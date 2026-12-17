<#
 F10-T01 - dispara o gancho debug CameraSpikeHook no Samsung e coleta o logcat filtrado (tag LcSpike).
 Watchdog proprio: prazo absoluto (-TimeoutSeconds) + 90 s sem saida nova. Nunca imprime/persiste o serial.
 Saida: docs/tests/evidence/fase-10/F10-T01/spike.json (apenas payloads LcSpike). Exit 0 se recebeu {"done":true}.
#>
[CmdletBinding()]
param(
    [int]$TimeoutSeconds = 540,
    [string]$Serial = ''
)
$ErrorActionPreference = 'Stop'
$InactivitySeconds = 90
$pkg = 'com.localcamera.app'
$action = 'com.localcamera.app.debug.CAMERA_SPIKE'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$outDir = Join-Path $root 'docs\tests\evidence\fase-10\F10-T01'
New-Item -ItemType Directory -Force $outDir | Out-Null
$outFile = Join-Path $outDir 'spike.json'

if (-not $Serial) {
    $devs = @(& adb devices | Select-Object -Skip 1 | Where-Object { $_ -match '\tdevice$' })
    if ($devs.Count -ne 1) { Write-Error "Esperado exatamente 1 dispositivo ADB (achei $($devs.Count))."; exit 1 }
    $Serial = ($devs[0] -split "`t")[0]
}
$sArgs = @('-s', $Serial)
function Invoke-LcAdb { param([string[]]$A) & adb.exe @sArgs @A 2>&1 }

$kg = (Invoke-LcAdb @('shell', 'dumpsys', 'window') | Select-String -Pattern 'mKeyguardShowing|isKeyguardShowing' | Select-Object -First 1)
if ($kg -and $kg.Line -match '(mKeyguardShowing|isKeyguardShowing)=true') {
    Write-Error 'Tela bloqueada (keyguard). Desbloqueie o aparelho e rode de novo.'; exit 1
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("lcspike-{0}.log" -f [guid]::NewGuid().ToString('N'))
$errTmp = "$tmp.err"
$reader = $null
$done = $false
$lines = New-Object System.Collections.Generic.List[string]
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    Invoke-LcAdb @('logcat', '-c') | Out-Null
    $reader = Start-Process -FilePath 'adb' -ArgumentList ($sArgs + @('logcat', '-v', 'raw', '-s', 'LcSpike:I')) `
        -RedirectStandardOutput $tmp -RedirectStandardError $errTmp -NoNewWindow -PassThru
    Invoke-LcAdb @('shell', 'am', 'start', '-n', "$pkg/.MainActivity") | Out-Null
    Start-Sleep -Seconds 3
    Invoke-LcAdb @('shell', 'am', 'broadcast', '-p', $pkg, '-a', $action) | Out-Null
    Write-Host "Spike disparado (prazo $TimeoutSeconds s, inatividade $InactivitySeconds s)."

    $lastLen = 0; $lastChange = $sw.Elapsed.TotalSeconds; $reason = ''
    while ($true) {
        Start-Sleep -Milliseconds 1000
        if (Test-Path $tmp) {
            $txt = Get-Content -Raw -LiteralPath $tmp -ErrorAction SilentlyContinue
            if ($txt -and $txt.Length -ne $lastLen) { $lastLen = $txt.Length; $lastChange = $sw.Elapsed.TotalSeconds }
            if ($txt -match '"done"\s*:\s*true') { $done = $true; break }
        }
        if ($reader.HasExited) { $reason = 'leitor de logcat encerrou'; break }
        if ($sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) { $reason = 'prazo absoluto'; break }
        if (($sw.Elapsed.TotalSeconds - $lastChange) -ge $InactivitySeconds) { $reason = 'inatividade'; break }
    }
    if (-not $done) { Write-Warning "Interrompido/incompleto: $reason" }
}
finally {
    if ($reader -and -not $reader.HasExited) { Stop-Process -Id $reader.Id -Force -ErrorAction SilentlyContinue }
    Invoke-LcAdb @('shell', 'am', 'force-stop', $pkg) | Out-Null
    if (Test-Path $tmp) {
        Get-Content -LiteralPath $tmp | ForEach-Object { if ($_ -match '^\s*\{') { $lines.Add($_.Trim()) } }
    }
    Remove-Item -LiteralPath $tmp, $errTmp -Force -ErrorAction SilentlyContinue
}

$parsed = foreach ($l in $lines) { try { $l | ConvertFrom-Json } catch { } }
'[' + (($lines) -join ",`n") + ']' | Set-Content -LiteralPath $outFile -Encoding utf8
Write-Host ("Linhas LcSpike: {0}; done={1}; tempo={2:n0}s; arquivo={3}" -f $lines.Count, $done, $sw.Elapsed.TotalSeconds, $outFile)
$parsed | Group-Object { if ($_.t) { $_.t } elseif ($_.done) { 'done' } else { '?' } } |
    ForEach-Object { Write-Host ("  {0}: {1}" -f $_.Name, $_.Count) }
if ($done) { exit 0 } else { exit 1 }
