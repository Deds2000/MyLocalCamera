function Invoke-F3T17AT304Observation {
    # Invoke-PreviewJS uses Invoke-PreviewCdp's 8 s cancellation timeout.
    $deadlineMs = 590000
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $checkDeadline = {
        if ($watch.ElapsedMilliseconds -ge $deadlineMs) { throw 'AT304_DEADLINE_EXCEEDED' }
    }
    $install = @'
(()=>{const c=document.querySelector('canvas[data-testid="preview-image"]');
 if(!c||window.__f3t17Canvas)return false;
 window.__f3t17Canvas=c;return true})()
'@
    $sample = @'
(()=>{const c=document.querySelector('canvas[data-testid="preview-image"]'),owned=window.__f3t17Canvas;
 const text=s=>document.querySelector(`[data-testid="${s}"]`)?.textContent?.trim()||'';
 return {same:!!c&&owned===c,frames:c?.dataset.previewFrames||'',reportedFps:c?.dataset.previewFps||'',width:c?.width||0,height:c?.height||0,
  live:text('preview-live-chip'),resolution:text('preview-resolution-chip'),bitrate:text('preview-bitrate-chip'),
  latency:text('preview-latency-chip'),dropped:text('preview-dropped-chip')}})()
'@
    $remove = @'
(()=>{if(!window.__f3t17Canvas)return false;
 delete window.__f3t17Canvas;return true})()
'@
     $out = [ordered]@{status='INCOMPLETE';failure='NOT_STARTED';canvasOwned=$false;resolution1080p=$false;liveChip=$false;resolutionChip=$false;bitrateChip=$false;latencyChip=$false;droppedChipValid=$false;framesStart=0;framesEnd=0;previewFpsStart=0.0;previewFpsEnd=0.0;resolutionHeightStart=$null;resolutionFpsStart=$null;resolutionHeightEnd=$null;resolutionFpsEnd=$null;elapsedMs=0;fpsApprox=0;durationMs=0;observerRemoved=$false;pt302=[ordered]@{status='INCOMPLETE'};pt303=[ordered]@{status='INCOMPLETE'}}
    try {
        & $checkDeadline
        if (-not (Invoke-PreviewJS $install)) { throw 'AT304_OBSERVER_INSTALL_FAILED' }
        & $checkDeadline
        # Stabilize before reading Stats-backed indicators; reconnecting or missing metrics is not a live 1080p30 stream.
        Start-Sleep -Milliseconds 2000
        & $checkDeadline
        $start = Invoke-PreviewJS $sample
        & $checkDeadline
        # Canvas dimensions are viewport pixels; the resolution chip proves 1080p source.
        if (!$start.same -or $start.width -le 0 -or $start.height -le 0) { throw 'AT304_PREVIEW_INVALID' }
        $out.canvasOwned=$true
        if ([string]$start.frames -notmatch '^\d+$' -or [string]$start.reportedFps -notmatch '^\d+(?:\.\d+)?$') { throw 'AT304_FRAME_METRICS_INVALID' }
        $out.framesStart=[long]$start.frames
        $out.previewFpsStart=[double]::Parse([string]$start.reportedFps,[Globalization.CultureInfo]::InvariantCulture)
        if ([string]$start.resolution -match '^(\d+)p · (\d+)$') {$out.resolutionHeightStart=[int]$Matches[1];$out.resolutionFpsStart=[int]$Matches[2]}
        elseif ([string]$start.resolution -match '^— · (\d+)$') {$out.resolutionFpsStart=[int]$Matches[1]}
        $out.resolution1080p=([string]$start.resolution -match '^1080p · \d+$')
        $out.liveChip=($start.live -match '^(LIVE|AO VIVO)$')
        $out.resolutionChip=$out.resolution1080p
        $out.bitrateChip=($start.bitrate -match '^\d+[.,]\d+ Mbps$')
        $out.latencyChip=($start.latency -match '^\d+ ms$')
        # The dropped chip is omitted at zero; otherwise i18n renders "{{count}} dropped/perdidos".
        $out.droppedChipValid=(!$start.dropped -or $start.dropped -match '^\d+ dropped$|^\d+ perdidos$')
        if (!$out.liveChip) { throw 'AT304_STREAM_NOT_LIVE' }
        if (!$out.bitrateChip -or !$out.latencyChip) { throw 'AT304_STREAM_METRICS_MISSING' }
        if (!$out.resolution1080p -or !$out.droppedChipValid) { throw 'AT304_CHIPS_INVALID' }
        # Measure exactly the agreed monotonic 15 s window.
        $measure=[Diagnostics.Stopwatch]::StartNew()
        Start-Sleep -Milliseconds 15000
        & $checkDeadline
        $end = Invoke-PreviewJS $sample
        & $checkDeadline
        $out.durationMs=$measure.ElapsedMilliseconds
        if ([string]$end.frames -notmatch '^\d+$' -or [string]$end.reportedFps -notmatch '^\d+(?:\.\d+)?$') { throw 'AT304_FRAME_METRICS_INVALID' }
        $out.framesEnd=[long]$end.frames
        $out.previewFpsEnd=[double]::Parse([string]$end.reportedFps,[Globalization.CultureInfo]::InvariantCulture)
        if (!$end.same -or $end.width -le 0 -or $end.height -le 0 -or $out.framesEnd -le $out.framesStart) { throw 'AT304_OBSERVATION_INVALID' }
        $out.resolution1080p=([string]$end.resolution -match '^1080p · \d+$')
        if ([string]$end.resolution -match '^(\d+)p · (\d+)$') {$out.resolutionHeightEnd=[int]$Matches[1];$out.resolutionFpsEnd=[int]$Matches[2]}
        elseif ([string]$end.resolution -match '^— · (\d+)$') {$out.resolutionFpsEnd=[int]$Matches[1]}
        $out.liveChip=($end.live -match '^(LIVE|AO VIVO)$')
        $out.resolutionChip=$out.resolution1080p
        $out.bitrateChip=($end.bitrate -match '^\d+[.,]\d+ Mbps$')
        $out.latencyChip=($end.latency -match '^\d+ ms$')
        $out.droppedChipValid=(!$end.dropped -or $end.dropped -match '^\d+ dropped$|^\d+ perdidos$')
        if (!$out.liveChip) { throw 'AT304_STREAM_NOT_LIVE' }
        if (!$out.bitrateChip -or !$out.latencyChip) { throw 'AT304_STREAM_METRICS_MISSING' }
        if (!$out.resolution1080p -or !$out.droppedChipValid) { throw 'AT304_CHIPS_INVALID' }
        $out.fpsApprox=[Math]::Round((1000.0*($out.framesEnd-$out.framesStart)/[Math]::Max(1,$out.durationMs)),2)
        # Collect after the fixed AT window: diagnostics are not included in its FPS denominator.
        try {
            $rust = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_latency_report')"
            $latency = $rust.receive_to_compose
            if ($latency -and $rust.samples -is [ValueType] -and [int]$rust.samples -gt 0 -and
                $latency.p50 -is [ValueType] -and $latency.p95 -is [ValueType]) {
                $out.pt302=[ordered]@{status='COLLECTED';samples=[int]$rust.samples;p50Us=[double]$latency.p50;p95Us=[double]$latency.p95}
            }
        } catch { $out.pt302=[ordered]@{status='INCOMPLETE'} }
        try {
            $drawExpression = @'
(async()=>{const origin=location.origin, path='/src/lib/preview-player.ts';
 const urls=[...new Set(performance.getEntriesByType('resource').map(e=>e.name).filter(n=>{
  try{const u=new URL(n);return u.origin===origin&&u.pathname===path}catch{return false}
 }))];
 if(urls.length!==1)throw Error('module');
 const m=await import(urls[0]);if(typeof m.getActivePreviewDrawStatsInput!=='function')throw Error('export');
 const i=m.getActivePreviewDrawStatsInput();
 const d=await window.__TAURI_INTERNALS__.invoke('get_preview_draw_stats',{
  timestamps:i.timestamps,receiveToCanvasUs:i.receiveToCanvasUs,clockUncertaintyUs:i.clockUncertaintyUs});
 return {receiveToCanvas:d.receiveToCanvas,correlatedSamples:d.correlatedSamples,clockUncertaintyUs:d.clockUncertaintyUs}
})()
'@
            $draw = Invoke-PreviewJS $drawExpression
            $latency = $draw.receiveToCanvas
            if ($latency -and [int]$draw.correlatedSamples -gt 0 -and
                $latency.p50 -is [ValueType] -and $latency.p95 -is [ValueType] -and
                $draw.clockUncertaintyUs -is [ValueType]) {
                $out.pt303=[ordered]@{status='COLLECTED';samples=[int]$draw.correlatedSamples;p50Us=[double]$latency.p50;p95Us=[double]$latency.p95;clockUncertaintyUs=[double]$draw.clockUncertaintyUs}
            }
        } catch { $out.pt303=[ordered]@{status='INCOMPLETE'} }
        if ($out.durationMs -lt 14000 -or $out.durationMs -gt 30000 -or $out.fpsApprox -lt 29.5 -or $out.fpsApprox -gt 30.5) { throw 'AT304_FPS_OUT_OF_RANGE' }
        $out.status='PASS';$out.failure='NONE'
    } catch {
        $m=[string]$_.Exception.Message
        $out.failure=if($m -match '^AT304_[A-Z0-9_]+$'){$m}else{'AT304_OBSERVATION_FAILED'}
    } finally {
        try {
            & $checkDeadline
            $out.observerRemoved=[bool](Invoke-PreviewJS $remove)
            & $checkDeadline
        } catch {$out.observerRemoved=$false}
        $out.elapsedMs=$watch.ElapsedMilliseconds
        if (!$out.observerRemoved -or $out.elapsedMs -ge $deadlineMs) {$out.status='INCOMPLETE';$out.failure='AT304_OBSERVER_CLEANUP_FAILED'}
    }
    [pscustomobject]$out
}
