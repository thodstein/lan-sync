// Page-context hook для navigator.credentials.get (WebAuthn assertion).
// Работает в MAIN world, не имеет доступа к chrome.* и общается с content
// script через window.postMessage с проверкой source/origin.
(() => {
  'use strict';
  if (window.__lanSyncPasskeyHookInstalled) {
    return;
  }
  const credentials = navigator.credentials;
  if (!credentials || typeof credentials.get !== 'function' || typeof PublicKeyCredential === 'undefined') {
    return;
  }
  window.__lanSyncPasskeyHookInstalled = true;
  const originalGet = credentials.get.bind(credentials);
  const pending = new Map();
  let sequence = 0;

  function bufferToBase64Url(buffer) {
    if (!buffer) {
      return '';
    }
    const bytes = buffer instanceof ArrayBuffer
      ? new Uint8Array(buffer)
      : new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength);
    let binary = '';
    for (let i = 0; i < bytes.length; i++) {
      binary += String.fromCharCode(bytes[i]);
    }
    return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }

  function base64UrlToBuffer(value) {
    const normalized = String(value || '').replace(/-/g, '+').replace(/_/g, '/');
    const padded = normalized + '='.repeat((4 - (normalized.length % 4)) % 4);
    const binary = atob(padded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    return bytes.buffer;
  }

  function buildCredential(data) {
    const credentialId = String(data.credentialId || data.id || '');
    const response = {
      clientDataJSON: base64UrlToBuffer(data.clientDataJSON),
      authenticatorData: base64UrlToBuffer(data.authenticatorData),
      signature: base64UrlToBuffer(data.signature),
      userHandle: null,
      getTransports: () => ['internal']
    };
    const credential = {
      id: credentialId,
      rawId: base64UrlToBuffer(credentialId),
      type: 'public-key',
      authenticatorAttachment: 'platform',
      response,
      getClientExtensionResults: () => ({}),
      toJSON: () => ({
        id: credentialId,
        rawId: base64UrlToBuffer(credentialId),
        type: 'public-key',
        authenticatorAttachment: 'platform',
        response: {
          clientDataJSON: data.clientDataJSON,
          authenticatorData: data.authenticatorData,
          signature: data.signature,
          userHandle: null
        },
        clientExtensionResults: {}
      })
    };
    return credential;
  }

  window.addEventListener('message', (event) => {
    if (event.source !== window || event.origin !== window.location.origin) {
      return;
    }
    const data = event.data;
    if (!data || data.source !== 'lansync-content' || data.type !== 'passkey-assertion-result') {
      return;
    }
    const requestId = String(data.requestId || '');
    const entry = pending.get(requestId);
    if (!entry) {
      return;
    }
    pending.delete(requestId);
    clearTimeout(entry.timer);
    if (data.ok === true && data.signature) {
      entry.resolve({ ok: true, data });
    } else {
      entry.resolve({ ok: false, fallback: true });
    }
  });

  async function hookedGet(options) {
    try {
      const publicKey = options && options.publicKey;
      const userActive = navigator.userActivation && navigator.userActivation.isActive === true;
      if (!publicKey || !publicKey.challenge || !publicKey.rpId || !userActive) {
        return originalGet(options);
      }
      const requestId = 'lansync-' + (++sequence) + '-' + Math.random().toString(36).slice(2);
      const result = await new Promise((resolve) => {
        const timer = setTimeout(() => {
          pending.delete(requestId);
          resolve({ ok: false, fallback: true });
        }, 8000);
        pending.set(requestId, { resolve, timer });
        const allowCredentials = Array.isArray(publicKey.allowCredentials)
          ? publicKey.allowCredentials.map((item) => ({
              id: item && item.id ? bufferToBase64Url(item.id) : '',
              type: item && item.type ? item.type : 'public-key'
            })).filter((item) => item.id)
          : [];
        window.postMessage({
          source: 'lansync-page-hook',
          type: 'passkey-get',
          requestId,
          rpId: String(publicKey.rpId || ''),
          challenge: bufferToBase64Url(publicKey.challenge),
          origin: window.location.origin,
          domain: window.location.hostname,
          allowCredentials
        }, window.location.origin);
      });
      if (!result.ok) {
        return originalGet(options);
      }
      return buildCredential(result.data);
    } catch (_error) {
      return originalGet(options);
    }
  }

  try {
    Object.defineProperty(CredentialsContainer.prototype, 'get', {
      value: function get(options) {
        return hookedGet(options);
      },
      configurable: true,
      writable: true
    });
  } catch (_error) {
    try {
      credentials.get = hookedGet;
    } catch (_ignored) {
      // Браузер запретил переопределение — остаётся штатный WebAuthn.
    }
  }
})();
