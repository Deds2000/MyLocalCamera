#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet(10,30,60)][int]$Minutes,
    [Parameter(Mandatory)][int]$ProcessId,
    [Parameter(Mandatory)][string]$ExpectedProcessPath,
    [Parameter(Mandatory)][string]$ExpectedProcessStartUtc,
    [Parameter(Mandatory)][ValidateRange(1,65535)][int]$CdpPort,
    [Parameter(Mandatory)][ValidateRange(1,65535)][int]$MediaPort,
    [Parameter(Mandatory)][string]$MockExe,
    [string]$StateFile,
    [Parameter(Mandatory)][string]$Out,
    [switch]$PreflightOnly
)
$ErrorActionPreference = 'Stop'
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
$limit = [double]$Minutes * 60
$clock = [Diagnostics.Stopwatch]::StartNew()
$absoluteClock = [Diagnostics.Stopwatch]::StartNew()
$repo = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $repo 'fixtures\pattern1080.h264'
$gpuScript = Join-Path $repo 'spikes\s5\gpu-sample.ps1'
$cpuHelper = Join-Path $PSScriptRoot 'soak-f3-counters.ps1'
. $cpuHelper
$scratchRoot = Join-Path $env:LOCALAPPDATA 'Temp\opencode'
[void][IO.Directory]::CreateDirectory($scratchRoot)
$gpuOut = Join-Path $scratchRoot ("soak-f3-{0}-{1}.txt" -f $PID,[Guid]::NewGuid().ToString('N'))
$owned = @()
$ws = $null
$csv = $null
$cleanupReserveSeconds = 15
$preflightSeconds = 60
$hardDeadlineMs = ($limit + $preflightSeconds + $cleanupReserveSeconds + 10) * 1000
$collectionDeadlineMs = $hardDeadlineMs - ($cleanupReserveSeconds * 1000)
$lockPath = Join-Path $scratchRoot 'localcamera-soak-f3.lock'
$lockStream = [IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
$failureCode = $null
$cleanupErrors = @()

function Get-Tree([int]$Root,[DateTime]$RootStart) {
    $all = @(Get-CimInstance Win32_Process -OperationTimeoutSec 5)
    $byId=@{}; foreach ($e in $all) { $byId[[int]$e.ProcessId]=$e }
    if (-not $byId.ContainsKey($Root)) { throw 'desktop root absent from process snapshot' }
    $rootRow=$byId[$Root]
    $rootCreated=if ($rootRow.CreationDate -is [DateTime]) { $rootRow.CreationDate.ToUniversalTime() } else { [Management.ManagementDateTimeConverter]::ToDateTime($rootRow.CreationDate).ToUniversalTime() }
    if ($rootRow.ExecutablePath -ine $ExpectedProcessPath -or [Math]::Abs(($rootCreated-$RootStart).TotalSeconds) -gt 0.01) { throw 'desktop root identity mismatch in process snapshot' }
    $ids=@{$Root=$true}
    foreach ($candidate in $all) {
        $node=$candidate; $seen=@{}; $valid=$false
        while ($null -ne $node) {
            $nodeId=[int]$node.ProcessId
            if ($nodeId -eq $Root) { $valid=$true; break }
            if ($seen.ContainsKey($nodeId)) { break }; $seen[$nodeId]=$true
            $parentId=[int]$node.ParentProcessId
            if (-not $byId.ContainsKey($parentId)) { break }
            $parent=$byId[$parentId]
            $childCreated=if ($node.CreationDate -is [DateTime]) { $node.CreationDate.ToUniversalTime() } else { [Management.ManagementDateTimeConverter]::ToDateTime($node.CreationDate).ToUniversalTime() }
            $parentCreated=if ($parent.CreationDate -is [DateTime]) { $parent.CreationDate.ToUniversalTime() } else { [Management.ManagementDateTimeConverter]::ToDateTime($parent.CreationDate).ToUniversalTime() }
            if ($parentCreated -gt $childCreated -or ($parentId -ne $Root -and $parentCreated -lt $RootStart)) { break }
            $node=$parent
        }
        if ($valid) { $ids[[int]$candidate.ProcessId]=$true }
    }
    $result = @()
    foreach ($procId in $ids.Keys) {
        $proc = Get-Process -Id ([int]$procId) -ErrorAction SilentlyContinue
        if ($proc) {
            $row=$byId[[int]$procId]
            $created=if ($row.CreationDate -is [DateTime]) { $row.CreationDate.ToUniversalTime() } else { [Management.ManagementDateTimeConverter]::ToDateTime($row.CreationDate).ToUniversalTime() }
            if ([Math]::Abs(($proc.StartTime.ToUniversalTime()-$created).TotalSeconds) -le 0.01 -and $proc.Path -ieq $row.ExecutablePath) { $result += $proc }
        }
    }
    if (-not ($result | Where-Object { $_.Id -eq $Root })) { throw 'desktop process exited or changed' }
    return ,$result
}
function Assert-MockMediaConnection([Diagnostics.Process]$Mock,[string]$MockPath,[string]$MockStart,[int]$Port,[int]$Root,[DateTime]$RootStart) {
    $Mock.Refresh()
    if ($Mock.HasExited -or $Mock.Path -cne $MockPath -or $Mock.StartTime.ToUniversalTime().ToString('o') -cne $MockStart) { throw 'mock process identity changed' }
    $tree = @(Get-Tree $Root $RootStart)
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction Stop)
    if ($listeners.Count -ne 1 -or -not ($tree | Where-Object { $_.Id -eq [int]$listeners[0].OwningProcess })) { throw 'media listener ownership ambiguous or outside desktop tree' }
    $all = @(Get-NetTCPConnection -State Established -LocalPort $Port -ErrorAction Stop)
    if ($all.Count -eq 0) { return $false }
    if ($all.Count -ne 1) { throw 'media listener has concurrent established connections' }
    $c = $all[0]
    if (-not ($tree | Where-Object { $_.Id -eq [int]$c.OwningProcess })) { throw 'media server socket owner outside desktop tree' }
    $peer = @(Get-NetTCPConnection -State Established -LocalAddress $c.RemoteAddress -LocalPort $c.RemotePort -RemoteAddress $c.LocalAddress -RemotePort $c.LocalPort -ErrorAction Stop)
    if ($peer.Count -ne 1 -or [int]$peer[0].OwningProcess -ne $Mock.Id) { throw 'media socket does not correlate uniquely to mock PID' }
}
function Invoke-LatencyReport([Net.WebSockets.ClientWebSocket]$Socket,[int]$Id,[double]$DeadlineMs) {
    $remaining=$DeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds
    if ($remaining -le 0) { throw 'collection deadline exhausted' }
    $ms=[int][Math]::Max(1,[Math]::Min(5000,$remaining))
    $cts=[Threading.CancellationTokenSource]::new($ms)
    try {
        $req=@{id=$Id;method='Runtime.evaluate';params=@{expression="window.__TAURI_INTERNALS__.invoke('get_latency_report')";awaitPromise=$true;returnByValue=$true}} | ConvertTo-Json -Depth 6 -Compress
        $bytes=[Text.Encoding]::UTF8.GetBytes($req)
        $Socket.SendAsync([ArraySegment[byte]]::new($bytes),[Net.WebSockets.WebSocketMessageType]::Text,$true,$cts.Token).GetAwaiter().GetResult()
        $buffer=New-Object byte[] 65536; $seg=[ArraySegment[byte]]::new($buffer)
        do {
            $memory=[IO.MemoryStream]::new()
            try {
                do { $part=$Socket.ReceiveAsync($seg,$cts.Token).GetAwaiter().GetResult(); $memory.Write($buffer,0,$part.Count) } while (-not $part.EndOfMessage)
                if ($memory.Length -gt 1MB) { throw 'CDP response exceeds bounded message size' }
                $answer=[Text.Encoding]::UTF8.GetString($memory.ToArray()) | ConvertFrom-Json
            } finally { $memory.Dispose() }
        } while ($null -eq $answer.id -or $answer.id -ne $Id)
        if ($answer.result.exceptionDetails) { throw 'get_latency_report failed' }
        return $answer.result.result.value
    } finally { $cts.Dispose() }
}
function Invoke-CdpExpression([Net.WebSockets.ClientWebSocket]$Socket,[int]$Id,[string]$Expression,[double]$DeadlineMs) {
    $remaining=$DeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds
    if($remaining -le 0){throw 'CDP deadline exhausted'}
    $cts=[Threading.CancellationTokenSource]::new([int][Math]::Max(1,[Math]::Min(5000,$remaining)))
    try {
        $req=@{id=$Id;method='Runtime.evaluate';params=@{expression=$Expression;awaitPromise=$true;returnByValue=$true}}|ConvertTo-Json -Depth 6 -Compress
        $bytes=[Text.Encoding]::UTF8.GetBytes($req);$Socket.SendAsync([ArraySegment[byte]]::new($bytes),[Net.WebSockets.WebSocketMessageType]::Text,$true,$cts.Token).GetAwaiter().GetResult()
        $buffer=New-Object byte[] 65536;$memory=[IO.MemoryStream]::new()
        try { do{$part=$Socket.ReceiveAsync([ArraySegment[byte]]::new($buffer),$cts.Token).GetAwaiter().GetResult();$memory.Write($buffer,0,$part.Count)}while(-not $part.EndOfMessage)
            if($memory.Length -gt 1MB){throw 'CDP response too large'}
            $answer=[Text.Encoding]::UTF8.GetString($memory.ToArray())|ConvertFrom-Json
        } finally {$memory.Dispose()}
        if($answer.id -ne $Id -or $answer.result.exceptionDetails){throw 'CDP evaluation failed'}
        return $answer.result.result.value
    } finally {$cts.Dispose()}
}
try {
    if (-not (Test-Path -LiteralPath $ExpectedProcessPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $MockExe -PathType Leaf) -or
        -not (Test-Path -LiteralPath $fixture -PathType Leaf)) { throw 'required executable or fixture missing' }
    if (-not $PreflightOnly -and -not (Test-Path -LiteralPath $gpuScript -PathType Leaf)) { throw 'GPU sampler missing' }
    $MockExe=(Resolve-Path -LiteralPath $MockExe).Path
    $fixture=(Resolve-Path -LiteralPath $fixture).Path
    $root = Get-Process -Id $ProcessId
    $rootStart = $root.StartTime.ToUniversalTime()
    if ($root.Path -cne $ExpectedProcessPath -or $rootStart.ToString('o') -cne $ExpectedProcessStartUtc -or
        $root.ProcessName -cne [IO.Path]::GetFileNameWithoutExtension($ExpectedProcessPath)) { throw 'desktop PID/path/start-time/name mismatch' }
    $http = [Net.HttpWebRequest]::Create("http://127.0.0.1:$CdpPort/json")
    $httpRemaining=[int][Math]::Min(5000,$collectionDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds)
    if ($httpRemaining -le 0) { throw 'CDP HTTP deadline exhausted' }
    $http.Timeout = $httpRemaining; $http.ReadWriteTimeout = $httpRemaining; $http.Proxy = $null
    $responseTask=$http.GetResponseAsync()
    if (-not $responseTask.Wait($httpRemaining)) { $http.Abort(); throw 'CDP HTTP deadline exceeded' }
    $response=$responseTask.Result; $stream=$response.GetResponseStream(); $body=[IO.MemoryStream]::new()
    try {
        $buffer=New-Object byte[] 8192
        while ($true) {
            $remaining=[int]($collectionDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds)
            if ($remaining -le 0) { $http.Abort(); throw 'CDP HTTP read deadline exceeded' }
            $readTask=$stream.ReadAsync($buffer,0,$buffer.Length)
            if (-not $readTask.Wait($remaining)) { $http.Abort(); throw 'CDP HTTP read deadline exceeded' }
            $n=$readTask.Result
            if ($n -eq 0) { break }
            $body.Write($buffer,0,$n)
            if ($body.Length -gt 1048576) { $http.Abort(); throw 'CDP HTTP response too large' }
        }
        $targets=@([Text.Encoding]::UTF8.GetString($body.ToArray()) | ConvertFrom-Json)
    } finally { $body.Dispose(); $stream.Dispose(); $response.Dispose() }
    $target = @($targets | Where-Object { $_.type -eq 'page' }) | Select-Object -First 1
    if (-not $target.webSocketDebuggerUrl) { throw 'CDP page missing' }
    $cdpUri = [Uri]$target.webSocketDebuggerUrl
    if ($cdpUri.Scheme -ne 'ws' -or $cdpUri.Port -ne $CdpPort -or $cdpUri.Host -notin @('127.0.0.1','localhost')) { throw 'CDP websocket is not the selected loopback endpoint' }
    $listeners=@(Get-NetTCPConnection -State Listen -LocalPort $CdpPort -ErrorAction Stop)
    if ($listeners.Count -ne 1) { throw 'CDP port ownership is ambiguous' }
    $owner=[int]$listeners[0].OwningProcess
    $ownerTree=@(Get-Tree $ProcessId $rootStart)
    if (-not ($ownerTree | Where-Object { $_.Id -eq $owner })) { throw 'CDP listener is not owned by desktop or proven descendant' }
    $builder = [UriBuilder]::new($cdpUri); $builder.Host = '127.0.0.1'; $cdpUri = $builder.Uri
    $ws = [Net.WebSockets.ClientWebSocket]::new()
    $connectRemaining=$collectionDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds
    if ($connectRemaining -le 0) { throw 'CDP connect deadline exhausted' }
    $connectMs=[int][Math]::Max(1,[Math]::Min(5000,$connectRemaining))
    $connectCts = [Threading.CancellationTokenSource]::new($connectMs)
    try { $ws.ConnectAsync($cdpUri,$connectCts.Token).GetAwaiter().GetResult() } finally { $connectCts.Dispose() }
    $connection=Invoke-CdpExpression $ws 1 "window.__TAURI_INTERNALS__.invoke('get_connection_info')" $collectionDeadlineMs
    $pairUri=[Uri]$connection.qrcodeUri
    $pairQuery=[Web.HttpUtility]::ParseQueryString($pairUri.Query)
    $token=[string]$pairQuery['token'];$pairPort=0
    if($token -notmatch '^[0-9a-fA-F]{32}$' -or -not [int]::TryParse($pairQuery['port'],[ref]$pairPort) -or $pairPort -ne $MediaPort -or [int]$connection.effectivePort -ne $MediaPort) { throw 'connection info does not prove the requested media port' }
    $deviceId='F3Soak-'+[Guid]::NewGuid().ToString('N')
    # Baseline must be empty before launching mock; concurrent sources starting later remain indistinguishable.
    $preflightDeadlineMs=[Math]::Min($absoluteClock.Elapsed.TotalMilliseconds + ($preflightSeconds*1000),$collectionDeadlineMs)
    $report=Invoke-LatencyReport $ws 1 $preflightDeadlineMs
    if ($null -eq $report.samples -or [long]$report.samples -ne 0) { throw 'CDP baseline is not empty' }
    $cpuResult = Join-Path $scratchRoot ("soak-f3-cpu-{0}-{1}.json" -f $PID,[Guid]::NewGuid().ToString('N'))
    $cpuPaths = Get-SoakCpuCounterPaths $cpuResult $preflightDeadlineMs $hardDeadlineMs $absoluteClock
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $MockExe
    $psi.WorkingDirectory = $repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.Arguments = (@('--host 127.0.0.1','--port ' + $MediaPort,'--token-stdin','--device-id ' + $deviceId,'--name ' + $deviceId,'--file ' + (Quote-Arg $fixture),'--loop','--fps 30','--seconds ' + [int]($limit+$preflightSeconds+10)) -join ' ')
    $mock = [Diagnostics.Process]::new(); $mock.StartInfo = $psi
    [void]$mock.Start()
    $mockStart = $mock.StartTime.ToUniversalTime().ToString('o')
    $mock.StandardInput.WriteLine($token); $mock.StandardInput.Close()
    $token=$null;$pairUri=$null;$pairQuery=$null;$connection=$null
    $owned += @{ process=$mock; path=$MockExe; start=$mockStart }
    $mockOut = $mock.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
    $mockErr = $mock.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    Add-Type -AssemblyName UIAutomationClient
    Add-Type -AssemblyName UIAutomationTypes
    $dialogDeadline=[Math]::Min($preflightDeadlineMs,$absoluteClock.Elapsed.TotalMilliseconds+20000)
    $dialogReady=$false
    while($absoluteClock.Elapsed.TotalMilliseconds -lt $dialogDeadline){
        $cdpId++
        $dialog=Invoke-CdpExpression $ws $cdpId "(()=>{const a=[...document.querySelectorAll('[role=alertdialog]')].filter(x=>x.getClientRects().length&&getComputedStyle(x).visibility!=='hidden');return a.length===1?a[0].textContent:null})()" $dialogDeadline
        if($null -ne $dialog){
            if(([regex]::Matches([string]$dialog,[regex]::Escape($deviceId))).Count -ne 1){throw 'approval dialog does not uniquely identify this mock'}
            $dialogReady=$true;break
        }
        Start-Sleep -Milliseconds 200
    }
    if(-not $dialogReady){throw 'owned-mock approval dialog unavailable'}
    $desktopWindow=Get-Process -Id $ProcessId
    if($desktopWindow.MainWindowHandle -eq [IntPtr]::Zero){throw 'desktop-owned approval window unavailable'}
    $uiRoot=[System.Windows.Automation.AutomationElement]::FromHandle($desktopWindow.MainWindowHandle)
    if($uiRoot.Current.ProcessId -ne $ProcessId){throw 'approval HWND does not belong to desktop PID'}
    $approval=$null
    foreach($label in @('Só desta vez','Just this time')){
        $condition=[System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::NameProperty,$label)
        $candidate=$uiRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$condition)
        if($candidate){$approval=$candidate;break}
    }
    if(-not $approval -or $approval.Current.ProcessId -ne $ProcessId){throw 'owned one-time approval button unavailable'}
    $cdpId++
    $confirmDialog=Invoke-CdpExpression $ws $cdpId "(()=>{const a=[...document.querySelectorAll('[role=alertdialog]')].filter(x=>x.getClientRects().length&&getComputedStyle(x).visibility!=='hidden');return a.length===1?a[0].textContent:null})()" $preflightDeadlineMs
    if($null -eq $confirmDialog -or ([regex]::Matches([string]$confirmDialog,[regex]::Escape($deviceId))).Count -ne 1){throw 'approval dialog precondition changed'}
    $approval.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $socketReady=$false
    while ($absoluteClock.Elapsed.TotalMilliseconds -lt $preflightDeadlineMs) {
        if ($mock.HasExited) { throw 'mock exited before media socket startup' }
        if (Assert-MockMediaConnection $mock $MockExe $mockStart $MediaPort $ProcessId $rootStart) { $socketReady=$true; break }
        Start-Sleep -Milliseconds 200
    }
    if (-not $socketReady) { throw 'mock media socket did not start within bounded preflight' }

    # The API has no source/session identity: require two successive post-start
    # sample advances; a reset re-arms the check and must itself be followed by advance.
    $cdpId=1; $streamReady=$false; $previousSamples=0L; $advanced=$false
    while ($absoluteClock.Elapsed.TotalMilliseconds -lt $preflightDeadlineMs) {
        if ($mock.HasExited) { $failureCode='MOCK_EXITED_BEFORE_STREAM'; throw 'mock exited before stream preflight' }
        Assert-MockMediaConnection $mock $MockExe $mockStart $MediaPort $ProcessId $rootStart
        $cdpId++
        $report=Invoke-LatencyReport $ws $cdpId $preflightDeadlineMs
        if ($null -eq $report.samples -or [long]$report.samples -lt 0) { throw 'latency report samples unavailable or invalid' }
        $samples=[long]$report.samples
        if ($null -ne $previousSamples) {
            if ($samples -lt $previousSamples) { $advanced=$false }
            elseif ($samples -gt $previousSamples) {
                if ($advanced -and $null -ne $report.fps -and [double]$report.fps -ge 25 -and [double]$report.fps -le 35) {
                    $streamReady=$true; break
                }
                $advanced=$true
            }
        }
        $previousSamples=$samples
        $remaining=$preflightDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds
        if ($remaining -le 0) { break }
        Start-Sleep -Milliseconds ([int][Math]::Min(2000,$remaining))
    }
    if (-not $streamReady) { $failureCode='PREFLIGHT_STREAM_NOT_ACTIVE'; throw 'stream preflight did not observe successive sample advances at plausible FPS' }
    $sourceProven=$true
    $preflightTree=@(Get-Tree $ProcessId $rootStart)
    $cpuResult=Join-Path $scratchRoot ("soak-f3-cpu-{0}-{1}.json" -f $PID,[Guid]::NewGuid().ToString('N'))
    [void](Get-SoakCpuPercent $preflightTree $ProcessId $rootStart $cpuPaths $cpuResult $preflightDeadlineMs $hardDeadlineMs $absoluteClock)
    if($PreflightOnly){Write-Host 'soak-f3 preflight passed; source identity remained unique; no soak/GPU started'}
    if ($PreflightOnly) { $failureCode=$null }
    else {
    $clock.Restart()
    $gpuPsi = [Diagnostics.ProcessStartInfo]::new()
    $gpuPsi.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $gpuPsi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' + (Quote-Arg $gpuScript) + ' -Csv ' + (Quote-Arg $gpuOut) + ' -MaxSamples ' + [int]$limit
    $gpuPsi.UseShellExecute = $false; $gpuPsi.CreateNoWindow = $true
    $gpu = [Diagnostics.Process]::new(); $gpu.StartInfo = $gpuPsi; [void]$gpu.Start()
    $gpuStart = $gpu.StartTime.ToUniversalTime().ToString('o')
    $owned += @{ process=$gpu; path=$gpuPsi.FileName; start=$gpuStart }
    $gpuState = @{ Offset=0L; Partial=''; PendingIndex=$null; PendingEngines=@{}; LastFinalized=0; Incomplete=$false }
    $csv = [IO.StreamWriter]::new([IO.File]::Open($Out,[IO.FileMode]::Create,[IO.FileAccess]::Write,[IO.FileShare]::Read),[Text.UTF8Encoding]::new($false))
    $csv.WriteLine('utc,elapsed_s,cpu_pct,cpu_denominator,working_set_mb,handles,fps,receive_to_compose_p95_us,receive_to_send_p95_us,gpu_3d_engine_sum_mean_pct,gpu_3d_engine_sum_max_pct,gpu_3d_engine_individual_peak_pct,gpu_reason')
    $csv.Flush()
    $prevElapsed = 0.0; $next = 0.0
    Write-Host ("soak-f3 started; duration={0} min; output={1}" -f $Minutes,$Out)
    while ($clock.Elapsed.TotalSeconds -lt $limit) {
        if ($absoluteClock.Elapsed.TotalMilliseconds -ge $collectionDeadlineMs) { throw 'absolute collection deadline reached' }
        if ($mock.HasExited) { throw ("mock-sender exited ({0})" -f $mock.ExitCode) }
        $wait = $next - $clock.Elapsed.TotalSeconds
        if ($wait -gt 0) {
            $sleepMs=[Math]::Min([Math]::Min(15000,[Math]::Ceiling($wait*1000)),$collectionDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds)
            if ($sleepMs -le 0) { throw 'absolute collection deadline reached' }
            Start-Sleep -Milliseconds ([int]$sleepMs)
        }
        if ($clock.Elapsed.TotalSeconds -ge $limit) { break }
        $rootNow = Get-Process -Id $ProcessId
        if ($rootNow.Path -cne $ExpectedProcessPath -or $rootNow.ProcessName -cne [IO.Path]::GetFileNameWithoutExtension($ExpectedProcessPath) -or
            $rootNow.StartTime.ToUniversalTime().ToString('o') -cne $ExpectedProcessStartUtc) { throw 'desktop identity changed during soak' }
        $tree = @(Get-Tree $ProcessId $rootStart)
        $elapsed = $clock.Elapsed.TotalSeconds
        $wsSum = 0L; $handleSum = 0
        foreach ($proc in $tree) { $wsSum += $proc.WorkingSet64; $handleSum += $proc.HandleCount }
        $cpuResult = Join-Path $scratchRoot ("soak-f3-cpu-{0}-{1}.json" -f $PID,[Guid]::NewGuid().ToString('N'))
        $cpuSample = Get-SoakCpuPercent $tree $ProcessId $rootStart $cpuPaths $cpuResult $collectionDeadlineMs $hardDeadlineMs $absoluteClock
        if ($absoluteClock.Elapsed.TotalMilliseconds -ge $collectionDeadlineMs) { throw 'Get-Counter exceeded absolute collection deadline' }
        $cpu=$cpuSample.Percent
        $prevElapsed = $elapsed
        $cdpId++
        $r=Invoke-LatencyReport $ws $cdpId $collectionDeadlineMs
        Assert-MockMediaConnection $mock $MockExe $mockStart $MediaPort $ProcessId $rootStart
        $gpuExit = if ($gpu.HasExited) { $gpu.ExitCode } else { -1 }
        $gpuBatch = Get-SoakGpuBatch $gpuState $gpuOut $ProcessId $elapsed $gpu.HasExited $gpuExit
        $gpuValue=$gpuBatch.Mean; $gpuMax=$gpuBatch.Maximum; $gpuEnginePeak=$gpuBatch.EnginePeak; $gpuReason=$gpuBatch.Reason
        $fps=if ($null -ne $r.fps) { ([double]$r.fps).ToString('0.00',[Globalization.CultureInfo]::InvariantCulture) } else { '' }
        $compose=if ($r.receive_to_compose) { $r.receive_to_compose.p95 } else { '' }
        $sent=if ($r.receive_to_send) { $r.receive_to_send.p95 } else { '' }
        $row='"{0}",{1},{2},{3},{4},{5},{6},{7},{8},{9},{10},{11},"{12}"' -f [DateTime]::UtcNow.ToString('o'),$elapsed.ToString('0.0',[Globalization.CultureInfo]::InvariantCulture),$cpu.ToString('0.0',[Globalization.CultureInfo]::InvariantCulture),$cpuSample.Denominator,($wsSum/1MB).ToString('0.0',[Globalization.CultureInfo]::InvariantCulture),$handleSum,$fps,$compose,$sent,$gpuValue,$gpuMax,$gpuEnginePeak,$gpuReason
        $csv.WriteLine($row); $csv.Flush()
        Write-Host ("heartbeat elapsed={0:N0}s fps={1} treeWS={2:N0}MB" -f $elapsed,$fps,($wsSum/1MB))
        $next=$elapsed+15
    }
    if (-not $failureCode) {
        $remaining=[int][Math]::Min($cleanupReserveSeconds*1000,$hardDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds)
        if ($remaining -gt 0 -and -not $gpu.HasExited) { [void]$gpu.WaitForExit($remaining) }
        $gpu.Refresh()
        if ($gpu.HasExited -and $gpu.ExitCode -ne 0) {
            $failureCode='GPU_SAMPLER_EXIT_UNCONFIRMED'
            throw 'GPU sampler failed'
        }
        if ($gpu.StartTime.ToUniversalTime().ToString('o') -cne $gpuStart) {
            $failureCode='GPU_SAMPLER_EXIT_UNCONFIRMED'
            throw 'GPU sampler identity unconfirmed'
        }
        $gpuFinal=Get-SoakGpuBatch $gpuState $gpuOut $ProcessId $limit $gpu.HasExited $(if($gpu.HasExited){$gpu.ExitCode}else{-1}) -Finalize
        $elapsed=$limit; $gpuValue=$gpuFinal.Mean; $gpuMax=$gpuFinal.Maximum; $gpuEnginePeak=$gpuFinal.EnginePeak; $gpuReason=$gpuFinal.Reason
        $cpu=''; $cpuDen=''; $wsFinal=''; $handlesFinal=''; $fps=''; $compose=''; $sent=''
        $gpuValue=$gpuFinal.Mean; $gpuMax=$gpuFinal.Maximum; $gpuEnginePeak=$gpuFinal.EnginePeak; $gpuReason=$gpuFinal.Reason
        $finalTree=@(Get-Tree $ProcessId $rootStart)
        $wsFinal=0L; $handlesFinal=0
        foreach($p in $finalTree){$wsFinal+=$p.WorkingSet64;$handlesFinal+=$p.HandleCount}
        $wsFinal=($wsFinal/1MB).ToString('0.0',[Globalization.CultureInfo]::InvariantCulture)
        $cdpId++; $finalReport=Invoke-LatencyReport $ws $cdpId $hardDeadlineMs
        $fps=if($null -ne $finalReport.fps){([double]$finalReport.fps).ToString('0.00',[Globalization.CultureInfo]::InvariantCulture)}else{''}
        $compose=if($finalReport.receive_to_compose){$finalReport.receive_to_compose.p95}else{''}
        $sent=if($finalReport.receive_to_send){$finalReport.receive_to_send.p95}else{''}
        Assert-MockMediaConnection $mock $MockExe $mockStart $MediaPort $ProcessId $rootStart
        $row='"{0}",{1},{2},{3},{4},{5},{6},{7},{8},{9},{10},{11},"{12}"' -f [DateTime]::UtcNow.ToString('o'),$limit.ToString('0.0',[Globalization.CultureInfo]::InvariantCulture),$cpu,$cpuDen,$wsFinal,$handlesFinal,$fps,$compose,$sent,$gpuValue,$gpuMax,$gpuEnginePeak,$gpuReason
        $csv.WriteLine($row); $csv.Flush()
        if (-not $gpuState.FinalizedOnExit -or $gpuState.Incomplete -or [string]::IsNullOrEmpty([string]$gpuFinal.Mean)) { $failureCode='GPU_COVERAGE_INCOMPLETE' }
        elseif (-not $sourceProven) { $failureCode='MOCK_SOURCE_UNPROVEN' }
    }
    }
} catch {
    if (-not $failureCode) { $failureCode='HARNESS_FAILURE' }
} finally {
    $cleanupErrors = @()
    if ($ws) {
        if ($ws.State -eq [Net.WebSockets.WebSocketState]::Open) {
            $remainingClose = $hardDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds
            if ($remainingClose -le 0) { $cleanupErrors += 'CDP close deadline missed' }
            else {
                $closeCts=[Threading.CancellationTokenSource]::new([int][Math]::Max(1,[Math]::Min(2000,$remainingClose)))
                try { $ws.CloseAsync([Net.WebSockets.WebSocketCloseStatus]::NormalClosure,'done',$closeCts.Token).GetAwaiter().GetResult() } catch { $cleanupErrors += 'CDP close unconfirmed' } finally { $closeCts.Dispose() }
            }
        }
        try { $ws.Dispose() } catch { $cleanupErrors += 'CDP disposal failed' }
    }
    foreach ($entry in $owned) {
        $remaining = [int][Math]::Max(0,($hardDeadlineMs-$absoluteClock.Elapsed.TotalMilliseconds))
        try { Stop-Owned $entry.process $entry.path $entry.start ([Math]::Min(5000,$remaining)) } catch { $cleanupErrors += 'owned process cleanup unconfirmed' }
    }
    if ($csv) { try { $csv.Dispose() } catch { $cleanupErrors += 'CSV close failed' } }
    try { if (Test-Path -LiteralPath $gpuOut) { Remove-Item -LiteralPath $gpuOut -Force } } catch { $cleanupErrors += 'GPU scratch cleanup failed' }
    try { $lockStream.Dispose() } catch { $cleanupErrors += 'execution lock close failed' }
    if (-not $cleanupErrors.Count) {
        try { Remove-Item -LiteralPath $lockPath -Force } catch { $cleanupErrors += 'execution lock removal failed' }
    }
}
if ($cleanupErrors.Count) { throw 'CLEANUP_UNCONFIRMED; execution lock retained; do not rerun' }
if ($failureCode) { Write-Error ("soak-f3 failed: {0}" -f $failureCode); exit 1 }
