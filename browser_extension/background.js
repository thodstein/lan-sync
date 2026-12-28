// Фоновый service worker: хранит адрес локального моста Vault и токен,
// проксирует запросы popup/content script к 127.0.0.1 и проверяет привязку
// сообщений content script к домену страницы (origin binding).
if (typeof importScripts === 'function') {
  importScripts('lib.js');
}

const DEFAULT_URL = 'http://127.0.0.1:48731';
const REQUEST_TIMEOUT_MS = 8000;

function lib() {
  return globalThis.LanSyncAutofill;
}

async function getConfig() {
  const stored = await chrome.storage.local.get(['bridgeUrl', 'token']);
  const safeUrl = lib().sanitizeBridgeUrl(stored.bridgeUrl || DEFAULT_URL) || DEFAULT_URL;
  return {
    bridgeUrl: safeUrl,
    token: String(stored.token || '').trim()
  };
}

async function bridgeFetch(path, params = {}, options = {}) {
  const { bridgeUrl, token } = await getConfig();
  if (!token) {
    return {
      ok: false,
      error: 'Токен моста Vault не настроен (откройте настройки Vault → Автозаполнение в браузере).'
    };
  }
  const method = options.method === 'POST' ? 'POST' : 'GET';
  const url = new URL(bridgeUrl + path);
  url.searchParams.set('token', token);
  for (const [key, value] of Object.entries(params)) {
    if (value !== undefined && value !== null && value !== '') {
      url.searchParams.set(key, String(value));
    }
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
  try {
    const init = {
      method,
      credentials: 'omit',
      cache: 'no-store',
      signal: controller.signal,
      headers: {}
    };
    if (method === 'POST') {
      init.headers['content-type'] = 'application/json';
      init.body = JSON.stringify(options.body || {});
    }
    const response = await fetch(url.toString(), init);
    let data = null;
    try {
      data = await response.json();
    } catch (_error) {
      data = null;
    }
    if (!response.ok) {
      const message = data && typeof data.error === 'string'
        ? data.error
        : ('HTTP ' + response.status);
      return { ok: false, status: response.status, error: message };
    }
    if (!data || typeof data !== 'object') {
      return { ok: false, error: 'Некорректный ответ моста Vault' };
    }
    return data;
  } catch (_error) {
    return { ok: false, error: 'Мост Vault недоступен (проверьте, что LAN Sync запущен и мост включён).' };
  } finally {
    clearTimeout(timer);
  }
}

function senderHost(sender) {
  if (!sender || typeof sender.url !== 'string') {
    return '';
  }
  return lib().extractHost(sender.url);
}

function isExtensionPage(sender) {
  if (!sender || typeof sender.url !== 'string') {
    return false;
  }
  const extensionOrigin = chrome.runtime.getURL('');
  return sender.url.startsWith(extensionOrigin);
}

function contentSenderMatches(sender, domain) {
  const normalized = lib().normalizeDomain(domain || '');
  if (!normalized) {
    return false;
  }
  const host = senderHost(sender);
  return host !== '' && host === normalized;
}

function validateDomainField(domain) {
  return lib().normalizeDomain(domain || '');
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  (async () => {
    if (!message || typeof message !== 'object') {
      sendResponse({ ok: false, error: 'Некорректный запрос' });
      return;
    }
    const type = String(message.type || '');
    try {
      if (type === 'ping') {
        if (!isExtensionPage(sender)) {
          sendResponse({ ok: false, error: 'Запрос разрешён только расширению' });
          return;
        }
        sendResponse(await bridgeFetch('/api/ping'));
        return;
      }
      if (type === 'entries') {
        const domain = validateDomainField(message.domain);
        if (!domain) {
          sendResponse({ ok: false, error: 'Недопустимый домен' });
          return;
        }
        if (!isExtensionPage(sender) && !contentSenderMatches(sender, domain)) {
          sendResponse({ ok: false, error: 'Домен не совпадает с вкладкой' });
          return;
        }
        const q = String(message.q || '').trim().slice(0, 200);
        sendResponse(await bridgeFetch('/api/entries', { domain, q }));
        return;
      }
      if (type === 'password' || type === 'totp' || type === 'card' || type === 'address' || type === 'passkeys') {
        const domain = validateDomainField(message.domain);
        const id = String(message.id || '').trim().slice(0, 200);
        const rpId = lib().normalizeDomain(message.rpId || '');
        if (!domain) {
          sendResponse({ ok: false, error: 'Недопустимый домен' });
          return;
        }
        if (!isExtensionPage(sender) && !contentSenderMatches(sender, domain)) {
          sendResponse({ ok: false, error: 'Домен не совпадает с вкладкой' });
          return;
        }
        if (type === 'passkeys') {
          if (!rpId || !lib().rpIdMatchesDomain(rpId, domain)) {
            sendResponse({ ok: false, error: 'rpId не соответствует домену' });
            return;
          }
          sendResponse(await bridgeFetch('/api/passkeys', { rpId, domain }));
          return;
        }
        if (!id) {
          sendResponse({ ok: false, error: 'Не указан id записи' });
          return;
        }
        if (type === 'password') {
          sendResponse(await bridgeFetch('/api/password', { id, domain }));
        } else if (type === 'totp') {
          sendResponse(await bridgeFetch('/api/totp', { id, domain }));
        } else if (type === 'card') {
          // CVV намеренно не запрашивается и не автозаполняется.
          sendResponse(await bridgeFetch('/api/card', { id, domain }));
        } else {
          sendResponse(await bridgeFetch('/api/address', { id, domain }));
        }
        return;
      }
      if (type === 'passkeyAssertion') {
        const domain = validateDomainField(message.domain);
        const rpId = lib().normalizeDomain(message.rpId || '');
        if (!domain || !rpId || !lib().rpIdMatchesDomain(rpId, domain)) {
          sendResponse({ ok: false, error: 'rpId не соответствует домену' });
          return;
        }
        if (!contentSenderMatches(sender, domain)) {
          sendResponse({ ok: false, error: 'Домен не совпадает с вкладкой' });
          return;
        }
        const origin = String(message.origin || '');
        const originHost = lib().extractHost(origin);
        if (!originHost || originHost !== domain) {
          sendResponse({ ok: false, error: 'Origin не соответствует домену' });
          return;
        }
        const challenge = String(message.challenge || '').trim().slice(0, 512);
        if (!challenge) {
          sendResponse({ ok: false, error: 'Не указан challenge' });
          return;
        }
        const body = {
          rpId,
          domain,
          challenge,
          origin
        };
        const id = String(message.id || '').trim();
        const credentialId = String(message.credentialId || '').trim();
        if (id) {
          body.id = id.slice(0, 200);
        }
        if (credentialId) {
          body.credentialId = credentialId.slice(0, 512);
        }
        sendResponse(await bridgeFetch('/api/passkey/assertion', {}, { method: 'POST', body }));
        return;
      }
      sendResponse({ ok: false, error: 'Неизвестный запрос' });
    } catch (_error) {
      sendResponse({ ok: false, error: 'Внутренняя ошибка расширения' });
    }
  })();
  return true;
});
