[CmdletBinding()]
param([string]$Repo = 'D:\Repositorios\MyLocalCamera')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')
$run = Join-Path $PSScriptRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($run)
$started = [DateTime]::UtcNow
$owned = [Collections.Generic.List[Diagnostics.Process]]::new()
$streams = @{}
$job = $null; $gateReserved = $false; $waiter = $null; $gateRefs = @{}
$probeInstalled = $false; $result = 'INCOMPLETE'; $failureCode = 'PREFLIGHT_FAILED'
$cleanupFailureCode = $null; $primaryFailureCode = $null; $metrics = [ordered]@{}
$atomicCleanupFailed = $false
$helperPath = Join-Path $PSScriptRoot 'AT-3.08.Helpers.ps1'
. $helperPath
$metrics.lifecycleGate = 'WRAPPER_GATE_AVAILABLE'
$metrics.lifecycleBasis = 'https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects (Managing Processes in Jobs): CreateProcess children inherit job membership by default unless breakaway limits are enabled. Assumption: wrapper/workload launch APIs use CreateProcess-compatible process creation and do not request breakaway; Win32_Process.Create is excluded.'
$metrics.statsCadenceGateNote = 'Stats gate uses average rate <= 2/s and every observed gap in the inclusive 450-580 ms tolerance; statsMaxInAnySecond is descriptive only.'

try {
    Add-Type -Path (Join-Path $PSScriptRoot 'F3T10OwnedJob.cs')
    $job=[F3T10OwnedJob]::CreateKillOnClose()
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'desktop already exists' }
    if (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object LocalPort -in @(1420,48650,9230)) { throw 'required port occupied' }
    $mockExe=Join-Path $Repo 'target\debug\mock-sender.exe'; $fixture=Join-Path $Repo 'fixtures\pattern1080.h264'
    if (!(Test-Path $mockExe) -or !(Test-Path $fixture)) { throw 'mock or fixture missing' }
    $gate=Join-Path $run ([guid]::NewGuid().ToString('N')+'.gate')
    $metrics.lifecycleGate='WRAPPER_JOB_ASSIGNED_BEFORE_RELEASE'
    $runtime=Start-RuntimeWaiter (Get-Command pwsh).Source $gate
    $ready=$false; $clock=[Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 150) {
        if ($runtime.HasExited) { throw 'runtime exited before ready' }
        try { $ready=[bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]')") } catch { $ready=$false }
        if ($ready) { break }; Start-Sleep -Milliseconds 250
    }
    if (!$ready) { throw 'runtime readiness deadline expired' }
    $apps=@(Get-Process desktop | Where-Object { $_.Path -eq (Join-Path $Repo 'target\release\desktop.exe') })
    if ($apps.Count -ne 1) { throw 'owned release app not uniquely identified' }
    $desktop=$apps[0]
    $listeners=@(Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq 9230)
    if (!$listeners.Count -or @($listeners | Where-Object LocalAddress -notin @('127.0.0.1','::1')).Count) { throw 'CDP not loopback-only' }
    $probe=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'F3T10PreviewProbe.js') -Raw
    $installed=Invoke-PreviewJS $probe
    if (!$installed.ok) { $failureCode='PROBE_INSTALL'; throw 'preview probe install failed' }
    $probeInstalled=$true
    $setup=Invoke-PreviewJS @'
(() => {
  window.__F3T10ProfilerSamples=[];window.__F3T10ProfilerOverflow=false;
  window.__F3T10StatsSamples=[];window.__F3T10StatsOverflow=false;
  window.__F3T10Profiler=m=>{
    const a=window.__F3T10ProfilerSamples;
    if(a.length<512) a.push([performance.now(),Number(m.actualDuration)]); else window.__F3T10ProfilerOverflow=true;
  };
  window.__F3T10StatsEvent=t=>{
    const a=window.__F3T10StatsSamples;
    if(a.length<64) a.push(Number(t)); else window.__F3T10StatsOverflow=true;
  };
  return true;
})()
'@
    if (!$setup) { throw 'instrumentation sink installation failed' }
    $pairing=Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $deviceId='F3-T10-'+[guid]::NewGuid().ToString('N')
    $mockGate=Join-Path $run ([guid]::NewGuid().ToString('N')+'.mock.gate')
    $mock=Start-GatedMock (Get-Command pwsh).Source $mockGate $mockExe @('--uri',$pairing.qrcodeUri,'--device-id',$deviceId,'--name',$deviceId,'--file',$fixture,'--loop','--fps','30')
    try {
        Wait-Condition {
            $children=@(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($mock.Id)" -ErrorAction Stop |
                Where-Object { $_.Name -eq 'mock-sender.exe' -and $_.ExecutablePath -eq $mockExe })
            foreach ($child in $children) {
                $process=$null
                try {
                    $process=Get-Process -Id ([int]$child.ProcessId) -ErrorAction Stop
                    $cimCreated=([datetime]$child.CreationDate).ToUniversalTime()
                    $startTime=$process.StartTime.ToUniversalTime()
                    $same=($process.Id -eq [int]$child.ProcessId -and $process.Path -eq $mockExe -and
                        [Math]::Abs(($startTime-$cimCreated).TotalSeconds) -le 2)
                    if ($same -and !$process.HasExited -and $job.IsProcessInJob($process) -and
                        [int]$job.ActiveProcessCount -gt $mockWrapperCount) {
                        $process.Refresh()
                        if (!$process.HasExited) { return $true }
                    }
                } catch {} finally { if ($process) { $process.Dispose() } }
            }
            return $false
        } 15
    } catch { $failureCode='MOCK_JOB_INHERITANCE_UNOBSERVED'; throw 'mock child Job inheritance was not observed before approval' }
    Wait-Condition { [bool](Invoke-PreviewJS "!!document.querySelector('[role=alertdialog]')") } 12
    $dialog=Invoke-PreviewJS "document.querySelector('[role=alertdialog]').textContent"
    if ($dialog -notlike "*$deviceId*") { throw 'approval prompt is not owned mock' }
    Add-Type -AssemblyName UIAutomationClient; Add-Type -AssemblyName UIAutomationTypes
    $root=[System.Windows.Automation.AutomationElement]::FromHandle($desktop.MainWindowHandle); $button=$null
    foreach ($label in @('Só desta vez','Just this time')) {
        $condition=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,$label)
        $button=$root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$condition); if ($button) { break }
    }
    if (!$button) { throw 'owned mock approval UIA control absent' }
    $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $metrics.mockApprovalMode='once'
    Wait-Condition { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") -ge 30 } 12
    $calibrated=Invoke-PreviewJS 'window.__F3T10ProfilerSamples.length>0'
    $metrics.profilerSinkCalibrated=[bool]$calibrated
    if (!$calibrated) { $failureCode='PROFILER_SINK_UNCALIBRATED'; throw 'Profiler sink did not observe natural preview commits' }
    $measurement=Invoke-PreviewJS @'
(() => {
  const p=window.__F3T10ProfilerSamples,s=window.__F3T10StatsSamples,d=window.__F310.drawTimestamps;
  p.length=0;s.length=0;d.length=0;window.__F310.drawnFrameIds.length=0;
  window.__F3T10ProfilerOverflow=false;window.__F3T10StatsOverflow=false;
  window.__F3T10SampleStart=performance.now();
  window.__F3T10SampleTimer=new Promise(resolve=>setTimeout(()=>{
    const t=performance.now();window.__F3T10SampleTimerValue=t;resolve(t);
  },5000));
  return window.__F3T10SampleStart;
})()
'@
    if ($null -eq $measurement) { throw 'sample arm failed' }
    $sample=Invoke-PreviewJS 'window.__F3T10SampleTimer'
    $snapshot=Invoke-PreviewJS @'
(() => {
  const p=window.__F3T10ProfilerSamples,s=window.__F3T10StatsSamples,d=window.__F310.drawTimestamps;
  const start=window.__F3T10SampleStart,end=Number(window.__F3T10SampleTimerValue);
  const pairs=d.map((t,i)=>[window.__F310.drawnFrameIds[i],t]);
  const draws=pairs.filter(x=>x[1]>=start&&x[1]<=end),prof=p.filter(x=>x[0]>=start&&x[0]<=end),stats=s.filter(t=>t>=start&&t<=end);
  const intervals=a=>a.slice(1).map((v,i)=>v-a[i]);
  const di=intervals(draws.map(x=>x[1])),si=intervals(stats),duration=end-start;
  const finite=a=>a.every(Number.isFinite),ids=draws.map(x=>x[0]);
  const actual=prof.reduce((n,x)=>n+x[1],0),drawFps=draws.length*1000/duration,
    profilerRate=prof.length*1000/duration,statsRate=stats.length*1000/duration;
  const profilerTimes=prof.map(x=>x[0]),statsTimes=stats,drawTimes=draws.map(x=>x[1]);
  const profilerTimestampsNonDecreasing=profilerTimes.every((t,i)=>i===0||t>=profilerTimes[i-1]);
  const statsTimestampsNonDecreasing=stats.every((t,i)=>i===0||t>=stats[i-1]);
  const rollingMax=a=>{let left=0,max=0;for(let right=0;right<a.length;right++){while(a[right]-a[left]>=1000)left++;max=Math.max(max,right-left+1);}return max;};
  const profilerMaxInAnySecond=profilerTimestampsNonDecreasing?rollingMax(profilerTimes):0,
    statsMaxInAnySecond=statsTimestampsNonDecreasing?rollingMax(statsTimes):0;
  const scalars=[start,end,duration,actual,drawFps,profilerRate,statsRate,profilerMaxInAnySecond,statsMaxInAnySecond,...di,...si];
  if(si.length&&Number.isFinite(Math.min(...si)))scalars.push(Math.min(...si));
  const valid=profilerTimestampsNonDecreasing&&statsTimestampsNonDecreasing&&finite(scalars)&&scalars.every(x=>x>=0)&&finite(draws.flat())&&finite(prof.flat())&&
    finite(stats)&&prof.every(x=>x[1]>=0);
  return {valid,overflow:window.__F3T10ProfilerOverflow||window.__F3T10StatsOverflow,
    aligned:window.__F310.drawnFrameIds.length===d.length&&ids.length===new Set(ids).size&&ids.every((v,i)=>i===0||v>ids[i-1]),
    drawTimestampsStrictlyIncreasing:draws.every((x,i)=>i===0||x[1]>draws[i-1][1]),
    profilerTimestampsNonDecreasing,statsTimestampsNonDecreasing,
    durationMs:duration,drawCount:draws.length,drawFps,
    drawIntervalMinMs:di.length?Math.min(...di):null,drawIntervalMaxMs:di.length?Math.max(...di):null,
    profilerCommits:prof.length,profilerActualDurationMs:actual,
    profilerRate,profilerMaxInAnySecond,statsCount:stats.length,statsRate,statsMaxInAnySecond,
    drawTimestamps:drawTimes,profilerTimestamps:profilerTimes,statsTimestamps:statsTimes,
    statsIntervalMinMs:si.length?Math.min(...si):null,statsIntervalMaxMs:si.length?Math.max(...si):null};
})()
'@
    foreach ($property in $snapshot.PSObject.Properties) { $metrics[$property.Name]=$property.Value }
    $decision=Get-AT308SnapshotDecision $snapshot
    $metrics.fewerProfilerCommitsThanDraws=$decision.fewerProfilerCommitsThanDraws
    $metrics.profilerCountRateProxyNote='Profiler commit count/rate proxy only; not frame-by-frame correlation.'
    $metrics.atNoRenderPerFramePass=$decision.atNoRenderPerFramePass
    $metrics.ptProfilerRatePass=$decision.ptProfilerRatePass
    $metrics.profilerRatePass=$decision.ptProfilerRatePass
    $metrics.statsRatePass=$decision.statsRatePass
    if ($decision.failureCode) { $failureCode=$decision.failureCode; throw 'snapshot failed bounded metric acceptance criteria' }
    $result='PASS'
} catch {
    if ($failureCode -eq 'PREFLIGHT_FAILED') { $failureCode='AT_STAGE_FAILED' }
    $primaryFailureCode=$failureCode
    Write-Output "INCOMPLETE $failureCode"
} finally {
    if ($probeInstalled) {
        try { if (!(Invoke-PreviewJS 'window.__F310.restore()')) { $cleanupFailureCode='CLEANUP_PROBE_RESTORE'; $result='INCOMPLETE' } }
        catch { $cleanupFailureCode='CLEANUP_PROBE_RESTORE'; $result='INCOMPLETE' }
        try { [void](Invoke-PreviewJS 'delete window.__F3T10Profiler;delete window.__F3T10StatsEvent;delete window.__F3T10ProfilerSamples;delete window.__F3T10StatsSamples;delete window.__F3T10SampleTimer;delete window.__F3T10SampleTimerValue;delete window.__F3T10SampleStart') } catch { $cleanupFailureCode='CLEANUP_SINKS'; $result='INCOMPLETE' }
    }
    if ($job) {
        try { if ($job.ActiveProcessCount -gt 0 -and !$job.TerminateAndWait(5000)) { $cleanupFailureCode='CLEANUP_JOB_TIMEOUT'; $result='INCOMPLETE' }; if ($job.ActiveProcessCount -ne 0) { $cleanupFailureCode='CLEANUP_JOB_RESIDUAL'; $result='INCOMPLETE' } }
        catch { $cleanupFailureCode='CLEANUP_JOB_ERROR'; $result='INCOMPLETE' }
    }
    if ($gateReserved) {
        foreach ($marker in @($gateRefs.Keys)) {
            try {
                $wrapper=$gateRefs[$marker]
                if (!$wrapper -or !$wrapper.HasExited) { throw 'wrapper exit not confirmed; marker retained' }
                if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force -ErrorAction Stop }
                $gateRefs.Remove($marker)
            } catch { $cleanupFailureCode='CLEANUP_GATE'; $result='INCOMPLETE' }
        }
        $gateReserved=($gateRefs.Count -gt 0)
    }
    foreach ($p in $owned) {
        try { if (!$p.HasExited) { $p.Kill() }; if (!$p.WaitForExit(5000)) { throw 'wait' } } catch { $cleanupFailureCode='CLEANUP_PROCESS'; $result='INCOMPLETE' }
        if ($streams.ContainsKey($p.Id)) {
            $s=$streams[$p.Id]
            try { [void]$s.stdout.Wait(2000); [void]$s.stderr.Wait(2000) } catch {}
            $outState=if($s.stdout.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion){'complete'}elseif($s.stdout.IsFaulted){'faulted'}elseif($s.stdout.IsCanceled){'canceled'}else{'pending'}
            $errState=if($s.stderr.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion){'complete'}elseif($s.stderr.IsFaulted){'faulted'}elseif($s.stderr.IsCanceled){'canceled'}else{'pending'}
            if (!$metrics.streamTasks) { $metrics.streamTasks=[ordered]@{} }
            $metrics.streamTasks["$($p.Id)"]=@{stdout=$outState;stderr=$errState}
            if ($outState -ne 'complete' -or $errState -ne 'complete') { $cleanupFailureCode='CLEANUP_STREAM_DRAIN'; $result='INCOMPLETE' }
        }
        try { $p.Dispose() } catch { $cleanupFailureCode='CLEANUP_PROCESS_DISPOSE'; $result='INCOMPLETE' }
    }
    if ($job) { try { $job.Dispose() } catch { $cleanupFailureCode='CLEANUP_JOB_DISPOSE'; $result='INCOMPLETE' } }
    if ($cleanupFailureCode) {
        $result='INCOMPLETE'
        if (!$primaryFailureCode) { $primaryFailureCode=$cleanupFailureCode }
        $failureCode=$primaryFailureCode
    }
    if (!$primaryFailureCode) { $primaryFailureCode=if($result -eq 'PASS'){'NONE'}else{$failureCode} }
    $evidence=[ordered]@{test='F3-T10-AT-3.08';result=$result;failureCode=$primaryFailureCode;primaryFailureCode=$primaryFailureCode;cleanupFailureCode=$cleanupFailureCode;startedUtc=$started.ToString('o');finishedUtc=[DateTime]::UtcNow.ToString('o');metrics=$metrics}
    $final=Join-Path $run 'evidence.json'; $temp=Join-Path $run ([guid]::NewGuid().ToString('N')+'.tmp')
    $tempCreated=$false; $finalMoved=$false
    try {
        $json=$evidence|ConvertTo-Json -Depth 6 -ErrorAction Stop
        $bytes=[Text.UTF8Encoding]::new($false).GetBytes($json)
        $file=[IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $tempCreated=$true
        try { $file.Write($bytes,0,$bytes.Length); $file.Flush($true) } finally { $file.Dispose() }
        [IO.File]::Move($temp,$final)
        $tempCreated=$false; $finalMoved=$true
    } catch {
        $result='INCOMPLETE'; $failureCode='EVIDENCE_ATOMIC_WRITE'; $primaryFailureCode='EVIDENCE_ATOMIC_WRITE'; $cleanupFailureCode='EVIDENCE_ATOMIC_WRITE'
        if ($tempCreated) { try { Remove-Item -LiteralPath $temp -Force -ErrorAction Stop; $tempCreated=$false } catch { $atomicCleanupFailed=$true } }
        if ($finalMoved) { try { Remove-Item -LiteralPath $final -Force -ErrorAction Stop; $finalMoved=$false } catch { $atomicCleanupFailed=$true } }
        if ($atomicCleanupFailed) { $cleanupFailureCode='EVIDENCE_PARTIAL_CLEANUP'; $failureCode='EVIDENCE_PARTIAL_CLEANUP'; $primaryFailureCode='EVIDENCE_PARTIAL_CLEANUP'; $result='INCOMPLETE' }
        Write-Output "INCOMPLETE $failureCode"
    }
    Write-Output "evidence=$run"
}
if ($result -ne 'PASS') { exit 1 }
