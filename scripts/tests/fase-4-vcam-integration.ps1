#Requires -Version 7
<#
F4-T12: cadeia mock-sender -> desktop (release) -> vcam-probe.
  -Target Pipe   : probe le o named pipe \\.\pipe\LocalCamera (sem elevacao, sem camera registrada).
  -Target Camera : mesma cadeia, probe abre a camera virtual registrada (--name LocalCamera).
Reusa Cdp.ps1 (F3-T09) e F3T10OwnedJob.cs (job kill-on-close) e o pareamento/aprovacao UIA do F3-T11.
Orcamento total <= 10 min; todo processo tem prazo; cleanup mata so o job proprio.
#>
[CmdletBinding()]
param(
    [ValidateSet('Pipe', 'Camera')][string]$Target = 'Pipe',
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$EvidencePath,
    [int]$Frames = 300,
    [int]$BudgetSeconds = 540,
    [int]$BuildTimeoutSeconds = 540,
    # Basic = IT-4.01; Loss5 = IT-4.06 (mock com 5% de perda); TwoProbes = IT-4.05; Transitions = IT-4.04
    # (probe aberto antes do mock, que encerra cedo: placeholder -> vídeo -> placeholder); Jitter5m = PT-4.01;
    # Letterbox43 / Rotate90 = IT-4.02 (região, barras e quadrantes segundo docs/composition.md).
    [ValidateSet('Basic', 'Loss5', 'TwoProbes', 'Transitions', 'Jitter5m', 'Letterbox43', 'Rotate90')][string]$Scenario = 'Basic'
)
$ErrorActionPreference = 'Stop'
if (!$EvidencePath) { $EvidencePath = Join-Path $Repo 'docs\tests\evidence\fase-4\F4-T12\pipe-chain.json' }
$ev = Join-Path $Repo 'docs\tests\evidence\fase-3'
# Cdp.ps1 so aceita a pagina de dev (localhost:1420); o release serve tauri://localhost ou http(s)://tauri.localhost.
$cdpSrc = (Get-Content -Raw -LiteralPath (Join-Path $ev 'F3-T09\Cdp.ps1')).Replace(
    "'^http://localhost:1420/'", "'^(https?|tauri)://(tauri\.)?localhost'")
Invoke-Expression $cdpSrc
Add-Type -Path (Join-Path $ev 'F3-T10\F3T10OwnedJob.cs')

$clock = [Diagnostics.Stopwatch]::StartNew()
$report = [ordered]@{
    schema = 'F4T12-chain-v2'; target = $Target; scenario = $Scenario; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    probeReport2 = $null; scenarioChecks = $null; scenarioPass = $null
    startedUtc = [DateTime]::UtcNow.ToString('o'); endedUtc = $null; elapsedMs = 0
    buildPerformed = $false; buildExit = $null
    desktopExeUtc = $null; fixture = 'pattern1080.h264'; frames = $Frames
    desktopStarted = $false; mockStarted = $false; approved = $false
    desktopAliveAtProbeEnd = $false; mockExit = $null
    probeExit = $null; probeReport = $null; probeElapsedMs = $null
    cleanupConfirmed = $false; leftoverProcesses = $null; harnessExit = $null
    errorDetail = $null; probeOutputTail = $null; mockOutputTail = $null; uiSnapshot = $null
}
$script:stage = 'init'; $script:mockOut = $null; $script:mockErr = $null
$job = $null; $desktop = $null; $mock = $null; $probe = $null; $probe2 = $null
$profileRoot = Join-Path ([IO.Path]::GetTempPath()) ('F4T12-' + [guid]::NewGuid().ToString('N'))
function Left([int]$cap = 0) { [Math]::Max(5, $BudgetSeconds - [int]$clock.Elapsed.TotalSeconds) }
function Stage([string]$n) { $script:stage = $n; Write-Output ("STAGE {0} t={1}s" -f $n, [int]$clock.Elapsed.TotalSeconds) }

function Sanitize([string]$t, [int]$max = 200) {
    if (!$t) { return $null }
    $t = [regex]::Replace($t, '(?i)[0-9a-f]{16,}', '<hex>')
    $t = [regex]::Replace($t, '\d{1,3}(\.\d{1,3}){3}(:\d+)?', '<ip>')
    $t = [regex]::Replace($t, '(?i)token[=:]\S+', 'token=<x>')
    $t = [regex]::Replace($t, '[A-Za-z]:\\Users\\[^\\\s]+', '<home>')
    $t = ($t -replace '\s+', ' ').Trim()
    if ($t.Length -gt $max) { $t = $t.Substring(0, $max) }
    return $t
}
function Tail-Lines([string]$t, [int]$n = 20) {
    if (!$t) { return @() }
    @(($t -split "`r?`n" | Where-Object { $_ } | Select-Object -Last $n) | ForEach-Object { Sanitize $_ 160 })
}
function Find-Exe([string]$name, [string[]]$rel) {
    foreach ($r in $rel) { $p = Join-Path $Repo $r; if (Test-Path -LiteralPath $p) { return (Resolve-Path $p).Path } }
    return $null
}
function Start-Owned([string]$Path, [string[]]$Arguments, [switch]$NeedsInput, [switch]$DesktopEnv) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Path; $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = [bool]$NeedsInput
    if ($DesktopEnv) {
        $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
        $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
        $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
            '--remote-debugging-port=9230 --remote-debugging-address=127.0.0.1'
    }
    foreach ($a in $Arguments) { [void]$psi.ArgumentList.Add($a) }
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi
    [void]$p.Start()
    $job.AssignProcess($p)
    return $p
}

# Probe independente com JSON próprio; o prazo interno é --timeout-s e o externo, +10 s.
function Start-Probe([string]$Tag) {
    $json = Join-Path $profileRoot "probe-$Tag.json"
    [string[]]$a = if ($Target -eq 'Pipe') { @('--pipe') } else { @('--name', 'LocalCamera') }
    # Câmera: exige vídeo vivo; placeholder (DLL sem conexão ao pipe) não pode passar (F4-T12).
    # lc-pattern: quadrantes na ordem e contador sem retrocesso (placeholder do Transitions não decodifica).
    if ($Target -eq 'Camera' -and $Scenario -in 'Letterbox43', 'Rotate90') {
        # composition.md: 4:3 contain -> x=240 1440x1080; retrato (90°, horário) contain -> x=656 607x1080.
        $a += if ($Scenario -eq 'Letterbox43') { @('--expect-live', '--expect-region', '240,0,1440,1080') }
        else { @('--expect-live', '--expect-region', '656,0,607,1080', '--expect-colors', 'blue,red,yellow,green') }
    } elseif ($Target -eq 'Camera' -and $Scenario -ne 'Transitions') { $a += @('--expect-live', '--expect-pattern') }
    $t = [int][Math]::Min($probeTimeoutCap, (Left) - 15)
    $a += @('--frames', [string]$probeFrames, '--timeout-s', [string]$t, '--json', $json)
    $p = Start-Owned $probeExe $a
    [pscustomobject]@{ p = $p; json = $json; t = $t; sw = [Diagnostics.Stopwatch]::StartNew()
        out = $p.StandardOutput.ReadToEndAsync(); err = $p.StandardError.ReadToEndAsync() }
}
function Wait-Probe($h) {
    $rest = [int][Math]::Max(1000, ($h.t + 10) * 1000 - $h.sw.ElapsedMilliseconds)
    if (!$h.p.WaitForExit($rest)) { try { $h.p.Kill($true) } catch { }; throw 'PROBE_HARD_TIMEOUT' }
    [void]$h.p.WaitForExit(2000)
    [pscustomobject]@{ exit = $h.p.ExitCode; ms = [int]$h.sw.ElapsedMilliseconds
        tail = @(Tail-Lines ([string]$h.out.Result + "`n" + [string]$h.err.Result) 20)
        report = $(if (Test-Path -LiteralPath $h.json) { Get-Content -Raw $h.json | ConvertFrom-Json } else { $null }) }
}
$probeFrames = switch ($Scenario) { 'Jitter5m' { 9000 } 'Transitions' { 600 } default { $Frames } }
$probeTimeoutCap = if ($Scenario -eq 'Jitter5m') { 330 } else { 90 }
$report.frames = $probeFrames

try {
    Stage 'preflight'
    $desktopExe = Find-Exe 'desktop' @('target\release\desktop.exe', 'desktop\src-tauri\target\release\desktop.exe')
    $mockExe = Find-Exe 'mock' @('target\debug\mock-sender.exe', 'target\release\mock-sender.exe')
    $probeExe = Find-Exe 'probe' @('target\release\vcam-probe.exe', 'target\debug\vcam-probe.exe')
    $fixtureName = if ($Scenario -eq 'Letterbox43') { 'pattern43.h264' } else { 'pattern1080.h264' }
    $report.fixture = $fixtureName
    $fixture = Join-Path $Repo "fixtures\$fixtureName"
    if ($mockExe -and !((& $mockExe --help 2>&1 | Out-String) -match '--token-stdin')) { throw 'MOCK_LACKS_TOKEN_STDIN' }
    if (!$mockExe -or !$probeExe -or !(Test-Path -LiteralPath $fixture)) { throw 'PREREQ_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'DESKTOP_ALREADY_RUNNING' }
    if (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object LocalPort -in @(1420, 48650, 9230)) { throw 'PORT_OCCUPIED' }

    $srcNewest = (Get-ChildItem (Join-Path $Repo 'desktop\src-tauri\src') -Recurse -File |
        Measure-Object LastWriteTimeUtc -Maximum).Maximum
    if (!$desktopExe -or (Get-Item $desktopExe).LastWriteTimeUtc -lt $srcNewest) {
        Stage 'build-desktop'
        $report.buildPerformed = $true
        $pnpm = (Get-Command pnpm.cmd -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        $b = [Diagnostics.Process]::Start([Diagnostics.ProcessStartInfo]@{
            FileName = $pnpm; Arguments = 'tauri build --no-bundle'
            WorkingDirectory = (Join-Path $Repo 'desktop'); UseShellExecute = $false; CreateNoWindow = $true })
        if (!$b.WaitForExit($BuildTimeoutSeconds * 1000)) {
            try { $b.Kill($true) } catch { }
            throw 'BUILD_TIMEOUT'
        }
        $report.buildExit = $b.ExitCode
        if ($b.ExitCode -ne 0) { throw 'BUILD_FAILED' }
        $desktopExe = Find-Exe 'desktop' @('target\release\desktop.exe', 'desktop\src-tauri\target\release\desktop.exe')
        if (!$desktopExe) { throw 'DESKTOP_EXE_MISSING' }
    }
    $report.desktopExeUtc = (Get-Item $desktopExe).LastWriteTimeUtc.ToString('o')

    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $job = [F3T10OwnedJob]::CreateKillOnClose()

    Stage 'start-desktop'
    $desktop = Start-Owned $desktopExe @() -DesktopEnv
    $report.desktopStarted = $true
    $w = [Diagnostics.Stopwatch]::StartNew(); $ready = $false
    while ($w.Elapsed.TotalSeconds -lt 60 -and (Left) -gt 5) {
        if ($desktop.HasExited) { throw 'DESKTOP_EXITED_EARLY' }
        $desktop.Refresh()
        if ($desktop.MainWindowHandle -ne [IntPtr]::Zero) {
            try {
                if ([bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]')")) { $ready = $true; break }
            } catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    if (!$ready) { throw 'DESKTOP_NOT_READY' }
    $hwnd = [IntPtr]$desktop.MainWindowHandle
    if ($Scenario -eq 'Transitions') { Stage 'probe-early'; $ph = Start-Probe 'a'; $probe = $ph.p; Start-Sleep -Seconds 3 }

    Stage 'pairing-and-mock'
    $pairing = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $query = [Web.HttpUtility]::ParseQueryString(([uri]$pairing.qrcodeUri).Query)
    $token = $query['token']; $port = 0
    if ($token -notmatch '^[0-9a-fA-F]{32}$' -or ![int]::TryParse($query['port'], [ref]$port) -or $port -lt 1) {
        throw 'PAIRING_INVALID'
    }
    $deviceId = 'F4-T12-' + [guid]::NewGuid().ToString('N')
    $mockSeconds = switch ($Scenario) {
        'Transitions' { 10 } 'Jitter5m' { [int][Math]::Min(380, (Left) - 20) } default { [int][Math]::Min(120, (Left) - 20) }
    }
    [string[]]$mockExtra = switch ($Scenario) { 'Loss5' { @('--loss', '5') } 'Rotate90' { @('--rotation-hint', '90') }
        'Letterbox43' { @('--size', '1440x1080') } default { @() } }
    $mock = Start-Owned $mockExe (@('--host', '127.0.0.1', '--port', [string]$port, '--token-stdin',
        '--device-id', $deviceId, '--name', $deviceId, '--file', $fixture, '--loop', '--fps', '30',
        '--seconds', [string]$mockSeconds) + $mockExtra) -NeedsInput
    $report.mockStarted = $true
    $mock.StandardInput.WriteLine($token); $mock.StandardInput.Close()
    $token = $null; $pairing = $null; $query = $null
    $script:mockOut = $mock.StandardOutput.ReadToEndAsync(); $script:mockErr = $mock.StandardError.ReadToEndAsync()

    Stage 'approve-one-time'
    [void](Wait-PreviewJS "!!document.querySelector('[role=alertdialog]')" 20)
    $dialog = [string](Invoke-PreviewJS "document.querySelector('[role=alertdialog]').textContent")
    if (([regex]::Matches($dialog, [regex]::Escape($deviceId))).Count -ne 1) { throw 'APPROVAL_DIALOG_MISMATCH' }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd); $btn = $null
    $uw = [Diagnostics.Stopwatch]::StartNew()
    while (!$btn -and $uw.Elapsed.TotalSeconds -lt 10) {
    foreach ($label in @("S$([char]0x00F3) desta vez", 'Just this time')) {
        $cond = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $label)
        $btn = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $cond)
        if ($btn) { break }
    }
    if (!$btn) { Start-Sleep -Milliseconds 300 }
    }
    if (!$btn) { throw 'APPROVE_BUTTON_MISSING' }
    $btn.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    $report.approved = $true
    [void](Wait-PreviewJS "(() => { const c=document.querySelector('[data-testid=preview-image]'); return !!c && Number(c.dataset.previewFrames)>=30; })()" 20)

    Stage 'probe'
    if ($Scenario -ne 'Transitions') { $ph = Start-Probe 'a'; $probe = $ph.p }
    if ($Scenario -eq 'TwoProbes') { $ph2 = Start-Probe 'b'; $probe2 = $ph2.p }
    $r1 = Wait-Probe $ph
    $report.probeElapsedMs = $r1.ms; $report.probeExit = $r1.exit; $report.probeOutputTail = $r1.tail; $report.probeReport = $r1.report
    $checks = [ordered]@{}
    if ($ph2) {
        $r2 = Wait-Probe $ph2
        $report.probeReport2 = $r2.report
        # IT-4.05: "dois probes corretos ou documenta o comportamento". Recusa limpa do 2º consumidor
        # (erro MF explícito no prazo, sem afetar o 1º, que precisa passar) é comportamento documentado.
        $secondPass = ($r2.exit -eq 0 -and $r2.report -and $r2.report.pass)
        $secondErr = if ($r2.report) { [string](@($r2.report.errors) | Select-Object -First 1) } else { 'NO_REPORT' }
        $checks['secondProbeOutcome'] = if ($secondPass) { 'pass' } else { 'refused:' + (Sanitize $secondErr 120) }
        $checks['secondProbeCleanOutcome'] = ($secondPass -or ($r2.exit -in 2, 3 -and $secondErr -match 'ReadSample.*0x[0-9A-F]{8}'))
    }
    $pr1 = $r1.report
    switch ($Scenario) {
        'Basic' {
            $checks['patternSeqGaps'] = $pr1.pattern.seq_gaps; $checks['patternSeqRepeats'] = $pr1.pattern.seq_repeats
            $checks['patternNoLossOrRepeat'] = ($Target -ne 'Camera' -or ($pr1.pattern -and $pr1.pattern.seq_gaps -eq 0 -and $pr1.pattern.seq_repeats -eq 0))
        }
        'Loss5' { $checks['repeatsUnderLoss'] = ($pr1 -and $pr1.repeats -ge 1) }
        'Transitions' {
            $kinds = @($pr1.segments | ForEach-Object { $_.kind })
            $checks['segments'] = ($kinds -join '>')
            $checks['placeholderLivePlaceholder'] = (($kinds -join '>') -match 'placeholder>live>placeholder')
            $checks['cameraStayedOpen'] = ($pr1 -and $pr1.frames -ge $probeFrames)
        }
        'Jitter5m' {
            $checks['deltaStdMs'] = $pr1.delta_std_ms; $checks['deltaMaxMs'] = $pr1.delta_ms.max
            $checks['stdWithin3ms'] = ($pr1 -and $pr1.delta_std_ms -le 3.0)
            $checks['noIntervalOver66ms'] = ($pr1 -and $pr1.delta_ms.max -le 66.0)
        }
    }
    $report.scenarioChecks = $checks
    $report.scenarioPass = -not @($checks.Values | Where-Object { $_ -is [bool] -and -not $_ }).Count
    $desktop.Refresh(); $report.desktopAliveAtProbeEnd = !$desktop.HasExited
    $report.failure = 'NONE'
} catch {
    $m = [string]$_.Exception.Message
    $report.failure = if ($m -match '^[A-Z0-9_]{3,64}$') { $m } else { 'HARNESS_ERROR' }
    try {
        $report.uiSnapshot = Sanitize ([string](Invoke-PreviewJS "(document.body.innerText||'').slice(0,400) + ' | dialogs=' + document.querySelectorAll('[role=alertdialog],[role=dialog]').length")) 300
    } catch { $report.uiSnapshot = 'unavailable' }
    $report.errorDetail = Sanitize ("{0} | stage={1} | line={2}" -f $m, $script:stage, $_.InvocationInfo.ScriptLineNumber)
} finally {
    Stage 'cleanup'
    $token = $null
    if ($mock -and $mock.HasExited) { $report.mockExit = $mock.ExitCode }
    try {
        if ($mock) {
            [void]$mock.WaitForExit(1500)
            $o = if ($script:mockOut -and $script:mockOut.IsCompleted) { $script:mockOut.Result } else { '' }
            $e = if ($script:mockErr -and $script:mockErr.IsCompleted) { $script:mockErr.Result } else { '' }
            $report.mockOutputTail = @(Tail-Lines ($o + "`n" + $e) 20)
        }
    } catch { }
    if ($job) {
        try {
            $ok = $job.TerminateAndWait(8000) -and $job.ActiveProcessCount -eq 0
            $job.Dispose()
            $report.cleanupConfirmed = [bool]$ok
        } catch { $report.cleanupConfirmed = $false }
    } else { $report.cleanupConfirmed = $true }
    $ids = @($desktop.Id, $mock.Id, $probe.Id, $probe2.Id)
    $cw = [Diagnostics.Stopwatch]::StartNew()
    do {
        $left = @(Get-Process desktop, mock-sender, vcam-probe -ErrorAction SilentlyContinue | Where-Object { $_.Id -in $ids })
        if ($left.Count) { Start-Sleep -Milliseconds 250 }
    } while ($left.Count -and $cw.Elapsed.TotalSeconds -lt 8)
    $report.leftoverProcesses = $left.Count
    if ($left.Count) { $report.cleanupConfirmed = $false }
    try {
        $full = [IO.Path]::GetFullPath($profileRoot)
        if ($full.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath())) -and (Split-Path $full -Leaf) -like 'F4T12-*') {
            for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $full); $i++) {
                try { Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop } catch { Start-Sleep -Milliseconds 300 }
            }
        }
    } catch { }
}

$pr = $report.probeReport
$report.status = if ($report.failure -eq 'NONE' -and $report.probeExit -eq 0 -and $pr -and $pr.pass -and
    $report.scenarioPass -and $report.cleanupConfirmed) { 'PASS' } else { 'FAIL' }
$report.endedUtc = [DateTime]::UtcNow.ToString('o')
$report.elapsedMs = [int]$clock.ElapsedMilliseconds
$report.harnessExit = if ($report.status -eq 'PASS') { 0 } else { 1 }
[IO.Directory]::CreateDirectory((Split-Path $EvidencePath)) | Out-Null
[IO.File]::WriteAllText($EvidencePath, ($report | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
Write-Output ("F4T12 {0} failure={1} probeExit={2}" -f $report.status, $report.failure, $report.probeExit)
exit $report.harnessExit
