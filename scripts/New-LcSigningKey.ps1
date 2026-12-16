#requires -Version 7
<#
F9-T05: cria UMA vez a chave local de assinatura do APK de release.
Pasta: %USERPROFILE%\.localcamera-signing\ (fora do repositorio, ACL so do usuario).
Nunca exibe a senha. Imprime so a pasta e o SHA-256 do certificado.
Recusa sobrescrever uma chave existente.
#>
[CmdletBinding()]
param([string]$Dir = (Join-Path $env:USERPROFILE '.localcamera-signing'))
$ErrorActionPreference = 'Stop'

$jks = Join-Path $Dir 'localcamera-release.jks'
$props = Join-Path $Dir 'keystore.properties'
if ((Test-Path -LiteralPath $jks) -or (Test-Path -LiteralPath $props)) {
    throw "Chave ja existe em '$Dir'. Recusando sobrescrever."
}

function Find-Keytool {
    $c = @()
    if ($env:JAVA_HOME) { $c += (Join-Path $env:JAVA_HOME 'bin\keytool.exe') }
    $c += (Join-Path $env:ProgramFiles 'Android\Android Studio\jbr\bin\keytool.exe')
    $cmd = Get-Command keytool -ErrorAction SilentlyContinue
    if ($cmd) { $c += $cmd.Source }
    foreach ($p in $c) { if (Test-Path -LiteralPath $p) { return $p } }
    throw 'keytool nao encontrado (defina JAVA_HOME).'
}
$keytool = Find-Keytool

New-Item -ItemType Directory -Force -Path $Dir | Out-Null
& icacls.exe $Dir /inheritance:r /grant:r "$($env:USERNAME):(OI)(CI)F" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Falha ao restringir a ACL da pasta.' }

# Senha aleatoria (RNG do sistema), 32 caracteres alfanumericos; nunca impressa.
$alphabet = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
$pw = -join (1..32 | ForEach-Object { $alphabet[[System.Security.Cryptography.RandomNumberGenerator]::GetInt32($alphabet.Length)] })
$pwFile = Join-Path $Dir '.pw.tmp'
try {
    [System.IO.File]::WriteAllText($pwFile, $pw)   # keytool le a senha do arquivo (nada na linha de comando)
    & $keytool -genkeypair -alias localcamera -keyalg RSA -keysize 4096 -validity 9125 `
        -dname 'CN=LocalCamera' -keystore $jks -storetype PKCS12 `
        "-storepass:file" $pwFile "-keypass:file" $pwFile 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $jks)) { throw 'keytool -genkeypair falhou.' }

    $storeFwd = $jks.Replace('\', '/')   # .properties trata '\' como escape
    $lines = @("storeFile=$storeFwd", "storePassword=$pw", 'keyAlias=localcamera', "keyPassword=$pw")
    [System.IO.File]::WriteAllLines($props, $lines)

    $out = & $keytool -list -v -alias localcamera -keystore $jks "-storepass:file" $pwFile 2>&1
    $sha = ($out | Select-String -Pattern 'SHA256:\s*(\S+)' | Select-Object -First 1).Matches[0].Groups[1].Value
} finally {
    Remove-Item -LiteralPath $pwFile -Force -ErrorAction SilentlyContinue
    $pw = $null
}
Write-Output "Pasta da chave: $Dir"
Write-Output "SHA-256 do certificado: $sha"
Write-Output 'ATENCAO: perder esta chave impede atualizar o APK por cima. Faca backup da pasta.'
