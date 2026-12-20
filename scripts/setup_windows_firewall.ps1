<#
.SYNOPSIS
    Настройка брандмауэра Windows Defender для LAN Sync.

.DESCRIPTION
    Создаёт входящие правила только для частного профиля (Private):
      - LAN Sync (TCP 48720) — защищённый WebSocket-транспорт и сопряжение;
      - LAN Sync mDNS (UDP 5353) — обнаружение сервиса _lansync._tcp в локальной сети.

    Запускать от имени администратора:
        powershell -ExecutionPolicy Bypass -File .\scripts\setup_windows_firewall.ps1

.PARAMETER Remove
    Удалить ранее созданные правила LAN Sync вместо добавления.

.EXAMPLE
    .\setup_windows_firewall.ps1
    .\setup_windows_firewall.ps1 -Remove
#>
[CmdletBinding()]
param(
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error 'Запустите скрипт от имени администратора (правый клик → «Запуск от имени администратора»).'
    exit 1
}

$rules = @(
    @{
        Name        = 'LAN Sync (TCP 48720)'
        DisplayName = 'LAN Sync — защищённый транспорт и сопряжение (TCP 48720)'
        Protocol    = 'TCP'
        LocalPort   = 48720
        Description = 'Разрешает входящие подключения LAN Sync по локальной сети (частный профиль).'
    },
    @{
        Name        = 'LAN Sync mDNS (UDP 5353)'
        DisplayName = 'LAN Sync — обнаружение mDNS _lansync._tcp (UDP 5353)'
        Protocol    = 'UDP'
        LocalPort   = 5353
        Description = 'Разрешает mDNS-обнаружение LAN Sync в локальной сети (частный профиль).'
    }
)

foreach ($rule in $rules) {
    $existing = Get-NetFirewallRule -DisplayName $rule.DisplayName -ErrorAction SilentlyContinue
    if ($existing) {
        if ($Remove) {
            Remove-NetFirewallRule -DisplayName $rule.DisplayName
            Write-Host ("Удалено правило: " + $rule.DisplayName) -ForegroundColor Yellow
        } else {
            Write-Host ("Правило уже существует: " + $rule.DisplayName) -ForegroundColor DarkGray
        }
        continue
    }
    if ($Remove) {
        continue
    }
    New-NetFirewallRule `
        -DisplayName $rule.DisplayName `
        -Name $rule.Name `
        -Description $rule.Description `
        -Direction Inbound `
        -Action Allow `
        -Protocol $rule.Protocol `
        -LocalPort $rule.LocalPort `
        -Profile Private `
        -Enabled True | Out-Null
    Write-Host ("Создано правило: " + $rule.DisplayName + " (профиль Private)") -ForegroundColor Green
}

if (-not $Remove) {
    Write-Host ''
    Write-Host 'Готово. Открыты только частные сети (Private): TCP 48720 и UDP 5353.' -ForegroundColor Cyan
    Write-Host 'Если сеть помечена как «Общедоступная», переключите её на «Частная» в параметрах Windows.' -ForegroundColor Cyan
}
