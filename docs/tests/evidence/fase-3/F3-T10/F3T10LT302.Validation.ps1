function Read-Lt302FiniteNumber($Object, [string]$Name) {
    $value = $Object.$Name
    if ($null -eq $value -or $value -isnot [ValueType] -or $value -is [bool]) {
        throw 'SOAK_METADATA_NUMBER_INVALID'
    }
    $number = 0.0
    if (![double]::TryParse([string]$value, [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
        ![double]::IsFinite($number)) { throw 'SOAK_METADATA_NONFINITE' }
    return $number
}

function Read-Lt302Integer($Object, [string]$Name) {
    $value = Read-Lt302FiniteNumber $Object $Name
    if ($value -ne [math]::Truncate($value)) { throw 'SOAK_METADATA_INTEGER_INVALID' }
    return $value
}

function Read-Lt302Utc($Object, [string]$Name) {
    $value = $Object.$Name
    if ($value -is [datetime]) {
        if ($value.Kind -ne [DateTimeKind]::Utc) { throw 'SOAK_METADATA_UTC_KIND_INVALID' }
        return $value
    }
    if ($value -isnot [string]) { throw 'SOAK_METADATA_UTC_INVALID' }
    $parsed = [datetime]::MinValue
    if (![datetime]::TryParse($value, [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed) -or
        $parsed.Kind -ne [DateTimeKind]::Utc) { throw 'SOAK_METADATA_UTC_INVALID' }
    return $parsed
}

function Assert-Lt302SoakEvidence {
    param(
        [Parameter(Mandatory)][string]$CsvPath,
        [Parameter(Mandatory)][string]$MetadataPath,
        [Parameter(Mandatory)][int]$SamplerExitCode,
        [Parameter(Mandatory)][ValidateRange(1, 60)][int]$SamplerMinutes,
        # This validator supports only LT runs without warmup: sampler rows and
        # post-warmup aggregates must cover the same interval.
        [Parameter(Mandatory)][double]$WarmupMinutes,
        [Parameter(Mandatory)][datetime]$RunStartedUtc,
        [Parameter(Mandatory)][int]$BaselineHandles,
        [Parameter(Mandatory)][double]$WorkingSetNetDeltaMb,
        [Parameter(Mandatory)][double]$WorkingSetRateMbPerHour
    )
    if (![double]::IsFinite($WarmupMinutes) -or $WarmupMinutes -ne 0) {
        throw 'SOAK_WARMUP_MINUTES_UNSUPPORTED'
    }
    if ($BaselineHandles -le 0) { throw 'SOAK_BASELINE_HANDLES_INVALID' }
    if (![double]::IsFinite($WorkingSetNetDeltaMb) -or
        ![double]::IsFinite($WorkingSetRateMbPerHour)) { throw 'SOAK_INPUT_NONFINITE' }
    $header = 't,cpu_pct,ws_mb,handles,threads'
    if ((Get-Content -LiteralPath $CsvPath -TotalCount 1) -cne $header) {
        throw 'SOAK_CSV_HEADER_INVALID'
    }
    $rows = @(Import-Csv -LiteralPath $CsvPath)
    $meta = Get-Content -LiteralPath $MetadataPath -Raw | ConvertFrom-Json
    $expected = @('elapsedSeconds','sampleCount','maxMonotonicGapSeconds',
        'firstSampleElapsedSeconds','lastSampleElapsedSeconds','sampleSpanSeconds',
        'firstSampleUtc','lastSampleUtc','firstUtc','lastUtc','exitCode','metrics')
    $actual = @($meta.PSObject.Properties.Name | Sort-Object)
    if (@($meta.PSObject.Properties.Name).Count -ne $expected.Count -or
        ($actual -join ',') -cne (@($expected | Sort-Object) -join ',')) {
        throw 'SOAK_METADATA_SCHEMA_INVALID'
    }
    $requiredSeconds = $SamplerMinutes * 60
    $minimumRows = [math]::Floor($requiredSeconds / 10 * 0.95)
    if ($rows.Count -lt $minimumRows) { throw 'SOAK_ROWS_INSUFFICIENT' }
    $elapsed = Read-Lt302FiniteNumber $meta 'elapsedSeconds'
    $firstElapsed = Read-Lt302FiniteNumber $meta 'firstSampleElapsedSeconds'
    $lastElapsed = Read-Lt302FiniteNumber $meta 'lastSampleElapsedSeconds'
    $sampleSpan = Read-Lt302FiniteNumber $meta 'sampleSpanSeconds'
    $metaGap = Read-Lt302FiniteNumber $meta 'maxMonotonicGapSeconds'
    $exitMeta = Read-Lt302Integer $meta 'exitCode'
    $countMeta = Read-Lt302Integer $meta 'sampleCount'
    if ($SamplerExitCode -ne 0 -or $exitMeta -ne 0 -or $countMeta -ne $rows.Count) {
        throw 'SOAK_METADATA_ROW_COUNT_MISMATCH'
    }
    if ($elapsed -lt $requiredSeconds) { throw 'SOAK_MONOTONIC_WINDOW_INCOMPLETE' }
    if ($firstElapsed -lt 0 -or $firstElapsed -gt 20 -or $lastElapsed -lt $firstElapsed -or
        $elapsed - $lastElapsed -gt 20 -or $sampleSpan -lt ($requiredSeconds - 20) -or
        [math]::Abs($sampleSpan - ($lastElapsed - $firstElapsed)) -gt 0.01) {
        throw 'SOAK_SAMPLE_COVERAGE_INVALID'
    }
    if ($metaGap -lt 0 -or $metaGap -gt 20) { throw 'SOAK_MONOTONIC_GAP_EXCEEDED' }

    $times = [Collections.Generic.List[datetime]]::new()
    $previous = $null
    $csvMaxGap = 0.0
    $maxWorkingSetMb = 0.0
    $maxHandles = 0.0
    $maxCpuPercent = 0.0
    $sampleWs = [Collections.Generic.List[double]]::new()
    $sampleHandles = [Collections.Generic.List[double]]::new()
    $expectedColumns = @('t','cpu_pct','ws_mb','handles','threads')
    foreach ($row in $rows) {
        if ((@($row.PSObject.Properties.Name | Sort-Object) -join ',') -cne
            (@($expectedColumns | Sort-Object) -join ',')) { throw 'SOAK_CSV_COLUMNS_INVALID' }
        $time = [datetime]::MinValue
        if (![datetime]::TryParse([string]$row.t, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind, [ref]$time) -or
            $time.Kind -ne [DateTimeKind]::Utc) { throw 'SOAK_TIMESTAMP_UTC_INVALID' }
        if ($null -ne $previous) {
            $gap = ($time - $previous).TotalSeconds
            if ($gap -le 0) { throw 'SOAK_TIMESTAMP_NOT_MONOTONIC' }
            if ($gap -gt $csvMaxGap) { $csvMaxGap = $gap }
        }
        $previous = $time
        $times.Add($time)
        foreach ($column in @('cpu_pct','ws_mb','handles','threads')) {
            $number = 0.0
            if (![double]::TryParse([string]$row.$column, [Globalization.NumberStyles]::Float,
                [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
                ![double]::IsFinite($number) -or $number -lt 0) { throw 'SOAK_SAMPLE_INVALID' }
            if ($column -in @('handles','threads') -and $number -ne [math]::Truncate($number)) {
                throw 'SOAK_SAMPLE_INTEGER_INVALID'
            }
        }
        $workingSet = [double]::Parse([string]$row.ws_mb,
            [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture)
        if ($workingSet -gt $maxWorkingSetMb) { $maxWorkingSetMb = $workingSet }
        $cpu = [double]::Parse([string]$row.cpu_pct,
            [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture)
        if ($cpu -gt $maxCpuPercent) { $maxCpuPercent = $cpu }
        $handles = [double]::Parse([string]$row.handles,
            [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture)
        if ($handles -gt $maxHandles) { $maxHandles = $handles }
        $sampleWs.Add($workingSet)
        $sampleHandles.Add($handles)
        if ([math]::Abs(($handles - $BaselineHandles) / [double]$BaselineHandles) * 100 -gt 5) {
            throw 'SOAK_ROW_HANDLE_VARIANCE_EXCEEDED'
        }
    }
    if ($csvMaxGap -lt 0 -or $csvMaxGap -gt 20) { throw 'SOAK_CSV_GAP_EXCEEDED' }
    # CSV timestamps are UTC wall-clock values; allow up to one second for timestamp
    # capture granularity and small clock adjustments. Larger clock steps fail closed.
    $csvSpan = ($times[$times.Count - 1] - $times[0]).TotalSeconds
    if ([math]::Abs($csvSpan - $sampleSpan) -gt 1.0) {
        throw 'SOAK_CSV_SAMPLE_SPAN_MISMATCH'
    }
    if ([math]::Abs($csvMaxGap - $metaGap) -gt 1.0) {
        throw 'SOAK_CSV_MONOTONIC_GAP_MISMATCH'
    }

    $firstRunUtc = Read-Lt302Utc $meta 'firstUtc'
    $lastRunUtc = Read-Lt302Utc $meta 'lastUtc'
    $firstSampleUtc = Read-Lt302Utc $meta 'firstSampleUtc'
    $lastSampleUtc = Read-Lt302Utc $meta 'lastSampleUtc'
    $now = [datetime]::UtcNow
    if ($firstSampleUtc.Ticks -ne $times[0].Ticks -or $lastSampleUtc.Ticks -ne $times[-1].Ticks -or
        $RunStartedUtc -gt $firstRunUtc -or $firstRunUtc -gt $firstSampleUtc -or
        $firstSampleUtc -gt $lastSampleUtc -or $lastSampleUtc -gt $lastRunUtc -or $lastRunUtc -gt $now) {
        throw 'SOAK_METADATA_UTC_MISMATCH'
    }
    $metricNames = @('wsGrowthMb','handleGrowthPercent','maxWorkingSetMb','maxHandles','maxCpuPercent')
    if ($null -eq $meta.metrics -or $meta.metrics -isnot [System.Management.Automation.PSCustomObject] -or
        (@($meta.metrics.PSObject.Properties.Name | Sort-Object) -join ',') -cne
        (@($metricNames | Sort-Object) -join ',')) { throw 'SOAK_NESTED_METRICS_INVALID' }
    $metricValues = @{}
    foreach ($name in $metricNames) { $metricValues[$name] = Read-Lt302FiniteNumber $meta.metrics $name }
    if ($sampleHandles[0] -le 0) { throw 'SOAK_FIRST_HANDLES_INVALID' }
    $expectedWsGrowth = $sampleWs[$sampleWs.Count - 1] - $sampleWs[0]
    $expectedHandleGrowth = (($sampleHandles[$sampleHandles.Count - 1] -
        $sampleHandles[0]) / $sampleHandles[0]) * 100
    if ([math]::Abs($metricValues.wsGrowthMb - $expectedWsGrowth) -gt 0.11 -or
        [math]::Abs($metricValues.handleGrowthPercent - $expectedHandleGrowth) -gt 0.11 -or
        [math]::Abs($metricValues.maxWorkingSetMb - $maxWorkingSetMb) -gt 0.11 -or
        $metricValues.maxHandles -ne $maxHandles -or
        [math]::Abs($metricValues.maxCpuPercent - $maxCpuPercent) -gt 0.11) {
        throw 'SOAK_METRICS_CSV_MISMATCH'
    }
    return @{
        exitCode = $SamplerExitCode; rows = $rows.Count; firstUtc = $times[0].ToString('o')
        lastUtc = $times[-1].ToString('o'); csvSpanSeconds = ($times[-1] - $times[0]).TotalSeconds
        csvMaxGapSeconds = $csvMaxGap; monotonicElapsedSeconds = $elapsed
        firstSampleElapsedSeconds = $firstElapsed; lastSampleElapsedSeconds = $lastElapsed
        sampleSpanSeconds = $sampleSpan; sampleCount = $countMeta; maxMonotonicGapSeconds = $metaGap
        samplerMetrics = $meta; requiredSeconds = $requiredSeconds; samplerMinutes = $SamplerMinutes
        samplerExitCode = $SamplerExitCode; csvMaxWorkingSetMb = $maxWorkingSetMb
        workingSetNetDeltaMb = $WorkingSetNetDeltaMb; workingSetRateMbPerHour = $WorkingSetRateMbPerHour
        csvColumns = @('cpu_pct','ws_mb','handles','threads')
    }
}
