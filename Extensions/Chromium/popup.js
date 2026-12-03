'use strict';
const profiles = document.getElementById('profile');
const feedback = document.getElementById('feedback');
const button = document.getElementById('connect');
async function refresh() {
  const state = await chrome.storage.local.get(['status', 'profiles', 'profileID']);
  document.getElementById('status').textContent = state.status || 'Aguardando o iMackPeek…';
  const previous = profiles.value || state.profileID;
  profiles.replaceChildren();
  for (const profile of state.profiles || []) {
    const option = document.createElement('option');
    option.value = profile.id;
    option.textContent = profile.name;
    option.selected = profile.id === previous;
    profiles.appendChild(option);
  }
  button.disabled = !profiles.value;
}
button.addEventListener('click', async () => {
  button.disabled = true;
  try {
    const response = await chrome.runtime.sendMessage({command:'selectProfile', profileID:profiles.value});
    feedback.textContent = response.error || 'Perfil conectado.';
  } catch (_) { feedback.textContent = 'Não foi possível conectar. Abra o iMackPeek e tente novamente.'; }
  button.disabled = !profiles.value;
});
chrome.storage.onChanged.addListener(() => { void refresh(); });
void refresh();
