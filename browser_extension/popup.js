// Popup расширения: настройки моста, онбординг, список записей для текущего
// домена и кнопки безопасного автозаполнения через content script.
(() => {
  'use strict';
  const lib = globalThis.LanSyncAutofill;
  const DEFAULT_URL = 'http://127.0.0.1:48731';

  const urlInput = document.getElementById('url');
  const tokenInput = document.getElementById('token');
  const statusBox = document.getElementById('status');
  const onboarding = document.getElementById('onboarding');
  const siteDomain = document.getElementById('site-domain');
  const entriesBox = document.getElementById('entries');
  const refreshButton = document.getElementById('refresh');

  let activeTab = null;
  let currentDomain = '';

  function setStatus(text) {
    statusBox.textContent = String(text || '');
  }

  function storageGet(keys) {
    return new Promise((resolve) => {
      try {
        chrome.storage.local.get(keys, (result) => resolve(result || {}));
      } catch (_error) {
        resolve({});
      }
    });
  }

  function storageSet(values) {
    return new Promise((resolve) => {
      try {
        chrome.storage.local.set(values, () => resolve(true));
      } catch (_error) {
        resolve(false);
      }
    });
  }

  function sendRuntimeMessage(message) {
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

  function sendTabMessage(message) {
    if (!activeTab || typeof activeTab.id !== 'number') {
      return Promise.resolve({ ok: false, error: 'Активная вкладка недоступна' });
    }
    return new Promise((resolve) => {
      try {
        chrome.tabs.sendMessage(activeTab.id, message, (result) => {
          if (chrome.runtime.lastError) {
            resolve({ ok: false, error: 'Обновите страницу и повторите' });
            return;
          }
          resolve(result || { ok: false, error: 'Страница не ответила' });
        });
      } catch (_error) {
        resolve({ ok: false, error: 'Не удалось связаться со страницей' });
      }
    });
  }

  async function loadConfig() {
    const stored = await storageGet(['bridgeUrl', 'token', 'onboardingDone']);
    urlInput.value = lib.sanitizeBridgeUrl(stored.bridgeUrl || DEFAULT_URL) || DEFAULT_URL;
    tokenInput.value = String(stored.token || '');
    if (stored.onboardingDone) {
      onboarding.removeAttribute('open');
    }
  }

  async function saveConfig() {
    const url = lib.sanitizeBridgeUrl(urlInput.value.trim() || DEFAULT_URL);
    if (!url) {
      setStatus('Адрес моста должен быть http://127.0.0.1:<порт> или http://localhost:<порт>.');
      return false;
    }
    const token = tokenInput.value.trim();
    if (!token) {
      setStatus('Введите токен моста Vault.');
      return false;
    }
    urlInput.value = url;
    tokenInput.value = token;
    await storageSet({ bridgeUrl: url, token });
    setStatus('Настройки сохранены.');
    return true;
  }

  async function markOnboardingDone() {
    onboarding.removeAttribute('open');
    await storageSet({ onboardingDone: true });
  }

  async function ping() {
    setStatus('Проверка связи…');
    const result = await sendRuntimeMessage({ type: 'ping' });
    if (!result || !result.ok) {
      setStatus('Ошибка: ' + ((result && result.error) || 'мост недоступен'));
      return;
    }
    const version = result.apiVersion || result.version || 1;
    setStatus(
      'Связь есть (API v' + version + '). Vault ' +
      (result.initialized ? 'создан и готов.' : 'ещё не создан в приложении LAN Sync.')
    );
    if (result.initialized) {
      await markOnboardingDone();
    }
  }

  function kindLabel(kind) {
    if (kind === 'card') {
      return 'Карта';
    }
    if (kind === 'address') {
      return 'Адрес';
    }
    if (kind === 'passkey') {
      return 'Passkey';
    }
    if (kind === 'note') {
      return 'Заметка';
    }
    return 'Логин';
  }

  function makeButton(label, onClick, secondary) {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = label;
    button.className = secondary ? 'secondary small' : 'small';
    button.addEventListener('click', () => {
      button.disabled = true;
      Promise.resolve(onClick()).finally(() => {
        button.disabled = false;
      });
    });
    return button;
  }

  async function fillLogin(entry, mode) {
    let username = mode === 'password' ? '' : (entry.username || '');
    let password = '';
    if (mode === 'password' || mode === 'both') {
      const secret = await sendRuntimeMessage({ type: 'password', id: entry.id, domain: currentDomain });
      if (!secret || !secret.ok) {
        setStatus('Ошибка: ' + ((secret && secret.error) || 'не удалось получить пароль'));
        return;
      }
      password = secret.password || '';
      if (mode === 'both') {
        username = secret.username || username;
      }
    }
    if (!username && !password) {
      setStatus('В записи нет логина или пароля.');
      return;
    }
    const result = await sendTabMessage({ type: 'lansync-fill-login', username, password });
    if (result && result.ok) {
      setStatus('Заполнено.');
    } else {
      setStatus('Ошибка: ' + ((result && result.error) || 'поля входа не найдены'));
    }
  }

  async function fillTotp(entry) {
    const result = await sendRuntimeMessage({ type: 'totp', id: entry.id, domain: currentDomain });
    if (!result || !result.ok) {
      setStatus('Ошибка: ' + ((result && result.error) || 'не удалось получить TOTP'));
      return;
    }
    const fill = await sendTabMessage({ type: 'lansync-fill-totp', code: result.code || '' });
    if (fill && fill.ok) {
      setStatus('Код TOTP заполнен (действует ещё ' + (result.remainingSeconds || 0) + ' с).');
    } else {
      setStatus('Ошибка: ' + ((fill && fill.error) || 'поле для кода не найдено'));
    }
  }

  async function fillCard(entry) {
    const result = await sendRuntimeMessage({ type: 'card', id: entry.id, domain: currentDomain });
    if (!result || !result.ok) {
      setStatus('Ошибка: ' + ((result && result.error) || 'не удалось получить карту'));
      return;
    }
    const fill = await sendTabMessage({
      type: 'lansync-fill-card',
      data: {
        number: result.number || '',
        expiry: result.expiry || '',
        holder: result.holder || ''
      }
    });
    if (fill && fill.ok) {
      setStatus('Карта заполнена (CVV не заполняется автоматически).');
    } else {
      setStatus('Ошибка: ' + ((fill && fill.error) || 'поля карты не найдены'));
    }
  }

  async function fillAddress(entry) {
    const result = await sendRuntimeMessage({ type: 'address', id: entry.id, domain: currentDomain });
    if (!result || !result.ok) {
      setStatus('Ошибка: ' + ((result && result.error) || 'не удалось получить адрес'));
      return;
    }
    const fill = await sendTabMessage({
      type: 'lansync-fill-address',
      data: {
        fullName: result.fullName || '',
        address: result.address || '',
        city: result.city || '',
        region: result.region || '',
        postalCode: result.postalCode || '',
        country: result.country || '',
        phone: result.phone || '',
        email: result.email || '',
        company: result.company || ''
      }
    });
    if (fill && fill.ok) {
      setStatus('Адрес заполнен.');
    } else {
      setStatus('Ошибка: ' + ((fill && fill.error) || 'поля адреса не найдены'));
    }
  }

  async function copyText(value) {
    try {
      await navigator.clipboard.writeText(value);
      setStatus('Скопировано.');
    } catch (_error) {
      setStatus('Не удалось скопировать в буфер обмена.');
    }
  }

  function renderEntries(entries) {
    while (entriesBox.firstChild) {
      entriesBox.removeChild(entriesBox.firstChild);
    }
    if (!entries || entries.length === 0) {
      const empty = document.createElement('div');
      empty.className = 'meta';
      empty.textContent = 'Записей для этого домена не найдено.';
      entriesBox.appendChild(empty);
      return;
    }
    for (const entry of entries) {
      const card = document.createElement('div');
      card.className = 'card';

      const title = document.createElement('div');
      title.className = 'title';
      title.textContent = entry.title || currentDomain;
      card.appendChild(title);

      const meta = document.createElement('div');
      meta.className = 'meta';
      meta.textContent = [kindLabel(entry.kind), entry.username, entry.host].filter(Boolean).join(' · ');
      card.appendChild(meta);

      const row = document.createElement('div');
      row.className = 'row';
      if (entry.kind === 'login') {
        row.appendChild(makeButton('Заполнить', () => fillLogin(entry, 'both'), false));
        row.appendChild(makeButton('Логин', () => fillLogin(entry, 'username'), true));
        row.appendChild(makeButton('Пароль', () => fillLogin(entry, 'password'), true));
        if (entry.hasTotp) {
          row.appendChild(makeButton('TOTP', () => fillTotp(entry), true));
        }
      } else if (entry.kind === 'card') {
        row.appendChild(makeButton('Заполнить карту', () => fillCard(entry), false));
        const hint = document.createElement('div');
        hint.className = 'meta';
        hint.textContent = 'CVV не автозаполняется.';
        card.appendChild(row);
        card.appendChild(hint);
        entriesBox.appendChild(card);
        continue;
      } else if (entry.kind === 'address') {
        row.appendChild(makeButton('Заполнить адрес', () => fillAddress(entry), false));
      } else if (entry.kind === 'passkey') {
        const info = entry.passkey || {};
        if (info.credentialId) {
          row.appendChild(makeButton('Скопировать ID', () => copyText(info.credentialId), true));
        }
        const hint = document.createElement('div');
        hint.className = 'passkey-hint';
        hint.textContent = 'Вход по passkey выполняется на странице входа (rpId: ' +
          (info.rpId || entry.host || '') + '). Создание passkey — в приложении LAN Sync.';
        card.appendChild(row);
        card.appendChild(hint);
        entriesBox.appendChild(card);
        continue;
      }
      card.appendChild(row);
      entriesBox.appendChild(card);
    }
  }

  async function loadEntries() {
    while (entriesBox.firstChild) {
      entriesBox.removeChild(entriesBox.firstChild);
    }
    if (!currentDomain) {
      const hint = document.createElement('div');
      hint.className = 'meta';
      hint.textContent = 'Откройте страницу сайта (http:// или https://).';
      entriesBox.appendChild(hint);
      return;
    }
    const result = await sendRuntimeMessage({ type: 'entries', domain: currentDomain });
    if (!result || !result.ok) {
      const error = document.createElement('div');
      error.className = 'meta';
      error.textContent = 'Ошибка: ' + ((result && result.error) || 'не удалось загрузить записи');
      entriesBox.appendChild(error);
      return;
    }
    renderEntries(result.entries || []);
  }

  async function detectActiveTab() {
    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      activeTab = tabs && tabs.length > 0 ? tabs[0] : null;
    } catch (_error) {
      activeTab = null;
    }
    const url = activeTab && typeof activeTab.url === 'string' ? activeTab.url : '';
    currentDomain = lib.extractHost(url);
    siteDomain.textContent = currentDomain || '—';
  }

  document.getElementById('save').addEventListener('click', async () => {
    await saveConfig();
  });
  document.getElementById('ping').addEventListener('click', async () => {
    const saved = await saveConfig();
    if (saved) {
      await ping();
    }
  });
  refreshButton.addEventListener('click', async () => {
    await loadEntries();
  });

  (async () => {
    await loadConfig();
    await detectActiveTab();
    await loadEntries();
  })();
})();
