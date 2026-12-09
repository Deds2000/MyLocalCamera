$previewResumeLimitMs = 2000

function Get-MinimizeSnapshot {
    $data = Invoke-PreviewJS "({visibility:document.visibilityState,draws:Number(window.__F310.uniqueDrawCount),received:Number(window.__F310.lastReceivedId),hiddenEvents:Number(window.__F310.hiddenCount),visibleInterleaved:Number(window.__F310.visibleInterleaved)})"
    $state = $script:window.GetCurrentPattern(
        [System.Windows.Automation.WindowPattern]::Pattern).Current.WindowVisualState
    $uia = switch ([string]$state) {
        'Minimized' { 'Minimized'; break }
        'Normal' { 'Normal'; break }
        'Maximized' { 'Maximized'; break }
        default { 'Other' }
    }
    $visibility = switch ([string]$data.visibility) {
        'hidden' { 'hidden'; break }
        'visible' { 'visible'; break }
        default { 'Other' }
    }
    return @{ visibility=$visibility; draws=[long]$data.draws
        received=[long]$data.received; hiddenEvents=[long]$data.hiddenEvents
        visibleInterleaved=[long]$data.visibleInterleaved; uia=$uia }
}

function Wait-PreviewQuiescent([int]$Seconds = 12) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $stable = [Diagnostics.Stopwatch]::new()
    $previous = $null
    $record = [ordered]@{ visibility='Other'; uniqueDrawCount=0L; lastReceivedId=0L
        hiddenEvents=0L; visibleInterleaved=0L; stableDurationMs=0L
        stable=$false; timedOut=$false; uiaState='Other' }
    $script:metrics.quiescent = $record
    while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
        $snapshot = Get-MinimizeSnapshot
        $record.visibility = $snapshot.visibility
        $record.uniqueDrawCount = $snapshot.draws
        $record.lastReceivedId = $snapshot.received
        $record.hiddenEvents = $snapshot.hiddenEvents
        $record.visibleInterleaved = $snapshot.visibleInterleaved
        $record.uiaState = $snapshot.uia
        if ($snapshot.uia -ne 'Minimized' -or $snapshot.visibility -eq 'Other') {
            throw 'UIA/visibility snapshot is invalid'
        }
        $key = "$($snapshot.draws):$($snapshot.received)"
        if ($key -ne $previous) {
            $previous = $key
            $stable.Restart()
        }
        $record.stableDurationMs = [long]$stable.ElapsedMilliseconds
        if ($clock.Elapsed.TotalSeconds -ge $Seconds) { break }
        if ($stable.Elapsed.TotalMilliseconds -ge 500) {
            $record.stable = $true
            $record.durationMs = [long]$clock.ElapsedMilliseconds
            return @{ draws=$snapshot.draws; received=$snapshot.received }
        }
        Start-Sleep -Milliseconds 100
    }
    $record.timedOut = $true
    $record.durationMs = [long]$clock.ElapsedMilliseconds
    throw 'preview counters did not quiesce within 12s'
}

function Assert-PreviewQuiescent([long]$Draws, [long]$Received) {
    $snapshot = Get-MinimizeSnapshot
    $record = [ordered]@{ visibility=$snapshot.visibility; uniqueDrawCount=$snapshot.draws
        lastReceivedId=$snapshot.received; hiddenEvents=$snapshot.hiddenEvents
        visibleInterleaved=$snapshot.visibleInterleaved; uiaState=$snapshot.uia
        countersStable=($snapshot.draws -eq $Draws -and $snapshot.received -eq $Received) }
    $script:metrics.minimizedContinuity = $record
    if ($snapshot.uia -ne 'Minimized' -or $snapshot.visibility -eq 'Other' -or
        $snapshot.visibleInterleaved -gt 0 -or !$record.countersStable) {
        throw 'minimized UIA/counter continuity failed'
    }
}
