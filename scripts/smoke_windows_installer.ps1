param(
    [Parameter(Mandatory = $true)]
    [string]$InstallerPath,
    [Parameter(Mandatory = $true)]
    [string]$ExpectedVersion
)

# Smoke-проверка установщика Inno Setup: тихая установка в отдельный каталог,
# проверка версии lan_sync.exe, запуск приложения и тихое удаление.
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $InstallerPath)) {
    throw "Установщик не найден: $InstallerPath"
}
$installer = (Resolve-Path -LiteralPath $InstallerPath).Path
$installDir = Join-Path $env:LOCALAPPDATA ("Programs\LAN Sync Smoke " + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$exePath = Join-Path $installDir 'lan_sync.exe'
$uninstaller = Join-Path $installDir 'unins000.exe'
$installed = $false

function Stop-LanSyncProcesses {
    Get-Process -Name 'lan_sync' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

try {
    $installArgs = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /DIR=`"$installDir`""
    $install = Start-Process -FilePath $installer -ArgumentList $installArgs -Wait -PassThru
    if ($install.ExitCode -ne 0) {
        throw "Установщик завершился с кодом $($install.ExitCode)"
    }
    if (-not (Test-Path -LiteralPath $exePath)) {
        throw "После установки не найден $exePath"
    }
    $installed = $true
    $versionInfo = (Get-Item -LiteralPath $exePath).VersionInfo
    $actualVersion = "$($versionInfo.ProductVersion)".Split('+')[0]
    if ($actualVersion -ne $ExpectedVersion) {
        throw "Версия установленного lan_sync.exe ($actualVersion) не совпадает с $ExpectedVersion"
    }
    Write-Host "Установлен lan_sync.exe версии $($versionInfo.ProductVersion): $installDir"

    Stop-LanSyncProcesses
    $app = Start-Process -FilePath $exePath -PassThru
    Start-Sleep -Seconds 10
    if ($app.HasExited) {
        throw "Приложение завершилось сразу после запуска (код $($app.ExitCode))"
    }
    $running = Get-Process -Name 'lan_sync' -ErrorAction SilentlyContinue
    if (-not $running) {
        throw 'Процесс lan_sync не обнаружен после запуска'
    }
    Write-Host "Приложение запущено (PID $($running[0].Id)), завершаем перед удалением"
    Stop-LanSyncProcesses
    Start-Sleep -Seconds 2

    if (-not (Test-Path -LiteralPath $uninstaller)) {
        throw "Не найден деинсталлятор $uninstaller"
    }
    $uninstallArgs = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
    $uninstall = Start-Process -FilePath $uninstaller -ArgumentList $uninstallArgs -Wait -PassThru
    if ($uninstall.ExitCode -ne 0) {
        throw "Деинсталлятор завершился с кодом $($uninstall.ExitCode)"
    }
    for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $exePath); $i++) {
        Start-Sleep -Seconds 1
    }
    if (Test-Path -LiteralPath $exePath) {
        throw "После удаления остался файл $exePath"
    }
    Write-Host "Windows installer smoke OK: установка, запуск и удаление $ExpectedVersion"
} finally {
    Stop-LanSyncProcesses
    if ($installed -and (Test-Path -LiteralPath $uninstaller)) {
        try {
            Start-Process -FilePath $uninstaller -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait -ErrorAction SilentlyContinue | Out-Null
        } catch {
            # Игнорируем ошибки повторного удаления в очистке.
        }
    }
    if (Test-Path -LiteralPath $installDir) {
        Remove-Item -LiteralPath $installDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
