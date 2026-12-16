#requires -Version 7
<#
F9-T05: gera o APK de release assinado, verifica (ST-9.02, ST-9.05) e registra
bytes/SHA-256 em docs/tests/evidence/fase-9/F9-T05/apk.json. Nunca imprime senhas.
#>
[CmdletBinding()]
param(
    [string]$PropsFile = (Join-Path $env:USERPROFILE '.localcamera-signing\keystore.properties'),
    [int]$TimeoutSeconds = 900
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$android = Join-Path $root 'mobile\android'
if (-not (Test-Path -LiteralPath $PropsFile)) { throw "keystore.properties nao encontrado: $PropsFile (rode New-LcSigningKey.ps1)." }

$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$bt = Get-ChildItem (Join-Path $sdk 'build-tools') -Directory | Sort-Object { [version]($_.Name -replace '[^\d\.].*$','') } | Select-Object -Last 1
$apksigner = Join-Path $bt.FullName 'apksigner.bat'
$aapt2 = Join-Path $bt.FullName 'aapt2.exe'

# 1) assembleRelease com watchdog (so no processo; arvore encerrada ao vencer o prazo)
$env:LC_KEYSTORE_PROPS = $PropsFile
$log = Join-Path ([System.IO.Path]::GetTempPath()) 'lc-assemble-release.log'
$p = Start-Process -FilePath (Join-Path $android 'gradlew.bat') -ArgumentList 'assembleRelease','--no-daemon' `
    -WorkingDirectory $android -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError "$log.err"
if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
    & taskkill.exe /PID $p.Id /T /F | Out-Null
    throw "assembleRelease excedeu $TimeoutSeconds s (interrompido)."
}
if ($p.ExitCode -ne 0) { Get-Content $log -Tail 30; throw "assembleRelease falhou (codigo $($p.ExitCode))." }

# 2) copia
$src = Join-Path $android 'app\build\outputs\apk\release\app-release.apk'
if (-not (Test-Path -LiteralPath $src)) { throw 'app-release.apk nao encontrado (build saiu nao assinado?).' }
$destDir = Join-Path $root 'target\release\bundle\apk'
New-Item -ItemType Directory -Force -Path $destDir | Out-Null
$dest = Join-Path $destDir 'LocalCamera_1.0.0.apk'
Copy-Item -LiteralPath $src -Destination $dest -Force

# 3) ST-9.05: assinatura
$vout = & $apksigner verify --verbose --print-certs $dest 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw 'apksigner verify falhou.' }
$v2 = $vout -match 'v2 scheme \(APK Signature Scheme v2\): true'
$v3 = $vout -match 'v3 scheme \(APK Signature Scheme v3\): true'
$certSha = ([regex]::Match($vout, 'certificate SHA-256 digest:\s*([0-9a-fA-F]+)')).Groups[1].Value

# 4) ST-9.02: manifesto
$tree = & $aapt2 dump xmltree --file AndroidManifest.xml $dest 2>&1 | Out-String
$badging = & $aapt2 dump badging $dest 2>&1 | Out-String
$debuggable = $tree -match 'debuggable'
$allowBackupFalse = $tree -match 'allowBackup\(0x[0-9a-f]+\)=(false|\(type 0x12\)0x0)'
$vName = ([regex]::Match($badging, "versionName='([^']*)'")).Groups[1].Value
$vCode = ([regex]::Match($badging, "versionCode='(\d+)'")).Groups[1].Value
# componentes exportados / receivers (nomes de classe)
$receivers = [regex]::Matches($tree, 'E: receiver[\s\S]*?A: http://schemas.android.com/apk/res/android:name[^\r\n]*="([^"]+)"') | ForEach-Object { $_.Groups[1].Value }
$exported = [regex]::Matches($tree, 'exported\(0x[0-9a-f]+\)=(true|\(type 0x12\)0xffffffff)').Count
$webDebug = Get-ChildItem -LiteralPath (Join-Path $android 'app\src\main') -Recurse -File | Select-String -Pattern 'setWebContentsDebuggingEnabled' -ErrorAction SilentlyContinue | ForEach-Object { $_.Path.Replace($root,'') }

$item = Get-Item -LiteralPath $dest
$ev = [ordered]@{
    task = 'F9-T05'; file = 'LocalCamera_1.0.0.apk'; bytes = $item.Length
    apk_sha256 = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLower()
    cert_sha256 = $certSha.ToLower(); signature_v2 = [bool]$v2; signature_v3 = [bool]$v3; apksigner_verified = $true
    versionName = $vName; versionCode = $vCode
    manifest = [ordered]@{ debuggable_attr_present = [bool]$debuggable; allowBackup_false = [bool]$allowBackupFalse
        exported_true_count = $exported; receivers = @($receivers); webcontents_debugging_in_main = @($webDebug) }
    when = (Get-Date).ToUniversalTime().ToString('o')
}
$evDir = Join-Path $root 'docs\tests\evidence\fase-9\F9-T05'
New-Item -ItemType Directory -Force -Path $evDir | Out-Null
$ev | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $evDir 'apk.json') -Encoding utf8
Write-Output ("APK: {0} bytes; v2={1}; cert SHA-256={2}; exported={3}; debuggable_attr={4}; allowBackup_false={5}" -f $item.Length, $v2, $certSha, $exported, $debuggable, $allowBackupFalse)
