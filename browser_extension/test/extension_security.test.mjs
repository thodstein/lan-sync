import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const testDir = path.dirname(fileURLToPath(import.meta.url));
const extDir = path.resolve(testDir, '..');
const rootDir = path.resolve(extDir, '..');

function readExt(name) {
  return fs.readFileSync(path.join(extDir, name), 'utf8');
}

test('manifest v3: версия 2.x, минимальные разрешения и CSP', () => {
  const manifest = JSON.parse(readExt('manifest.json'));
  assert.equal(manifest.manifest_version, 3);
  assert.match(manifest.version, /^2\./);
  assert.deepEqual(manifest.permissions, ['storage', 'activeTab']);
  assert.equal(manifest.content_security_policy.extension_pages, "script-src 'self'; object-src 'none'");
  assert.ok(manifest.host_permissions.includes('http://127.0.0.1/*'));
  assert.ok(manifest.host_permissions.includes('http://localhost/*'));
  assert.ok(Array.isArray(manifest.content_scripts));
  const mainWorld = manifest.content_scripts.find(
    (item) => Array.isArray(item.js) && item.js.includes('page_hook.js'),
  );
  assert.ok(mainWorld, 'page_hook.js должен быть зарегистрирован');
  assert.equal(mainWorld.world, 'MAIN');
  assert.equal(mainWorld.run_at, 'document_start');
  const isolated = manifest.content_scripts.find(
    (item) => Array.isArray(item.js) && item.js.includes('content.js'),
  );
  assert.ok(isolated, 'content.js должен быть зарегистрирован');
  assert.ok(isolated.js.includes('lib.js'));
  assert.notEqual(isolated.world, 'MAIN');
});

test('JS/HTML расширения: нет динамического кода, разметки из данных и внешних скриптов', () => {
  const files = ['background.js', 'content.js', 'page_hook.js', 'popup.js', 'lib.js'];
  const forbidden = [
    'ev' + 'al(',
    'new ' + 'Function',
    'inner' + 'HTML',
    'outer' + 'HTML',
    'document.' + 'write',
    'setTimeout(' + '"',
  ];
  for (const name of files) {
    const source = readExt(name);
    for (const token of forbidden) {
      assert.equal(
        source.includes(token),
        false,
        `${name} не должен содержать ${token}`,
      );
    }
    // Все JS-файлы должны быть синтаксически корректны.
    assert.doesNotThrow(() => new vm.Script(source, { filename: name }));
  }
  const html = readExt('popup.html');
  assert.equal(html.includes('<script>'), false);
  assert.ok(!/src\s*=\s*["']https?:/i.test(html), 'в popup.html нет внешних скриптов');
  assert.ok(!/\son[a-z]+\s*=/i.test(html), 'в popup.html нет inline-обработчиков');
  assert.equal(html.includes('inner' + 'HTML'), false);
  assert.equal(html.includes('ev' + 'al('), false);
});

test('content.js не использует innerHTML и не логирует секреты', () => {
  const source = readExt('content.js');
  assert.equal(source.includes('inner' + 'HTML'), false);
  assert.equal(source.includes('console.'), false);
  assert.ok(source.includes('lansync-fill-login'));
  assert.ok(source.includes('passkeyAssertion'));
  assert.ok(source.includes('window.location.origin'));
});

test('background.js проверяет домен отправителя и origin для passkey', () => {
  const source = readExt('background.js');
  assert.ok(source.includes('contentSenderMatches'));
  assert.ok(source.includes('isExtensionPage'));
  assert.ok(source.includes('/api/password'));
  assert.ok(source.includes('/api/totp'));
  assert.ok(source.includes('/api/card'));
  assert.ok(source.includes('/api/address'));
  assert.ok(source.includes('/api/passkeys'));
  assert.ok(source.includes('/api/passkey/assertion'));
  assert.equal(source.includes('console.'), false);
});

test('документация расширения описывает безопасность и ограничения', () => {
  const readme = fs.readFileSync(path.join(extDir, 'README.md'), 'utf8');
  assert.ok(readme.includes('Origin'));
  assert.ok(readme.includes('origin'));
  assert.ok(readme.includes('passkey') || readme.includes('Passkeys'));
  assert.ok(readme.includes('CVV'));
  assert.ok(readme.includes('TOTP'));
  assert.ok(readme.includes('127.0.0.1'));
});

test('Dart-тесты v3.10.0 присутствуют', () => {
  const media = fs.readFileSync(path.join(rootDir, 'test', 'v310_media_gallery_test.dart'), 'utf8');
  const vault = fs.readFileSync(path.join(rootDir, 'test', 'v310_vault_autofill_test.dart'), 'utf8');
  assert.ok(media.includes('ExifSanitizer'));
  assert.ok(media.includes('MediaGalleryDialog'));
  assert.ok(media.includes('MediaPreviewCache'));
  assert.ok(vault.includes('/api/passkey/assertion'));
  assert.ok(vault.includes('/api/totp'));
});
