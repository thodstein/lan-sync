# Подпись Windows-артефактов (Authenticode + MSIX)

LAN Sync собирает три Windows-артефакта: portable ZIP, установщик Inno Setup
(`lan-sync-setup-x64.exe`) и MSIX-пакет. ZIP не подписывается Authenticode
(целостность обеспечивается SHA-256 в манифесте обновления); EXE, установщик и
MSIX подписываются в `release.yml`, если в секретах репозитория заданы
`WINDOWS_CERT_PFX_BASE64` и `WINDOWS_CERT_PASSWORD`.

## Почему без сертификата появляется SmartScreen

Неподписанные EXE/установщик/MSIX имеют издателя «Unknown Publisher»:
SmartScreen показывает предупреждение при первом запуске, а скачанный из
интернета файл получает Mark-of-the-Web (Zone.Identifier). Встроенное
обновление LAN Sync проверяет подпись (`NativeBridge.checkWindowsSignature`):
неподписанный portable ZIP допускается только как неподписанный артефакт с
проверенным SHA-256, а при наличии подписи недействительная подпись
отклоняется.

## Как получить сертификат

Подходят:

1. **OV/EV Code Signing Certificate** у публичного CA (DigiCert, Sectigo,
   GlobalSign и др.) — файл `.pfx`/`.p12` и пароль. EV-сертификат на
   аппаратном токене/HSM требует отдельного шага экспорта или облачного
   подписания (Azure Trusted Signing).
2. **Azure Trusted Signing** — подпись через облачный сервис без хранения
   закрытого ключа на runner; для этого workflow нужно заменить шаг `signtool
sign` на вызов `TrustedSigning` (см. документацию Azure). Текущая
   конфигурация рассчитана на PFX-сертификат.
3. Для внутреннего тестирования — самоподписанный сертификат (подпись будет
   валидной только на ПК, где сертификат добавлен в доверенные). SmartScreen
   такой сертификат не «успокоит», но позволит проверить шаги подписи/проверки.

Полезно заранее проверить, что сертификат содержит Extended Key Usage
`Code Signing` и действителен на момент релиза.

## Настройка секретов GitHub

В PowerShell (не логируйте пароль и не коммитьте `.pfx` в репозиторий):

```powershell
$pfx = [Convert]::ToBase64String([IO.File]::ReadAllBytes('C:\secure\lansync-codesign.pfx'))
$pfx | gh secret set WINDOWS_CERT_PFX_BASE64 --repo thodstein/lan-sync
gh secret set WINDOWS_CERT_PASSWORD --repo thodstein/lan-sync
```

Проверка наличия секретов (значения не выводятся):

```powershell
gh secret list --repo thodstein/lan-sync | Select-String WINDOWS_CERT
```

`WINDOWS_CERT_PFX_BASE64` может отсутствовать — тогда workflow не падает, а шаг
«Verify Windows signatures» печатает предупреждение и сборка остаётся
неподписанной. Если задан только один из секретов или неверный пароль,
подпись завершится ошибкой.

## Что делает release-workflow

- `Sign Windows executable`: `signtool sign /fd SHA256 /f ... /tr
http://timestamp.digicert.com /td SHA256` для `lan_sync.exe`.
- `Build MSIX package`: `scripts/build_msix.ps1 -CertPath ... -CertPassword ...`.
- `Sign Windows installer`: тот же `signtool` для `lan-sync-setup-x64.exe`.
- `Verify Windows signatures`: `Get-AuthenticodeSignature` для EXE и
  установщика (статус `NotSigned`/`HashMismatch` — ошибка; предупреждение, если
  сертификат не доверен на runner) и `signtool verify /pa /fd SHA256` для MSIX.
- Временные `.pfx` во `$env:RUNNER_TEMP` удаляются в `finally`/после подписи.

## Проверка после релиза

На чистом Windows-профиле (или ВМ):

```powershell
Get-AuthenticodeSignature .\lan-sync-setup-x64.exe | Format-List Status,StatusMessage,SignerCertificate
Get-AuthenticodeSignature .\lan_sync.exe | Format-List Status,StatusMessage,SignerCertificate
Get-AuthenticodeSignature .\lan-sync-windows-x64.msix | Format-List Status,StatusMessage,SignerCertificate
```

Для самоподписанного сертификата перед проверкой установите его в
`Cert:\LocalMachine\TrustedPublisher` / `Cert:\CurrentUser\TrustedPublisher`.
Проверьте установку per-user (`%LOCALAPPDATA%\Programs\LAN Sync`), запуск,
обновление поверх предыдущей версии и отсутствие предупреждения SmartScreen
для подписанного установщика.

## Ограничение текущего репозитория

На 29.12.2026 секреты `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` в
репозитории не заданы (есть только Android keystore и ключ подписи манифеста
обновлений). Поэтому релизные Windows-артефакты собираются неподписанными:
инфраструктура подписи и проверки готова и включится автоматически после
добавления сертификата, но снять предупреждение SmartScreen без него
невозможно. Защита обновлений без сертификата обеспечивается HTTPS +
SHA-256 + Ed25519-подписью манифеста (неподписанный файл Windows без
подписи манифеста отклоняется, см. `docs/UPDATES.md` и
`docs/THREAT_MODEL.md`). После добавления секретов достаточно перезапустить
релизный workflow — шаги `Sign Windows executable`, `Build MSIX package`,
`Sign Windows installer` и `Verify Windows signatures` включатся без правок
кода.
