 function Stage([string]$s) {
  $last.Restart()
  $line = '{0:o} {1}' -f [DateTime]::UtcNow, $s
  if ($s -cmatch '^(?:android-and-desktop-bootstrap|awaiting-approval|awaiting-real-preview|usb-control-wifi-preview-verified|cycle-[0-9]{1,3}-(?:start|complete)|(?:release-startup|final-dwell|android-stream-tail|preview-smoke) elapsed=[0-9]{1,4}s|INCOMPLETE [A-Z][A-Z0-9_]{0,95})$') {
   [IO.File]::AppendAllText((Join-Path $run 'progress.log'), $line + [Environment]::NewLine)
  }
  Write-Output $line
 }
 function Assert-Lt302MonitorTransport {
  param([AllowNull()][string]$TransportSerial,[AllowNull()][string]$DeviceSerial)
  if([string]::IsNullOrWhiteSpace($TransportSerial)){throw 'ANDROID_LOG_MONITOR_TRANSPORT_MISSING'}
  if($TransportSerial -match '[\s\x00-\x1f\x7f]' -or [string]::IsNullOrWhiteSpace($DeviceSerial) -or
     $DeviceSerial -match '[\s\x00-\x1f\x7f]'){throw 'ANDROID_LOG_MONITOR_TRANSPORT_INVALID'}
  if(-not [string]::Equals($TransportSerial,$DeviceSerial,[StringComparison]::Ordinal)){
   throw 'ANDROID_LOG_MONITOR_TRANSPORT_MISMATCH'
  }
 }
function Check-Deadline {
  if($hardClock.Elapsed.TotalSeconds -ge $HardTimeoutSeconds){throw 'HARD_TIMEOUT'}
  if($last.Elapsed.TotalSeconds -ge $IdleTimeoutSeconds){throw 'IDLE_TIMEOUT'}
  if($script:androidMonitorRequired){Assert-Lt302AndroidLogMonitor}
 }
 function Get-Lt302AndroidLogStatus {
   if([string]::IsNullOrWhiteSpace($monitorControlPath)-or [string]::IsNullOrWhiteSpace($monitorStatusPath)){
    throw 'ANDROID_LOG_MONITOR_STATUS_MISSING'
   }
   $stream=$null; $reader=$null
   # The monitor replaces the file while we read it. Match the wrapper's bounded retry.
   for($attempt=1; $attempt -le 8; $attempt++){
    try{
     $stream=[IO.File]::Open($monitorStatusPath,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
     break
    }catch{
     $cause=$_.Exception.GetBaseException()
     $missing=$cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]
     $sharingViolation=$cause -is [IO.IOException] -and $cause.HResult -eq -2147024864
     if(!$missing -and !$sharingViolation){throw 'ANDROID_LOG_MONITOR_STATUS_INVALID'}
     if($attempt -eq 8){
      if($missing){throw 'ANDROID_LOG_MONITOR_STATUS_MISSING'}
      throw 'ANDROID_LOG_MONITOR_STATUS_INVALID'
     }
     Start-Sleep -Milliseconds 5
    }
   }
   try{
    if($stream.Length -gt 4096){throw 'ANDROID_LOG_MONITOR_STATUS_LIMIT'}
    $reader=[IO.StreamReader]::new($stream)
    $s=ConvertFrom-Json -InputObject $reader.ReadToEnd() -ErrorAction Stop
   }catch{
    if($_.Exception.Message -ceq 'ANDROID_LOG_MONITOR_STATUS_LIMIT'){throw}
    throw 'ANDROID_LOG_MONITOR_STATUS_INVALID'
   }finally{
    if($reader){$reader.Dispose()}elseif($stream){$stream.Dispose()}
   }
  $actual=@($s.PSObject.Properties.Name|Sort-Object)
  if(($actual -join ',') -cne (($monitorStatusFields|Sort-Object)-join ',')){throw 'ANDROID_LOG_MONITOR_STATUS_SHAPE_INVALID'}
  foreach($flag in @('markerSeen','monitorHealthy','finished','cleanupAck','wrapperAck')){if($s.$flag -isnot [bool]){throw 'ANDROID_LOG_MONITOR_STATUS_TYPE_INVALID'}}
  if($s.sequence -isnot [ValueType] -or $s.sequence -is [bool] -or [long]$s.sequence -lt 1 -or [long]$s.sequence -gt 2000000){throw 'ANDROID_LOG_MONITOR_SEQUENCE_INVALID'}
  $sequence=[long]$s.sequence
  if($sequence -lt $script:monitorLastSequence){throw 'ANDROID_LOG_MONITOR_SEQUENCE_REGRESSED'}
  if($sequence -gt $script:monitorLastSequence){$script:monitorLastSequence=$sequence;$script:monitorSequenceChangedUtc=[DateTime]::UtcNow}
  elseif(-not $s.finished -and ([DateTime]::UtcNow-$script:monitorSequenceChangedUtc).TotalSeconds -gt 8){throw 'ANDROID_LOG_MONITOR_STATUS_STALE'}
   if($s.errorCount -isnot [ValueType] -or $s.errorCount -is [bool] -or [long]$s.errorCount -lt 0 -or [long]$s.errorCount -gt 1000000){throw 'ANDROID_LOG_MONITOR_ERROR_COUNT_INVALID'}
   $allowedErrorCategories=@('','fatal','hidden_api','camera','codec','webview','runtime','other')
    if($s.firstErrorCategory -isnot [string] -or $s.firstErrorCategory -cnotin $allowedErrorCategories -or
       $s.firstErrorElapsedMs -isnot [ValueType] -or $s.firstErrorElapsedMs -is [bool]){throw 'ANDROID_LOG_MONITOR_FIRST_ERROR_INVALID'}
    $firstErrorElapsedNumber=0.0
    if(-not [double]::TryParse([string]$s.firstErrorElapsedMs,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$firstErrorElapsedNumber) -or
       -not [double]::IsFinite($firstErrorElapsedNumber) -or
       $firstErrorElapsedNumber -ne [math]::Truncate($firstErrorElapsedNumber)){throw 'ANDROID_LOG_MONITOR_FIRST_ERROR_INVALID'}
    if(([long]$s.errorCount -eq 0 -and ($s.firstErrorCategory -cne '' -or $firstErrorElapsedNumber -ne -1)) -or
       ([long]$s.errorCount -gt 0 -and ($s.firstErrorCategory -ceq '' -or $firstErrorElapsedNumber -lt 0 -or $firstErrorElapsedNumber -gt 900000))){throw 'ANDROID_LOG_MONITOR_FIRST_ERROR_INVALID'}
  $allowedMonitorFailures=@('','byte-limit','line-limit','record-limit','logcat-stream-ended','logcat-loss-indicator','ambiguous-error-record','ambiguous-logcat-line','ambiguous-error-pid','marker-malformed-or-wrong-priority','marker-ambiguous','marker-missing','stderr-byte-limit','stderr-line-limit','stderr-unexpected','stderr-truncated-line','monitor-incomplete','wrapper-ack-invalid')
  if($s.heartbeatUtcTicks -isnot [ValueType] -or $s.heartbeatUtcTicks -is [bool] -or
    $s.lastRecordUtcTicks -isnot [ValueType] -or $s.lastRecordUtcTicks -is [bool] -or
    $s.failure -isnot [string] -or $s.failure -notin $allowedMonitorFailures){throw 'ANDROID_LOG_MONITOR_STATUS_TYPE_INVALID'}
  if([long]$s.heartbeatUtcTicks -lt 0 -or [long]$s.heartbeatUtcTicks -gt [DateTime]::MaxValue.Ticks -or
    [long]$s.lastRecordUtcTicks -lt 0 -or [long]$s.lastRecordUtcTicks -gt [DateTime]::MaxValue.Ticks){throw 'ANDROID_LOG_MONITOR_TIMESTAMP_INVALID'}
  $heartbeat=[DateTime]::new([long]$s.heartbeatUtcTicks,[DateTimeKind]::Utc)
  if(!$s.finished -and ([DateTime]::UtcNow-$heartbeat).TotalSeconds -gt 8){throw 'ANDROID_LOG_MONITOR_HEARTBEAT_STALE'}
  if($s.monitorHealthy -ne $true){throw 'ANDROID_LOG_MONITOR_UNHEALTHY'}
  return $s
 }
 function Assert-Lt302AndroidLogMonitor {
  $s=Get-Lt302AndroidLogStatus
  if($s.markerSeen -ne $true){throw 'ANDROID_LOG_MARKER_MISSING'}
   if([long]$s.errorCount -ne 0){
     if(!$controlsSmoke -and !$nonSdkTrace){throw 'ANDROID_APP_EF_LOGS_OBSERVED'}
    # In touch diagnostics, let the app keep running so the test cannot
    # cause the closure it is looking for. Final monitor validation still fails.
    if(!$metrics.touchErrorObserved){
     $metrics.touchErrorObserved=@{elapsedSeconds=$clock.Elapsed.TotalSeconds;errorCount=[long]$s.errorCount}
    }
   }
  if($s.finished -eq $true){throw 'ANDROID_LOG_MONITOR_FINISHED_EARLY'}
 }
 function Stop-Lt302AndroidLogMonitor {
  [IO.File]::WriteAllText($monitorControlPath,'STOP',[Text.Encoding]::ASCII)
  $wait=[Diagnostics.Stopwatch]::StartNew()
  while($wait.Elapsed.TotalSeconds -lt 7){
   if(Test-Path -LiteralPath $monitorStatusPath){
    try{$s=Get-Lt302AndroidLogStatus}catch{$s=$null}
    if($s -and $s.finished -eq $true -and $s.wrapperAck -eq $true -and $s.cleanupAck -eq $true){
      $metrics.androidLogMonitor=@{markerSeen=([bool]$s.markerSeen);errorCount=[long]$s.errorCount;firstErrorCategory=[string]$s.firstErrorCategory;firstErrorElapsedMs=[long]$s.firstErrorElapsedMs;monitorHealthy=([bool]$s.monitorHealthy);finished=([bool]$s.finished);cleanupAck=([bool]$s.cleanupAck);wrapperAck=([bool]$s.wrapperAck);sequence=[long]$s.sequence;lossModel='bounded observed Logcat stream; no lossless guarantee'}
      if($s.monitorHealthy -ne $true){
      $script:androidMonitorCleanupFailed=$true
      throw 'ANDROID_LOG_MONITOR_FINALIZATION_FAILED'
     }
     if($s.markerSeen -ne $true){throw 'ANDROID_LOG_MARKER_MISSING'}
     if([long]$s.errorCount -ne 0){throw 'ANDROID_APP_EF_LOGS_OBSERVED'}
     return
    }
   }
   Start-Sleep -Milliseconds 50
  }
  throw 'ANDROID_LOG_MONITOR_ACK_TIMEOUT'
 }
function Get-Root {
 $p=Get-Process -Id $rootPid -ErrorAction Stop
 if($p.Path -ne $rootPath -or $p.StartTime.ToUniversalTime().ToString('o') -ne $rootStart){throw 'ROOT_IDENTITY_CHANGED'}
 $named=@(Get-Process desktop -ErrorAction SilentlyContinue)
 if($named.Count -ne 1 -or $named[0].Id -ne $rootPid){throw 'DESKTOP_NAME_COLLISION'}
 return $p
}
 function Read-ErrorCounter {
  $snapshot=Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_error_instrumentation').then(x=>({status:x.status,errorEvents:x.errorEvents}))"
 $count=0.0
 if(!$snapshot -or $snapshot.status -cne 'active' -or $snapshot.errorEvents -isnot [ValueType] -or
  $snapshot.errorEvents -is [bool] -or ![double]::TryParse([string]$snapshot.errorEvents,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$count) -or
  ![double]::IsFinite($count) -or $count -lt 0 -or $count -ne [math]::Truncate($count)){throw 'ERROR_COUNTER_INACTIVE_OR_INVALID'}
  return [long]$count
  }
  function Read-FrontendErrorSnapshot {
   try{$snapshot=Invoke-PreviewJS 'window.__LOCAL_CAMERA_ERROR_OBSERVER__?.snapshot?.() ?? null'}catch{throw 'FRONTEND_ERROR_OBSERVER_EVALUATION_FAILED'}
  $expected=@('consoleErrorCount','status','unhandledRejectionCount','windowErrorCount')
  if($null -eq $snapshot -or $null -eq $snapshot.PSObject -or
   (@($snapshot.PSObject.Properties.Name|Sort-Object) -join ',') -cne ($expected -join ',')){throw 'FRONTEND_ERROR_OBSERVER_INVALID'}
  if($snapshot.status -isnot [string] -or $snapshot.status -cne 'active'){throw 'FRONTEND_ERROR_OBSERVER_INACTIVE'}
  $counts=[ordered]@{}
  foreach($name in @('consoleErrorCount','windowErrorCount','unhandledRejectionCount')){
   $value=$snapshot.$name; $number=0.0
   if($value -isnot [ValueType] -or $value -is [bool] -or
    ![double]::TryParse([string]$value,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$number) -or
    ![double]::IsFinite($number) -or $number -lt 0 -or $number -ne [math]::Truncate($number)){throw 'FRONTEND_ERROR_OBSERVER_INVALID'}
   $counts[$name]=[long]$number
  }
  return [pscustomobject]@{status='active';consoleErrorCount=$counts.consoleErrorCount;windowErrorCount=$counts.windowErrorCount;unhandledRejectionCount=$counts.unhandledRejectionCount}
 }
 function Assert-NoNewErrors([string]$Checkpoint) {
  $count=Read-ErrorCounter
  if($count -lt $errorBaseline){throw 'ERROR_COUNTER_REGRESSED'}
   if($count -gt $errorBaseline){throw 'NEW_RUST_LOG_ERROR_EVENTS'}
  $frontend=Read-FrontendErrorSnapshot
  $script:frontendErrorLatest=$frontend
  if($Checkpoint -ceq 'baseline'){$script:frontendErrorBaseline=$frontend}
  elseif($null -eq $script:frontendErrorBaseline){throw 'FRONTEND_ERROR_BASELINE_MISSING'}
  else{
   foreach($name in @('consoleErrorCount','windowErrorCount','unhandledRejectionCount')){
    if([long]$frontend.$name -lt [long]$script:frontendErrorBaseline.$name){throw 'FRONTEND_ERROR_COUNTER_REGRESSED'}
    if([long]$frontend.$name -gt [long]$script:frontendErrorBaseline.$name){throw 'NEW_FRONTEND_ERROR_EVENTS'}
   }
  }
  $errorObservations.Add(@{checkpoint=$Checkpoint;elapsedSeconds=$clock.Elapsed.TotalSeconds;errorEvents=$count;frontend=$frontend})
 }
 function Add-PhoneTemperatureSample([string]$Reason) {
  Check-Deadline
  if(!$androidTest -or $androidTest.HasExited){throw 'ANDROID_STREAM_TEST_EXITED_DURING_TEMPERATURE_SAMPLE'}
   $battery=Get-Lt302BatterySample -Serial $androidDevice.Serial
  if(!$androidTest -or $androidTest.HasExited){throw 'ANDROID_STREAM_TEST_EXITED_DURING_TEMPERATURE_SAMPLE'}
  if([int]$battery.HealthCode -eq 3){throw 'PHONE_BATTERY_OVERHEAT'}
   $preview=Invoke-PreviewJS '({received:Number(window.__F310.lastReceivedId),draws:Number(window.__F310.uniqueDrawCount),callbacks:window.__F310.trackedCallbacks,server:window.__F310.serverStats})'
  if(!$androidTest -or $androidTest.HasExited){throw 'ANDROID_STREAM_TEST_EXITED_DURING_TEMPERATURE_SAMPLE'}
  $received=[double]$preview.received; $draws=[double]$preview.draws
  if(![double]::IsFinite($received) -or ![double]::IsFinite($draws) -or $received -lt 0 -or $draws -lt 0 -or
   $received -ne [math]::Truncate($received) -or $draws -ne [math]::Truncate($draws)){throw 'DESKTOP_FRAME_PROBE_INVALID'}
  if($temperatureSamples.Count -eq 0){
   if($received -le 0 -or $draws -le 0){throw 'DESKTOP_FRAME_PROBE_NO_INITIAL_PROGRESS'}
   $receivedDelta=[long]$received; $drawDelta=[long]$draws; $elapsedGap=0.0
  }else{
   $receivedDelta=[long]$received-[long]$script:lastTemperatureReceivedId
   $drawDelta=[long]$draws-[long]$script:lastTemperatureDrawCount
    if($receivedDelta -le 0 -or $drawDelta -le 0){throw 'DESKTOP_FRAME_PROGRESS_NOT_ADVANCING'}
  }
   $elapsed=$clock.Elapsed.TotalSeconds
   if($temperatureSamples.Count -eq 0){$elapsedGap=0.0}else{$elapsedGap=$elapsed-[double]$script:lastTemperatureElapsed;if($elapsedGap -le 0){throw 'TEMPERATURE_SAMPLE_MONOTONIC_GAP_INVALID'}}
   $utc=[DateTime]::UtcNow.ToString('o')
   $sample=[ordered]@{elapsedSeconds=$elapsed;utc=$utc;batteryTemperatureC=[double]$battery.TemperatureC;healthCode=[int]$battery.HealthCode;desktopReceivedFrameId=[long]$received;desktopUniqueDrawCount=[long]$draws;receivedFrameIdDelta=$receivedDelta;uniqueDrawCountDelta=$drawDelta;elapsedGapSeconds=$elapsedGap;streamTestAlive=$true;trackedPreviewCallbacks=[int]$preview.callbacks;serverStatsCount=[long]$preview.server.count;serverFpsSum=[double]$preview.server.fpsSum;serverDroppedFrames=[long]$preview.server.dropped}
   $temperatureSamples.Add($sample)
   $script:lastTemperatureReceivedId=[long]$received; $script:lastTemperatureDrawCount=[long]$draws; $script:lastTemperatureElapsed=$elapsed
  $line=('{0:F3},{1},{2:F1},{3},{4},{5},{6},{7},{8:F3}' -f $elapsed,$utc,$battery.TemperatureC,$battery.HealthCode,[long]$received,[long]$draws,$receivedDelta,$drawDelta,$elapsedGap)
 [IO.File]::AppendAllText($temperatureCsv,$line+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
 Stage ("phone-temperature-{0} elapsed={1:F0}s batteryC={2:F1}" -f $Reason,$elapsed,$battery.TemperatureC)
 $script:nextTemperatureSampleAt=$elapsed+60
}
 function Add-PhoneTemperatureIfDue {
 if($clock.Elapsed.TotalSeconds -ge $nextTemperatureSampleAt){Add-PhoneTemperatureSample 'interval'}
 }
  function Test-Lt302PreviewSmoke {
   Add-PhoneTemperatureSample 'baseline'
   if($Scenario -eq 'Controls'){
    if(!(Invoke-PreviewJS (Get-Content -Raw (Join-Path $PSScriptRoot 'F3T10PresentationProbe.js')))){throw 'PRESENTATION_PROBE_FAILED'}
    $metrics.presentation=@{initial=(Invoke-PreviewJS "window.samplePresentation('initial')")}
    $seenControlAt=@{}
   }
  $startDraws=[long]$temperatureSamples[0].desktopUniqueDrawCount
  $nextCheckpoint=15
  while($clock.Elapsed.TotalSeconds -lt $measurementSeconds){
   Check-Deadline
   if($androidTest.HasExited){throw 'ANDROID_STREAM_TEST_EXITED_EARLY'}
    Add-PhoneTemperatureIfDue
    if($Scenario -eq 'Controls'){
     foreach($item in @(@{marker='ROTATE_UI';effect='clockwise'},@{marker='MIRROR_UI';effect='mirror'})){
      $effect=$item.effect
      if(!$metrics.presentation.ContainsKey($effect) -and $instrumentationCapture.Controls -contains $item.marker){
       if(!$seenControlAt.ContainsKey($effect)){$seenControlAt[$effect]=$clock.Elapsed.TotalSeconds}
       if($clock.Elapsed.TotalSeconds - $seenControlAt[$effect] -ge 1){
        $metrics.presentation[$effect]=Invoke-PreviewJS "window.samplePresentation('$effect')"
       }
      }
     }
    }
    if($clock.Elapsed.TotalSeconds -ge $nextCheckpoint){
     Stage ("preview-smoke elapsed={0}s" -f [int]$clock.Elapsed.TotalSeconds)
     Assert-NoNewErrors ("preview-$nextCheckpoint")
     if($Scenario -eq 'Preview' -and $nextCheckpoint -eq 15 -and
        [long](Invoke-PreviewJS 'window.__F310.serverStats.count') -le $temperatureSamples[0].serverStatsCount){
      throw 'SERVER_STATS_PROBE_NOT_ADVANCING'
     }
    if($AdbTransport -eq 'Usb'){Assert-Lt302WifiMediaConnection $phoneRoute $pair.effectivePort}
    $nextCheckpoint+=15
   }
   Start-Sleep -Milliseconds 250
  }
  if($temperatureSamples[-1].elapsedSeconds -lt $measurementSeconds){Add-PhoneTemperatureSample 'final'}
  $first=$temperatureSamples[0]; $lastSample=$temperatureSamples[-1]
   $metrics.previewSmoke=@{
   elapsedSeconds=$lastSample.elapsedSeconds
   uniqueDraws=$lastSample.desktopUniqueDrawCount-$startDraws
   averageFps=($lastSample.desktopUniqueDrawCount-$startDraws)/($lastSample.elapsedSeconds-$first.elapsedSeconds)
   temperatureSamples=$temperatureSamples.Count
  }
  if(-not $androidTest.WaitForExit(25000) -or $androidTest.ExitCode -ne 0){throw 'ANDROID_STREAM_TEST_FAILED'}
  $captureTask=$runtimeStreams[$androidTest.Id].stdout
   if(-not $captureTask.Wait(5000) -or -not $instrumentationCapture.Success -or $instrumentationCapture.Failed){
     throw 'ANDROID_INSTRUMENTATION_RESULT_INVALID'
   }
   $statsCount=$lastSample.serverStatsCount-$first.serverStatsCount
   if($statsCount -gt 0){
    $metrics.previewSmoke.serverStatsCount=$statsCount
    $metrics.previewSmoke.serverMeanFps=($lastSample.serverFpsSum-$first.serverFpsSum)/$statsCount
    $metrics.previewSmoke.serverDroppedFrames=$lastSample.serverDroppedFrames-$first.serverDroppedFrames
    $metrics.previewSmoke.channelFrames=$lastSample.desktopReceivedFrameId-$first.desktopReceivedFrameId
   }
   if($touchDiagnostic){
     $control=$isolatedControl.ToUpperInvariant()
    $expected=(@("${control}_TOUCH","${control}_UI") * 3) -join ','
    if(($instrumentationCapture.Controls -join ',') -cne $expected){throw 'ANDROID_ISOLATED_CONTROL_RESULTS_INVALID'}
    $metrics.touchHoldCompleted=$true
   }
   if($Scenario -eq 'Controls'){
    if(($instrumentationCapture.Controls -join ',') -cne 'ROTATE_TOUCH,ROTATE_UI,MIRROR_TOUCH,MIRROR_UI,FRONT_OPEN,BACK_OPEN,MIC_UI,STOP_IDLE'){
     throw 'ANDROID_CONTROL_RESULTS_INVALID'
    }
    Wait-Condition {
     [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]') && !document.querySelector('[data-testid=preview-image]')")
    } 5 'Android stop cleared desktop preview'
     $metrics.controlsDesktopStopped=$true
     if(!$metrics.presentation.clockwise.verified -or !$metrics.presentation.mirror.verified){throw 'PRESENTATION_PIXELS_UNCONFIRMED'}
   }
   Stop-Lt302AndroidLogMonitor
  Assert-NoNewErrors 'final'
 }
 function Save-Evidence {
  # Called after cleanup: redact identities only from the final persisted metrics.
  function Remove-PersistedIdentity($Value) {
   if($Value -is [System.Collections.IDictionary]){
    foreach($key in @($Value.Keys)){
     if($key -in @('pid','rootPid','processId','rootProcessId','path','rootPath','executablePath','processPath','startUtc','rootStartUtc','processStartUtc','startTimeUtc','processStartTimeUtc','serial','serialNo','serialNumber','deviceSerial','deviceSerialNumber','transportSerial','transportSerialNumber','ip','ipAddress','localIp','localIpAddress','remoteIp','remoteIpAddress','hostIp','peerIp','address','deviceAddress','hostAddress','peerAddress','localAddress','remoteAddress','endpoint','endpointAddress','localEndpoint','remoteEndpoint','listener','listenerAddress','listenerPort','processTarget','targetPid','targetProcessId','targetPath','targetStartUtc','port','localPort','remotePort')){$Value.Remove($key)}
     else{Remove-PersistedIdentity $Value[$key]}
    }
   }elseif($Value -is [pscustomobject]){
    foreach($property in @($Value.PSObject.Properties)){
      if($property.Name -in @('pid','rootPid','processId','rootProcessId','path','rootPath','executablePath','processPath','startUtc','rootStartUtc','processStartUtc','startTimeUtc','processStartTimeUtc','serial','serialNo','serialNumber','deviceSerial','deviceSerialNumber','transportSerial','transportSerialNumber','ip','ipAddress','localIp','localIpAddress','remoteIp','remoteIpAddress','hostIp','peerIp','address','deviceAddress','hostAddress','peerAddress','localAddress','remoteAddress','endpoint','endpointAddress','localEndpoint','remoteEndpoint','listener','listenerAddress','listenerPort','processTarget','targetPid','targetProcessId','targetPath','targetStartUtc','port','localPort','remotePort')){$Value.PSObject.Properties.Remove($property.Name)}
     else{Remove-PersistedIdentity $property.Value}
    }
    }elseif($Value -is [System.Collections.IList]){foreach($item in $Value){Remove-PersistedIdentity $item}}
  }
  if($metrics.streamTasks){$metrics.streamTasks=@(foreach($task in $metrics.streamTasks.Values){[ordered]@{stdout=$task.stdout;stderr=$task.stderr}})}
  Remove-PersistedIdentity $metrics
  $e=[ordered]@{test='F3-T10-LT-3.02';result=$result;failureCode=$failure;cleanupFailureCode=$cleanupFailure
   startedUtc=$started.ToString('o');finishedUtc=[DateTime]::UtcNow.ToString('o');metrics=$metrics;csv='root-soak.csv';temperatureCsv='phone-temperature.csv'}
 $tmp=Join-Path $run 'evidence.json.tmp'; $dst=Join-Path $run 'evidence.json'
 $bytes=[Text.UTF8Encoding]::new($false).GetBytes(($e|ConvertTo-Json -Depth 12))
 $f=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try{$f.Write($bytes,0,$bytes.Length);$f.Flush($true)}finally{$f.Dispose()}
 [IO.File]::Move($tmp,$dst)
}
