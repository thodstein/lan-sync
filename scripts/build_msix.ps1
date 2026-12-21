# Сборка MSIX-пакета LAN Sync из build\windows\x64\runner\Release.
# Использование:
#   powershell -File scripts\build_msix.ps1 -Version 1.4.0
#   (опционально) -CertPath cert.pfx -CertPassword secret -Publisher "CN=..."
# Без сертификата пакет собирается неподписанным (Publisher по умолчанию "CN=LAN Sync").
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$CertPath = '',
    [string]$CertPassword = '',
    [string]$Publisher = '',
    [string]$OutputPath = 'dist\lan-sync-windows-x64.msix'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function Find-SdkTool([string]$name) {
    $roots = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\bin",
        "${env:ProgramFiles}\Windows Kits\10\bin"
    )
    foreach ($root in $roots) {
        if (Test-Path $root) {
            $tool = Get-ChildItem $root -Recurse -Filter $name -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -match '\\x64\\' } |
                Sort-Object FullName -Descending |
                Select-Object -First 1
            if ($tool) { return $tool.FullName }
        }
    }
    return $null
}

$makeappx = Find-SdkTool 'makeappx.exe'
if (-not $makeappx) { throw 'makeappx.exe не найден в Windows SDK' }
$signtool = Find-SdkTool 'signtool.exe'

# Publisher: из сертификата (Subject), параметра или значение по умолчанию.
$cert = $null
if ($CertPath -and (Test-Path $CertPath)) {
    $secure = ConvertTo-SecureString $CertPassword -AsPlainText -Force
    $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($CertPath, $secure)
    if (-not $Publisher) { $Publisher = $cert.Subject }
}
if (-not $Publisher) { $Publisher = 'CN=LAN Sync' }
$Publisher = $Publisher.Replace('"', '').Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;')
if ($Version -notmatch '^\d+\.\d+\.\d+\.\d+$') { $Version = "$Version.0" }

$stage = Join-Path $env:TEMP ("lansync_msix_" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $stage | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $stage 'Assets') | Out-Null
try {
    Copy-Item -Path 'build\windows\x64\runner\Release\*' -Destination $stage -Recurse -Force
    $manifest = [IO.File]::ReadAllText((Join-Path (Get-Location) 'msix\AppxManifest.xml'), [Text.Encoding]::UTF8)
    $manifest = $manifest.Replace('__PUBLISHER__', $Publisher).Replace('__VERSION__', $Version)
    [IO.File]::WriteAllText((Join-Path $stage 'AppxManifest.xml'), $manifest, (New-Object Text.UTF8Encoding($false)))

    $sourceImage = Join-Path (Get-Location) 'assets\app_icon.png'
    if (-not (Test-Path $sourceImage)) { $sourceImage = Join-Path (Get-Location) 'assets\tray_icon.ico' }
    $source = [System.Drawing.Image]::FromFile($sourceImage)
    try {
        function Save-Logo([string]$name, [int]$width, [int]$height) {
            $bmp = New-Object System.Drawing.Bitmap $width, $height, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $graphics = [System.Drawing.Graphics]::FromImage($bmp)
            $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $graphics.Clear([System.Drawing.Color]::Transparent)
            $side = [Math]::Min($width, $height)
            $scale = [Math]::Min([double]$side / $source.Width, [double]$side / $source.Height)
            $drawW = [int]($source.Width * $scale)
            $drawH = [int]($source.Height * $scale)
            $x = [int](($width - $drawW) / 2)
            $y = [int](($height - $drawH) / 2)
            $graphics.DrawImage($source, $x, $y, $drawW, $drawH)
            $graphics.Dispose()
            $target = Join-Path $stage ("Assets\" + $name)
            $bmp.Save($target, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
        }
        Save-Logo 'StoreLogo.png' 50 50
        Save-Logo 'Square44x44Logo.png' 44 44
        Save-Logo 'Square150x150Logo.png' 150 150
        Save-Logo 'Wide310x150Logo.png' 310 150
        Save-Logo 'LargeTile.png' 310 310
    } finally {
        $source.Dispose()
    }

    $outDir = Split-Path -Parent $OutputPath
    if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
    if (Test-Path $OutputPath) { Remove-Item $OutputPath -Force }
    & $makeappx pack /d $stage /p $OutputPath /o
    if ($LASTEXITCODE -ne 0) { throw "makeappx завершился с кодом $LASTEXITCODE" }

    if ($cert) {
        if (-not $signtool) { throw 'signtool.exe не найден для подписи MSIX' }
        & $signtool sign /fd SHA256 /f $CertPath /p $CertPassword /tr http://timestamp.digicert.com /td SHA256 $OutputPath
        if ($LASTEXITCODE -ne 0) { throw "signtool завершился с кодом $LASTEXITCODE" }
    }
    Write-Host "MSIX готов: $OutputPath (publisher=$Publisher, version=$Version, signed=$([bool]$cert))"
} finally {
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
