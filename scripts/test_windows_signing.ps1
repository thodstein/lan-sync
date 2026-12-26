param(
    [Parameter(Mandatory = $false)]
    [string]$ExePath = 'build\windows\x64\runner\Release\lan_sync.exe',
    [Parameter(Mandatory = $false)]
    [switch]$UseTimestamp
)

# Dry-run проверки шагов Authenticode-подписи на временном самоподписанном
# сертификате. Подписывается временная копия EXE — артефакты релиза не
# изменяются. Секреты/сертификат создаются в CurrentUser\My и удаляются в finally.
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $ExePath)) {
    throw "Не найден exe для проверки подписи: $ExePath"
}
$signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin" -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $signtool) {
    throw 'signtool.exe не найден в Windows SDK'
}
$tempDir = Join-Path ([IO.Path]::GetTempPath()) ("lansync-sign-dryrun-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
$copyExe = Join-Path $tempDir 'lan_sync_sign_test.exe'
$pfx = Join-Path $tempDir 'dryrun-codesign.pfx'
$password = 'DryRun-' + [Guid]::NewGuid().ToString('N')
$secure = ConvertTo-SecureString -String $password -AsPlainText -Force
$cert = $null
try {
    Copy-Item -LiteralPath $ExePath -Destination $copyExe -Force
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=LAN Sync DryRun Test' -CertStoreLocation 'Cert:\CurrentUser\My' -NotAfter (Get-Date).AddDays(1)
    Export-PfxCertificate -Cert $cert -FilePath $pfx -Password $secure | Out-Null
    $signArgs = @('sign', '/fd', 'SHA256', '/f', $pfx, '/p', $password)
    if ($UseTimestamp) {
        $signArgs += @('/tr', 'http://timestamp.digicert.com', '/td', 'SHA256')
    }
    $signArgs += $copyExe
    & $signtool.FullName @signArgs
    if ($LASTEXITCODE -ne 0) {
        throw "signtool sign завершился с кодом $LASTEXITCODE"
    }
    $signature = Get-AuthenticodeSignature -FilePath $copyExe
    if ($null -eq $signature.SignerCertificate) {
        throw 'После подписи сертификат подписи не найден'
    }
    if ($signature.SignerCertificate.Thumbprint -ne $cert.Thumbprint) {
        throw 'Отпечаток подписанта не совпадает с временным сертификатом'
    }
    if ($signature.Status -in @('NotSigned', 'HashMismatch')) {
        throw "Подпись недействительна: статус $($signature.Status)"
    }
    Write-Host "Dry-run Authenticode OK: $($signature.Status), subject=$($signature.SignerCertificate.Subject), thumbprint=$($signature.SignerCertificate.Thumbprint)"
} finally {
    if ($cert) {
        Remove-Item -LiteralPath ("Cert:\CurrentUser\My\$($cert.Thumbprint)") -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
