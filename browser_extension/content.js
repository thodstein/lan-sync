// Встраиваемое в страницы автозаполнение: при фокусе на поле логина/пароля
// запрашивает подходящие записи Vault LAN Sync и показывает компактный список.
(() => {
  if (window.top !== window && !window.location.href.startsWith('http')) {
    return;
  }
  let popup = null;
  let activeInput = null;

  function ensurePopup() {
    if (popup) return popup;
    popup = document.createElement('div');
    popup.id = 'lansync-vault-popup';
    popup.style.cssText = [
      'position:fixed', 'z-index:2147483647', 'background:#ffffff', 'color:#102a26',
      'border:1px solid #b7d5cf', 'border-radius:10px', 'box-shadow:0 8px 24px rgba(0,0,0,0.18)',
      'font:13px system-ui,sans-serif', 'min-width:240px', 'max-width:360px', 'display:none',
      'overflow:hidden'
    ].join(';');
    document.documentElement.appendChild(popup);
    return popup;
  }

  function hidePopup() {
    if (popup) popup.style.display = 'none';
    activeInput = null;
  }

  function fillFields(usernameInput, passwordInput, username, password) {
    const setValue = (input, value) => {
      if (!input) return;
      const proto = input instanceof HTMLTextAreaElement
        ? HTMLTextAreaElement.prototype
        : HTMLInputElement.prototype;
      const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
      if (setter) setter.call(input, value); else input.value = value;
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
    };
    if (usernameInput && username) setValue(usernameInput, username);
    if (passwordInput && password) setValue(passwordInput, password);
  }

  function findPasswordInput(input) {
    const container = input.form || input.closest('form') || document;
    if (input.type === 'password') return input;
    const pass = container.querySelector('input[type="password"]');
    if (pass) return pass;
    return document.querySelector('input[type="password"]');
  }

  function findUsernameInput(passwordInput) {
    const container = passwordInput.form || passwordInput.closest('form') || passwordInput.parentElement;
    if (!container) return null;
    const candidates = Array.from(container.querySelectorAll('input'));
    const index = candidates.indexOf(passwordInput);
    for (let i = index - 1; i >= 0; i--) {
      const type = (candidates[i].type || 'text').toLowerCase();
      if (['text', 'email', 'tel', 'username'].includes(type)) return candidates[i];
    }
    for (const element of candidates) {
      const type = (element.type || 'text').toLowerCase();
      if (['text', 'email', 'tel', 'username'].includes(type)) return element;
    }
    return null;
  }

  async function showSuggestions(input) {
    const passwordInput = findPasswordInput(input);
    if (!passwordInput) return;
    const domain = window.location.hostname;
    chrome.runtime.sendMessage({ type: 'entries', domain }, (result) => {
      if (!result || !result.ok || !result.entries || result.entries.length === 0) {
        return;
      }
      activeInput = input;
      const box = ensurePopup();
      box.innerHTML = '';
      const header = document.createElement('div');
      header.textContent = 'LAN Sync Vault';
      header.style.cssText = 'padding:6px 10px;background:#00695c;color:#fff;font-weight:600;font-size:12px';
      box.appendChild(header);
      for (const entry of result.entries.slice(0, 8)) {
        const item = document.createElement('button');
        item.type = 'button';
        item.style.cssText = 'display:block;width:100%;text-align:left;padding:8px 10px;border:0;background:#fff;cursor:pointer;color:#102a26';
        item.innerHTML = '<b>' + escapeHtml(entry.title || domain) + '</b><br><small style="color:#567">'
          + escapeHtml(entry.username || entry.url || '') + '</small>';
        item.addEventListener('mousedown', (event) => {
          event.preventDefault();
          chrome.runtime.sendMessage({ type: 'password', id: entry.id, domain }, (data) => {
            if (data && data.ok) {
              fillFields(findUsernameInput(passwordInput), passwordInput, data.username, data.password);
            }
            hidePopup();
          });
        });
        box.appendChild(item);
      }
      const rect = input.getBoundingClientRect();
      box.style.left = Math.max(8, Math.min(window.innerWidth - 280, rect.left)) + 'px';
      box.style.top = Math.min(window.innerHeight - 180, rect.bottom + 6) + 'px';
      box.style.display = 'block';
    });
  }

  function escapeHtml(value) {
    return String(value).replace(/[&<>"']/g, (c) => ({
      '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
    }[c]));
  }

  document.addEventListener('focusin', (event) => {
    const target = event.target;
    if (!(target instanceof HTMLInputElement)) return;
    const type = (target.type || 'text').toLowerCase();
    if (type !== 'password' && !['text', 'email', 'tel'].includes(type)) return;
    const passwordInput = findPasswordInput(target);
    if (!passwordInput) return;
    showSuggestions(target);
  });

  document.addEventListener('mousedown', (event) => {
    if (popup && popup.style.display === 'block' && !popup.contains(event.target)) {
      hidePopup();
    }
  });
  window.addEventListener('scroll', hidePopup, true);
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') hidePopup();
  });
})();
