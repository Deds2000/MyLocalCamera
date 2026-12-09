function Quote-Arg([string]$s) { '"' + $s.Replace('"','\"') + '"' }

function Stop-Owned([Diagnostics.Process]$proc,[string]$path,[string]$startUtc,[int]$waitMs) {
    if (-not $proc) { return }
    $proc.Refresh()
    if ($proc.HasExited) { return }
    if ($waitMs -le 0) { throw 'cleanup deadline exhausted; process left running' }
    if ($proc.Path -cne $path -or $proc.StartTime.ToUniversalTime().ToString('o') -cne $startUtc) {
        throw 'owned process identity changed; refusing to stop'
    }
    $proc.Kill()
    if (-not $proc.WaitForExit($waitMs) -or -not $proc.HasExited) { throw 'owned process cleanup not confirmed before cleanup deadline' }
}

function Invoke-SoakCounterChild([string]$Code, [string]$ResultPath, [double]$DeadlineMs, [double]$HardDeadlineMs, [Diagnostics.Stopwatch]$Clock) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Code))
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $psi.Arguments = '-NoLogo -NoProfile -NonInteractive -EncodedCommand ' + $encoded
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $child = [Diagnostics.Process]::new(); $child.StartInfo = $psi
    [void]$child.Start()
    $path = $psi.FileName; $start = $child.StartTime.ToUniversalTime().ToString('o')
    if ($child.Path -cne $path) { throw 'counter child executable identity mismatch at start' }
    $stdout = $child.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
    $stderr = $child.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    try {
        $remaining = $DeadlineMs - $Clock.Elapsed.TotalMilliseconds
        if ($remaining -le 0 -or -not $child.WaitForExit([int][Math]::Max(1,$remaining))) {
            $cleanup = [int][Math]::Max(1,[Math]::Min(2000,$HardDeadlineMs-$Clock.Elapsed.TotalMilliseconds))
            Stop-Owned $child $path $start $cleanup
            throw 'counter collection exceeded bounded deadline'
        }
        if ($child.StartTime.ToUniversalTime().ToString('o') -cne $start -or $child.ExitCode -ne 0) {
            throw 'counter subprocess result invalid'
        }
        if (-not $stdout.Wait(1000) -or -not $stderr.Wait(1000)) { throw 'counter subprocess output drain incomplete' }
        if (-not (Test-Path -LiteralPath $ResultPath -PathType Leaf) -or (Get-Item -LiteralPath $ResultPath).Length -gt 1048576) {
            throw 'counter subprocess result missing or oversized'
        }
        return [IO.File]::ReadAllText($ResultPath,[Text.Encoding]::UTF8) | ConvertFrom-Json
    } finally {
        $child.Refresh()
        if (-not $child.HasExited) {
            $cleanup = [int][Math]::Max(1,[Math]::Min(2000,$HardDeadlineMs-$Clock.Elapsed.TotalMilliseconds))
            Stop-Owned $child $path $start $cleanup
        }
        $child.Dispose()
        if (Test-Path -LiteralPath $ResultPath) { Remove-Item -LiteralPath $ResultPath -Force }
    }
}

function Get-SoakCpuCounterPaths([string]$ResultPath, [double]$DeadlineMs, [double]$HardDeadlineMs, [Diagnostics.Stopwatch]$Clock) {
    $out = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ResultPath))
    $code = @'
$ErrorActionPreference='Stop'
$out=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__OUT__'))
$sets=@(Get-Counter -ListSet * -ErrorAction Stop)
$aliases=@(@{Set='Processo';Cpu='% tempo de processador';Pid='Processo de identificação'},@{Set='Process';Cpu='% Processor Time';Pid='ID Process'})
$matchSets=@()
foreach($a in $aliases){$matchSets+=@($sets | Where-Object { $_.CounterSetName -ceq $a.Set -and @($_.Paths | Where-Object { $_ -ceq "\$($a.Set)(*)\$($a.Cpu)" }).Count -eq 1 -and @($_.Paths | Where-Object { $_ -ceq "\$($a.Set)(*)\$($a.Pid)" }).Count -eq 1 } | ForEach-Object { [pscustomobject]@{Set=$_;Alias=$a} })}
if($matchSets.Count -ne 1){exit 20}
$a=$matchSets[0].Alias; $result=@{CpuPath=(@($matchSets[0].Set.Paths | Where-Object {$_ -ceq "\$($a.Set)(*)\$($a.Cpu)"})[0]);PidPath=(@($matchSets[0].Set.Paths | Where-Object {$_ -ceq "\$($a.Set)(*)\$($a.Pid)"})[0]);CpuLeaf=$a.Cpu;PidLeaf=$a.Pid}
[IO.File]::WriteAllText($out,(ConvertTo-Json -InputObject $result -Compress),[Text.UTF8Encoding]::new($false))
'@
    $code = $code.Replace('__OUT__',$out)
    return Invoke-SoakCounterChild $code $ResultPath $DeadlineMs $HardDeadlineMs $Clock
}

function Get-SoakCpuPercent([object[]]$Tree, [int]$Root, [DateTime]$RootStart, [object]$Paths, [string]$ResultPath, [double]$DeadlineMs, [double]$HardDeadlineMs, [Diagnostics.Stopwatch]$Clock) {
    $cpuPath64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$Paths.CpuPath))
    $pidPath64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$Paths.PidPath))
    $cpuLeaf64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$Paths.CpuLeaf))
    $pidLeaf64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$Paths.PidLeaf))
    $targetIds = (@($Tree | ForEach-Object { [int]$_.Id }) -join ',')
    $out64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ResultPath))
    $code = @'
$ErrorActionPreference='Stop'
$cpuPath=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__CPU__'))
$pidPath=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PID__'))
$out=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__OUT__'))
$ids=@(__IDS__)
$cpuLeaf=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__CPULEAF__')); $pidLeaf=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__PIDLEAF__'))
$samples=@(Get-Counter -Counter @($cpuPath,$pidPath) -SampleInterval 1 -MaxSamples 2 -ErrorAction Stop)
if($samples.Count -lt 2){exit 21}
$cpuBy=@{}; $pidBy=@{}
foreach($s in $samples[-1].CounterSamples){
 if($s.Status -ne 0){continue}; $leaf=([string]$s.Path).Split('\')[-1]
 if([string]::Equals($leaf,$cpuLeaf,[StringComparison]::OrdinalIgnoreCase)){$cpuBy[[string]$s.InstanceName]=[double]$s.CookedValue}
 elseif([string]::Equals($leaf,$pidLeaf,[StringComparison]::OrdinalIgnoreCase)){$pidBy[[string]$s.InstanceName]=[int]$s.CookedValue}
}
$rows=@(); foreach($instance in $pidBy.Keys){$id=$pidBy[$instance];if(($ids -contains $id) -and $cpuBy.ContainsKey($instance)){$rows+=@{Id=$id;Cpu=$cpuBy[$instance]}}}
[IO.File]::WriteAllText($out,(ConvertTo-Json -InputObject @{Rows=@($rows)} -Compress),[Text.UTF8Encoding]::new($false))
'@
    $code = $code.Replace('__CPU__',$cpuPath64).Replace('__PID__',$pidPath64).Replace('__CPULEAF__',$cpuLeaf64).Replace('__PIDLEAF__',$pidLeaf64).Replace('__OUT__',$out64).Replace('__IDS__',$targetIds)
    $result = Invoke-SoakCounterChild $code $ResultPath $DeadlineMs $HardDeadlineMs $Clock
    $seen = @{}; $sum = 0.0
    foreach ($row in @($result.Rows)) {
        $id=[int]$row.Id
        if (-not (@($Tree | Where-Object { [int]$_.Id -eq $id }).Count) -or $seen.ContainsKey($id)) { throw 'CPU sampled process association ambiguous' }
        $seen[$id]=$true; $sum += [double]$row.Cpu
    }
    if ($seen.Count -ne $Tree.Count) { throw 'CPU samples do not cover validated process tree' }
    $after = @(Get-Tree $Root $RootStart)
    if ($after.Count -ne $Tree.Count) { throw 'process tree membership changed during CPU samples' }
    foreach($beforeProc in $Tree){$afterProc=@($after | Where-Object {$_.Id -eq $beforeProc.Id});if($afterProc.Count -ne 1 -or $afterProc[0].Path -ine $beforeProc.Path -or [Math]::Abs(($afterProc[0].StartTime.ToUniversalTime()-$beforeProc.StartTime.ToUniversalTime()).TotalSeconds) -gt 0.01){throw 'process tree identity changed during CPU samples'}}
    $denominator = [Environment]::ProcessorCount
    if ($denominator -le 0) { throw 'CPU denominator unavailable' }
    return [pscustomobject]@{ Percent=$sum/$denominator; Denominator=$denominator }
}

function Get-SoakGpuBatch([hashtable]$State, [string]$Path, [int]$TargetPid, [double]$Elapsed, [bool]$SamplerExited, [int]$ExitCode, [switch]$Finalize) {
    $batch = [Collections.Generic.List[double]]::new()
    $enginePeaks = [Collections.Generic.List[double]]::new()
    if (-not $State.ContainsKey('AllSamples')) { $State.AllSamples = [Collections.Generic.List[double]]::new() }
    if (-not $State.ContainsKey('AllEnginePeaks')) { $State.AllEnginePeaks = [Collections.Generic.List[double]]::new() }
    if ($ExitCode -ne 0 -and $SamplerExited) { throw 'GPU sampler failed' }
    if (Test-Path -LiteralPath $Path) {
        $file = [IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
        if (($file.Length - $State.Offset) -gt 1048576) { $file.Dispose(); throw 'GPU sampler output exceeded bounded read size' }
        [void]$file.Seek($State.Offset,[IO.SeekOrigin]::Begin)
        $reader = [IO.StreamReader]::new($file,[Text.Encoding]::UTF8,$true,4096,$true)
        try {
            $chunk = $State.Partial + $reader.ReadToEnd()
            $lines = @($chunk -split "`n")
            if ($chunk.EndsWith("`n")) { $State.Partial = '' }
            elseif ($lines.Count -gt 1) { $State.Partial = $lines[-1]; $lines = @($lines[0..($lines.Count - 2)]) }
            else { $State.Partial = $chunk; $lines = @() }
            $State.Offset = $file.Position
        } finally { $reader.Dispose(); $file.Dispose() }
        foreach ($line in $lines) {
            $parts = $line.TrimEnd("`r") -split '\|'
            if ($parts.Count -lt 2 -or $parts[1] -notmatch ('^pid_{0}_.*_engtype_3d$' -f $TargetPid)) { continue }
            if ($parts.Count -ne 4) { $State.Incomplete = $true; continue }
            $index = 0; $value = 0.0
            if (-not [int]::TryParse($parts[0],[ref]$index) -or $index -lt 1 -or
                -not [double]::TryParse($parts[2],[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$value) -or [double]::IsNaN($value) -or [double]::IsInfinity($value) -or $value -lt 0) {
                $State.Incomplete = $true; continue
            }
            if ($null -eq $State.PendingIndex) {
                if ($index -ne 1) { $State.Incomplete = $true }
                $State.PendingIndex = $index
            } elseif ($index -gt $State.PendingIndex) {
                $total = 0.0; foreach ($engineValue in $State.PendingEngines.Values) { $total += $engineValue }
                if (-not $State.PendingEngines.Count) { $State.Incomplete = $true }
                if (($State.LastFinalized -eq 0 -and $State.PendingIndex -ne 1) -or
                    ($State.LastFinalized -ne 0 -and $State.PendingIndex -ne ($State.LastFinalized + 1))) { $State.Incomplete = $true }
                if ($State.PendingEngines.Count) {
                    $peak=($State.PendingEngines.Values | Measure-Object -Maximum).Maximum
                    $batch.Add($total); $State.AllSamples.Add($total); $enginePeaks.Add([double]$peak); $State.AllEnginePeaks.Add([double]$peak)
                }; $State.LastFinalized = $State.PendingIndex
                $State.PendingIndex = $index; $State.PendingEngines = @{}
            } elseif ($index -lt $State.PendingIndex) { $State.Incomplete = $true; continue }
            if ($State.PendingEngines.ContainsKey($parts[1])) { $State.Incomplete = $true }
            else { $State.PendingEngines[$parts[1]] = $value }
        }
    }
    if ($Finalize -and (-not $SamplerExited -or $ExitCode -eq 0)) {
        if ($State.Partial) { $State.Incomplete = $true }
        elseif ($null -ne $State.PendingIndex) {
            $total = 0.0; foreach ($engineValue in $State.PendingEngines.Values) { $total += $engineValue }
            if (($State.LastFinalized -eq 0 -and $State.PendingIndex -ne 1) -or
                ($State.LastFinalized -ne 0 -and $State.PendingIndex -ne ($State.LastFinalized + 1))) { $State.Incomplete = $true }
            if ($State.PendingEngines.Count) {
                $peak=($State.PendingEngines.Values | Measure-Object -Maximum).Maximum
                $batch.Add($total); $State.AllSamples.Add($total); $enginePeaks.Add([double]$peak); $State.AllEnginePeaks.Add([double]$peak)
            }; $State.LastFinalized = $State.PendingIndex
            $State.PendingIndex = $null; $State.PendingEngines = @{}
        }
        $State.FinalizedOnExit = -not [bool]$State.Partial
    }
    $coveredIndex = if ($null -ne $State.PendingIndex) { $State.PendingIndex } else { $State.LastFinalized }
    if ($coveredIndex -lt [Math]::Floor($Elapsed)) { $State.Incomplete = $true }
    $mean = ''; $maximum = ''; $enginePeak = ''
    if ($State.AllSamples.Count) {
        $mean = ($State.AllSamples | Measure-Object -Average).Average.ToString('0.0',[Globalization.CultureInfo]::InvariantCulture)
        $maximum = ($State.AllSamples | Measure-Object -Maximum).Maximum.ToString('0.0',[Globalization.CultureInfo]::InvariantCulture)
    }
    if ($State.AllEnginePeaks.Count) { $enginePeak=($State.AllEnginePeaks | Measure-Object -Maximum).Maximum.ToString('0.0',[Globalization.CultureInfo]::InvariantCulture) }
    $reason = if ($Finalize -and $State.Partial) { 'partial GPU record at sampler exit; final sample incomplete' }
        elseif (-not $State.AllSamples.Count) { 'no finalized GPU samples; peak unavailable' }
        elseif ($State.Incomplete) { 'sample index gaps; peak coverage incomplete' }
        elseif ($null -ne $State.PendingIndex) { 'latest GPU sample index pending; peak provisional' }
        else { '' }
    if ($SamplerExited -and -not $Finalize -and $null -ne $State.PendingIndex) { $reason = 'sampler exited; final GPU index awaits flush confirmation' }
    elseif ($SamplerExited -and -not $State.AllSamples.Count) { $reason = 'sampler exited without finalized samples; peak unavailable' }
    return [pscustomobject]@{ Mean = $mean; Maximum = $maximum; EnginePeak = $enginePeak; Reason = $reason }
}
