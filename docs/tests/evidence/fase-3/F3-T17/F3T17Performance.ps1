function Invoke-F3T17GpuSample {
    param([Parameter(Mandatory)]$Desktop)
    if ($Desktop.HasExited) { return [ordered]@{status='INCOMPLETE';failure='GPU_OWNER_UNVERIFIED'} }
    $snapshot = @(Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CreationDate `
        -OperationTimeoutSec 5 -ErrorAction Stop)
    $root = [int]$Desktop.Id
    $owned = [Collections.Generic.HashSet[int]]::new()
    [void]$owned.Add($root)
    $desktopStarted = $Desktop.StartTime
    do {
        $added = $false
        foreach ($process in $snapshot) {
            $pidValue = [int]$process.ProcessId
            if ($owned.Contains([int]$process.ParentProcessId) -and
                $process.Name -ieq 'msedgewebview2.exe' -and $process.CreationDate -ge $desktopStarted) {
                if ($owned.Add($pidValue)) { $added = $true }
            }
        }
    } while ($added)

    $helper = Join-Path $PSScriptRoot 'Measure-F3T17Gpu.ps1'
    if (!(Test-Path -LiteralPath $helper -PathType Leaf)) {
        return [ordered]@{status='INCOMPLETE';failure='GPU_HELPER_UNAVAILABLE'}
    }
    $ids = (@($owned | Sort-Object) -join ',')
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($arg in @('-NoProfile','-File',$helper,'-ProcessIds',$ids,'-MaxSamples','10')) {
        [void]$psi.ArgumentList.Add([string]$arg)
    }
    $child = [Diagnostics.Process]::new()
    $child.StartInfo = $psi
    $started = $false
    $result = [ordered]@{status='INCOMPLETE';failure='GPU_SAMPLER_FAILED'}
    try {
        if (!$child.Start()) { throw 'GPU_SAMPLER_START_FAILED' }
        $started = $true
        $stdoutTask = $child.StandardOutput.ReadToEndAsync()
        $stderrTask = $child.StandardError.ReadToEndAsync()
        if (!$child.WaitForExit(25000)) {
            throw 'GPU_SAMPLER_TIMEOUT'
        }
        if (!$stdoutTask.Wait(1000) -or !$stderrTask.Wait(1000)) {
            throw 'GPU_SAMPLER_INVALID_OUTPUT'
        }
        $sample = $stdoutTask.Result | ConvertFrom-Json -ErrorAction Stop
        if ($sample.samplesRequested -ne 10 -or $sample.samplesWithTarget -notin (0..10) -or
            $sample.sampledMs -isnot [ValueType] -or $sample.sampledMs -lt 0) {
            throw 'GPU_SAMPLER_INVALID_OUTPUT'
        }
        if ($child.ExitCode -eq 0 -and $sample.status -eq 'COLLECTED' -and !$sample.failure -and
            $sample.samplesWithTarget -ge 3 -and $sample.peakPercent -is [ValueType] -and
            [double]::IsFinite([double]$sample.peakPercent) -and $sample.peakPercent -ge 0) {
            $result = [ordered]@{status='COLLECTED';failure=$null;peakPercent=[double]$sample.peakPercent}
        } elseif ($child.ExitCode -eq 1 -and $sample.status -eq 'INCOMPLETE' -and
            $sample.failure -in @('INVALID_PROCESS_IDS','GPU_COUNTER_SET_UNAVAILABLE',
                'GPU_UTILIZATION_COUNTER_UNAVAILABLE','INSUFFICIENT_TARGET_COVERAGE','PDH_COLLECTION_FAILED')) {
            $result.failure = [string]$sample.failure
        } else {
            throw 'GPU_SAMPLER_INVALID_OUTPUT'
        }
        $result.samplesRequested = 10
        $result.samplesWithTarget = [int]$sample.samplesWithTarget
        $result.sampledMs = [long]$sample.sampledMs
    } catch {
        if ($_.Exception.Message -in @('GPU_SAMPLER_START_FAILED','GPU_SAMPLER_TIMEOUT','GPU_SAMPLER_INVALID_OUTPUT')) {
            $result.failure = $_.Exception.Message
        }
    } finally {
        if ($started -and !$child.HasExited) {
            try {
                $child.Kill($true)
                if (!$child.WaitForExit(3000)) { throw 'GPU_SAMPLER_CLEANUP_FAILED' }
            } catch { $result = [ordered]@{status='INCOMPLETE';failure='GPU_SAMPLER_CLEANUP_FAILED'} }
        }
        $child.Dispose()
    }
    $result
}

function Invoke-F3T17PerformanceObservation {
    param([Parameter(Mandatory)]$Desktop, [Parameter(Mandatory)]$Result)
    $probe = @'
(() => {
  const canvas = document.querySelector('[data-testid="preview-image"]');
  const live = document.querySelector('[data-testid="preview-live-chip"]')?.textContent?.trim();
  const chip = document.querySelector('[data-testid="preview-resolution-chip"]')?.textContent?.trim();
  const height = chip?.match(/^(\d+)p · \d+$/)?.[1];
  return { active: !!canvas && /^(LIVE|AO VIVO)$/.test(live), frames: Number(canvas?.dataset.previewFrames||0),
    height: height ? Number(height) : null };
})()
'@
    try {
        $before = Invoke-PreviewJS $probe
        if (!$before.active -or $before.frames -lt 1) {
            $Result.failure = 'PT306_STREAM_NOT_ACTIVE'
            return
        }
        $Result.gpu = Invoke-F3T17GpuSample -Desktop $Desktop
        $after = Invoke-PreviewJS $probe
        if (!$after.active -or $after.frames -le $before.frames -or $after.height -ne $before.height) {
            $Result.failure = 'PT306_STREAM_NOT_ACTIVE'
            return
        }
        $Result.framesDrawn = [long]($after.frames - $before.frames)
        $Result.videoHeight = if ($after.height) { [int]$after.height } else { $null }
        $Result.status = $Result.gpu.status
        $Result.failure = if ($Result.gpu.status -ne 'COLLECTED') { $Result.gpu.failure }
            elseif ($Result.gpu.peakPercent -ge 100) { 'PT306_GPU_LIMIT_EXCEEDED' }
            else { $null }
    } catch { $Result.failure = 'PT306_COLLECTION_FAILED' }

    # Existing Rust timing, read only; no export or AT-3.04 observation in this mode.
    try {
        $latency = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_latency_report')"
        $steps = [ordered]@{}
        foreach ($step in @('receive_to_decode','decode_to_compose','compose_to_send','receive_to_compose','receive_to_send')) {
            $entry = $latency.$step
            if ($entry -and $entry.p50 -is [ValueType] -and $entry.p95 -is [ValueType]) {
                $steps[$step] = [ordered]@{p50Us=[double]$entry.p50;p95Us=[double]$entry.p95}
            }
        }
        if ($steps.Count -gt 0 -and $latency.samples -gt 0) {
            $Result.latency = [ordered]@{status='COLLECTED';samples=[int]$latency.samples;drops=[long]$latency.drops;steps=$steps}
        } else { $Result.latency = [ordered]@{status='INCOMPLETE'} }
    } catch { $Result.latency = [ordered]@{status='INCOMPLETE'} }
}
