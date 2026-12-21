# Добавляет/удаляет пункт «Отправить в LAN Sync» в контекстном меню Проводника Windows
# для файлов (HKCU, не требует прав администратора). Запуск:
#   powershell -ExecutionPolicy Bypass -File scripts\install_explorer_menu.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\install_explorer_menu.ps1 -Uninstall
param(
    [string]$ExePath = '',
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$keyPath = 'HKCU:\Software\Classes\*\shell\LANSync'

if ($Uninstall) {
    if (Test-Path $keyPath) {
        Remove-Item $keyPath -Recurse -Force
        Write-Host 'Пункт «Отправить в LAN Sync» удалён из контекстного меню.'
    } else {
        Write-Host 'Пункт «Отправить в LAN Sync» не был установлен.'
    }
    $sendToLink = Join-Path ([Environment]::GetFolderPath('SendTo')) 'LAN Sync.lnk'
    if (Test-Path $sendToLink) {
        Remove-Item $sendToLink -Force
        Write-Host 'Ярлык LAN Sync удалён из меню «Отправить».'
    }
    exit 0
}

if (-not $ExePath) {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\LAN Sync\lan_sync.exe'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'lan_sync.exe'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'build\windows\x64\runner\Release\lan_sync.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) {
            $ExePath = (Resolve-Path $candidate).Path
            break
        }
    }
}
if (-not $ExePath -or -not (Test-Path $ExePath)) {
    throw 'lan_sync.exe не найден. Установите LAN Sync или укажите -ExePath "C:\путь\lan_sync.exe".'
}
$ExePath = (Resolve-Path $ExePath).Path

New-Item -Path $keyPath -Force | Out-Null
Set-ItemProperty -Path $keyPath -Name '(Default)' -Value 'Отправить в LAN Sync'
Set-ItemProperty -Path $keyPath -Name 'Icon' -Value "$ExePath,0"
$commandPath = Join-Path $keyPath 'command'
New-Item -Path $commandPath -Force | Out-Null
Set-ItemProperty -Path $commandPath -Name '(Default)' -Value "`"$ExePath`" --send `"%1`""
Write-Host "Пункт «Отправить в LAN Sync» добавлен для файлов. EXE: $ExePath"

# Ярлык в меню «Отправить» (SendTo): Проводник → ПКМ → Отправить → LAN Sync
$sendToDir = [Environment]::GetFolderPath('SendTo')
if (-not $sendToDir) {
    $sendToDir = Join-Path $env:APPDATA 'Microsoft\Windows\SendTo'
}
$sendToLink = Join-Path $sendToDir 'LAN Sync.lnk'
try {
    New-Item -ItemType Directory -Path $sendToDir -Force | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($sendToLink)
    $shortcut.TargetPath = $ExePath
    $shortcut.Arguments = '--send "%1"'
    $shortcut.IconLocation = "$ExePath,0"
    $shortcut.Description = 'Отправить файл через LAN Sync'
    $shortcut.Save()
    Write-Host "Ярлык SendTo добавлен: $sendToLink"
} catch {
    Write-Warning "Не удалось создать ярлык SendTo: $($_.Exception.Message)"
}
Write-Host 'Файл будет отправлен на сопряжённое устройство через E2EE-канал (работает и при уже запущенном LAN Sync).'
