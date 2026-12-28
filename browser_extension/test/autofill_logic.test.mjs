import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const lib = require('../lib.js');

test('normalizeDomain: только валидные ASCII-домены без трюков', () => {
  assert.equal(lib.normalizeDomain(' Example.COM. '), 'example.com');
  assert.equal(lib.normalizeDomain('login.example.com'), 'login.example.com');
  assert.equal(lib.normalizeDomain('xn--e1afmkfd.xn--p1ai'), 'xn--e1afmkfd.xn--p1ai');
  assert.equal(lib.normalizeDomain(''), '');
  assert.equal(lib.normalizeDomain('https://example.com'), '');
  assert.equal(lib.normalizeDomain('example.com@evil.com'), '');
  assert.equal(lib.normalizeDomain('example.com:443'), '');
  assert.equal(lib.normalizeDomain('example.com/path'), '');
  assert.equal(lib.normalizeDomain('exаmple.com'), '');
  assert.equal(lib.normalizeDomain('пример.рф'), '');
  assert.equal(lib.normalizeDomain('example..com'), '');
  assert.equal(lib.normalizeDomain('-bad.example.com'), '');
});

test('extractHost отклоняет userinfo и не-HTTP схемы', () => {
  assert.equal(lib.extractHost('https://example.com/login'), 'example.com');
  assert.equal(lib.extractHost('http://login.example.com:8080/x'), 'login.example.com');
  assert.equal(lib.extractHost('https://user:pass@example.com/login'), '');
  assert.equal(lib.extractHost('javascript:alert(1)'), '');
  assert.equal(lib.extractHost('chrome://extensions'), '');
  assert.equal(lib.extractHost('not a url'), '');
});

test('hostMatchesDomain / rpIdMatchesDomain: границы меток домена', () => {
  assert.equal(lib.hostMatchesDomain('example.com', 'example.com'), true);
  assert.equal(lib.hostMatchesDomain('login.example.com', 'example.com'), true);
  assert.equal(lib.hostMatchesDomain('example.com', 'login.example.com'), true);
  assert.equal(lib.hostMatchesDomain('evil.com', 'example.com'), false);
  assert.equal(lib.hostMatchesDomain('notexample.com', 'example.com'), false);
  assert.equal(lib.hostMatchesDomain('example.com.evil.com', 'example.com'), false);
  assert.equal(lib.hostMatchesDomain('', 'example.com'), false);

  assert.equal(lib.rpIdMatchesDomain('example.com', 'login.example.com'), true);
  assert.equal(lib.rpIdMatchesDomain('example.com', 'example.com'), true);
  assert.equal(lib.rpIdMatchesDomain('login.example.com', 'example.com'), false);
  assert.equal(lib.rpIdMatchesDomain('evil.com', 'example.com'), false);
  assert.equal(lib.rpIdMatchesDomain('example.com', 'notexample.com'), false);
});

test('isAllowedExtensionOrigin и sanitizeBridgeUrl', () => {
  assert.equal(lib.isAllowedExtensionOrigin('chrome-extension://abcdef'), true);
  assert.equal(lib.isAllowedExtensionOrigin('moz-extension://uuid-1'), true);
  assert.equal(lib.isAllowedExtensionOrigin('https://evil.example'), false);
  assert.equal(lib.isAllowedExtensionOrigin('chrome-extension://abcdef/path'), false);
  assert.equal(lib.isAllowedExtensionOrigin(''), false);

  assert.equal(lib.sanitizeBridgeUrl('http://127.0.0.1:48731'), 'http://127.0.0.1:48731');
  assert.equal(lib.sanitizeBridgeUrl('http://localhost:48731/'), 'http://localhost:48731');
  assert.equal(lib.sanitizeBridgeUrl('http://evil.com:48731'), '');
  assert.equal(lib.sanitizeBridgeUrl('https://127.0.0.1:48731'), '');
  assert.equal(lib.sanitizeBridgeUrl('http://user@127.0.0.1:48731'), '');
  assert.equal(lib.sanitizeBridgeUrl('http://127.0.0.1:48731/path'), '');
});

test('Luhn и форматирование карты', () => {
  assert.equal(lib.luhnValid('4111 1111 1111 1111'), true);
  assert.equal(lib.luhnValid('5500 0000 0000 0004'), true);
  assert.equal(lib.luhnValid('4111 1111 1111 1112'), false);
  assert.equal(lib.luhnValid('1234'), false);
  assert.equal(lib.luhnValid(''), false);
  assert.equal(lib.digitsOnly('4111-1111 1111 1111'), '4111111111111111');
  assert.equal(lib.formatCardNumber('4111111111111111'), '4111 1111 1111 1111');
  assert.equal(lib.formatCardNumber('4111 1111 1111 1112 345'), '4111 1111 1111 1112 345');
  assert.equal(lib.formatCardNumber('4111 1111 1111 1111 2345'), '4111 1111 1111 1111 234');
});

test('normalizeExpiry и OTP', () => {
  assert.equal(lib.normalizeExpiry('12/29'), '12/29');
  assert.equal(lib.normalizeExpiry('1229'), '12/29');
  assert.equal(lib.normalizeExpiry('13/29'), '');
  assert.equal(lib.normalizeExpiry('0'), '0');
  assert.equal(lib.normalizeExpiryMonth('9'), '09');
  assert.equal(lib.normalizeExpiryMonth('12'), '12');
  assert.equal(lib.normalizeExpiryMonth('13'), '');
  assert.equal(lib.normalizeExpiryYear('29'), '29');
  assert.equal(lib.normalizeExpiryYear('2029'), '2029');
  assert.equal(lib.normalizeOtp('123 456'), '123456');
  assert.equal(lib.normalizeOtp('12ab34'), '1234');
});

test('маскирование не раскрывает полные значения', () => {
  assert.equal(lib.maskCardNumber('4111 1111 1111 1234'), '•••• •••• •••• 1234');
  assert.equal(lib.maskCardNumber('12'), '••••');
  assert.equal(lib.maskValue('IVAN PETROV'), 'IV•••V');
  assert.equal(lib.maskValue('ab'), '•••');
  assert.equal(lib.maskEmail('ivan@example.com'), 'i•••@example.com');
  assert.equal(lib.maskPhone('+7 999 123-45-67'), '•••4567');
  assert.equal(lib.maskPhone('42'), '•••42');
});

test('detectFieldKind: autocomplete, type и эвристики name/id/label', () => {
  assert.equal(lib.detectFieldKind({ autocomplete: 'username', type: 'text' }), 'username');
  assert.equal(lib.detectFieldKind({ autocomplete: 'section-a shipping current-password', type: 'password' }), 'password');
  assert.equal(lib.detectFieldKind({ autocomplete: 'one-time-code', type: 'text' }), 'otp');
  assert.equal(lib.detectFieldKind({ autocomplete: 'cc-number', type: 'text' }), 'cardNumber');
  assert.equal(lib.detectFieldKind({ autocomplete: 'cc-exp', type: 'text' }), 'cardExpiry');
  assert.equal(lib.detectFieldKind({ autocomplete: 'cc-csc', type: 'text' }), 'cardCsc');
  assert.equal(lib.detectFieldKind({ type: 'email' }), 'email');
  assert.equal(lib.detectFieldKind({ type: 'tel' }), 'phone');
  assert.equal(lib.detectFieldKind({ type: 'password', name: 'q' }), 'password');
  assert.equal(lib.detectFieldKind({ type: 'text', name: 'card_number' }), 'cardNumber');
  assert.equal(lib.detectFieldKind({ type: 'text', id: 'cc-exp' }), 'cardExpiry');
  assert.equal(lib.detectFieldKind({ type: 'text', placeholder: 'Номер карты' }), 'cardNumber');
  assert.equal(lib.detectFieldKind({ type: 'text', labelText: 'Срок действия' }), 'cardExpiry');
  assert.equal(lib.detectFieldKind({ type: 'text', labelText: 'Код из SMS' }), 'otp');
  assert.equal(lib.detectFieldKind({ type: 'text', labelText: 'ФИО получателя' }), 'fullName');
  assert.equal(lib.detectFieldKind({ type: 'text', labelText: 'Почтовый индекс' }), 'postalCode');
  assert.equal(lib.detectFieldKind({ type: 'text', labelText: 'Город' }), 'city');
  assert.equal(lib.detectFieldKind({ type: 'text', name: 'address' }), 'address');
  assert.equal(lib.detectFieldKind({ type: 'text', name: 'company' }), 'company');
  assert.equal(lib.detectFieldKind({ type: 'text', name: 'search' }), null);
  assert.equal(lib.detectFieldKind({ type: 'hidden', name: 'password' }), null);
  assert.equal(lib.detectFieldKind({ type: 'password', disabled: true }), null);
  assert.equal(lib.detectFieldKind({ type: 'password', readOnly: true }), null);
  assert.equal(lib.detectFieldKind(null), null);
});

test('isFillableDescriptor отсекает скрытые/отключённые/readonly поля', () => {
  assert.equal(lib.isFillableDescriptor({ type: 'text', visible: true }), true);
  assert.equal(lib.isFillableDescriptor({ type: 'text', visible: false }), false);
  assert.equal(lib.isFillableDescriptor({ type: 'text', disabled: true }), false);
  assert.equal(lib.isFillableDescriptor({ type: 'text', readOnly: true }), false);
  assert.equal(lib.isFillableDescriptor({ type: 'hidden' }), false);
  assert.equal(lib.isFillableDescriptor({ type: 'checkbox' }), false);
  assert.equal(lib.isFillableDescriptor({ type: 'submit' }), false);
  assert.equal(lib.isFillableDescriptor(null), false);
});
