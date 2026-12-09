param(
    [string]$Mode = 'main',
    [string]$Gate,
    [string]$StateFile,
    [string]$ChildExe
)

$ErrorActionPreference = 'Stop'

function Wait-Path([string]$Path, [int]$Milliseconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt $Milliseconds) {
        if ([IO.File]::Exists($Path)) { return $true }
        Start-Sleep -Milliseconds 25
    }
    return $false
}

if ($Mode -eq 'parent') {
    $nested = $null
    $parentExitCode = 0
    try {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        while ([IO.File]::Exists($Gate) -and $watch.ElapsedMilliseconds -lt 15000) {
            Start-Sleep -Milliseconds 25
        }
        if ([IO.File]::Exists($Gate)) { $parentExitCode = 21 }
        else {
            $psi = [Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $ChildExe
            $psi.UseShellExecute = $false
            $psi.ArgumentList.Add('-NoProfile')
            $psi.ArgumentList.Add('-NonInteractive')
            $psi.ArgumentList.Add('-Command')
            $psi.ArgumentList.Add('Start-Sleep -Seconds 30')
            $nested = [Diagnostics.Process]::Start($psi)
            [IO.File]::WriteAllText($StateFile, [string]$nested.Id)
            if (-not $nested.WaitForExit(20000)) { $parentExitCode = 22 }
        }
    } catch { $parentExitCode = 23 }
    finally {
        if ($nested) {
            try {
                if (-not $nested.HasExited) { $nested.Kill() }
                if (-not $nested.WaitForExit(5000) -or -not $nested.HasExited) {
                    $parentExitCode = 24
                }
            } catch {
                $parentExitCode = 24
            }
            $nested.Dispose()
        }
    }
    exit $parentExitCode
}

$temp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
$job = $null
$parent = $null
$child = $null
$gatePath = Join-Path $temp 'gate'
$statePath = Join-Path $temp 'state'
$ok = $false
$pre = $false
$parentMember = $false
$childMember = $false
$count0 = -1
$count1 = -1
$count2 = -1
$countEnd = -1
$parentWait = $false
$childWait = $false
$assigned = $false
try {
    [void][IO.Directory]::CreateDirectory($temp)
    $marker = [IO.File]::Open($gatePath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $marker.Dispose()
    $source = Join-Path $PSScriptRoot 'F3T10OwnedJob.cs'
    Add-Type -Path $source
    $pwsh = (Get-Process -Id $PID).Path
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $pwsh
    $psi.UseShellExecute = $false
    foreach ($arg in @('-NoProfile','-NonInteractive','-File',$PSCommandPath,
                        '-Mode','parent','-Gate',$gatePath,'-StateFile',$statePath,'-ChildExe',$pwsh)) {
        $psi.ArgumentList.Add($arg)
    }
    $parent = [Diagnostics.Process]::Start($psi)
    $pre = -not $job.IsProcessInJob($parent)
    $job.AssignProcess($parent)
    $assigned = $true
    $parentMember = $job.IsProcessInJob($parent)
    $count0 = $job.ActiveProcessCount
    if (-not $pre -or -not $parentMember -or $count0 -ne 1 -or $parent.HasExited) { throw 'check' }
    Remove-Item -LiteralPath $gatePath -Force -ErrorAction Stop
    if (-not (Wait-Path $statePath 15000)) { throw 'check' }
    $id = 0
    if (-not [int]::TryParse([IO.File]::ReadAllText($statePath), [ref]$id)) { throw 'check' }
    $child = [Diagnostics.Process]::GetProcessById($id)
    $childMember = $job.IsProcessInJob($child)
    $count1 = $job.ActiveProcessCount
    if (-not $childMember -or $count1 -ne 2) { throw 'check' }
    $ok = $job.TerminateAndWait(5000)
    $countEnd = $job.ActiveProcessCount
    $parentWait = $parent.WaitForExit(5000)
    $childWait = $child.WaitForExit(5000)
    $ok = $ok -and $countEnd -eq 0 -and $parentWait -and $childWait
} catch {
    $ok = $false
} finally {
    foreach ($proc in @($parent,$child)) {
        if ($proc) {
            try {
                if (-not $proc.HasExited) { $proc.Kill() }
                if (-not $proc.WaitForExit(5000)) { $ok = $false }
            } catch { $ok = $false }
        }
    }
    $parentDead = $null -eq $parent
    $childDead = $null -eq $child
    if ($parent) {
        try { $parentDead = $parent.WaitForExit(5000) -and $parent.HasExited }
        catch { $parentDead = $false }
    }
    if ($child) {
        try { $childDead = $child.WaitForExit(5000) -and $child.HasExited }
        catch { $childDead = $false }
    }
    $jobEmpty = $null -eq $job
    if ($job) {
        try {
            $terminated = $job.TerminateAndWait(5000)
            $jobEmpty = $terminated -and ($job.ActiveProcessCount -eq 0)
            if (-not $jobEmpty) { $ok = $false }
        } catch { $jobEmpty = $false; $ok = $false }
        if (-not $jobEmpty) {
            try { $job.Dispose() } catch {}
            $job = $null
            $ok = $false
        } else {
            try { $job.Dispose() } catch { $ok = $false }
            $job = $null
        }
    }
    foreach ($proc in @($parent,$child)) {
        if ($proc) { $proc.Dispose() }
    }
    if ($parentDead -and $childDead -and $jobEmpty) {
        try { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction Stop }
        catch { $ok = $false; $cleanupPath = $temp }
        if (Test-Path -LiteralPath $temp) { $ok = $false; $cleanupPath = $temp }
    } else {
        $ok = $false
        $script:cleanupPath = $temp
    }
}
Write-Output ("RESULT ok={0} pre={1} assigned={2} parentMember={3} childMember={4} count0={5} count1={6} countEnd={7} parentWait={8} childWait={9} cleanupVerified={10} residualPath={11}" -f `
    $ok,$pre,$assigned,$parentMember,$childMember,$count0,$count1,$countEnd,$parentWait,$childWait,($parentDead -and $childDead -and $jobEmpty),$(if ($cleanupPath) { $cleanupPath } else { 'none' }))
if (-not $ok) { exit 1 }
exit 0
