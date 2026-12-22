// Фоновый service worker: хранит адрес моста Vault и токен, проксирует
// запросы content script / popup к локальному HTTP-мосту LAN Sync Vault.
const DEFAULT_URL = 'http://127.0.0.1:48731';

async function getConfig() {
  const stored = await chrome.storage.local.get(['bridgeUrl', 'token']);
  return {
    bridgeUrl: (stored.bridgeUrl || DEFAULT_URL).replace(/\/+$/, ''),
    token: (stored.token || '').trim(),
  };
}

async function bridgeFetch(path, params = {}) {
  const { bridgeUrl, token } = await getConfig();
  if (!token) {
    return { ok: false, error: 'Токен моста Vault не настроен (откройте настройки Vault → Автозаполнение в браузере).' };
  }
  const url = new URL(bridgeUrl + path);
  url.searchParams.set('token', token);
  for (const [key, value] of Object.entries(params)) {
    if (value !== undefined && value !== null) {
      url.searchParams.set(key, String(value));
    }
  }
  try {
    const response = await fetch(url.toString(), { method: 'GET' });
    const data = await response.json();
    if (!response.ok) {
      return { ok: false, error: data.error || ('HTTP ' + response.status) };
    }
    return data;
  } catch (error) {
    return { ok: false, error: 'Мост Vault недоступен: ' + error };
  }
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  (async () => {
    switch (message.type) {
      case 'ping':
        sendResponse(await bridgeFetch('/api/ping'));
        break;
      case 'entries':
        sendResponse(await bridgeFetch('/api/entries', { domain: message.domain || '' }));
        break;
      case 'password':
        sendResponse(await bridgeFetch('/api/password', { id: message.id || '', domain: message.domain || '' }));
        break;
      default:
        sendResponse({ ok: false, error: 'Неизвестный запрос' });
    }
  })();
  return true;
});
