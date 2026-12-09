[CmdletBinding()]
param([string]$Repo = 'D:\Repositorios\MyLocalCamera')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')
$run = Join-Path $PSScriptRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($run)
$owned = [Collections.Generic.List[Diagnostics.Process]]::new()
$runtimeStreams = @{}
$runtimeDiagnosticPath = Join-Path $run 'runtime-startup.json'
$job = $null
$gatePath = Join-Path $run ([guid]::NewGuid().ToString('N') + '.gate')
$gateReserved = $false
$waiter = $null
$mockLauncher = $null
$mockGatePath = Join-Path $run ([guid]::NewGuid().ToString('N') + '.mock-gate')
$mockGateReserved = $false
$primaryFailureCode = $null
$cleanupFailureCode = $null
$result = 'INCOMPLETE'; $failureCode = 'PREFLIGHT_FAILED'; $metrics = [ordered]@{}
$started = [DateTime]::UtcNow
$shotPath = Join-Path $run 'synthetic-preview.png'
. (Join-Path $PSScriptRoot 'F3T10AT306.Helpers.ps1')
. (Join-Path $PSScriptRoot 'F3T10AT306.Minimize.ps1')
$metrics.previewResumeLimitMs = $previewResumeLimitMs
. (Join-Path $PSScriptRoot 'F3T10AT306.Startup.ps1')
try {
    $helperPath = Join-Path $PSScriptRoot 'F3T10OwnedJob.cs'
    Add-Type -Path $helperPath
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    if ([IO.File]::Exists($gatePath)) { $failureCode = 'GATE_COLLISION'; throw 'gate collision' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'desktop already exists; refusing unrelated app' }
    if (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object LocalPort -in @(1420,48650,9230)) { throw 'required port already occupied' }
    $mockExe = Join-Path $Repo 'target\debug\mock-sender.exe'
    $fixture = Join-Path $Repo 'fixtures\pattern1080.h264'
    if (!(Test-Path $mockExe) -or !(Test-Path $fixture)) { throw 'prebuilt mock or 1080p fixture missing' }
    $runtime = Start-RuntimeWaiter (Get-Command pwsh).Source
    Stage 'release-startup elapsed=0s'
    $ready = $false; $clock = [Diagnostics.Stopwatch]::StartNew()
    $nextHeartbeat = 10
    while ($clock.Elapsed.TotalSeconds -lt 150) {
        if ($runtime.HasExited) {
            $metrics.runtimeStartup = Get-RuntimeStartupMetrics $runtime
            throw 'release app exited during startup'
        }
        $releasePath = Join-Path $Repo 'target\release\desktop.exe'
        $observedApp = @(Get-Process desktop -ErrorAction SilentlyContinue | Where-Object {
            $_.StartTime.ToUniversalTime() -ge $started -and $_.Path -eq $releasePath
        })
        if ($observedApp.Count -eq 1 -and !$metrics.releaseProcess) {
            $metrics.releaseProcess = @{ pid=$observedApp[0].Id; path=$releasePath
                startUtc=$observedApp[0].StartTime.ToUniversalTime().ToString('o') }
        }
        try { $ready = [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]')") }
        catch { $ready = $false }
        if ($ready) { break }
        if ($clock.Elapsed.TotalSeconds -ge $nextHeartbeat) {
            Stage ("release-startup elapsed={0}s" -f [int]$clock.Elapsed.TotalSeconds)
            $nextHeartbeat += 10
        }
        Start-Sleep -Milliseconds 250
    }
    if (!$ready) { throw 'app readiness exceeded 150s' }
    Stage ("release-startup-ready elapsed={0}s" -f [int]$clock.Elapsed.TotalSeconds)
    $apps = @(Get-Process desktop | Where-Object {
        $_.StartTime.ToUniversalTime() -ge $started -and
        $_.Path -eq (Join-Path $Repo 'target\release\desktop.exe')
    })
    if ($apps.Count -ne 1) { throw 'could not uniquely identify owned desktop root' }
    $desktop = $apps[0]
    $listeners = @(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq 9230)
    if (!$listeners.Count -or @($listeners | Where-Object LocalAddress -notin @('127.0.0.1','::1')).Count) {
        throw 'CDP listener not confined to loopback'
    }
    $pages = @(Invoke-RestMethod 'http://127.0.0.1:9230/json' -TimeoutSec 3 |
        Where-Object { $_.type -eq 'page' -and $_.url -match '^http://localhost:1420/' })
    if ($pages.Count -ne 1 -or ([uri]$pages[0].webSocketDebuggerUrl).Host -notin @('127.0.0.1','localhost')) {
        throw 'expected exactly one owned loopback LocalCamera page'
    }
    $probeSource = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'F3T10PreviewProbe.js') -Raw
    $probeInstall = Invoke-PreviewJS $probeSource
    if (!$probeInstall.ok) { $failureCode = 'PROBE_INSTALL'; throw 'preview probe installation failed' }
    $pairing = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $deviceId = 'F3-T10-' + [guid]::NewGuid().ToString('N')
    $mock = Start-MockThroughLauncher (Get-Command pwsh).Source $mockExe @(
        '--uri',$pairing.qrcodeUri,'--device-id',$deviceId,'--name',$deviceId,
        '--file',$fixture,'--loop','--fps','30')
    $spawnClock = [Diagnostics.Stopwatch]::StartNew()
    $mockChildObserved = $false
    while ($spawnClock.Elapsed.TotalSeconds -lt 12) {
        try {
            if ([int]$job.ActiveProcessCount -gt [int]$mockWrapperCount) {
                $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($mockLauncher.Id)" |
                    Where-Object { $_.ExecutablePath -and
                        [string]::Equals($_.ExecutablePath,$mockExe,[StringComparison]::OrdinalIgnoreCase) })
                foreach ($child in $children) {
                    $candidate = $null
                    try {
                        $candidate = [Diagnostics.Process]::GetProcessById([int]$child.ProcessId)
                        $candidatePath = $candidate.MainModule.FileName
                        $processStart = $candidate.StartTime.ToUniversalTime()
                        $cimStart = ([datetime]$child.CreationDate).ToUniversalTime()
                        $startDelta = [Math]::Abs(($processStart - $cimStart).TotalSeconds)
                        if ([string]::Equals($candidatePath,$mockExe,[StringComparison]::OrdinalIgnoreCase) -and
                            $startDelta -le 2 -and $job.IsProcessInJob($candidate)) {
                            $mockChildObserved = $true
                            break
                        }
                    } catch { }
                    finally { if ($candidate) { $candidate.Dispose() } }
                }
            }
        } catch { }
        if ($mockChildObserved) {
            break
        }
        Start-Sleep -Milliseconds 100
    }
    if (!$mockChildObserved) {
        $failureCode = 'MOCK_JOB_INHERITANCE_UNOBSERVED'
        throw 'mock workload child was not observed in owned job'
    }
    $metrics.mockJobActiveCountAfterSpawn = [int]$job.ActiveProcessCount
    $metrics.mockChildInOwnedJob = $true
    Wait-Condition { [bool](Invoke-PreviewJS "!!document.querySelector('[role=alertdialog]')") } 12 'mock pairing'
    $dialog = Invoke-PreviewJS "document.querySelector('[role=alertdialog]').textContent"
    if ($dialog -notlike "*$deviceId*") { throw 'approval prompt is not the owned mock' }
    Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes
    $window = [System.Windows.Automation.AutomationElement]::FromHandle($desktop.MainWindowHandle)
    $script:window = $window
    $button = $null
    foreach ($label in @('Só desta vez','Just this time')) {
        $c = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::NameProperty,$label)
        $button = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$c)
        if ($button) { break }
    }
    if (!$button) { throw 'ApproveOnce UIA action absent' }
    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $metrics.mockApprovalMode = 'once'
    Wait-Condition { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") -ge 30 } 12 'preview start'
    $metrics.before = Sample-Cpu 'before' 15
    Stage 'minimize-and-await-preview-quiescent'
    [void](Invoke-PreviewJS 'window.__F310.expectHidden=true')
    Set-Minimized $true
    $quiescent = Wait-PreviewQuiescent 12
    $metrics.minimizedStart = $script:metrics.quiescent
    Stage 'minimized-window-60s-cpu-sample-start'
    $minimizedSampleClock = [Diagnostics.Stopwatch]::StartNew()
    $duringCsv = Join-Path $run 'during.csv'
    $sampler = Join-Path $Repo 'scripts\soak-f3-cpu.ps1'
    $duringProc = Start-Owned (Get-Command pwsh).Source @('-NoProfile','-File',$sampler,
        '-ProcessName','desktop','-Seconds','65','-IntervalSeconds','5','-Out',$duringCsv) 'cpu-during'
    $minimizedSampleClock = [Diagnostics.Stopwatch]::StartNew()
    $minimizedViolation = $false
    while ($minimizedSampleClock.Elapsed.TotalSeconds -lt 60 -and !$duringProc.HasExited) {
        try { Assert-PreviewQuiescent $quiescent.draws $quiescent.received }
        catch {
            $minimizedViolation = $true; $failureCode = 'MINIMIZED_CONTINUITY'; break
        }
        Start-Sleep -Milliseconds 1000
    }
    if ($minimizedViolation) { try { [void]$job.TerminateAndWait(5000) } catch {}; throw 'minimized continuity failed' }
    if (!$duringProc.WaitForExit(30000) -or $duringProc.ExitCode -ne 0 -or !(Test-Path $duringCsv)) {
        $failureCode = 'CPU_SAMPLES_DURING'; throw 'CPU during sampler incomplete'
    }
    $duringRows = @(Import-Csv -LiteralPath $duringCsv)
    if ($duringRows.Count -lt 3) { $failureCode = 'CPU_SAMPLES_DURING'; throw 'CPU sample count below three' }
    $duringSamples = @()
    try {
        foreach ($row in $duringRows) {
            $value = [double]::Parse($row.cpu_pct,[Globalization.NumberStyles]::Float,
                [Globalization.CultureInfo]::InvariantCulture)
            if (-not [double]::IsFinite($value) -or $value -lt 0) { throw 'invalid CPU sample' }
            $duringSamples += $value
        }
    } catch { $failureCode='CPU_SAMPLES_DURING'; throw 'invalid CPU sample' }
    $metrics.during = @{ csv='during.csv'; samples=$duringSamples }
    $minimizedSampleClock.Stop()
    Assert-PreviewQuiescent $quiescent.draws $quiescent.received
    $metrics.minimizedEnd = $script:metrics.minimizedContinuity
    if ($minimizedSampleClock.Elapsed.TotalSeconds -lt 60) {
        throw 'window did not remain minimized for full CPU sample'
    }
    $metrics.minimizedSampleElapsedSeconds = $minimizedSampleClock.Elapsed.TotalSeconds
    Stage 'restore-window-via-uia'
    [void](Invoke-PreviewJS 'window.__F310.expectHidden=false')
    $resumeBoundary = Invoke-PreviewJS 'window.__F310.markResumeStart()'
    if ($null -eq $resumeBoundary.startedAt -or $null -eq $resumeBoundary.boundaryId -or
        -not [double]::IsFinite([double]$resumeBoundary.startedAt) -or
        -not [double]::IsFinite([double]$resumeBoundary.boundaryId) -or
        [double]$resumeBoundary.boundaryId -lt 0) {
        throw 'resume boundary snapshot invalid'
    }
    Set-Minimized $false
    $resumeClock = [Diagnostics.Stopwatch]::StartNew()
    $resume = $null
    while ($resumeClock.Elapsed.TotalSeconds -lt 12) {
        $resume = Invoke-PreviewJS '({at:window.__F310.firstFreshDrawAt,start:window.__F310.resumeStartAt})'
        if ($null -ne $resume.at -and [double]::IsFinite([double]$resume.at)) { break }
        Start-Sleep -Milliseconds 100
    }
    if ($resumeClock.Elapsed.TotalSeconds -ge 12) { throw 'first fresh resumed draw exceeded 12s' }
    if ($null -eq $resume.at -or $null -eq $resume.start) { throw 'resume boundary/draw timestamp unavailable' }
    if ([double]$resume.start -ne [double]$resumeBoundary.startedAt) {
        throw 'resume start getter does not match markResumeStart boundary'
    }
    $resumeMs = [double]$resume.at - [double]$resume.start
    $metrics.resumeDrawDeltaMs = $resumeMs
    if (-not [double]::IsFinite($resumeMs) -or $resumeMs -lt 0 -or $resumeMs -gt $previewResumeLimitMs) {
        throw "preview first draw latency outside [0,$previewResumeLimitMs] ms"
    }
    Wait-Condition { [int](Invoke-PreviewJS 'window.__F310.resumedFrameCount') -ge 30 } 12 '30 new preview frames'
    $resumeData = Invoke-PreviewJS '({boundary:window.__F310.visibleBoundaryId,received:window.__F310.lastReceivedId,ids:window.__F310.resumedFrameIds,count:window.__F310.resumedFrameCount})'
    if ([long]$resumeData.boundary -ne [long]$resumeBoundary.boundaryId) {
        throw 'resumed frame boundary does not match markResumeStart snapshot'
    }
    if ($resumeData.count -lt 30 -or @($resumeData.ids | Select-Object -Unique).Count -lt 30 -or
        @($resumeData.ids | Where-Object { $_ -le $resumeData.boundary }).Count) {
        $failureCode = 'RESUME_FRAME_IDS'; throw 'resumed frames were not distinct post-boundary IDs'
    }
    $metrics.framesAfterResume = $resumeData.count
    $metrics.resumeBoundary = $resumeData.boundary
    $metrics.resumeLastReceived = $resumeData.received
    $metrics.after = Sample-Cpu 'after' 15
    $metrics.cpuComparison = @{
        baselineAverage = ($metrics.before.samples | Measure-Object -Average).Average
        minimizedAverage = ($metrics.during.samples | Measure-Object -Average).Average
        afterAverage = ($metrics.after.samples | Measure-Object -Average).Average
        minimizedBelowBaseline = (($metrics.during.samples | Measure-Object -Average).Average -lt
            ($metrics.before.samples | Measure-Object -Average).Average)
    }
    . (Join-Path $PSScriptRoot 'F3T10AT306.Screenshot.ps1')
    if ($metrics.cpuComparison.baselineAverage -le 0 -or
        $metrics.cpuComparison.minimizedAverage -ge $metrics.cpuComparison.baselineAverage) {
        throw 'CPU reduction requirement not met or baseline is zero'
    }
    $metrics.runtimeStartup = Get-RuntimeStartupMetrics $runtime
    if (-not $metrics.runtimeStartup.diagnosticReportValid) {
        $failureCode = 'RUNTIME_DIAGNOSTIC_REPORT_MISSING'
        throw 'runtime startup diagnostic report missing or invalid'
    }
    $result = 'PASS'
} catch {
    if ($failureCode -eq 'PREFLIGHT_FAILED') { $failureCode = 'AT_STAGE_FAILED' }
    $primaryFailureCode = $failureCode
    Write-Output "INCOMPLETE $failureCode"
} finally {
        if ($runtime -and -not $metrics.runtimeStartup) {
            try { $metrics.runtimeStartup = Get-RuntimeStartupMetrics $runtime } catch {
                $metrics.runtimeStartup = @{ diagnosticReportValid=$false; diagnosticReportStatus='invalid' }
            }
        }
        foreach ($diagnosticFile in @($runtimeDiagnosticPath, "$runtimeDiagnosticPath.tmp")) {
            try {
                if ($diagnosticFile -and [IO.File]::Exists($diagnosticFile)) {
                    Remove-Item -LiteralPath $diagnosticFile -Force -ErrorAction Stop
                }
            } catch {
                if (-not $cleanupFailureCode) { $cleanupFailureCode = 'CLEANUP_RUNTIME_DIAGNOSTIC_REPORT' }
                $result = 'INCOMPLETE'
            }
        }
        if ($mockGateReserved) {
            # Stop the job first so the launcher cannot create another child; remove its gate
            # only after the launcher is confirmed dead.
            try { if ($job -and $job.ActiveProcessCount -gt 0) { [void]$job.TerminateAndWait(5000) } } catch {}
            $mockLauncherDead = $false
            try {
                if ($null -eq $mockLauncher) {
                    # Start-Owned synchronously kills/waits if it throws before returning.
                    $mockLauncherDead = $true
                } else {
                    if (!$mockLauncher.HasExited) { $mockLauncher.Kill() }
                    $mockLauncherDead = $mockLauncher.WaitForExit(5000) -and $mockLauncher.HasExited
                }
            } catch {}
            if ($mockLauncherDead) {
                try { Remove-Item -LiteralPath $mockGatePath -Force -ErrorAction Stop; $mockGateReserved=$false }
                catch { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_MOCK_GATE' }
            } else { $result='INCOMPLETE'; $cleanupFailureCode='CLEANUP_MOCK_LAUNCHER_NOT_EXITED' }
        }
        . (Join-Path $PSScriptRoot 'F3T10AT306.Cleanup.ps1')
}
if ($result -ne 'PASS') { exit 1 }
