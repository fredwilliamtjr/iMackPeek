const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const {randomUUID} = require('node:crypto');
const workerSource = fs.readFileSync(require.resolve('../service_worker.js'), 'utf8');
const flush = () => new Promise(resolve => setImmediate(resolve));
function event() {
  const listeners = [];
  return {addListener(fn) { listeners.push(fn); }, emit(value) { for (const fn of listeners) fn(value); }};
}
async function worker(initial = {}) {
  const stored = {...initial};
  const messages = [];
  const timers = new Map();
  let nextTimer = 1, connectionCount = 0, applyCount = 0;
  let tree = {bar:[],other:[]};
  const port = {onMessage:event(),onDisconnect:event(),postMessage(value) { messages.push(structuredClone(value)); },disconnect() { this.onDisconnect.emit(); }};
  const bookmarks = Object.fromEntries(['onCreated','onChanged','onRemoved','onMoved','onChildrenReordered'].map(name=>[name,event()]));
  const chrome = {
    bookmarks,
    storage:{local:{
      async get(keys) { return Object.fromEntries(keys.filter(key=>key in stored).map(key=>[key,structuredClone(stored[key])])); },
      async set(value) { Object.assign(stored,structuredClone(value)); },
      async remove(key) { delete stored[key]; }
    }},
    runtime:{connectNative() { connectionCount++; return port; },onStartup:event(),onInstalled:event(),onMessage:event()},
    alarms:{onAlarm:event(),async create() {}}
  };
  vm.runInNewContext(workerSource, {
    chrome,crypto:{randomUUID},importScripts() {},
    setTimeout(fn, delay) { const id=nextTimer++; timers.set(id,{fn,delay}); return id; },
    clearTimeout(id) { timers.delete(id); },
    IMackPeekBookmarks:{
      async readSnapshot() { return structuredClone(tree); },
      async applyTree(_api, desired) {
        applyCount++;
        bookmarks.onCreated.emit(); bookmarks.onMoved.emit();
        await Promise.resolve();
        tree = {bar:desired.bar.map(n=>({...n,id:'99'})),other:[]};
        return {tree,idMapping:{new:'99'}};
      }
    }
  });
  await flush();
  return {
    stored,messages,port,bookmarks,
    get connectionCount() { return connectionCount; },
    get applyCount() { return applyCount; },
    async receive(value) { port.onMessage.emit(value); await flush(); },
    async fire(delay) {
      const entry = [...timers].find(([,timer])=>timer.delay===delay);
      assert.ok(entry, `timer ${delay} should be scheduled`);
      timers.delete(entry[0]); entry[1].fn(); await flush();
    }
  };
}
const profile = {id:'chrome:fixture',name:'Fixture',browser:'chrome'};
const request = {id:'write-1',tree:{bar:[{id:'new',title:'New',url:'https://new.test',children:[]}],other:[]},expectedTree:{bar:[],other:[]}};

test('serializes event storms, persists the actual write acknowledgement and reuses one native port', async () => {
  const state = await worker();
  assert.equal(state.messages.length,1);
  for (let i=0;i<10;i++) state.bookmarks.onChanged.emit();
  assert.equal(state.messages.length,1);
  await state.receive({profileID:profile.id,profiles:[profile],write:request});
  assert.equal(state.applyCount,1);
  assert.equal(state.stored.pendingAck.requestID,request.id);
  await state.fire(50);
  assert.equal(state.messages.length,2);
  assert.equal(state.messages[1].writeAck.idMapping.new,'99');
  assert.equal(state.messages[1].snapshot.bar[0].id,'99');
  await state.receive({profileID:profile.id,profiles:[profile]});
  assert.equal(state.stored.pendingAck,undefined);
  await state.fire(3000);
  assert.equal(state.messages.length,3);
  assert.equal(state.messages[2].writeAck,undefined);
  assert.equal(state.connectionCount,1);
});

test('replays a persisted ack after worker restart without applying the request again', async () => {
  const state = await worker({profileID:profile.id,pendingAck:{requestID:request.id,idMapping:{new:'99'}}});
  assert.equal(state.messages[0].writeAck.requestID,request.id);
  await state.receive({profileID:profile.id,profiles:[profile],write:request});
  assert.equal(state.applyCount,0);
  await state.fire(3000);
  assert.equal(state.messages[1].writeAck.requestID,request.id);
});

test('connection errors retry after three seconds without recursive polling', async () => {
  const state = await worker();
  await state.receive({profiles:[],error:'Escolha o perfil novamente.'});
  assert.equal(state.messages.length,1);
  assert.equal(state.stored.status,'Escolha o perfil novamente.');
  await state.fire(3000);
  assert.equal(state.messages.length,2);
});
