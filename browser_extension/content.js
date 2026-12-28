// Content script (isolated world): безопасное автозаполнение полей входа,
// TOTP, карт и адресов, подсказки при фокусе и мост page_hook → background для
// WebAuthn assertion. Значения полей не логируются и не отправляются на
// сторонние домены; автоматический submit не выполняется.
(() => {
  'use strict';
  const lib = globalThis.LanSyncAutofill;
  if (!lib || typeof chrome === 'undefined' || !chrome.runtime) {
    return;
  }

  const FIELD_SELECTOR = [
    'input:not([type="hidden"]):not([type="submit"]):not([type="button"])',
    ':not([type="checkbox"]):not([type="radio"]):not([type="file"])',
    ', textarea'
  ].join('');

  let panel = null;
  let panelAnchor = null;
  let requestSerial = 0;

  function isVisible(element) {
    if (!element || !element.isConnected) {
      return false;
    }
    if (element.disabled || element.readOnly) {
      return false;
    }
    const type = String(element.type || 'text').toLowerCase();
    if (type === 'hidden') {
      return false;
    }
    try {
      const style = window.getComputedStyle(element);
      if (!style || style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0') {
        return false;
      }
      const rect = element.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) {
        return false;
      }
    } catch (_error) {
      return true;
    }
    return true;
  }

  function labelTextOf(element) {
    try {
      if (element.labels && element.labels.length > 0) {
        return Array.from(element.labels)
          .map((label) => label.textContent || '')
          .join(' ')
          .trim();
      }
      if (element.id && typeof CSS !== 'undefined' && typeof CSS.escape === 'function') {
        const label = document.querySelector('label[for="' + CSS.escape(element.id) + '"]');
        if (label) {
          return (label.textContent || '').trim();
        }
      }
      const parentLabel = element.closest ? element.closest('label') : null;
      if (parentLabel) {
        return (parentLabel.textContent || '').trim();
      }
    } catch (_error) {
      return '';
    }
    return '';
  }

  function describe(element) {
    return {
      type: element.type || 'text',
      autocomplete: element.getAttribute('autocomplete') || '',
      name: element.getAttribute('name') || '',
      id: element.id || '',
      placeholder: element.getAttribute('placeholder') || '',
      ariaLabel: element.getAttribute('aria-label') || '',
      labelText: labelTextOf(element),
      disabled: element.disabled === true,
      readOnly: element.readOnly === true,
      hidden: !isVisible(element),
      visible: isVisible(element)
    };
  }

  function kindOf(element) {
    if (!(element instanceof HTMLInputElement) && !(element instanceof HTMLTextAreaElement)) {
      return null;
    }
    return lib.detectFieldKind(describe(element));
  }

  function setElementValue(element, value) {
    if (!element || value === undefined || value === null) {
      return false;
    }
    const descriptor = describe(element);
    if (!lib.isFillableDescriptor(descriptor)) {
      return false;
    }
    const proto = element instanceof HTMLTextAreaElement
      ? HTMLTextAreaElement.prototype
      : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, 'value');
    if (setter && typeof setter.set === 'function') {
      setter.set.call(element, String(value));
    } else {
      element.value = String(value);
    }
    element.dispatchEvent(new Event('input', { bubbles: true }));
    element.dispatchEvent(new Event('change', { bubbles: true }));
    return true;
  }

  function collectFields() {
    const result = [];
    const elements = document.querySelectorAll(FIELD_SELECTOR);
    for (const element of elements) {
      if (!isVisible(element)) {
        continue;
      }
      const kind = kindOf(element);
      if (kind) {
        result.push({ element, kind });
      }
    }
    return result;
  }

  function findFields(kind) {
    return collectFields().filter((item) => item.kind === kind);
  }

  function fillFirst(kind, value) {
    if (value === undefined || value === null || String(value) === '') {
      return false;
    }
    const fields = findFields(kind);
    if (fields.length === 0) {
      return false;
    }
    return setElementValue(fields[0].element, value);
  }

  function fillLogin(data) {
    const filledUsername = fillFirst('username', data.username) || fillFirst('email', data.username);
    const filledPassword = fillFirst('password', data.password);
    return filledUsername || filledPassword;
  }

  function fillTotp(data) {
    const code = lib.normalizeOtp(data.code || '');
    if (!code) {
      return false;
    }
    let fields = findFields('otp');
    if (fields.length === 0) {
      const candidates = document.querySelectorAll('input, textarea');
      for (const element of candidates) {
        if (!isVisible(element)) {
          continue;
        }
        const ac = String(element.getAttribute('autocomplete') || '').toLowerCase();
        if (ac.split(/\s+/).includes('one-time-code')) {
          fields = [{ element, kind: 'otp' }];
          break;
        }
      }
    }
    if (fields.length === 0) {
      return false;
    }
    return setElementValue(fields[0].element, code);
  }

  function fillCard(data) {
    let filled = false;
    const number = data.number ? lib.formatCardNumber(data.number) : '';
    if (number) {
      filled = fillFirst('cardNumber', number) || filled;
    }
    const expMonth = lib.normalizeExpiryMonth(data.expiry || '');
    const expYear = lib.normalizeExpiryYear(data.expiry || '');
    if (fillFirst('cardExpMonth', expMonth)) {
      filled = true;
    }
    if (fillFirst('cardExpYear', expYear)) {
      filled = true;
    }
    if (!findFields('cardExpMonth').length && !findFields('cardExpYear').length) {
      const expiry = lib.normalizeExpiry(data.expiry || '');
      if (expiry) {
        filled = fillFirst('cardExpiry', expiry) || filled;
      }
    }
    if (data.holder) {
      filled = fillFirst('cardHolder', data.holder) || filled;
    }
    // CVV/CVC намеренно не заполняется автоматически.
    return filled;
  }

  function fillAddress(data) {
    const mapping = [
      ['fullName', data.fullName],
      ['phone', data.phone],
      ['email', data.email],
      ['address', data.address],
      ['city', data.city],
      ['region', data.region],
      ['postalCode', data.postalCode],
      ['country', data.country],
      ['company', data.company]
    ];
    let filled = false;
    for (const [kind, value] of mapping) {
      if (value && fillFirst(kind, value)) {
        filled = true;
      }
    }
    return filled;
  }

  function sendMessage(message) {
    return new Promise((resolve) => {
      try {
        chrome.runtime.sendMessage(message, (result) => {
          if (chrome.runtime.lastError) {
            resolve({ ok: false, error: 'Фоновый скрипт недоступен' });
            return;
          }
          resolve(result || { ok: false, error: 'Нет ответа от расширения' });
        });
      } catch (_error) {
        resolve({ ok: false, error: 'Расширение недоступно' });
      }
    });
  }

  function domainOfPage() {
    return lib.normalizeDomain(window.location.hostname || '');
  }

  function ensurePanel() {
    if (panel) {
      return panel;
    }
    panel = document.createElement('div');
    panel.id = 'lansync-vault-panel';
    panel.setAttribute('role', 'listbox');
    panel.style.cssText = [
      'position:fixed',
      'z-index:2147483647',
      'background:#ffffff',
      'color:#102a26',
      'border:1px solid #b7d5cf',
      'border-radius:10px',
      'box-shadow:0 8px 24px rgba(0,0,0,0.18)',
      'font:13px system-ui,sans-serif',
      'min-width:240px',
      'max-width:360px',
      'display:none',
      'overflow:hidden'
    ].join(';');
    document.documentElement.appendChild(panel);
    return panel;
  }

  function hidePanel() {
    if (panel) {
      panel.style.display = 'none';
      while (panel.firstChild) {
        panel.removeChild(panel.firstChild);
      }
    }
    panelAnchor = null;
  }

  function makeButton(text, onClick) {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = text;
    button.style.cssText = [
      'display:block',
      'width:100%',
      'text-align:left',
      'padding:8px 10px',
      'border:0',
      'background:#ffffff',
      'cursor:pointer',
      'color:#102a26',
      'font:inherit'
    ].join(';');
    button.addEventListener('mousedown', (event) => {
      event.preventDefault();
    });
    button.addEventListener('click', () => {
      onClick();
    });
    return button;
  }

  function positionPanel(anchor) {
    if (!panel || !anchor) {
      return;
    }
    const rect = anchor.getBoundingClientRect();
    const width = Math.min(340, Math.max(240, window.innerWidth - 16));
    panel.style.width = width + 'px';
    panel.style.left = Math.max(8, Math.min(window.innerWidth - width - 8, rect.left)) + 'px';
    const maxTop = Math.max(8, window.innerHeight - 200);
    panel.style.top = Math.max(8, Math.min(maxTop, rect.bottom + 6)) + 'px';
    panel.style.display = 'block';
  }

  function appendHeader(text) {
    const header = document.createElement('div');
    header.textContent = text;
    header.style.cssText = 'padding:6px 10px;background:#00695c;color:#ffffff;font-weight:600;font-size:12px';
    panel.appendChild(header);
  }

  function kindLabel(entry) {
    if (entry.kind === 'card') {
      return 'Карта';
    }
    if (entry.kind === 'address') {
      return 'Адрес';
    }
    if (entry.kind === 'passkey') {
      return 'Passkey';
    }
    if (entry.kind === 'note') {
      return 'Заметка';
    }
    return 'Вход';
  }

  async function fillEntry(entry, domain) {
    if (entry.kind === 'login') {
      const result = await sendMessage({ type: 'password', id: entry.id, domain });
      if (!result.ok) {
        return false;
      }
      return fillLogin({ username: result.username || entry.username || '', password: result.password || '' });
    }
    if (entry.kind === 'card') {
      const result = await sendMessage({ type: 'card', id: entry.id, domain });
      if (!result.ok) {
        return false;
      }
      return fillCard(result);
    }
    if (entry.kind === 'address') {
      const result = await sendMessage({ type: 'address', id: entry.id, domain });
      if (!result.ok) {
        return false;
      }
      return fillAddress(result);
    }
    return false;
  }

  async function fillTotpEntry(entry, domain) {
    const result = await sendMessage({ type: 'totp', id: entry.id, domain });
    if (!result.ok) {
      return false;
    }
    return fillTotp({ code: result.code || '' });
  }

  async function showSuggestions(anchor) {
    const domain = domainOfPage();
    if (!domain) {
      return;
    }
    const serial = ++requestSerial;
    const result = await sendMessage({ type: 'entries', domain });
    if (serial !== requestSerial) {
      return;
    }
    if (!result || !result.ok || !Array.isArray(result.entries) || result.entries.length === 0) {
      hidePanel();
      return;
    }
    const box = ensurePanel();
    while (box.firstChild) {
      box.removeChild(box.firstChild);
    }
    appendHeader('LAN Sync Vault');
    panelAnchor = anchor;
    for (const entry of result.entries.slice(0, 8)) {
      const row = document.createElement('div');
      row.style.cssText = 'display:flex;align-items:stretch;border-top:1px solid #e0f2ef';
      const title = [entry.title || domain, entry.username || entry.host || ''].filter(Boolean).join(' · ');
      const fillButton = makeButton(title + ' [' + kindLabel(entry) + ']', async () => {
        hidePanel();
        await fillEntry(entry, domain);
      });
      fillButton.title = title;
      row.appendChild(fillButton);
      if (entry.kind === 'login' && entry.hasTotp) {
        const totpButton = makeButton('TOTP', async () => {
          hidePanel();
          await fillTotpEntry(entry, domain);
        });
        totpButton.style.width = '64px';
        totpButton.style.textAlign = 'center';
        totpButton.style.borderLeft = '1px solid #e0f2ef';
        row.appendChild(totpButton);
      }
      box.appendChild(row);
    }
    positionPanel(anchor);
  }

  function handleFocus(event) {
    const target = event.target;
    if (!(target instanceof HTMLInputElement)) {
      return;
    }
    const kind = kindOf(target);
    if (!['username', 'email', 'password', 'otp'].includes(kind)) {
      return;
    }
    showSuggestions(target);
  }

  document.addEventListener('focusin', handleFocus, true);
  document.addEventListener('mousedown', (event) => {
    if (panel && panel.style.display === 'block' && !panel.contains(event.target)) {
      hidePanel();
    }
  }, true);
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') {
      hidePanel();
    }
  }, true);
  window.addEventListener('scroll', () => {
    if (panelAnchor) {
      positionPanel(panelAnchor);
    }
  }, true);
  window.addEventListener('resize', hidePanel, true);

  chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
    if (!sender || sender.id !== chrome.runtime.id || !message || typeof message !== 'object') {
      return;
    }
    const type = String(message.type || '');
    if (type === 'lansync-ping-content') {
      sendResponse({ ok: true, version: '2.0.0' });
      return;
    }
    if (type === 'lansync-fill-login') {
      const ok = fillLogin({ username: message.username || '', password: message.password || '' });
      sendResponse(ok ? { ok: true } : { ok: false, error: 'Поля входа не найдены' });
      return;
    }
    if (type === 'lansync-fill-totp') {
      const ok = fillTotp({ code: message.code || '' });
      sendResponse(ok ? { ok: true } : { ok: false, error: 'Поле для кода не найдено' });
      return;
    }
    if (type === 'lansync-fill-card') {
      const ok = fillCard(message.data || {});
      sendResponse(ok ? { ok: true } : { ok: false, error: 'Поля карты не найдены' });
      return;
    }
    if (type === 'lansync-fill-address') {
      const ok = fillAddress(message.data || {});
      sendResponse(ok ? { ok: true } : { ok: false, error: 'Поля адреса не найдены' });
      return;
    }
  });

  window.addEventListener('message', (event) => {
    if (event.source !== window || event.origin !== window.location.origin) {
      return;
    }
    const data = event.data;
    if (!data || data.source !== 'lansync-page-hook' || data.type !== 'passkey-get') {
      return;
    }
    const requestId = String(data.requestId || '');
    if (!requestId) {
      return;
    }
    const domain = domainOfPage();
    const rpId = lib.normalizeDomain(data.rpId || '');
    if (!domain || !rpId || !lib.rpIdMatchesDomain(rpId, domain)) {
      window.postMessage({
        source: 'lansync-content',
        type: 'passkey-assertion-result',
        requestId,
        ok: false,
        fallback: true
      }, event.origin);
      return;
    }
    sendMessage({
      type: 'passkeyAssertion',
      rpId,
      domain,
      challenge: String(data.challenge || ''),
      origin: window.location.origin
    }).then((result) => {
      if (result && result.ok) {
        window.postMessage({
          source: 'lansync-content',
          type: 'passkey-assertion-result',
          requestId,
          ok: true,
          id: result.id,
          credentialId: result.credentialId,
          rpId: result.rpId,
          authenticatorData: result.authenticatorData,
          clientDataJSON: result.clientDataJSON,
          signature: result.signature,
          signCount: result.signCount
        }, event.origin);
      } else {
        window.postMessage({
          source: 'lansync-content',
          type: 'passkey-assertion-result',
          requestId,
          ok: false,
          fallback: true
        }, event.origin);
      }
    });
  });
})();
