const DEFAULT_URL = 'http://127.0.0.1:48731';
const urlInput = document.getElementById('url');
const tokenInput = document.getElementById('token');
const statusBox = document.getElementById('status');

function setStatus(text) {
  statusBox.textContent = text;
}

async function loadConfig() {
  const stored = await chrome.storage.local.get(['bridgeUrl', 'token']);
  urlInput.value = stored.bridgeUrl || DEFAULT_URL;
  tokenInput.value = stored.token || '';
}

async function saveConfig() {
  await chrome.storage.local.set({
    bridgeUrl: (urlInput.value.trim() || DEFAULT_URL).replace(/\/+$/, ''),
    token: tokenInput.value.trim(),
  });
  setStatus('Настройки сохранены.');
}

async function ping() {
  setStatus('Проверка…');
  chrome.runtime.sendMessage({ type: 'ping' }, (result) => {
    if (!result) {
      setStatus('Нет ответа от фонового скрипта.');
    } else if (result.ok) {
      setStatus('Связь есть. Vault ' + (result.initialized ? 'создан и готов.' : 'ещё не создан в приложении.'));
    } else {
      setStatus('Ошибка: ' + (result.error || 'неизвестно'));
    }
  });
}

document.getElementById('save').addEventListener('click', async () => {
  await saveConfig();
});
document.getElementById('ping').addEventListener('click', async () => {
  await saveConfig();
  ping();
});
loadConfig();
