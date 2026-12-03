importScripts('bookmarks.js');

const HOST = 'com.smartfull.imackpeek.bookmarks';
let port = null;
let waiting = false;
let timer = null;
let responseTimeout = null;
let instanceID;
let profileID;
let pendingAck = null;
let availableProfiles = [];

const ready = (async () => {
  const stored = await chrome.storage.local.get(['instanceID', 'profileID', 'pendingAck']);
  instanceID = stored.instanceID || crypto.randomUUID();
  profileID = stored.profileID;
  pendingAck = stored.pendingAck || null;
  await chrome.storage.local.set({instanceID});
})();

function schedule(delay = 3000) {
  clearTimeout(timer);
  timer = setTimeout(poll, delay);
}
async function status(text) { await chrome.storage.local.set({status:text}); }
function connect() {
  if (port) return port;
  port = chrome.runtime.connectNative(HOST);
  const current = port;
  current.onMessage.addListener(response => { void receive(response); });
  current.onDisconnect.addListener(() => {
    // Access lastError to consume Chrome's disconnect diagnostic; product text is friendly.
    void chrome.runtime.lastError;
    if (port !== current) return;
    port = null;
    waiting = false;
    clearTimeout(responseTimeout);
    void status('Aguardando o iMackPeek. Abra o app para conectar este navegador.');
    schedule();
  });
  return current;
}
async function poll() {
  if (waiting) return;
  waiting = true;
  try {
    await ready;
    const snapshot = await IMackPeekBookmarks.readSnapshot(chrome.bookmarks);
    const message = {command:'poll', instanceID, snapshot};
    if (profileID) message.profileID = profileID;
    if (pendingAck) message.writeAck = pendingAck;
    connect().postMessage(message);
    responseTimeout = setTimeout(() => {
      if (port) port.disconnect();
      port = null; waiting = false;
      void status('O iMackPeek ainda não respondeu. Tentando novamente…');
      schedule();
    }, 15000);
  } catch (_) {
    waiting = false;
    await status('Não foi possível conectar ao iMackPeek. Abra o app e tente novamente.');
    schedule();
  }
}
async function receive(response) {
  clearTimeout(responseTimeout);
  let nextDelay = 3000;
  try {
    if (!response || !Array.isArray(response.profiles)) throw new Error('Resposta inválida');
    availableProfiles = response.profiles;
    await chrome.storage.local.set({profiles:availableProfiles});
    if (response.error) {
      await status(response.error);
      return;
    }
    if (!response.profileID) {
      await status('Escolha o perfil deste navegador para conectar ao iMackPeek.');
      return;
    }
    profileID = response.profileID;
    await chrome.storage.local.set({profileID});
    const request = response.write;
    if (pendingAck && (!request || request.id !== pendingAck.requestID)) {
      pendingAck = null;
      await chrome.storage.local.remove('pendingAck');
    }
    if (request && request.id !== pendingAck?.requestID) {
      await status('Aplicando favoritos…');
      try {
        const result = await IMackPeekBookmarks.applyTree(chrome.bookmarks, request.tree, request.expectedTree);
        pendingAck = {requestID:request.id, idMapping:result.idMapping};
      } catch (error) {
        const conflict = String(error.message).includes('mudaram durante');
        pendingAck = {requestID:request.id, idMapping:{}, error:conflict ? 'changedDuringSync' : 'Não foi possível aplicar todos os favoritos no navegador. O iMackPeek tentará novamente.'};
      }
      await chrome.storage.local.set({pendingAck});
      await status(pendingAck.error ? 'Aguardando uma nova tentativa do iMackPeek.' : 'Favoritos atualizados.');
      // Acknowledge immediately in the next serialized cycle, with the actual browser tree.
      nextDelay = 50;
      return;
    }
    await status('Conectado ao iMackPeek. Sincronização disponível.');
  } catch (_) {
    await status('Não foi possível conversar com o iMackPeek. Tentando novamente…');
  } finally {
    waiting = false;
    schedule(nextDelay);
  }
}

for (const name of ['onCreated', 'onChanged', 'onRemoved', 'onMoved', 'onChildrenReordered']) {
  chrome.bookmarks[name].addListener(() => { if (!waiting) schedule(100); });
}
chrome.alarms.onAlarm.addListener(alarm => { if (alarm.name === 'imackpeek-sync') void poll(); });
chrome.runtime.onStartup.addListener(() => { void poll(); });
chrome.runtime.onInstalled.addListener(() => {
  void chrome.alarms.create('imackpeek-sync', {periodInMinutes:0.5});
  void poll();
});
chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.command !== 'selectProfile') return false;
  (async () => {
    await ready;
    if (!availableProfiles.some(profile => profile.id === message.profileID)) {
      sendResponse({error:'Atualize a conexão antes de escolher um perfil.'});
      return;
    }
    if (waiting) { sendResponse({error:'Aguarde a atualização em andamento e tente novamente.'}); return; }
    profileID = message.profileID;
    pendingAck = null;
    await chrome.storage.local.set({profileID});
    await chrome.storage.local.remove('pendingAck');
    sendResponse({ok:true});
    schedule(0);
  })().catch(() => sendResponse({error:'Não foi possível guardar a escolha do perfil.'}));
  return true;
});
void chrome.alarms.create('imackpeek-sync', {periodInMinutes:0.5});
void poll();
