[CmdletBinding()]
param(
    [string]$Repo='D:\Repositorios\MyLocalCamera',
    [int]$HardTimeoutSeconds=840,
    [int]$IdleTimeoutSeconds=90,
    [ValidateSet('Wifi','Usb')][string]$AdbTransport='Wifi',
    [ValidateSet('Cycles','Preview','Controls','Resume','Rotate','Mirror','NonSdkTrace','NonSdkTouch')][string]$Scenario='Cycles'
)
$ErrorActionPreference='Stop'
[Globalization.CultureInfo]::CurrentCulture=[Globalization.CultureInfo]::InvariantCulture
$started=[DateTime]::UtcNow; $clock=[Diagnostics.Stopwatch]::new(); $hardClock=[Diagnostics.Stopwatch]::StartNew(); $last=[Diagnostics.Stopwatch]::StartNew()
$result='INCOMPLETE'; $failure='PREFLIGHT_FAILED'; $cleanupFailure=$null
$script:androidMonitorRequired=$false; $script:androidMonitorCleanupFailed=$false
$monitorControlPath=$env:LOCALCAMERA_LOGCAT_CONTROL; $monitorStatusPath=$env:LOCALCAMERA_LOGCAT_STATUS
$monitorTransportSerial=$env:LOCALCAMERA_LOGCAT_TRANSPORT
Remove-Item Env:LOCALCAMERA_LOGCAT_TRANSPORT -ErrorAction SilentlyContinue
$monitorLastSequence=-1L; $monitorSequenceChangedUtc=[DateTime]::UtcNow
$monitorStatusFields=@('cleanupAck','errorCount','failure','finished','firstErrorCategory','firstErrorElapsedMs','heartbeatUtcTicks','lastRecordUtcTicks','markerSeen','monitorHealthy','sequence','wrapperAck')
 $run=Join-Path $PSScriptRoot ([guid]::NewGuid().ToString('N')); [void][IO.Directory]::CreateDirectory($run)
 $isolatedControl=switch ($Scenario) {
   'Rotate' { 'rotate' }
   'Mirror' { 'mirror' }
   'NonSdkTouch' { 'mirror' }
 }
 $touchDiagnostic=[bool]$isolatedControl
 $controlsSmoke=$touchDiagnostic -or $Scenario -eq 'Controls'
  $nonSdkTrace=$Scenario -in @('NonSdkTrace','NonSdkTouch','Controls')
  $previewSmoke=$controlsSmoke -or $nonSdkTrace -or $Scenario -eq 'Preview'
  $resumeDiagnostic=$Scenario -eq 'Resume'
  $requiredCycles=10
  $cycleCount=if($previewSmoke){0}elseif($resumeDiagnostic){35}else{$requiredCycles}
 $samplerMinutes=12
   $measurementSeconds=if($controlsSmoke -or $nonSdkTrace){45}elseif($previewSmoke){180}elseif($resumeDiagnostic){$cycleCount*12}else{$samplerMinutes*60}
 $slotSeconds=if($previewSmoke){0}else{$measurementSeconds/[double]$cycleCount}
  $streamHoldMs=if($previewSmoke -or $resumeDiagnostic){($measurementSeconds+15)*1000}else{($measurementSeconds+60)*1000}
 $maxMemoryGrowthMb=20.0*$measurementSeconds/3600
$owned=[Collections.Generic.List[Diagnostics.Process]]::new(); $runtimeStreams=@{}
 $metrics=[ordered]@{scenario=$Scenario;expectedCycles=$cycleCount;slotSeconds=$slotSeconds;measurementSeconds=$measurementSeconds;cycles=@();checkpoints=@();streamTasks=@{};temperatureSamples=@();hardTimeoutSeconds=$HardTimeoutSeconds;rootIdentityValidation='PID/path/StartTime at every cycle, checkpoints, and final; sampler pinned to root PID/path/StartTime'}
 $job=$null; $waiter=$null; $androidTest=$null; $pairingBroker=$null; $androidTestStarted=$false; $gateReserved=$false
 $gatePath=Join-Path $run ([guid]::NewGuid().ToString('N')+'.gate')
 $csv=Join-Path $run 'root-soak.csv'; $temperatureCsv=Join-Path $run 'phone-temperature.csv'; $samplerMetricsPath=Join-Path $run 'sampler-metrics.json'; $runtimeDiagnosticPath=Join-Path $run 'runtime-startup.json'
  $temperatureSamples=[Collections.Generic.List[object]]::new(); $errorObservations=[Collections.Generic.List[object]]::new(); $nextTemperatureSampleAt=0.0
  $script:lastTemperatureReceivedId=$null; $script:lastTemperatureDrawCount=$null; $script:lastTemperatureElapsed=$null
 $metrics.temperatureSamples=$temperatureSamples
 try {
    $expectedHardSeconds=if($controlsSmoke -or $nonSdkTrace){180}elseif($previewSmoke){315}elseif($resumeDiagnostic){540}else{840}
   if($HardTimeoutSeconds -ne $expectedHardSeconds -or $IdleTimeoutSeconds -ne 90){throw 'WATCHDOG_PARAMETERS_MUST_MATCH_APPROVED_BUDGET'}
   if([string]::IsNullOrWhiteSpace($monitorTransportSerial)){throw 'ANDROID_LOG_MONITOR_TRANSPORT_MISSING'}
   if($monitorTransportSerial -match '[\s\x00-\x1f\x7f]'){throw 'ANDROID_LOG_MONITOR_TRANSPORT_INVALID'}
   if([string]::IsNullOrWhiteSpace($monitorControlPath)-or [string]::IsNullOrWhiteSpace($monitorStatusPath)){throw 'ANDROID_LOG_MONITOR_WRAPPER_REQUIRED'}
  $monitorBlockPath=Join-Path $env:LOCALAPPDATA 'Temp\opencode\localcamera-bounded\monitor-incomplete.block'
  if(Test-Path -LiteralPath $monitorBlockPath){throw 'ANDROID_LOG_MONITOR_PREVIOUS_INCOMPLETE'}
 . (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')
  . (Join-Path $PSScriptRoot 'F3T10AT306.Helpers.ps1')
   . (Join-Path $PSScriptRoot 'F3T10AT306.Minimize.ps1')
   $metrics.previewResumeLimitMs=$previewResumeLimitMs
  . (Join-Path $PSScriptRoot 'F3T10AT306.Startup.ps1')
  . (Join-Path $PSScriptRoot 'F3T10LT302.Device.ps1')
   . (Join-Path $PSScriptRoot 'F3T10LT302.Validation.ps1')
    . (Join-Path $PSScriptRoot 'F3T10LT302.Monitor.ps1')
    Stage 'android-and-desktop-bootstrap'
    . (Join-Path $PSScriptRoot 'F3T10LT302.Bootstrap.ps1')
 $startup=[Diagnostics.Stopwatch]::StartNew(); $nextStartupBeat=10; $releasePath=Join-Path $Repo 'target\release\desktop.exe'
 while($startup.Elapsed.TotalSeconds -lt 150){
  Check-Deadline; if($runtime.HasExited){throw 'RUNTIME_EXITED_DURING_STARTUP'}
  $apps=@(Get-Process desktop -ErrorAction SilentlyContinue|Where-Object {$_.Path -eq $releasePath -and $_.StartTime.ToUniversalTime() -ge $started})
  if($apps.Count -gt 1){throw 'ROOT_NOT_UNIQUE'}
  try{$ready=[bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]')")}catch{$ready=$false}
  if($ready){break}; Start-Sleep -Milliseconds 250
  if($startup.Elapsed.TotalSeconds -ge $nextStartupBeat){Stage ("release-startup elapsed={0}s" -f [int]$startup.Elapsed.TotalSeconds);$nextStartupBeat+=10}
 }
 if(!$ready){throw 'RELEASE_READINESS_TIMEOUT'}
 if(!$apps.Count){$apps=@(Get-Process desktop|Where-Object {$_.Path -eq $releasePath -and $_.StartTime.ToUniversalTime() -ge $started})}
 if($apps.Count -ne 1){throw 'ROOT_NOT_UNIQUE'}
 $desktop=$apps[0]
 if(-not $job.IsProcessInJob($desktop)){throw 'RELEASE_ROOT_NOT_IN_OWNED_JOB'}
  $windowHandle=$desktop.MainWindowHandle
  if($windowHandle -eq [IntPtr]::Zero){throw 'RELEASE_WINDOW_NOT_FOUND'}
  $script:window=[System.Windows.Automation.AutomationElement]::FromHandle($windowHandle)
 $listeners=@(Get-NetTCPConnection -State Listen|Where-Object LocalPort -eq 9230)
 if(!$listeners.Count -or @($listeners|Where-Object LocalAddress -notin @('127.0.0.1','::1')).Count){throw 'CDP_NOT_LOOPBACK'}
  $probe=Get-Content (Join-Path $PSScriptRoot 'F3T10PreviewProbe.js') -Raw
  if(!(Invoke-PreviewJS $probe).ok){throw 'PROBE_INSTALL_FAILED'}
  if(!$previewSmoke){
   $ipcProbe=Get-Content (Join-Path $PSScriptRoot 'F3T10ResumeIpcProbe.js') -Raw
   if(!(Invoke-PreviewJS $ipcProbe)){throw 'RESUME_IPC_PROBE_INSTALL_FAILED'}
  }
 $pair=Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
   $phoneRoute=Get-Lt302PairingRoute -Interfaces @($pair.interfaces) -PhoneAddresses @($androidDevice.Addresses)
   if($AdbTransport -eq 'Usb'){Assert-Lt302WifiRoute $androidDevice.Serial $phoneRoute}
  $pairingBroker=[F3T10PairingBroker]::new([string]$pair.qrcodeUri,[string]$phoneRoute.HostIp,[string]$phoneRoute.PeerIp)
  $brokerAddress=('{0}:{1}' -f $phoneRoute.HostIp,$pairingBroker.Port)
  $runner='com.localcamera.app.test/androidx.test.runner.AndroidJUnitRunner'
    $controlArgs=if($controlsSmoke){@('-e','exerciseControls','true')}else{@()}
    if($touchDiagnostic){$controlArgs+=@('-e','controlOnly',$isolatedControl)}
    $testMethod=if($nonSdkTrace){'traceNonSdkDuringPairing'}else{'actionView_deliversAndRedactsPairingData'}
    # The default pretty output can omit INSTRUMENTATION_CODE even after JUnit finishes.
    $androidTest=Start-Owned $adbPath (@('-s',$androidDevice.Serial,'shell','am','instrument','-w','-r',
    '-e','class',"com.localcamera.app.DeepLinkDispatchTest#$testMethod",
   '-e','pairingBroker',$brokerAddress,'-e','holdStreamingMs',[string]$streamHoldMs,
   '-e','expectOneTimeApproval','true')+$controlArgs+@($runner)) 'android-test'
  $androidTestStarted=$true
  $brokerWait=[Diagnostics.Stopwatch]::StartNew()
  while(!$pairingBroker.RequestServed -and $brokerWait.Elapsed.TotalSeconds -lt 60){
   Check-Deadline
   if($androidTest.HasExited){throw 'ANDROID_INSTRUMENTATION_EXITED_BEFORE_PAIRING'}
   Start-Sleep -Milliseconds 100
  }
  if(!$pairingBroker.RequestServed){throw 'ANDROID_PAIRING_BROKER_NOT_USED'}
   $metrics.phonePairing=@{brokerRequestServed=$true;routeVerified=$true;holdStreamingMilliseconds=$streamHoldMs;testMethod="DeepLinkDispatchTest.$testMethod";desktopTcpObserved=$false;approvalDialogObserved=$false;approvalInvoked=$false}
  $pairingBroker.Dispose();$pairingBroker=$null
   Stage 'awaiting-approval'
    try {
     Wait-Condition {
      if(!$metrics.phonePairing.desktopTcpObserved){
       $metrics.phonePairing.desktopTcpObserved=[bool]([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpConnections() |
        Where-Object { $_.State -eq 'Established' -and $_.LocalEndPoint.Port -eq $pair.effectivePort -and
         $_.LocalEndPoint.Address.ToString() -ceq $phoneRoute.HostIp -and
         $_.RemoteEndPoint.Address.ToString() -ceq $phoneRoute.PeerIp } | Select-Object -First 1)
      }
      if($androidTest.HasExited){throw 'ANDROID_INSTRUMENTATION_EXITED_BEFORE_APPROVAL'}
      [bool](Invoke-PreviewJS "!!document.querySelector('[role=alertdialog]')")
     } 60 'real Android pairing'
    } catch {
     if($_.Exception.Message -ceq 'real Android pairing exceeded 60s'){throw 'ANDROID_APPROVAL_DIALOG_TIMEOUT'}
     throw
    }
   $metrics.phonePairing.approvalDialogObserved=$true
  $button=$null
  foreach($label in @('Só desta vez','Just this time')){$c=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,$label);$button=$script:window.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$c);if($button){break}}
  if(!$button){throw 'APPROVE_ONCE_NOT_FOUND'}
   $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
   $metrics.phonePairing.approvalInvoked=$true
   Stage 'awaiting-real-preview'
   Wait-Condition {
    if($androidTest.HasExited){throw 'ANDROID_INSTRUMENTATION_EXITED_BEFORE_PREVIEW'}
    [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") -ge 30
   } 45 'real Android preview start'
   if($AdbTransport -eq 'Usb'){
    Assert-Lt302WifiMediaConnection $phoneRoute $pair.effectivePort
    $metrics.phonePairing.adbTransport='Usb'
    $metrics.phonePairing.mediaTransport='Wifi'
    Stage 'usb-control-wifi-preview-verified'
   }
  $script:androidMonitorRequired=$true
  Assert-Lt302AndroidLogMonitor
 $rootPath=$releasePath; $rootPid=$desktop.Id; $rootStart=$desktop.StartTime.ToUniversalTime().ToString('o')
 $base=Get-Root; $baselineWs=[double]$base.WorkingSet64; $baselineHandles=[int]$base.HandleCount
 if($baselineHandles -le 0){throw 'BASELINE_HANDLES_ZERO'}
   $metrics.rootBaseline=@{pid=$rootPid;path=$rootPath;startUtc=$rootStart;workingSetBytes=$baselineWs;privateBytes=[long]$base.PrivateMemorySize64;handles=$baselineHandles}
  $ps=(Get-Command pwsh).Source
  $clock.Start()
  $metrics.baselineElapsedSeconds=0
  $metrics.samplerStartUtc=[DateTime]::UtcNow.ToString('o')
  $errorBaseline=Read-ErrorCounter
  Assert-NoNewErrors 'baseline'
  $metrics.errorCounter=@{status='active';baselineErrorEvents=$errorBaseline;frontendBaseline=$script:frontendErrorBaseline;observations=$errorObservations}
    Set-Content -LiteralPath $temperatureCsv -Value 'elapsedSeconds,utc,batteryTemperatureC,batteryHealthCode,desktopReceivedFrameId,desktopUniqueDrawCount,receivedFrameIdDelta,uniqueDrawCountDelta,elapsedGapSeconds' -Encoding ascii
   if($previewSmoke){
    Test-Lt302PreviewSmoke
     $metrics.coverage=@{status='PREVIEW_SMOKE';uncoveredCriteria=@("${requiredCycles}_cycles","${samplerMinutes}_minute_measurement")}
   }else{
    if(!$resumeDiagnostic){
     $sampler=Start-Owned $ps @('-NoProfile','-File',(Join-Path $Repo 'scripts\soak.ps1'),'-ProcessName','desktop','-ProcessId',[string]$rootPid,'-ExpectedProcessPath',$rootPath,'-ExpectedProcessStartUtc',$rootStart,'-Minutes',[string]$samplerMinutes,'-WarmupMinutes','0','-MaxWorkingSetGrowthMb',[string]$maxMemoryGrowthMb,'-Out',$csv,'-MetricsOut',$samplerMetricsPath) 'sampler'
    }
  Add-PhoneTemperatureSample 'baseline'
  $fpsSegments=[Collections.Generic.List[object]]::new(); $fpsBase=$null
  $metrics.fpsSegments=$fpsSegments
   for($n=1;$n -le $cycleCount;$n++){
    Check-Deadline; if($androidTest.HasExited){throw 'ANDROID_STREAM_TEST_EXITED_EARLY'}; $target=($n-1)*$slotSeconds
   while($clock.Elapsed.TotalSeconds -lt $target){Check-Deadline;Add-PhoneTemperatureIfDue;if($androidTest.HasExited){throw 'ANDROID_STREAM_TEST_EXITED_EARLY'};Start-Sleep -Milliseconds 100}
   $nextDeadline=$n*$slotSeconds
  if($clock.Elapsed.TotalSeconds -ge $nextDeadline){throw 'INCOMPLETE_CYCLE_SLOT_MISSED'}
   Stage "cycle-$n-start"
   $cycleRoot=Get-Root
   if($null -ne $fpsBase){
    $fpsNow=Invoke-PreviewJS '({count:window.__F310.uniqueDrawCount,at:performance.now()})'
    $countNow=[double]$fpsNow.count; $timeNow=[double]$fpsNow.at
    if(-not [double]::IsFinite($countNow)-or -not [double]::IsFinite($timeNow)-or $countNow -lt $fpsBase.count -or $timeNow -le $fpsBase.at){throw 'FPS_COUNTER_INVALID'}
    $frames=$countNow-$fpsBase.count; $seconds=($timeNow-$fpsBase.at)/1000
    if($frames -le 0 -or $seconds -le 0){throw 'FPS_SEGMENT_EMPTY'}
    $fpsSegments.Add(@{fromCycle=$fpsBase.cycle;toCycle=$n;uniqueFrames=$frames;activeSeconds=$seconds;fps=$frames/$seconds})
   }
    Set-Minimized $true $windowHandle $rootPid
  if([string]$script:metrics.uiTransition_minimize.stateAtWaitEnd -ne 'Minimized'){throw 'UIA_MINIMIZED_STATE_INVALID'}
  $q=Wait-PreviewQuiescent 12
  $qData=$script:metrics.quiescent
  if($clock.Elapsed.TotalSeconds -ge $nextDeadline){throw 'INCOMPLETE_CYCLE_SLOT_MISSED'}
   $resumeTrace=[ordered]@{cycle=$n;boundaryCdpRoundTripMs=$null;restoreRequestMs=$null;restoreAndUiaWaitMs=$null;firstReceiveAfterBoundaryMs=$null;firstDrawAfterBoundaryMs=$null}
   $metrics.lastResume=$resumeTrace
   $boundaryClock=[Diagnostics.Stopwatch]::StartNew()
   $boundary=Invoke-PreviewJS 'window.__F310.markResumeStart()'
   $resumeTrace.boundaryCdpRoundTripMs=$boundaryClock.Elapsed.TotalMilliseconds
  if($null -eq $boundary.startedAt -or $null -eq $boundary.boundaryId -or -not [double]::IsFinite([double]$boundary.startedAt) -or -not [double]::IsFinite([double]$boundary.boundaryId)){throw 'RESUME_BOUNDARY_INVALID'}
   $restoreClock=[Diagnostics.Stopwatch]::StartNew()
   Set-Minimized $false $windowHandle $rootPid
   $resumeTrace.restoreAndUiaWaitMs=$restoreClock.Elapsed.TotalMilliseconds
   $resumeTrace.restoreRequestMs=$script:metrics.uiTransition_restore.requestDurationMs
  if([string]$script:metrics.uiTransition_restore.stateAtWaitEnd -ne 'Normal'){throw 'UIA_RESTORE_STATE_INVALID'}
  $rw=[Diagnostics.Stopwatch]::StartNew(); $draw=$null
   while($rw.Elapsed.TotalSeconds -lt 12){
    $draw=Invoke-PreviewJS '({received:window.__F310.firstFreshReceiveAt,at:window.__F310.firstFreshDrawAt,start:window.__F310.resumeStartAt,ids:window.__F310.resumedFrameIds,boundary:window.__F310.visibleBoundaryId})'
    if($draw.start -eq $boundary.startedAt -and $null -ne $draw.received -and [double]::IsFinite([double]$draw.received)){
     $resumeTrace.firstReceiveAfterBoundaryMs=[double]$draw.received-[double]$boundary.startedAt
    }
    if($null -ne $draw.at -and [double]::IsFinite([double]$draw.at)){break}
    Start-Sleep -Milliseconds 100
   }
  if($null -eq $draw.at -or $null -eq $draw.start -or [double]$draw.start -ne [double]$boundary.startedAt){throw 'FRESH_DRAW_TIMEOUT_OR_BOUNDARY_MISMATCH'}
   $lat=[double]$draw.at-[double]$draw.start
   if([double]::IsFinite($lat)){$resumeTrace.firstDrawAfterBoundaryMs=$lat}
    $resumeLatencyValid=[double]::IsFinite($lat) -and $lat -ge 0 -and $lat -le $previewResumeLimitMs
    if($resumeDiagnostic -or !$resumeLatencyValid){
    $resumeTrace.ipc=Invoke-PreviewJS 'window.__F310.readResumeIpc()'
   }
   if(!$resumeLatencyValid){throw 'FRESH_DRAW_LATENCY_INVALID'}
  if($clock.Elapsed.TotalSeconds -ge $nextDeadline){throw 'INCOMPLETE_CYCLE_SLOT_MISSED'}
  $freshIds=@($draw.ids|Where-Object {$null -ne $_ -and [long]$_ -gt [long]$boundary.boundaryId}|Select-Object -Unique)
   if([long]$draw.boundary -ne [long]$boundary.boundaryId -or !$freshIds.Count){throw 'FRESH_FRAME_ID_INVALID'}
   $fpsNow=Invoke-PreviewJS '({count:window.__F310.uniqueDrawCount,at:performance.now()})'
   $fpsCount=[double]$fpsNow.count; $fpsAt=[double]$fpsNow.at
   if(-not [double]::IsFinite($fpsCount)-or -not [double]::IsFinite($fpsAt)){throw 'FPS_BASE_INVALID'}
   $fpsBase=@{count=$fpsCount;at=$fpsAt;cycle=$n}
  $state=$script:window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Current.WindowVisualState
  if([string]$state -ne 'Normal'){throw 'UIA_NOT_NORMAL'}
  $cycleRoot=Get-Root
   $metrics.cycles+=@{cycle=$n;rootPid=$cycleRoot.Id;rootPath=$cycleRoot.Path;rootStartUtc=$cycleRoot.StartTime.ToUniversalTime().ToString('o');boundary=[long]$boundary.boundaryId;firstFreshFrameId=[long]$freshIds[0];latencyMs=$lat;resumeTiming=$resumeTrace;postBoundaryDistinctIds=$freshIds.Count;quiescence=@{visibility=$qData.visibility;stableDurationMs=$qData.stableDurationMs;stable=$qData.stable;uiaState=$qData.uiaState};minimizeState=$script:metrics.uiTransition_minimize.stateAtWaitEnd;restoreState=$script:metrics.uiTransition_restore.stateAtWaitEnd}
     if(!$resumeDiagnostic -or $n%10 -eq 0){
     if($AdbTransport -eq 'Usb'){
      Assert-Lt302WifiRoute $androidDevice.Serial $phoneRoute
      Assert-Lt302WifiMediaConnection $phoneRoute $pair.effectivePort
     }
      $p=Get-Root;$metrics.checkpoints+=@{cycle=$n;workingSetBytes=[long]$p.WorkingSet64;privateBytes=[long]$p.PrivateMemorySize64;handles=[int]$p.HandleCount;elapsedSeconds=$clock.Elapsed.TotalSeconds;csvWorkingSetMb=([double]$p.WorkingSet64/1MB);csvHandles=[int]$p.HandleCount};Assert-NoNewErrors ("cycle-$n")
    }
   Add-PhoneTemperatureIfDue
  if($clock.Elapsed.TotalSeconds -ge $nextDeadline){throw 'INCOMPLETE_CYCLE_SLOT_MISSED'}
  Stage "cycle-$n-complete"
  }
    if($metrics.cycles.Count -ne $cycleCount){throw 'CYCLE_COUNT_MISMATCH'}
    if(!$resumeDiagnostic -and $metrics.checkpoints.Count -ne $requiredCycles){throw 'CHECKPOINT_COUNT_MISMATCH'}
  $metrics.completedCycleCount=$metrics.cycles.Count
  $nextDwellBeat=$clock.Elapsed.TotalSeconds+30
   while($clock.Elapsed.TotalSeconds -lt $measurementSeconds){Check-Deadline;Add-PhoneTemperatureIfDue;if($clock.Elapsed.TotalSeconds -ge $nextDwellBeat){Stage ("final-dwell elapsed={0}s" -f [int]$clock.Elapsed.TotalSeconds);$nextDwellBeat+=30};Start-Sleep -Milliseconds 250}
   Add-PhoneTemperatureIfDue
  $fpsNow=Invoke-PreviewJS '({count:window.__F310.uniqueDrawCount,at:performance.now()})'
  $countNow=[double]$fpsNow.count; $timeNow=[double]$fpsNow.at
  if(-not [double]::IsFinite($countNow)-or -not [double]::IsFinite($timeNow)-or $countNow -lt $fpsBase.count -or $timeNow -le $fpsBase.at){throw 'FPS_FINAL_INVALID'}
  $frames=$countNow-$fpsBase.count; $seconds=($timeNow-$fpsBase.at)/1000
  if($frames -le 0 -or $seconds -le 0){throw 'FPS_FINAL_SEGMENT_EMPTY'}
   $fpsSegments.Add(@{fromCycle=$fpsBase.cycle;toCycle='final';uniqueFrames=$frames;activeSeconds=$seconds;fps=$frames/$seconds})
    if($fpsSegments.Count -ne $cycleCount){throw 'FPS_SEGMENT_COUNT_MISMATCH'}
  $finalSegment=$fpsSegments[$fpsSegments.Count-1]
   if([int]$finalSegment.fromCycle -ne $cycleCount -or [string]$finalSegment.toCycle -cne 'final' -or
     -not [double]::IsFinite([double]$finalSegment.activeSeconds) -or
     [double]$finalSegment.activeSeconds -lt ($slotSeconds-6) -or
     [double]$finalSegment.activeSeconds -gt ($slotSeconds+4)){throw 'FPS_FINAL_WINDOW_INVALID'}
  foreach($segment in $fpsSegments){
   $segmentFrames=0.0; $segmentSeconds=0.0
   if(![double]::TryParse([string]$segment.uniqueFrames,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$segmentFrames) -or
    -not [double]::IsFinite($segmentFrames) -or $segmentFrames -le 0 -or $segmentFrames -ne [math]::Truncate($segmentFrames) -or
    ![double]::TryParse([string]$segment.activeSeconds,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$segmentSeconds) -or
    -not [double]::IsFinite($segmentSeconds) -or $segmentSeconds -le 0){throw 'FPS_SEGMENT_INVALID'}
   if([double]$segment.fromCycle -ne [math]::Truncate([double]$segment.fromCycle) -or
    ($segment.toCycle -isnot [string] -and [double]$segment.toCycle -ne [math]::Truncate([double]$segment.toCycle))){throw 'FPS_SEGMENT_CYCLE_INVALID'}
  }
  $activeSeconds=0.0; $totalFrames=0.0
  foreach($segment in $fpsSegments){$activeSeconds += [double]$segment.activeSeconds; $totalFrames += [double]$segment.uniqueFrames}
  $fpsAverage=$totalFrames/$activeSeconds
   $metrics.fpsSegments=$fpsSegments.ToArray(); $metrics.fpsActiveAverage=$fpsAverage; $metrics.fpsTotalUniqueFrames=$totalFrames; $metrics.fpsTotalActiveSeconds=$activeSeconds
   if(!$resumeDiagnostic -and $temperatureSamples[-1].elapsedSeconds -lt $measurementSeconds){
    Add-PhoneTemperatureSample 'final'
   }
   $end=Get-Root; $metrics.final=@{workingSetBytes=[long]$end.WorkingSet64;privateBytes=[long]$end.PrivateMemorySize64;handles=[int]$end.HandleCount;elapsedSeconds=$clock.Elapsed.TotalSeconds}
 if($clock.Elapsed.TotalSeconds -lt $measurementSeconds){throw 'MEASUREMENT_WINDOW_INCOMPLETE'}
 $delta=($end.WorkingSet64-$baselineWs)/1MB; $rate=$delta/($clock.Elapsed.TotalSeconds/3600)
  $metrics.rootWorkingSetGrowthMbPerHour=$rate
  $handleVariances=foreach($s in @($metrics.checkpoints)+@($metrics.final)){
   [math]::Abs(($s.handles-$baselineHandles)/[double]$baselineHandles)*100
  }
  $metrics.rootMaxHandleVariancePercent=($handleVariances|Measure-Object -Maximum).Maximum
    if(!$resumeDiagnostic){
     $samplerExited=$sampler.WaitForExit(30000)
     $metrics.samplerExitUtc=[DateTime]::UtcNow.ToString('o')
     if(!$samplerExited -or !(Test-Path $csv) -or !(Test-Path $samplerMetricsPath)){throw 'SOAK_SAMPLER_FAILED'}
     $metrics.samplerExitCode=[int]$sampler.ExitCode
    }
  $metrics.runtimeStartup=Get-RuntimeStartupMetrics $runtime
  if(!$metrics.runtimeStartup.diagnosticReportValid){throw 'RUNTIME_DIAGNOSTIC_REPORT_INVALID'}
  if($runtime.HasExited){throw 'APP_EXITED'}
  $phoneTail=[Diagnostics.Stopwatch]::StartNew(); $phoneTailBeat=30
  while(!$androidTest.HasExited -and $phoneTail.Elapsed.TotalSeconds -lt 180){
   Check-Deadline; Add-PhoneTemperatureIfDue
   if($phoneTail.Elapsed.TotalSeconds -ge $phoneTailBeat){Stage ("android-stream-tail elapsed={0}s" -f [int]$phoneTail.Elapsed.TotalSeconds);$phoneTailBeat+=30}
   Start-Sleep -Milliseconds 500
  }
  if(!$androidTest.HasExited){throw 'ANDROID_STREAM_TEST_DID_NOT_FINISH'}
   if($androidTest.ExitCode -ne 0){throw 'ANDROID_STREAM_TEST_FAILED'}
   $captureTask=$runtimeStreams[$androidTest.Id].stdout
   if(-not $captureTask.Wait(5000) -or -not $instrumentationCapture.Success -or $instrumentationCapture.Failed){
    throw 'ANDROID_INSTRUMENTATION_RESULT_INVALID'
   }
   Stop-Lt302AndroidLogMonitor
   Assert-NoNewErrors 'final'
   if($resumeDiagnostic){
     $metrics.coverage=@{status='RESUME_DIAGNOSTIC';uncoveredCriteria=@("${requiredCycles}_cycles","${samplerMinutes}_minute_measurement")}
   }else{
  if($temperatureSamples.Count -lt $samplerMinutes){throw 'PHONE_TEMPERATURE_SAMPLE_COUNT_INSUFFICIENT'}
  $tempGaps=@(); for($i=1;$i -lt $temperatureSamples.Count;$i++){$tempGaps+=([double]$temperatureSamples[$i].elapsedSeconds-[double]$temperatureSamples[$i-1].elapsedSeconds)}
  $maxTempGap=($tempGaps|Measure-Object -Maximum).Maximum
  $temperatureSpan=[double]$temperatureSamples[-1].elapsedSeconds-[double]$temperatureSamples[0].elapsedSeconds
  $temperatureTail=$clock.Elapsed.TotalSeconds-[double]$temperatureSamples[-1].elapsedSeconds
  if([double]$temperatureSamples[0].elapsedSeconds -gt 20 -or
   [double]$temperatureSamples[-1].elapsedSeconds -lt $measurementSeconds -or
   $temperatureSpan -lt ($measurementSeconds-20) -or $maxTempGap -gt 90 -or $temperatureTail -gt 90){throw 'PHONE_TEMPERATURE_COVERAGE_INCOMPLETE'}
      $metrics.phoneStream=@{instrumentationExitCode=[int]$androidTest.ExitCode;streamConnectedForHold=$true;connectionStateAssertionCadence='monotonic start-to-start <=1.05s, inclusive final assertion';holdMilliseconds=$streamHoldMs;androidAppErrorLevels=@('E','F');zeroObservedAndroidEFAfterMarker=$true;androidLogcatLossless=$false;androidAppErrorObservationSource='host streaming parser; bounded line/byte/record/time and loss-indicator checks; independent heartbeat stale >8s fails; no universal Logcat losslessness claim';temperatureSource='adb dumpsys battery temperature';temperatureUnit='Celsius';temperatureSamples=$temperatureSamples.Count;temperatureSpanSeconds=$temperatureSpan;temperatureMaxGapSeconds=$maxTempGap;temperatureTailSeconds=$temperatureTail;maxBatteryTemperatureC=($temperatureSamples|Measure-Object -Property batteryTemperatureC -Maximum).Maximum;healthCodes=@($temperatureSamples|ForEach-Object {[int]$_.healthCode}|Sort-Object -Unique);desktopFrameProgressAtSamples='both lastReceivedId and uniqueDrawCount advanced strictly at every sample'}
  $metrics.errorCounter.finalErrorEvents=Read-ErrorCounter
  $metrics.errorCounter.newErrorEvents=[long]$metrics.errorCounter.finalErrorEvents-[long]$errorBaseline
   $metrics.errorCounter.observations=$errorObservations
   $metrics.errorCounter.frontendFinal=$script:frontendErrorLatest
    if($metrics.errorCounter.newErrorEvents -ne 0){throw 'NEW_RUST_LOG_ERROR_EVENTS'}
    # Judge performance after the sampler, Android instrumentation, and monitor have finished.
     if($rate -gt 20){throw 'ROOT_MEMORY_GROWTH_RATE_EXCEEDED'}
    if($metrics.rootMaxHandleVariancePercent -gt 5){throw 'ROOT_HANDLE_VARIANCE_EXCEEDED'}
    if($sampler.ExitCode -ne 0){throw 'SOAK_SAMPLER_FAILED'}
     $metrics.sampler=Assert-Lt302SoakEvidence -CsvPath $csv -MetadataPath $samplerMetricsPath `
       -SamplerExitCode $sampler.ExitCode -SamplerMinutes $samplerMinutes -RunStartedUtc $started -BaselineHandles $baselineHandles `
       -WorkingSetNetDeltaMb $delta -WorkingSetRateMbPerHour $rate -WarmupMinutes 0
     if($fpsAverage -lt 29.5){throw 'ACTIVE_PREVIEW_FPS_BELOW_29_5'}
      $metrics.coverage=@{status='COMPLETE';uncoveredCriteria=@();completedCriteria=@('preview_cycles','active_preview_fps','root_memory','root_handles','zero_new_rust_log_errors','zero_new_frontend_error_events','zero_observed_android_EF_records_after_marker_with_loss_checks','android_real_stream','mobile_temperature_under_load','no_thermal_shutdown_observed');androidLogcatLossless=$false}
    }
    }
  $failure='NONE'; $result='PASS'
 } catch {
   $candidate=[string]$_.Exception.Message
   $failure=if($candidate -match '^[A-Z][A-Z0-9_]{0,95}$'){$candidate}else{'UNCLASSIFIED_FAILURE'}
   $metrics.failureLocation=@{script=[IO.Path]::GetFileName([string]$_.InvocationInfo.ScriptName);line=$_.InvocationInfo.ScriptLineNumber;exceptionType=$_.Exception.GetType().Name}
  Stage "INCOMPLETE $failure"
     } finally {
    if($script:androidMonitorRequired -and !$metrics.androidLogMonitor){
     try{Stop-Lt302AndroidLogMonitor}catch{$script:androidMonitorCleanupFailed=$true;$cleanupFailure='ANDROID_LOG_MONITOR_CLEANUP_FAILED';$result='INCOMPLETE'}
    }
    if($script:androidMonitorRequired -and $metrics.androidLogMonitor -and
      ($metrics.androidLogMonitor.monitorHealthy -ne $true -or
       $metrics.androidLogMonitor.cleanupAck -ne $true -or
       $metrics.androidLogMonitor.wrapperAck -ne $true)){
      $script:androidMonitorCleanupFailed=$true;$cleanupFailure='ANDROID_LOG_MONITOR_CLEANUP_FAILED';$result='INCOMPLETE'
    }
   try{if($pairingBroker){$pairingBroker.Dispose();$pairingBroker=$null}}catch{$cleanupFailure='PAIRING_BROKER_CLEANUP_FAILED';$result='INCOMPLETE'}
    try{if($job){if(!$job.TerminateAndWait(10000)){throw 'JOB_DRAIN_TIMEOUT'};if($job.ActiveProcessCount -ne 0){throw 'JOB_ACTIVE_PROCESSES_REMAIN'}}}catch{$cleanupFailure='JOB_TERMINATION_FAILED';$result='INCOMPLETE';if(!$failure){$failure='CLEANUP_FAILED'}}
      if($androidTestStarted){
      try{
       # Let instrumentation observe the desktop disconnect and run its own finally.
       # Only an instrumentation process that fails to exit naturally is force-stopped.
       $instrumentationExited=$false
       if($androidTest){
        if(!$androidTest.HasExited){$instrumentationExited=$androidTest.WaitForExit(15000)}else{$instrumentationExited=$true}
       }
       $instrumentationForcedStop=$false
       if(!$instrumentationExited){
        [void](Invoke-Lt302AdbPrivate -Arguments @('-s',$androidDevice.Serial,'shell','am','force-stop','com.localcamera.app.test') -TimeoutSeconds 15)
        [void](Invoke-Lt302AdbPrivate -Arguments @('-s',$androidDevice.Serial,'shell','am','force-stop','com.localcamera.app') -TimeoutSeconds 15)
        $instrumentationForcedStop=$true
        if($androidTest -and !$androidTest.HasExited){[void]$androidTest.WaitForExit(5000)}
        $cleanupFailure='ANDROID_CLEANUP_FORCED_STOP';$result='INCOMPLETE'
       }
       $postAndroid=Test-Lt302AndroidPackages -Serial $androidDevice.Serial
       if($postAndroid.PreexistingProcess){
        # No package process existed at preflight; these package-scoped stops are ours only.
        [void](Invoke-Lt302AdbPrivate -Arguments @('-s',$androidDevice.Serial,'shell','am','force-stop','com.localcamera.app.test') -TimeoutSeconds 15)
        [void](Invoke-Lt302AdbPrivate -Arguments @('-s',$androidDevice.Serial,'shell','am','force-stop','com.localcamera.app') -TimeoutSeconds 15)
        $postAndroid=Test-Lt302AndroidPackages -Serial $androidDevice.Serial
        if($postAndroid.PreexistingProcess){throw 'ANDROID_PROCESS_REMAINS'}
       }
       if($instrumentationForcedStop -and $androidTest -and !$androidTest.HasExited){throw 'ANDROID_INSTRUMENTATION_RESIDUAL_AFTER_FORCE_STOP'}
       $metrics.androidCleanup=@{testAndAppProcessesStopped=(!$postAndroid.PreexistingProcess);instrumentationExited=[bool]($androidTest -and $androidTest.HasExited);testPairingCleanupSucceeded=($androidTest -and $androidTest.HasExited -and $androidTest.ExitCode -eq 0);forcedStop=$instrumentationForcedStop}
     }catch{$cleanupFailure='ANDROID_CLEANUP_FAILED';$result='INCOMPLETE'}
    }
   $runtimeDead=$false
   try{if($null -eq $waiter){$runtimeDead=$true}else{if(!$waiter.HasExited){[void]$waiter.WaitForExit(5000)};$runtimeDead=$waiter.HasExited}}catch{$runtimeDead=$false}
   foreach($p in $owned){try{if(!$p.HasExited){$p.Kill()};if(!$p.WaitForExit(5000) -or !$p.HasExited){throw 'OWNED_PROCESS_DRAIN_TIMEOUT'}}catch{$cleanupFailure='OWNED_PROCESS_DRAIN_FAILED';$result='INCOMPLETE'}}
   if($gateReserved -and $runtimeDead){try{if(Test-Path $gatePath){Remove-Item $gatePath -Force};$gateReserved=$false}catch{$cleanupFailure='RUNTIME_GATE_CLEANUP_FAILED';$result='INCOMPLETE'}}
   elseif($gateReserved){$cleanupFailure='RUNTIME_WAITER_RESIDUAL_GATE_RETAINED';$result='INCOMPLETE'}
   foreach($id in @($runtimeStreams.Keys)){
  $tasks=$runtimeStreams[$id]; $ok=$true
  foreach($task in @($tasks.stdout,$tasks.stderr)){try{if(!$task.Wait(5000) -or $task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion){$ok=$false}}catch{$ok=$false}}
  $metrics.streamTasks[$id]=@{stdout=if($tasks.stdout.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion){'RanToCompletion'}else{'Incomplete'};stderr=if($tasks.stderr.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion){'RanToCompletion'}else{'Incomplete'}}
  if(!$ok){$cleanupFailure='RUNTIME_STREAM_DRAIN_FAILED';$result='INCOMPLETE'}
  }
    if($instrumentationCapture){
     $metrics.androidInstrumentation=@{success=$instrumentationCapture.Success;failed=$instrumentationCapture.Failed;failure=$instrumentationCapture.Failure;handshakeStep=$instrumentationCapture.HandshakeStep;handshakeError=$instrumentationCapture.HandshakeError;controls=@($instrumentationCapture.Controls)}
     if($nonSdkTrace){$metrics.nonSdkCaller=$instrumentationCapture.NonSdkCaller}
    }
   if($runtimeDead -and (!$job -or $job.ActiveProcessCount -eq 0) -and $isolatedAppData -and (Test-Path $isolatedAppData)){try{Remove-Item -LiteralPath $isolatedAppData -Recurse -Force;if(Test-Path $isolatedAppData){throw 'ISOLATED_APPDATA_REMAINS'}}catch{$cleanupFailure='ISOLATED_APPDATA_CLEANUP_FAILED';$result='INCOMPLETE'}}elseif($isolatedAppData -and (Test-Path $isolatedAppData)){$cleanupFailure='ISOLATED_APPDATA_RUNTIME_RESIDUAL';$result='INCOMPLETE'}
   foreach($p in $owned){try{$p.StandardOutput.Dispose();$p.StandardError.Dispose();$p.Dispose()}catch{$cleanupFailure='OWNED_PROCESS_DISPOSE_FAILED';$result='INCOMPLETE'}}
   try{if($job){$job.Dispose()}}catch{$cleanupFailure='JOB_DISPOSE_FAILED';$result='INCOMPLETE'}
 foreach($d in @($runtimeDiagnosticPath,"$runtimeDiagnosticPath.tmp")){try{if(Test-Path $d){Remove-Item $d -Force}}catch{$cleanupFailure='DIAGNOSTIC_CLEANUP_FAILED';$result='INCOMPLETE'}}
    if($cleanupFailure){if(!$failure){$failure=$cleanupFailure};$result='INCOMPLETE'}
    if($cleanupFailure -and $metrics.coverage -and $metrics.coverage.status -eq 'COMPLETE'){
     $metrics.coverage.status='INCOMPLETE'
     $metrics.coverage.uncoveredCriteria=@($metrics.coverage.uncoveredCriteria)+@('cleanup')
     $metrics.coverage.completedCriteria=@($metrics.coverage.completedCriteria|Where-Object {$_ -ne 'cleanup'})
    }
  try{Save-Evidence}catch{$cleanupFailure='EVIDENCE_WRITE_FAILED';$result='INCOMPLETE';$failure='EVIDENCE_WRITE_FAILED'}
}
if($result -eq 'PASS'){exit 0};exit 1
