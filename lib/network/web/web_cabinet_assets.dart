/// Встроенные ассеты веб-кабинета LAN Sync 2.0: HTML, CSS, JS, PWA-манифест,
/// иконка и service worker. Всё отдаётся локально (без внешних CDN и inline
/// скриптов/стилей — совместимо со строгим CSP).
library;

/// Строгая Content-Security-Policy для HTML-страниц веб-кабинета.
const String webContentSecurityPolicy =
    "default-src 'self'; script-src 'self'; style-src 'self'; "
    "img-src 'self' data: blob:; connect-src 'self'; object-src 'none'; "
    "base-uri 'none'; frame-ancestors 'none'; form-action 'self'";

const String webManifestJson =
    '{"name":"LAN Sync","short_name":"LAN Sync","start_url":"/",'
    '"scope":"/","display":"standalone","background_color":"#f4fbf8",'
    '"theme_color":"#00695c","icons":[{"src":"/icon.svg","sizes":"any",'
    '"type":"image/svg+xml","purpose":"any maskable"}]}';

const String webIconSvg = '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" role="img" aria-label="LAN Sync">
<rect width="128" height="128" rx="28" fill="#00695c"/>
<path d="M34 50a40 40 0 0 1 68-8" fill="none" stroke="#ffffff" stroke-width="10" stroke-linecap="round"/>
<path d="M104 30v20H84" fill="none" stroke="#ffffff" stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>
<path d="M94 78a40 40 0 0 1-68 8" fill="none" stroke="#b2dfdb" stroke-width="10" stroke-linecap="round"/>
<path d="M24 98V78h20" fill="none" stroke="#b2dfdb" stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>
</svg>''';

const String webCabinetHtml = '''<!DOCTYPE html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="theme-color" content="#00695c">
<title>LAN Sync — веб-кабинет</title>
<link rel="manifest" href="/manifest.webmanifest">
<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="/app.css">
<script src="/app.js" defer></script>
</head>
<body data-page="cabinet">
<header class="app-header">
  <div class="brand">
    <img class="brand-mark" src="/icon.svg" alt="" width="36" height="36">
    <div>
      <h1>LAN Sync</h1>
      <div id="device-status" class="brand-sub">Загрузка…</div>
    </div>
  </div>
  <div class="header-badge">Веб-кабинет 2.0 · PWA</div>
</header>
<div class="layout">
  <aside class="card tree-panel" aria-label="Папки">
    <h2 class="card-title">Папки</h2>
    <nav id="folder-tree" aria-label="Дерево папок"></nav>
  </aside>
  <main class="main-area">
    <div class="tabs" role="tablist" aria-label="Разделы веб-кабинета">
      <button type="button" class="tab-btn" role="tab" id="tab-files" data-tab="files" aria-selected="true" aria-controls="panel-files">Файлы</button>
      <button type="button" class="tab-btn" role="tab" id="tab-links" data-tab="links" aria-selected="false" aria-controls="panel-links">Ссылки</button>
    </div>
    <section id="panel-files" data-panel="files" role="tabpanel" aria-labelledby="tab-files">
      <div class="card">
        <h2 class="card-title">Загрузка в LAN Sync</h2>
        <div id="dropzone" class="dropzone" aria-label="Область перетаскивания файлов">
          <p class="dropzone-title">Перетащите файлы сюда или выберите их</p>
          <p class="dropzone-text">Можно загрузить несколько файлов сразу — они попадут в корневую папку синхронизации и станут доступны сопряжённым устройствам.</p>
          <input type="file" id="file-input" multiple class="visually-hidden" aria-label="Выбрать файлы для загрузки">
          <button type="button" id="pick-files" class="btn btn-primary">Выбрать файлы</button>
        </div>
        <p id="upload-destination" class="status">Папка назначения: корень</p>
        <div id="upload-queue" aria-live="polite"></div>
      </div>
      <div class="card">
        <h2 class="card-title">Файлы в индексе</h2>
        <div id="file-list" aria-live="polite"><p class="empty">Загрузка…</p></div>
      </div>
    </section>
    <section id="panel-links" data-panel="links" role="tabpanel" aria-labelledby="tab-links" hidden>
      <div class="card">
        <h2 class="card-title">Создать временную ссылку</h2>
        <form id="share-create-form" class="share-form">
          <label class="field-label" for="share-file">Файл</label>
          <select id="share-file" class="field"></select>
          <div class="form-row">
            <div class="form-col">
              <label class="field-label" for="share-ttl">Срок действия</label>
              <select id="share-ttl" class="field">
                <option value="5">5 минут</option>
                <option value="60" selected>1 час</option>
                <option value="1440">24 часа</option>
                <option value="10080">7 дней</option>
                <option value="43200">30 дней</option>
              </select>
            </div>
            <div class="form-col">
              <label class="field-label" for="share-max">Лимит скачиваний (0 — без лимита)</label>
              <input id="share-max" class="field" type="number" min="0" max="100" value="0" inputmode="numeric">
            </div>
          </div>
          <div class="form-row">
            <div class="form-col">
              <label class="field-label" for="share-password">Пароль (необязательно)</label>
              <input id="share-password" class="field" type="password" name="password" autocomplete="new-password" minlength="8" maxlength="128" placeholder="Минимум 8 символов">
              <p class="field-hint">Если указать пароль, получатель введёт его на странице ссылки. Пароль не попадает в QR-код и хранится только в виде хеша.</p>
            </div>
            <div class="form-col">
              <label class="field-label" for="share-session-ttl">Сессия после ввода пароля</label>
              <select id="share-session-ttl" class="field">
                <option value="5">5 минут</option>
                <option value="15">15 минут</option>
                <option value="30" selected>30 минут</option>
                <option value="60">1 час</option>
                <option value="0">До конца ссылки</option>
              </select>
            </div>
          </div>
          <button type="submit" class="btn btn-primary">Создать ссылку</button>
        </form>
        <p id="share-status" class="status" role="status"></p>
      </div>
      <div class="card">
        <div class="card-head">
          <h2 class="card-title">Временные ссылки</h2>
          <div class="card-head-actions">
            <label class="checkbox-row" for="share-include-inactive"><input id="share-include-inactive" type="checkbox"> Показать неактивные</label>
            <button type="button" id="share-revoke-all" class="btn btn-danger">Отозвать все</button>
          </div>
        </div>
        <div id="share-links" aria-live="polite"><p class="empty">Загрузка…</p></div>
      </div>
    </section>
    <p id="system-status" class="status" role="status" aria-live="polite"></p>
  </main>
</div>
<div id="preview-modal" class="modal-backdrop" role="dialog" aria-modal="true" aria-labelledby="preview-title" hidden>
  <div class="modal">
    <div class="modal-head">
      <h2 id="preview-title" class="card-title">Превью</h2>
      <button type="button" id="preview-close" class="btn btn-secondary" aria-label="Закрыть превью">Закрыть</button>
    </div>
    <div id="preview-body" class="modal-body"></div>
    <div class="modal-actions">
      <a id="preview-download" class="btn btn-primary" href="#" download>Скачать</a>
    </div>
  </div>
</div>
</body>
</html>''';

const String webGuestHtml = '''<!DOCTYPE html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="theme-color" content="#00695c">
<title>LAN Sync — отправить файл</title>
<link rel="manifest" href="/manifest.webmanifest">
<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="stylesheet" href="/app.css">
<script src="/app.js" defer></script>
</head>
<body data-page="guest">
<header class="app-header">
  <div class="brand">
    <img class="brand-mark" src="/icon.svg" alt="" width="36" height="36">
    <div>
      <h1>LAN Sync</h1>
      <div class="brand-sub">отправить файл рядом</div>
    </div>
  </div>
</header>
<main class="guest-wrap">
  <div class="card">
    <h2 class="card-title">Отправка файла на компьютер LAN Sync</h2>
    <p class="muted">Выберите один или несколько файлов и отправьте их на компьютер LAN Sync. Сессия временная и защищена кодом доступа.</p>
    <div id="guest-dropzone" class="dropzone" aria-label="Область перетаскивания файлов">
      <p class="dropzone-title">Перетащите файлы сюда</p>
      <p class="dropzone-text">или выберите файлы на устройстве</p>
      <input type="file" id="guest-file-input" multiple class="visually-hidden" aria-label="Выбрать файлы для отправки">
      <button type="button" id="guest-pick" class="btn btn-primary">Выбрать файлы</button>
    </div>
    <div id="guest-queue" aria-live="polite"></div>
    <p id="guest-status" class="status" role="status"></p>
  </div>
</main>
</body>
</html>''';

const String webAppCss = r'''
:root{color-scheme:light;--teal:#00695c;--teal-dark:#004d40;--teal-soft:#d7efea;--bg:#f4fbf8;--surface:#ffffff;--text:#102a26;--muted:#56716b;--border:#d9ebe5;--danger:#b3261e;}
*{box-sizing:border-box;}
[hidden]{display:none!important;}
html,body{margin:0;padding:0;}
body{font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;background:var(--bg);color:var(--text);line-height:1.45;min-height:100vh;}
a{color:var(--teal);}
button,input,select{font:inherit;}
button{cursor:pointer;}
:focus-visible{outline:3px solid #ffb300;outline-offset:2px;}
.app-header{background:var(--teal);color:#fff;padding:14px 20px;display:flex;flex-wrap:wrap;gap:8px 16px;align-items:center;justify-content:space-between;box-shadow:0 2px 8px #0000001a;}
.brand{display:flex;align-items:center;gap:10px;min-width:0;}
.brand-mark{width:36px;height:36px;border-radius:10px;flex:none;}
.brand h1{margin:0;font-size:19px;line-height:1.2;}
.brand-sub{font-size:12px;opacity:.85;}
.header-badge{font-size:12px;border:1px solid #ffffff55;border-radius:999px;padding:4px 10px;background:#ffffff1a;}
.layout{max-width:1240px;margin:0 auto;padding:16px;display:grid;grid-template-columns:280px minmax(0,1fr);gap:16px;align-items:start;}
.main-area{min-width:0;}
.card{background:var(--surface);border:1px solid var(--border);border-radius:16px;padding:16px;margin-bottom:16px;box-shadow:0 1px 2px #0000000a;}
.card-title{margin:0 0 10px;font-size:16px;}
.card-head{display:flex;align-items:center;justify-content:space-between;gap:10px;flex-wrap:wrap;margin-bottom:6px;}
.card-head .card-title{margin:0;}
.muted{color:var(--muted);font-size:13px;}
.tree-panel{position:sticky;top:16px;}
.tree-btn{display:flex;align-items:center;justify-content:space-between;gap:8px;width:100%;min-height:40px;padding:8px 10px;border:0;border-radius:10px;background:transparent;color:var(--text);text-align:left;font-size:14px;}
.tree-btn:hover{background:#edf7f4;}
.tree-btn[aria-current="true"]{background:var(--teal-soft);font-weight:700;color:var(--teal-dark);}
.tree-name{overflow-wrap:anywhere;}
.tree-count{font-size:11px;color:var(--muted);background:#eef5f3;border-radius:999px;padding:1px 7px;flex:none;}
.tree-list{list-style:none;margin:0;padding:0;}
.tree-list .tree-list{padding-left:14px;}
.tabs{display:flex;gap:6px;margin-bottom:12px;flex-wrap:wrap;}
.tab-btn{min-height:40px;padding:8px 16px;border-radius:12px;border:1px solid var(--border);background:#fff;color:var(--teal);font-weight:600;}
.tab-btn[aria-selected="true"]{background:var(--teal);color:#fff;border-color:var(--teal);}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;min-height:40px;padding:8px 14px;border-radius:12px;border:1px solid transparent;font-weight:600;font-size:14px;text-decoration:none;line-height:1.2;background:#fff;color:var(--teal);}
.btn:disabled{opacity:.55;cursor:not-allowed;}
.btn-primary{background:var(--teal);color:#fff;border-color:var(--teal);}
.btn-primary:hover{background:var(--teal-dark);}
.btn-secondary{background:#fff;color:var(--teal);border-color:#9ccdc4;}
.btn-secondary:hover{background:#eef7f5;}
.btn-danger{background:#fff;color:var(--danger);border-color:#e6b4b0;}
.btn-danger:hover{background:#fbeeed;}
.dropzone{border:2px dashed #7fb8ad;border-radius:14px;padding:18px;text-align:center;background:#f7fdfb;transition:background .15s,border-color .15s;}
.dropzone.dragover{background:#e0f2ef;border-color:var(--teal);}
.dropzone-title{margin:0 0 4px;font-weight:700;}
.dropzone-text{margin:0 0 12px;color:var(--muted);font-size:13px;}
.visually-hidden{position:absolute;width:1px;height:1px;padding:0;margin:-1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap;border:0;}
.status{margin:8px 0 0;font-size:13px;color:var(--muted);}
.status.error{color:var(--danger);}
.status.ok{color:var(--teal);}
.empty{color:var(--muted);font-size:14px;margin:6px 0;}
.file-row{display:flex;gap:10px;align-items:center;justify-content:space-between;flex-wrap:wrap;padding:10px 0;border-bottom:1px solid var(--border);}
.file-row:last-child{border-bottom:0;}
.file-main{flex:1 1 220px;min-width:0;}
.file-name{font-weight:700;color:var(--teal);font-size:15px;overflow-wrap:anywhere;}
button.file-name{background:none;border:0;padding:0;text-align:left;min-height:auto;}
button.file-name:hover{text-decoration:underline;}
span.file-name.static{color:var(--text);}
.file-meta{font-size:12px;color:var(--muted);overflow-wrap:anywhere;margin-top:2px;}
.file-actions{display:flex;gap:8px;flex-wrap:wrap;}
.queue-item{border:1px solid var(--border);border-radius:12px;padding:10px;margin-top:8px;}
.queue-head{display:flex;justify-content:space-between;gap:8px;flex-wrap:wrap;font-size:13px;}
.queue-name{overflow-wrap:anywhere;}
.queue-status{color:var(--muted);}
progress{width:100%;height:10px;margin-top:6px;accent-color:var(--teal);}
.share-form{display:flex;flex-direction:column;gap:10px;}
.field-label{font-size:12px;font-weight:700;color:var(--muted);display:block;margin-bottom:2px;}
.field{width:100%;min-height:42px;border:1px solid #b8d8d0;border-radius:12px;padding:8px 10px;background:#fff;color:var(--text);}
.field-hint{font-size:11px;line-height:1.35;color:var(--muted);margin:4px 0 0;}
.form-row{display:flex;gap:12px;flex-wrap:wrap;}
.form-col{flex:1 1 180px;min-width:0;}
.share-form .btn{align-self:flex-start;}
.card-head-actions{display:flex;gap:8px;align-items:center;flex-wrap:wrap;}
.checkbox-row{display:inline-flex;align-items:center;gap:6px;font-size:13px;color:var(--muted);min-height:40px;cursor:pointer;}
.link-item{border:1px solid var(--border);border-radius:12px;padding:10px;margin-top:10px;}
.link-item.is-inactive{opacity:.78;}
.link-head{display:flex;justify-content:space-between;align-items:center;gap:8px;flex-wrap:wrap;}
.link-title{font-weight:700;overflow-wrap:anywhere;}
.link-meta{font-size:12px;color:var(--muted);overflow-wrap:anywhere;margin-top:2px;}
.link-stats{font-size:12px;color:var(--muted);overflow-wrap:anywhere;margin-top:4px;}
.link-warning{font-size:12px;color:#8a4b00;font-weight:700;margin-top:6px;}
.link-badges{display:flex;gap:6px;flex-wrap:wrap;margin-top:6px;}
.badge{display:inline-flex;align-items:center;gap:4px;border-radius:999px;padding:2px 8px;font-size:11px;font-weight:700;background:var(--teal-soft);color:var(--teal-dark);}
.badge-lock{background:#e8f0fe;color:#1a3b7a;}
.badge-warn{background:#fff4e5;color:#8a4b00;}
.badge-danger{background:#fbeeed;color:var(--danger);}
.link-log{margin-top:8px;font-size:12px;color:var(--muted);}
.link-log summary{cursor:pointer;min-height:32px;display:flex;align-items:center;font-weight:600;color:var(--teal-dark);}
.access-log{list-style:none;margin:4px 0 0;padding:0;border-top:1px solid var(--border);}
.access-log li{display:flex;justify-content:space-between;gap:8px;flex-wrap:wrap;padding:3px 0;border-bottom:1px solid var(--border);}
.url-row{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-top:6px;}
.url-row code{flex:1 1 220px;min-width:0;background:#f4faf8;border-radius:8px;padding:6px 8px;font-size:12px;overflow-wrap:anywhere;font-family:ui-monospace,Consolas,monospace;}
.link-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:8px;}
.guest-wrap{max-width:720px;margin:24px auto;padding:0 16px;}
.modal-backdrop{position:fixed;inset:0;background:#00000080;display:flex;align-items:center;justify-content:center;padding:16px;z-index:50;}
.modal{background:#fff;border-radius:18px;width:100%;max-width:900px;max-height:90vh;display:flex;flex-direction:column;gap:10px;padding:16px;box-shadow:0 12px 40px #00000040;}
.modal-head{display:flex;align-items:center;justify-content:space-between;gap:10px;}
.modal-head .card-title{margin:0;overflow-wrap:anywhere;}
.modal-body{flex:1;min-height:120px;overflow:auto;}
.modal-body img{max-width:100%;height:auto;border-radius:10px;display:block;margin:0 auto;}
.modal-body pre{white-space:pre-wrap;overflow-wrap:anywhere;margin:0;font-family:ui-monospace,Consolas,monospace;font-size:12px;background:#f6faf9;padding:12px;border-radius:10px;max-height:60vh;overflow:auto;}
.modal-actions{display:flex;justify-content:flex-end;gap:8px;}
.error-page{max-width:560px;margin:48px auto;padding:0 16px;text-align:center;}
.error-card h1{margin:0 0 8px;font-size:22px;}
.error-card p{margin:0;color:var(--muted);}
.unlock-page{max-width:460px;margin:48px auto;padding:0 16px;}
.unlock-card{display:flex;flex-direction:column;gap:10px;}
.unlock-form{display:flex;flex-direction:column;gap:10px;}
@media (max-width:820px){
  .layout{grid-template-columns:1fr;padding:12px;gap:12px;}
  .tree-panel{position:static;}
  .tree-panel nav{max-height:220px;overflow:auto;}
  .card{padding:14px;border-radius:14px;}
  .app-header{padding:12px 14px;}
  .btn{min-height:44px;}
}
''';

const String webServiceWorkerJs = r'''
const CACHE_NAME = 'lansync-web-v2';
const STATIC_ASSETS = ['/app.css', '/app.js', '/icon.svg', '/manifest.webmanifest'];
const OFFLINE_HTML = '<!DOCTYPE html><html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>LAN Sync — нет соединения</title></head><body><h1>LAN Sync недоступен</h1><p>Нет соединения с компьютером LAN Sync. Проверьте, что устройство в той же сети и веб-доступ включён, затем повторите попытку.</p></body></html>';

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(STATIC_ASSETS))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((key) => key !== CACHE_NAME).map((key) => caches.delete(key))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET') {
    return;
  }
  const url = new URL(request.url);
  if (url.origin !== self.location.origin) {
    return;
  }
  if (url.pathname.startsWith('/api/') || url.pathname.startsWith('/qr/') || url.pathname.startsWith('/s/')) {
    return;
  }
  if (request.mode === 'navigate') {
    event.respondWith(
      fetch(request).catch(() => new Response(OFFLINE_HTML, {
        status: 503,
        headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' }
      }))
    );
    return;
  }
  const isStaticAsset = STATIC_ASSETS.indexOf(url.pathname) !== -1;
  if (isStaticAsset) {
    event.respondWith(
      fetch(request)
        .then((response) => {
          if (response && response.ok) {
            const copy = response.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(request, copy)).catch(() => {});
          }
          return response;
        })
        .catch(() => caches.match(request).then((cached) => cached || new Response('', { status: 503 })))
    );
    return;
  }
  event.respondWith(fetch(request));
});
''';

const String webAppJs = r'''
(function () {
  'use strict';

  var page = document.body ? document.body.getAttribute('data-page') : '';
  var token = new URLSearchParams(window.location.search).get('token') || '';

  if ('serviceWorker' in navigator) {
    window.addEventListener('load', function () {
      navigator.serviceWorker.register('/sw.js').catch(function () {});
    });
  }

  function apiUrl(path, params) {
    var url = new URL(path, window.location.origin);
    if (params) {
      Object.keys(params).forEach(function (key) {
        var value = params[key];
        if (value !== undefined && value !== null && value !== '') {
          url.searchParams.set(key, value);
        }
      });
    }
    if (token) {
      url.searchParams.set('token', token);
    }
    return url.pathname + url.search;
  }

  function make(tag, className, text) {
    var node = document.createElement(tag);
    if (className) {
      node.className = className;
    }
    if (text !== undefined && text !== null) {
      node.textContent = String(text);
    }
    return node;
  }

  async function fetchJson(url, options) {
    var init = Object.assign({ credentials: 'same-origin' }, options || {});
    var response = await fetch(url, init);
    var data = null;
    try {
      data = await response.json();
    } catch (error) {
      data = null;
    }
    if (!response.ok || (data && data.ok === false)) {
      var message = data && data.error ? data.error : ('HTTP ' + response.status);
      var failure = new Error(message);
      failure.status = response.status;
      throw failure;
    }
    return data || {};
  }

  function formatSize(bytes) {
    var n = Number(bytes) || 0;
    if (n < 1024) {
      return n + ' Б';
    }
    if (n < 1024 * 1024) {
      return (n / 1024).toFixed(1) + ' КБ';
    }
    if (n < 1024 * 1024 * 1024) {
      return (n / (1024 * 1024)).toFixed(1) + ' МБ';
    }
    return (n / (1024 * 1024 * 1024)).toFixed(2) + ' ГБ';
  }

  function formatDate(value) {
    if (!value) {
      return '';
    }
    var date = new Date(Number(value));
    if (isNaN(date.getTime())) {
      return '';
    }
    try {
      return date.toLocaleString('ru-RU');
    } catch (error) {
      return date.toISOString();
    }
  }

  function formatIsoDate(value) {
    if (!value) {
      return '';
    }
    var date = new Date(value);
    if (isNaN(date.getTime())) {
      return String(value);
    }
    try {
      return date.toLocaleString('ru-RU');
    } catch (error) {
      return date.toISOString();
    }
  }

  function createUploadController(options) {
    var queue = [];
    var active = 0;
    var maxParallel = 2;
    var queueEl = options.queueEl;

    function render() {
      if (!queueEl) {
        return;
      }
      queueEl.textContent = '';
      queue.forEach(function (item) {
        var row = make('div', 'queue-item');
        var head = make('div', 'queue-head');
        head.appendChild(make('strong', 'queue-name', item.file.name));
        var statusText = 'Ожидает';
        if (item.status === 'uploading') {
          statusText = 'Загрузка ' + item.progress + '%';
        } else if (item.status === 'done') {
          statusText = 'Готово';
        } else if (item.status === 'error') {
          statusText = 'Ошибка: ' + item.message;
        }
        head.appendChild(make('span', 'queue-status', statusText));
        row.appendChild(head);
        var progress = document.createElement('progress');
        progress.max = 100;
        progress.value = item.status === 'done' ? 100 : item.progress;
        progress.setAttribute('aria-label', 'Прогресс загрузки ' + item.file.name);
        row.appendChild(progress);
        if (item.status === 'done' && item.message) {
          row.appendChild(make('div', 'file-meta', item.message));
        }
        queueEl.appendChild(row);
      });
    }

    function pump() {
      while (active < maxParallel) {
        var next = null;
        for (var i = 0; i < queue.length; i++) {
          if (queue[i].status === 'queued') {
            next = queue[i];
            break;
          }
        }
        if (!next) {
          break;
        }
        start(next);
      }
    }

    function start(item) {
      item.status = 'uploading';
      item.progress = 0;
      active += 1;
      render();
      var xhr = new XMLHttpRequest();
      xhr.open('POST', item.url, true);
      xhr.upload.onprogress = function (event) {
        if (event.lengthComputable && event.total > 0) {
          item.progress = Math.min(99, Math.round((event.loaded / event.total) * 100));
          render();
        }
      };
      function finish() {
        active = Math.max(0, active - 1);
        render();
        pump();
        var pending = queue.some(function (entry) {
          return entry.status === 'queued' || entry.status === 'uploading';
        });
        if (!pending && options.onAllDone) {
          var failed = queue.some(function (entry) {
            return entry.status === 'error';
          });
          options.onAllDone(failed);
        }
      }
      xhr.onload = function () {
        var ok = xhr.status >= 200 && xhr.status < 300;
        var data = null;
        try {
          data = JSON.parse(xhr.responseText);
        } catch (error) {
          data = null;
        }
        if (ok && data && data.ok) {
          item.status = 'done';
          item.progress = 100;
          item.message = data.path || data.file || 'Готово';
        } else {
          item.status = 'error';
          item.message = (data && data.error) ? data.error : ('HTTP ' + xhr.status);
        }
        finish();
      };
      xhr.onerror = function () {
        item.status = 'error';
        item.message = 'Сеть недоступна';
        finish();
      };
      xhr.ontimeout = function () {
        item.status = 'error';
        item.message = 'Таймаут загрузки';
        finish();
      };
      xhr.onabort = function () {
        item.status = 'error';
        item.message = 'Загрузка отменена';
        finish();
      };
      xhr.send(item.file);
    }

    return {
      addFiles: function (fileList) {
        var files = Array.prototype.slice.call(fileList || []);
        if (!files.length) {
          return;
        }
        files.forEach(function (file) {
          queue.push({
            file: file,
            status: 'queued',
            progress: 0,
            message: '',
            url: options.buildUrl(file)
          });
        });
        render();
        pump();
      }
    };
  }

  function bindDropzone(drop, input, uploader, pickButton) {
    if (drop) {
      ['dragenter', 'dragover'].forEach(function (name) {
        drop.addEventListener(name, function (event) {
          event.preventDefault();
          drop.classList.add('dragover');
        });
      });
      ['dragleave', 'dragend'].forEach(function (name) {
        drop.addEventListener(name, function (event) {
          event.preventDefault();
          drop.classList.remove('dragover');
        });
      });
      drop.addEventListener('drop', function (event) {
        event.preventDefault();
        drop.classList.remove('dragover');
        if (event.dataTransfer && event.dataTransfer.files) {
          uploader.addFiles(event.dataTransfer.files);
        }
      });
    }
    if (pickButton && input) {
      pickButton.addEventListener('click', function () {
        input.click();
      });
    }
    if (input) {
      input.addEventListener('change', function () {
        uploader.addFiles(input.files);
        input.value = '';
      });
    }
  }

  function initCabinet() {
    var state = {
      folder: '',
      tree: [],
      entries: [],
      allEntries: []
    };
    var statusEl = document.getElementById('device-status');
    var systemStatusEl = document.getElementById('system-status');
    var treeEl = document.getElementById('folder-tree');
    var filesEl = document.getElementById('file-list');
    var uploadDestEl = document.getElementById('upload-destination');
    var queueEl = document.getElementById('upload-queue');
    var inputEl = document.getElementById('file-input');
    var dropEl = document.getElementById('dropzone');
    var pickEl = document.getElementById('pick-files');
    var previewModal = document.getElementById('preview-modal');
    var previewBody = document.getElementById('preview-body');
    var previewTitle = document.getElementById('preview-title');
    var previewDownload = document.getElementById('preview-download');
    var previewClose = document.getElementById('preview-close');
    var linksEl = document.getElementById('share-links');
    var shareStatusEl = document.getElementById('share-status');

    function setSystemStatus(message, kind) {
      if (!systemStatusEl) {
        return;
      }
      systemStatusEl.textContent = message || '';
      systemStatusEl.className = 'status' + (kind ? ' ' + kind : '');
    }

    function setLinksStatus(message, kind) {
      if (!shareStatusEl) {
        return;
      }
      shareStatusEl.textContent = message || '';
      shareStatusEl.className = 'status' + (kind ? ' ' + kind : '');
    }

    function updateDestination() {
      if (!uploadDestEl) {
        return;
      }
      uploadDestEl.textContent = state.folder
        ? 'Папка назначения: ' + state.folder
        : 'Папка назначения: корень (по дате: documents/YYYY/MM)';
    }

    function inferCategory(name) {
      var dot = name.lastIndexOf('.');
      var ext = dot >= 0 ? name.slice(dot).toLowerCase() : '';
      if (['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic'].indexOf(ext) !== -1) {
        return 'photos';
      }
      if (['.mp4', '.mov', '.mkv', '.avi', '.webm', '.3gp'].indexOf(ext) !== -1) {
        return 'videos';
      }
      return 'documents';
    }

    function buildTreeList(nodes) {
      var list = make('ul', 'tree-list');
      nodes.forEach(function (node) {
        var li = document.createElement('li');
        var button = make('button', 'tree-btn');
        button.type = 'button';
        button.title = node.path;
        button.appendChild(make('span', 'tree-name', node.name));
        button.appendChild(make('span', 'tree-count', node.fileCount));
        if (state.folder === node.path) {
          button.setAttribute('aria-current', 'true');
        }
        button.addEventListener('click', function () {
          selectFolder(node.path);
        });
        li.appendChild(button);
        if (node.children && node.children.length) {
          li.appendChild(buildTreeList(node.children));
        }
        list.appendChild(li);
      });
      return list;
    }

    function renderTree(folders) {
      if (!treeEl) {
        return;
      }
      treeEl.textContent = '';
      var rootButton = make('button', 'tree-btn');
      rootButton.type = 'button';
      rootButton.appendChild(make('span', 'tree-name', 'Все файлы'));
      if (state.folder === '') {
        rootButton.setAttribute('aria-current', 'true');
      }
      rootButton.addEventListener('click', function () {
        selectFolder('');
      });
      treeEl.appendChild(rootButton);
      treeEl.appendChild(buildTreeList(folders || []));
    }

    function selectFolder(path) {
      state.folder = path || '';
      updateDestination();
      renderTree(state.tree);
      loadEntries();
    }

    function renderFiles() {
      if (!filesEl) {
        return;
      }
      filesEl.textContent = '';
      if (!state.entries.length) {
        filesEl.appendChild(make('p', 'empty', 'Файлов пока нет'));
        return;
      }
      state.entries.forEach(function (entry) {
        var row = make('div', 'file-row');
        var main = make('div', 'file-main');
        if (entry.previewKind) {
          var nameButton = make('button', 'file-name', entry.name);
          nameButton.type = 'button';
          nameButton.title = 'Открыть превью';
          nameButton.addEventListener('click', function () {
            openPreview(entry);
          });
          main.appendChild(nameButton);
        } else {
          main.appendChild(make('span', 'file-name static', entry.name));
        }
        var meta = entry.path + ' · ' + formatSize(entry.size);
        if (entry.modifiedAt) {
          meta += ' · ' + formatDate(entry.modifiedAt);
        }
        main.appendChild(make('div', 'file-meta', meta));
        row.appendChild(main);
        var actions = make('div', 'file-actions');
        if (entry.previewKind) {
          var previewButton = make('button', 'btn btn-secondary', 'Превью');
          previewButton.type = 'button';
          previewButton.setAttribute('aria-label', 'Превью файла ' + entry.name);
          previewButton.addEventListener('click', function () {
            openPreview(entry);
          });
          actions.appendChild(previewButton);
        }
        var download = make('a', 'btn btn-primary', 'Скачать');
        download.href = apiUrl('/api/download/' + encodeURIComponent(entry.id));
        download.setAttribute('download', entry.name || 'file');
        download.setAttribute('aria-label', 'Скачать файл ' + entry.name);
        actions.appendChild(download);
        row.appendChild(actions);
        filesEl.appendChild(row);
      });
    }

    async function loadEntries() {
      if (!filesEl) {
        return;
      }
      try {
        var params = state.folder ? { folder: state.folder } : null;
        var data = await fetchJson(apiUrl('/api/list', params));
        state.entries = Array.isArray(data.entries) ? data.entries : [];
        if (!state.folder) {
          state.allEntries = state.entries.slice();
          populateShareFiles();
        }
        renderFiles();
      } catch (error) {
        filesEl.textContent = '';
        filesEl.appendChild(make('p', 'status error', 'Не удалось загрузить файлы: ' + error.message));
      }
    }

    async function loadStatus() {
      try {
        var data = await fetchJson(apiUrl('/api/status'));
        if (statusEl) {
          statusEl.textContent = (data.deviceName || 'LAN Sync') + ' · файлов: ' + (data.files || 0);
        }
      } catch (error) {
        if (statusEl) {
          statusEl.textContent = 'Нет связи с LAN Sync';
        }
      }
    }

    async function refreshAll() {
      await loadStatus();
      try {
        var treeData = await fetchJson(apiUrl('/api/tree'));
        state.tree = Array.isArray(treeData.folders) ? treeData.folders : [];
        renderTree(state.tree);
      } catch (error) {
        state.tree = [];
        renderTree(state.tree);
      }
      try {
        var allData = await fetchJson(apiUrl('/api/list'));
        state.allEntries = Array.isArray(allData.entries) ? allData.entries : [];
        populateShareFiles();
        if (!state.folder) {
          state.entries = state.allEntries.slice();
          renderFiles();
        } else {
          await loadEntries();
        }
      } catch (error) {
        setSystemStatus('Не удалось загрузить список файлов: ' + error.message, 'error');
      }
      var linksPanel = document.querySelector('[data-panel="links"]');
      if (linksPanel && !linksPanel.hidden) {
        loadLinks();
      }
    }

    function openPreview(entry) {
      if (!previewModal || !previewBody) {
        return;
      }
      if (previewTitle) {
        previewTitle.textContent = entry.name;
      }
      if (previewDownload) {
        previewDownload.href = apiUrl('/api/download/' + encodeURIComponent(entry.id));
        previewDownload.setAttribute('download', entry.name || 'file');
      }
      previewBody.textContent = '';
      previewModal.hidden = false;
      if (previewClose) {
        previewClose.focus();
      }
      var url = apiUrl('/api/preview/' + encodeURIComponent(entry.id));
      if (entry.previewKind === 'image') {
        var img = document.createElement('img');
        img.src = url;
        img.alt = 'Превью: ' + entry.name;
        img.addEventListener('error', function () {
          previewBody.textContent = 'Не удалось показать изображение';
        });
        previewBody.appendChild(img);
      } else if (entry.previewKind === 'text') {
        previewBody.appendChild(make('p', 'status', 'Загрузка…'));
        fetch(url, { credentials: 'same-origin' })
          .then(function (response) {
            if (!response.ok) {
              throw new Error('HTTP ' + response.status);
            }
            return response.text();
          })
          .then(function (text) {
            previewBody.textContent = '';
            var pre = document.createElement('pre');
            pre.textContent = text;
            previewBody.appendChild(pre);
          })
          .catch(function (error) {
            previewBody.textContent = 'Не удалось загрузить превью: ' + error.message;
          });
      } else {
        previewBody.textContent = 'Превью недоступно';
      }
    }

    function closePreview() {
      if (!previewModal) {
        return;
      }
      previewModal.hidden = true;
      if (previewBody) {
        previewBody.textContent = '';
      }
    }

    if (previewClose) {
      previewClose.addEventListener('click', closePreview);
    }
    if (previewModal) {
      previewModal.addEventListener('click', function (event) {
        if (event.target === previewModal) {
          closePreview();
        }
      });
    }
    document.addEventListener('keydown', function (event) {
      if (event.key === 'Escape' && previewModal && !previewModal.hidden) {
        closePreview();
      }
    });

    var uploader = createUploadController({
      queueEl: queueEl,
      buildUrl: function (file) {
        var params = { name: file.name, category: inferCategory(file.name) };
        if (state.folder) {
          params.folder = state.folder;
        }
        return apiUrl('/api/upload', params);
      },
      onAllDone: function (failed) {
        setSystemStatus(failed ? 'Часть файлов не загрузилась' : 'Файлы загружены', failed ? 'error' : 'ok');
        refreshAll();
      }
    });
    bindDropzone(dropEl, inputEl, uploader, pickEl);

    function copyText(text) {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        return navigator.clipboard.writeText(text).then(function () {
          setLinksStatus('Ссылка скопирована', 'ok');
        }).catch(function () {
          setLinksStatus('Не удалось скопировать ссылку', 'error');
        });
      }
      setLinksStatus('Буфер обмена недоступен', 'error');
      return Promise.resolve();
    }

    function formatLogEventName(event) {
      switch (event) {
        case 'unlocked': return 'Разблокировка';
        case 'download': return 'Скачивание';
        case 'denied': return 'Неверный пароль';
        case 'locked': return 'Блокировка';
        case 'revoked': return 'Отзыв ссылки';
        case 'expired': return 'Срок действия истёк';
        default: return String(event || 'Событие');
      }
    }

    function formatRevokeReason(reason) {
      switch (reason) {
        case 'manual': return 'Отозвана';
        case 'limit': return 'Лимит скачиваний исчерпан';
        case 'expired': return 'Срок действия истёк';
        case 'locked': return 'Заблокирована';
        case 'replaced': return 'Заменена';
        default: return 'Неактивна';
      }
    }

    function formatLastAccess(link) {
      if (!link.lastAccessAt) {
        return 'Доступов ещё не было';
      }
      var text = 'Последний доступ: ' + formatIsoDate(link.lastAccessAt);
      if (link.lastAccessIp) {
        text += ' · IP ' + link.lastAccessIp;
      }
      return text;
    }

    function renderLinks() {
      if (!linksEl) {
        return;
      }
      linksEl.textContent = '';
      if (!state.links || !state.links.length) {
        var includeEl = document.getElementById('share-include-inactive');
        var showInactive = includeEl && includeEl.checked;
        linksEl.appendChild(make('p', 'empty', showInactive ? 'Ссылок нет' : 'Активных ссылок нет'));
        return;
      }
      state.links.forEach(function (link) {
        var isActive = link.active !== false && !link.revoked;
        var item = make('div', 'link-item' + (isActive ? '' : ' is-inactive'));
        var head = make('div', 'link-head');
        head.appendChild(make('span', 'link-title', link.fileName || link.relativePath || 'Файл'));
        head.appendChild(make('span', 'link-meta', 'до ' + formatIsoDate(link.expiresAt)));
        item.appendChild(head);
        var hasPassword = !!(link.hasPassword || link.passwordProtected);
        var badges = make('div', 'link-badges');
        if (hasPassword) {
          badges.appendChild(make('span', 'badge badge-lock', 'Пароль'));
        }
        if (!isActive) {
          badges.appendChild(make('span', 'badge badge-danger', formatRevokeReason(link.revokedReason)));
        } else if (link.locked) {
          badges.appendChild(make('span', 'badge badge-warn', 'Временная блокировка'));
        }
        if (badges.childNodes.length) {
          item.appendChild(badges);
        }
        item.appendChild(make('div', 'link-meta', (link.relativePath || '') + ' · скачиваний: ' + (link.downloads || 0) + (link.maxDownloads > 0 ? ' / ' + link.maxDownloads : ' (без лимита)')));
        item.appendChild(make('div', 'link-stats', formatLastAccess(link)));
        if (hasPassword) {
          var sessionInfo = link.sessionTtlMinutes === 0
            ? 'сессия до конца ссылки'
            : 'сессия ' + (link.sessionTtlMinutes || 30) + ' мин';
          item.appendChild(make('div', 'link-stats', 'Разблокировок: ' + (link.unlockCount || 0) + ' · ошибок ввода: ' + (link.failedUnlockCount || 0) + ' · ' + sessionInfo));
        }
        if (link.locked) {
          item.appendChild(make('div', 'link-warning', 'Временная блокировка ввода пароля после серии неверных попыток.'));
        }
        if (!isActive && link.revokedReason) {
          var reasonText = 'Причина: ' + formatRevokeReason(link.revokedReason);
          if (link.revokedAt) {
            reasonText += ' · ' + formatIsoDate(link.revokedAt);
          }
          item.appendChild(make('div', 'link-meta', reasonText));
        }
        var links = Array.isArray(link.urls) ? link.urls : (link.url ? [link.url] : []);
        links.forEach(function (linkUrl) {
          var row = make('div', 'url-row');
          row.appendChild(make('code', null, linkUrl));
          var copyButton = make('button', 'btn btn-secondary', 'Копировать');
          copyButton.type = 'button';
          copyButton.addEventListener('click', function () {
            copyText(linkUrl);
          });
          row.appendChild(copyButton);
          item.appendChild(row);
        });
        var log = Array.isArray(link.accessLog) ? link.accessLog : [];
        if (log.length) {
          var details = make('details', 'link-log');
          details.appendChild(make('summary', null, 'Журнал доступа (' + log.length + ')'));
          var list = make('ul', 'access-log');
          log.slice().reverse().forEach(function (entry) {
            var row = make('li');
            var label = formatLogEventName(entry.event);
            if (entry.ip) {
              label += ' · ' + entry.ip;
            }
            row.appendChild(make('span', null, label));
            row.appendChild(make('span', null, formatIsoDate(entry.at)));
            list.appendChild(row);
          });
          details.appendChild(list);
          item.appendChild(details);
        }
        var actions = make('div', 'link-actions');
        if (isActive) {
          var revokeButton = make('button', 'btn btn-danger', 'Отозвать');
          revokeButton.type = 'button';
          revokeButton.addEventListener('click', async function () {
            revokeButton.disabled = true;
            try {
              await fetchJson(apiUrl('/api/share-links/' + encodeURIComponent(link.id)), { method: 'DELETE' });
              setLinksStatus('Ссылка отозвана', 'ok');
              await loadLinks();
            } catch (error) {
              revokeButton.disabled = false;
              setLinksStatus('Не удалось отозвать ссылку: ' + error.message, 'error');
            }
          });
          actions.appendChild(revokeButton);
        }
        if (actions.childNodes.length) {
          item.appendChild(actions);
        }
        linksEl.appendChild(item);
      });
    }

    async function loadLinks() {
      if (!linksEl) {
        return;
      }
      try {
        var includeEl = document.getElementById('share-include-inactive');
        var params = includeEl && includeEl.checked ? { includeInactive: '1' } : null;
        var data = await fetchJson(apiUrl('/api/share-links', params));
        state.links = Array.isArray(data.links) ? data.links : [];
        renderLinks();
      } catch (error) {
        linksEl.textContent = '';
        linksEl.appendChild(make('p', 'status error', 'Не удалось загрузить ссылки: ' + error.message));
      }
    }

    function populateShareFiles() {
      var select = document.getElementById('share-file');
      if (!select) {
        return;
      }
      var previous = select.value;
      select.textContent = '';
      if (!state.allEntries.length) {
        var empty = document.createElement('option');
        empty.value = '';
        empty.textContent = 'Нет файлов';
        select.appendChild(empty);
        return;
      }
      state.allEntries.forEach(function (entry, index) {
        var option = document.createElement('option');
        option.value = String(index);
        option.textContent = entry.path + ' (' + formatSize(entry.size) + ')';
        select.appendChild(option);
      });
      if (previous && Number(previous) < state.allEntries.length) {
        select.value = previous;
      }
    }

    var tabButtons = Array.prototype.slice.call(document.querySelectorAll('[data-tab]'));
    var panels = Array.prototype.slice.call(document.querySelectorAll('[data-panel]'));
    tabButtons.forEach(function (button) {
      button.addEventListener('click', function () {
        var name = button.getAttribute('data-tab');
        tabButtons.forEach(function (other) {
          other.setAttribute('aria-selected', other === button ? 'true' : 'false');
        });
        panels.forEach(function (panel) {
          panel.hidden = panel.getAttribute('data-panel') !== name;
        });
        if (name === 'links') {
          loadLinks();
        }
      });
    });

    var createForm = document.getElementById('share-create-form');
    if (createForm) {
      createForm.addEventListener('submit', async function (event) {
        event.preventDefault();
        if (!state.allEntries.length) {
          setLinksStatus('Нет доступных файлов', 'error');
          return;
        }
        var select = document.getElementById('share-file');
        var entry = select ? state.allEntries[Number(select.value)] : null;
        if (!entry) {
          setLinksStatus('Выберите файл', 'error');
          return;
        }
        var ttlSelect = document.getElementById('share-ttl');
        var maxInput = document.getElementById('share-max');
        var passwordInput = document.getElementById('share-password');
        var sessionSelect = document.getElementById('share-session-ttl');
        var ttlMinutes = parseInt(ttlSelect ? ttlSelect.value : '60', 10);
        if (isNaN(ttlMinutes)) {
          ttlMinutes = 60;
        }
        var maxDownloads = parseInt(maxInput ? maxInput.value : '0', 10);
        if (isNaN(maxDownloads) || maxDownloads < 0) {
          maxDownloads = 0;
        }
        var password = passwordInput ? passwordInput.value : '';
        if (password && (password.length < 8 || password.length > 128 || !password.trim())) {
          setLinksStatus('Пароль должен содержать от 8 до 128 символов и не состоять из одних пробелов', 'error');
          return;
        }
        var sessionTtlMinutes = parseInt(sessionSelect ? sessionSelect.value : '30', 10);
        if (isNaN(sessionTtlMinutes) || sessionTtlMinutes < 0) {
          sessionTtlMinutes = 30;
        }
        var payload = {
          relativePath: entry.path,
          category: entry.category || '',
          ttlMinutes: ttlMinutes,
          maxDownloads: maxDownloads,
          sessionTtlMinutes: sessionTtlMinutes
        };
        if (password) {
          payload.password = password;
        }
        setLinksStatus('Создание ссылки…', '');
        try {
          await fetchJson(apiUrl('/api/share-links'), {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(payload)
          });
          if (passwordInput) {
            passwordInput.value = '';
          }
          setLinksStatus('Ссылка создана', 'ok');
          await loadLinks();
        } catch (error) {
          setLinksStatus('Не удалось создать ссылку: ' + error.message, 'error');
        }
      });
    }

    var includeInactiveCheckbox = document.getElementById('share-include-inactive');
    if (includeInactiveCheckbox) {
      includeInactiveCheckbox.addEventListener('change', function () {
        loadLinks();
      });
    }

    var revokeAllButton = document.getElementById('share-revoke-all');
    if (revokeAllButton) {
      revokeAllButton.addEventListener('click', async function () {
        if (!window.confirm('Отозвать все активные ссылки?')) {
          return;
        }
        try {
          await fetchJson(apiUrl('/api/share-links/revoke-all'), { method: 'POST' });
          setLinksStatus('Все ссылки отозваны', 'ok');
          await loadLinks();
        } catch (error) {
          setLinksStatus('Не удалось отозвать ссылки: ' + error.message, 'error');
        }
      });
    }

    updateDestination();
    renderTree(state.tree);
    refreshAll();
  }

  function initGuest() {
    var input = document.getElementById('guest-file-input');
    var drop = document.getElementById('guest-dropzone');
    var pick = document.getElementById('guest-pick');
    var queueEl = document.getElementById('guest-queue');
    var statusEl = document.getElementById('guest-status');

    function setGuestStatus(message, kind) {
      if (!statusEl) {
        return;
      }
      statusEl.textContent = message || '';
      statusEl.className = 'status' + (kind ? ' ' + kind : '');
    }

    var uploader = createUploadController({
      queueEl: queueEl,
      buildUrl: function (file) {
        return apiUrl('/api/guest/upload', { name: file.name });
      },
      onAllDone: function (failed) {
        setGuestStatus(failed ? 'Не все файлы отправлены' : 'Файлы отправлены', failed ? 'error' : 'ok');
      }
    });
    bindDropzone(drop, input, uploader, pick);
  }

  if (page === 'cabinet') {
    initCabinet();
  } else if (page === 'guest') {
    initGuest();
  }
})();
''';
