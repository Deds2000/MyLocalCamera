#Requires -Version 7
<#
F4-T10 (apps com login executados pelo usuário, decisão 2026-12-09): leva a câmera ao ar com o
Samsung REAL e a mantém viva até um sinal de parada ou o prazo. Pré-condição: a câmera LocalCamera já
está registrada pela E1 (este script não registra nem remove; a restauração da base é passo à parte).
Passos: seleção USB do Samsung -> desktop release com perfil isolado -> broker + instrumentação +
aprovação "Só desta vez" -> probe curto com vídeo vivo (30 quadros) e câmera LIBERADA (consumidor
único) -> espera o arquivo de parada ou o prazo -> encerra desktop e Android (cleanup confirmado).
Prazo total 590 s (limite de 10 min por teste); -HoldSeconds é o tempo máximo no ar após o probe.
Sinal de parada: criar o arquivo indicado por -StopFile. Serial/IP ficam só em memória.
#>
[CmdletBinding()]
param([ValidateRange(30, 480)][int]$HoldSeconds = 480, [Parameter(Mandatory)][string]$StopFile,
    [Parameter(Mandatory)][string]$EvidencePath)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
. (Join-Path $PSScriptRoot 'LcSamsungSession.ps1')
$probeExe = Join-Path $Repo 'target\release\vcam-probe.exe'
$work = Join-Path ([IO.Path]::GetTempPath()) ('LcUser-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
Remove-Item -LiteralPath $StopFile -Force -ErrorAction SilentlyContinue
$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $adbPath = $null; $androidTest = $null
$script:LcDeadlineSeconds = 590
$report = [ordered]@{ schema = 'F4-user-session-v1'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    source = 'Samsung real via USB/ADB (sem mock)'; startUtc = [DateTime]::UtcNow.ToString('o')
    stages = [Collections.Generic.List[string]]::new(); sessions = [Collections.Generic.List[object]]::new()
    probe = $null; checks = [ordered]@{}; onAirSeconds = 0; stopReason = $null
    androidCleanupConfirmed = $false; elapsedMs = 0 }
try {
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source
    Invoke-SamsungSession $HoldSeconds {
        Add-Stage 'probe-live'
        $r = Wait-CameraProbe (Start-CameraProbe 30 30 @('--expect-live'))
        $report.probe = $r.report; $report.checks['probeExit'] = $r.exit
        $report.checks['liveOnCamera'] = ($r.exit -eq 0 -and $r.report -and $r.report.pass)
        if (!$report.checks['liveOnCamera']) { throw 'F4U_PROBE_NOT_LIVE' }
        Add-Stage 'on-air'
        Write-Host 'F4U ON-AIR (camera liberada para o usuario)'
        $onAir = [Diagnostics.Stopwatch]::StartNew(); $next = 30
        while ($true) {
            if (Test-Path -LiteralPath $StopFile) { $report.stopReason = 'stop-file'; break }
            if ($onAir.Elapsed.TotalSeconds -ge $HoldSeconds -or $clock.Elapsed.TotalSeconds -ge ($script:LcDeadlineSeconds - 20)) {
                $report.stopReason = 'deadline'; break
            }
            if ($script:androidTest -and $script:androidTest.HasExited) { $report.stopReason = 'android-exited'; break }
            if ($onAir.Elapsed.TotalSeconds -ge $next) {
                $f = [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)")
                Write-Host "F4U HEARTBEAT t=$([int]$clock.Elapsed.TotalSeconds)s previewFrames=$f"; $next += 30
            }
            Start-Sleep -Milliseconds 500
        }
        $report.onAirSeconds = [int]$onAir.Elapsed.TotalSeconds
    }
    $report.checks['androidAliveUntilStop'] = ($report.stopReason -ne 'android-exited')
    $bad = @($report.checks.Values | Where-Object { $_ -is [bool] -and -not $_ })
    $report.status = if ($bad.Count -eq 0) { 'PASS' } else { 'FAIL' }
    $report.failure = if ($report.status -eq 'PASS') { 'NONE' } else { 'CHECKS_FAILED' }
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'F4U_HARNESS_ERROR' }
    $report['errorDetail'] = ($m -replace '\d{1,3}(\.\d{1,3}){3}', '<ip>' -replace '[A-Za-z]:\\Users\\[^\\\s]+', '<home>').Substring(0, [Math]::Min(200, $m.Length))
} finally {
    if ($phone) { try { $report.androidCleanupConfirmed = Stop-OwnedAndroid } catch { $report.androidCleanupConfirmed = $false } }
    if (!$report.androidCleanupConfirmed -and $report.status -eq 'PASS') { $report.status = 'INCOMPLETE'; $report.failure = 'F4U_ANDROID_CLEANUP' }
    $report.elapsedMs = [int]$clock.ElapsedMilliseconds; $report['endUtc'] = [DateTime]::UtcNow.ToString('o')
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 7), [Text.UTF8Encoding]::new($false))
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "F4U $($report.status) failure=$($report.failure) stop=$($report.stopReason) onAir=$($report.onAirSeconds)s t=$([int]$clock.Elapsed.TotalSeconds)s"
}
exit $(if ($report.status -eq 'PASS') { 0 } else { 1 })
