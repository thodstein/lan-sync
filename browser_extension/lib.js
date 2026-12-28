// Чистые функции автозаполнения LAN Sync Vault (общие для popup,
// background и content script; экспортируются также для Node-тестов).
(function (root, factory) {
  'use strict';
  const api = factory();
  if (typeof module === 'object' && module.exports) {
    module.exports = api;
  }
  if (root) {
    root.LanSyncAutofill = api;
  }
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  function normalizeDomain(input) {
    let value = String(input == null ? '' : input).trim().toLowerCase();
    if (!value || value.length > 253) {
      return '';
    }
    if (value.endsWith('.')) {
      value = value.slice(0, -1);
    }
    if (!value || value.length > 253) {
      return '';
    }
    if (
      value.includes('://') ||
      value.includes('/') ||
      value.includes('\\') ||
      value.includes('@') ||
      value.includes(':') ||
      value.includes('?') ||
      value.includes('#') ||
      value.includes('%') ||
      /\s/.test(value)
    ) {
      return '';
    }
    if (!/^[a-z0-9.-]+$/.test(value)) {
      return '';
    }
    if (value.includes('..') || value.startsWith('.') || value.startsWith('-')) {
      return '';
    }
    const labels = value.split('.');
    if (labels.length > 127) {
      return '';
    }
    for (const label of labels) {
      if (!label || label.length > 63) {
        return '';
      }
      if (label.startsWith('-') || label.endsWith('-')) {
        return '';
      }
    }
    return value;
  }

  function extractHost(url) {
    const raw = String(url == null ? '' : url).trim();
    if (!raw) {
      return '';
    }
    let parsed;
    try {
      parsed = new URL(raw);
    } catch (_error) {
      return '';
    }
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
      return '';
    }
    if (parsed.username || parsed.password) {
      return '';
    }
    return normalizeDomain(parsed.hostname);
  }

  function hostMatchesDomain(host, domain) {
    const h = normalizeDomain(host);
    const d = normalizeDomain(domain);
    if (!h || !d) {
      return false;
    }
    if (h === d) {
      return true;
    }
    return h.endsWith('.' + d) || d.endsWith('.' + h);
  }

  function rpIdMatchesDomain(rpId, domain) {
    const r = normalizeDomain(rpId);
    const d = normalizeDomain(domain);
    if (!r || !d) {
      return false;
    }
    return r === d || d.endsWith('.' + r);
  }

  function isAllowedExtensionOrigin(origin) {
    const raw = String(origin == null ? '' : origin).trim();
    if (!raw) {
      return false;
    }
    try {
      const parsed = new URL(raw);
      if (!['chrome-extension:', 'moz-extension:', 'safari-web-extension:'].includes(parsed.protocol)) {
        return false;
      }
      if (!parsed.host) {
        return false;
      }
      if (parsed.pathname && parsed.pathname !== '/') {
        return false;
      }
      if (parsed.search || parsed.hash || parsed.username || parsed.password) {
        return false;
      }
      return true;
    } catch (_error) {
      return false;
    }
  }

  function sanitizeBridgeUrl(raw) {
    const value = String(raw == null ? '' : raw).trim();
    if (!value) {
      return '';
    }
    let parsed;
    try {
      parsed = new URL(value);
    } catch (_error) {
      return '';
    }
    if (parsed.protocol !== 'http:') {
      return '';
    }
    const host = parsed.hostname.toLowerCase();
    if (host !== '127.0.0.1' && host !== 'localhost') {
      return '';
    }
    if (parsed.username || parsed.password) {
      return '';
    }
    if (parsed.pathname && parsed.pathname !== '/') {
      return '';
    }
    if (parsed.search || parsed.hash) {
      return '';
    }
    return parsed.protocol + '//' + parsed.host;
  }

  function digitsOnly(value) {
    return String(value == null ? '' : value).replace(/\D+/g, '');
  }

  function luhnValid(value) {
    const digits = digitsOnly(value);
    if (digits.length < 12 || digits.length > 19) {
      return false;
    }
    let sum = 0;
    let doubleDigit = false;
    for (let i = digits.length - 1; i >= 0; i--) {
      let n = digits.charCodeAt(i) - 48;
      if (n < 0 || n > 9) {
        return false;
      }
      if (doubleDigit) {
        n *= 2;
        if (n > 9) {
          n -= 9;
        }
      }
      sum += n;
      doubleDigit = !doubleDigit;
    }
    return sum % 10 === 0;
  }

  function formatCardNumber(value) {
    const digits = digitsOnly(value).slice(0, 19);
    const groups = [];
    for (let i = 0; i < digits.length; i += 4) {
      groups.push(digits.slice(i, i + 4));
    }
    return groups.join(' ');
  }

  function normalizeExpiry(value) {
    const digits = digitsOnly(value);
    if (!digits) {
      return '';
    }
    let month = '';
    let year = '';
    if (digits.length <= 2) {
      month = digits;
      if (digits.length === 2) {
        const m = Number(digits);
        if (m < 1 || m > 12) {
          return '';
        }
      }
      return month;
    }
    month = digits.slice(0, 2);
    year = digits.slice(2, 4);
    const m = Number(month);
    if (!Number.isFinite(m) || m < 1 || m > 12) {
      return '';
    }
    if (!year) {
      return month;
    }
    return month + '/' + year;
  }

  function normalizeExpiryMonth(value) {
    const digits = digitsOnly(value);
    if (!digits) {
      return '';
    }
    const m = Number(digits.slice(0, 2));
    if (m < 1 || m > 12) {
      return '';
    }
    return String(m).padStart(2, '0');
  }

  function normalizeExpiryYear(value) {
    const digits = digitsOnly(value);
    if (!digits) {
      return '';
    }
    return digits.length >= 4 ? digits.slice(-4) : digits;
  }

  function maskCardNumber(value) {
    const digits = digitsOnly(value);
    if (digits.length >= 4) {
      return '•••• •••• •••• ' + digits.slice(-4);
    }
    return '••••';
  }

  function maskValue(value, visible) {
    const text = String(value == null ? '' : value).trim();
    if (!text) {
      return '';
    }
    const keep = Number.isFinite(visible) ? visible : 2;
    if (text.length <= keep) {
      return '•'.repeat(3);
    }
    return text.slice(0, keep) + '•'.repeat(3) + text.slice(-1);
  }

  function maskEmail(value) {
    const text = String(value == null ? '' : value).trim();
    const at = text.indexOf('@');
    if (at <= 0 || at === text.length - 1) {
      return maskValue(text, 1);
    }
    return text.slice(0, 1) + '•••@' + text.slice(at + 1);
  }

  function maskPhone(value) {
    const digits = digitsOnly(value);
    if (!digits) {
      return '';
    }
    if (digits.length <= 4) {
      return '•••' + digits.slice(-2);
    }
    return '•••' + digits.slice(-4);
  }

  function normalizeOtp(value) {
    return digitsOnly(value).slice(0, 10);
  }

  function normalizeText(value) {
    return String(value == null ? '' : value).toLowerCase().replace(/\s+/g, ' ').trim();
  }

  function tokensFromAutocomplete(value) {
    const raw = normalizeText(value);
    if (!raw) {
      return [];
    }
    return raw
      .split(' ')
      .filter((token) => token && token !== 'on' && token !== 'off' && !token.startsWith('section-') && token !== 'shipping' && token !== 'billing')
      .map((token) => token.replace(/^(shipping|billing)[-_]/, ''));
  }

  function detectFieldKind(descriptor) {
    if (!descriptor) {
      return null;
    }
    const disabled = descriptor.disabled === true;
    const readOnly = descriptor.readOnly === true;
    const hidden = descriptor.hidden === true || descriptor.visible === false;
    const type = normalizeText(descriptor.type || 'text');
    if (disabled || readOnly || hidden || type === 'hidden') {
      return null;
    }
    const autocompleteTokens = tokensFromAutocomplete(descriptor.autocomplete);
    const acMap = {
      'username': 'username',
      'nickname': 'username',
      'email': 'email',
      'current-password': 'password',
      'password': 'password',
      'new-password': 'password',
      'one-time-code': 'otp',
      'cc-number': 'cardNumber',
      'cc-exp': 'cardExpiry',
      'cc-exp-month': 'cardExpMonth',
      'cc-exp-year': 'cardExpYear',
      'cc-name': 'cardHolder',
      'cc-csc': 'cardCsc',
      'name': 'fullName',
      'given-name': 'fullName',
      'additional-name': 'fullName',
      'family-name': 'fullName',
      'tel': 'phone',
      'tel-national': 'phone',
      'street-address': 'address',
      'address-line1': 'address',
      'address-line2': 'address2',
      'address-level2': 'city',
      'address-level1': 'region',
      'postal-code': 'postalCode',
      'country': 'country',
      'country-name': 'country',
      'organization': 'company'
    };
    for (const token of autocompleteTokens) {
      if (acMap[token]) {
        return acMap[token];
      }
    }
    if (type === 'password') {
      return 'password';
    }
    if (type === 'email') {
      return 'email';
    }
    if (type === 'tel') {
      return 'phone';
    }
    return detectFieldKindFromText({
      name: descriptor.name,
      id: descriptor.id,
      placeholder: descriptor.placeholder,
      ariaLabel: descriptor.ariaLabel,
      labelText: descriptor.labelText
    });
  }

  function detectFieldKindFromText(textDescriptor) {
    const haystack = normalizeText([
      textDescriptor.name || '',
      textDescriptor.id || '',
      textDescriptor.placeholder || '',
      textDescriptor.ariaLabel || '',
      textDescriptor.labelText || ''
    ].join(' '));
    if (!haystack) {
      return null;
    }
    const rules = [
      ['cardNumber', /(cc[-_ ]?num|card[-_ ]?number|cardnumber|номер.{0,12}карт)/],
      ['cardExpiry', /(cc[-_ ]?exp|expir|срок.{0,12}действ|mm\s*\/\s*yy|мм\s*\/\s*гг)/],
      ['cardCsc', /(cc[-_ ]?csc|ccv|cvv|cvc|код.{0,12}безопас|cvc2)/],
      ['cardHolder', /(cc[-_ ]?name|cardholder|card[-_ ]?holder|владелец|держател)/],
      ['otp', /(one[-_ ]?time|otp|totp|2fa|mfa|verification[-_ ]?code|код.{0,12}(sms|смс|подтвержд|входа|из приложения)|одноразов)/],
      ['email', /(e-?mail|email|почта|почту|почте)/],
      ['username', /(user(name)?|login|логин|username)/],
      ['postalCode', /(zip|postal|индекс)/],
      ['city', /(city|город)/],
      ['region', /(region|state|област|регион)/],
      ['country', /(country|страна)/],
      ['company', /(company|organi[sz]ation|компан|организац)/],
      ['phone', /(phone|mobile|телефон|мобил|тел\.)/],
      ['address', /(street|address|адрес|улиц)/],
      ['fullName', /(full[-_ ]?name|fio|фио|имя|фамил|first[-_ ]?name|last[-_ ]?name|получател)/]
    ];
    for (const [kind, pattern] of rules) {
      if (pattern.test(haystack)) {
        return kind;
      }
    }
    return null;
  }

  function isFillableDescriptor(descriptor) {
    if (!descriptor) {
      return false;
    }
    if (descriptor.disabled === true || descriptor.readOnly === true) {
      return false;
    }
    if (descriptor.hidden === true || descriptor.visible === false) {
      return false;
    }
    const type = normalizeText(descriptor.type || 'text');
    if (type === 'hidden' || type === 'submit' || type === 'button' || type === 'checkbox' || type === 'radio' || type === 'file') {
      return false;
    }
    return true;
  }

  return {
    normalizeDomain,
    extractHost,
    hostMatchesDomain,
    rpIdMatchesDomain,
    isAllowedExtensionOrigin,
    sanitizeBridgeUrl,
    digitsOnly,
    luhnValid,
    formatCardNumber,
    normalizeExpiry,
    normalizeExpiryMonth,
    normalizeExpiryYear,
    maskCardNumber,
    maskValue,
    maskEmail,
    maskPhone,
    normalizeOtp,
    normalizeText,
    detectFieldKind,
    detectFieldKindFromText,
    isFillableDescriptor
  };
});
