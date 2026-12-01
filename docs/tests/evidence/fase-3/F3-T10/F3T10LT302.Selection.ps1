# Read-only device identity selection. Serial and properties stay in memory only.
function ConvertFrom-Lt302HardwareId {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return $null }
    $value = $Value.TrimEnd("`r", "`n")
    if ($value -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$' -or
        $value -match '^(unknown|null)$') { return $null }
    return $value
}

function Select-Lt302SamsungUsb {
    $queryFailure = 'LT302_USB_SELECTION_FAILED'
    try {
        if ($env:ADB_SERVER_SOCKET -or $env:ANDROID_ADB_SERVER_ADDRESS -or $env:ANDROID_ADB_SERVER_PORT) {
            throw 'LT302_USB_SERVER_OVERRIDE'
        }
        $listeners = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
        if (-not ($listeners | Where-Object {
            $_.Port -eq 5037 -and $_.Address.Equals([Net.IPAddress]::Loopback)
        })) { throw 'LT302_USB_SERVER_UNAVAILABLE' }

        $devices = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object {
            $_.InstanceId -match '^USB\\VID_04E8&PID_[A-F0-9]{4}\\[A-Z0-9._-]+$' -and
                (Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName 'DEVPKEY_Device_Manufacturer' `
                    -ErrorAction Stop).Data -match '^Samsung\b'
        })
        if ($devices.Count -ne 1) { throw 'LT302_USB_PNP_NOT_UNIQUE' }
        $pnpId = $devices[0].InstanceId.Split('\')[-1]

        # -d is ambiguous with other USB devices attached. Match the hardware ID
        # of the physical Samsung before sending any remote command.
        $queryFailure = 'LT302_USB_INVENTORY_QUERY_FAILED'
        $listing = Invoke-Lt302AdbPrivate -Arguments @(
            '-H', '127.0.0.1', '-P', '5037', 'devices', '-l'
        ) -TimeoutSeconds 5
        $rows = @($listing -split '\r?\n' | Where-Object { ($_ -split '[ \t]+', 2)[0] -ieq $pnpId })
        if ($rows.Count -ne 1 -or $rows[0] -cnotmatch '^([A-Za-z0-9][A-Za-z0-9._-]{0,127})[ \t]+device(?:[ \t]|$)') {
            throw 'LT302_USB_IDENTITY_MISMATCH'
        }
        $serial = ConvertFrom-Lt302HardwareId $Matches[1]
        if (-not $serial -or $serial -imatch '^emulator-|_adb-tls-') { throw 'LT302_USB_IDENTITY_MISMATCH' }
        $queryFailure = 'LT302_USB_MANUFACTURER_QUERY_FAILED'
        $manufacturer = Invoke-Lt302AdbPrivate -Arguments @('-s', $serial, 'shell', 'getprop', 'ro.product.manufacturer') `
            -TimeoutSeconds 5
        if ($manufacturer.TrimEnd("`r", "`n") -ine 'Samsung') { throw 'LT302_USB_MANUFACTURER_MISMATCH' }
        return [pscustomobject]@{ Serial = $serial }
    } catch {
        if ($_.Exception.Message -ceq 'LT302_ADB_FAILED') { throw $queryFailure }
        if ($_.Exception.Message -cmatch '^LT302_[A-Z_]+$') { throw }
        throw 'LT302_USB_SELECTION_FAILED'
    }
}

function Select-Lt302Samsung {
    [CmdletBinding()]
    param([switch]$RequireWifi)

    try {
        $listing = Invoke-Lt302AdbPrivate -Arguments @('devices', '-l') -TimeoutSeconds 10
    } catch {
        throw 'LT302_DEVICE_UNAVAILABLE'
    }
    $rows = @()
    foreach ($line in ($listing -split "`r?`n")) {
        if ($line -match '^\s*(\S+)\s+device(?:\s|$)') {
            $rows += [pscustomobject]@{ Serial = $Matches[1] }
        }
    }
    if ($rows.Count -lt 1 -or $rows.Count -gt 8) { throw 'LT302_DEVICE_UNAVAILABLE' }
    $ids = @($rows | ForEach-Object { $_.Serial })
    if (@($ids | Sort-Object -Unique).Count -ne $ids.Count -or
        @($ids | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object -Unique).Count -ne $ids.Count) {
        throw 'LT302_DEVICE_UNAVAILABLE'
    }

    $samsung = @()
    foreach ($row in $rows) {
        try {
            $manufacturer = Invoke-Lt302AdbPrivate -Arguments @(
                '-s', $row.Serial, 'shell', 'getprop', 'ro.product.manufacturer'
            ) -TimeoutSeconds 10
            $model = Invoke-Lt302AdbPrivate -Arguments @(
                '-s', $row.Serial, 'shell', 'getprop', 'ro.product.model'
            ) -TimeoutSeconds 10
        } catch {
            throw 'LT302_DEVICE_UNAVAILABLE'
        }

        # Properties must each be exactly one non-empty, safe line. Reject diagnostics,
        # ambiguity and control characters without ever forwarding their values.
        $manufacturerText = ([string]$manufacturer).TrimEnd("`r", "`n")
        $modelText = ([string]$model).TrimEnd("`r", "`n")
        $manufacturerLines = @($manufacturerText -split "`r?`n")
        $modelLines = @($modelText -split "`r?`n")
        if ($manufacturerLines.Count -ne 1 -or $modelLines.Count -ne 1) {
            throw 'LT302_DEVICE_UNAVAILABLE'
        }
        $manufacturerValue = $manufacturerLines[0].Trim()
        $modelValue = $modelLines[0].Trim()
        if ([string]::IsNullOrWhiteSpace($manufacturerValue) -or
            [string]::IsNullOrWhiteSpace($modelValue) -or
            $manufacturerValue -match '[\x00-\x1f\x7f]' -or
            $modelValue -match '[^\p{L}\p{N} _().+\-]') {
            throw 'LT302_DEVICE_UNAVAILABLE'
        }
        $row | Add-Member -NotePropertyName ModelValue -NotePropertyValue $modelValue
        if ([string]::Equals($manufacturerValue, 'samsung',
                [StringComparison]::OrdinalIgnoreCase)) {
            $samsung += $row
        }
    }
    if ($RequireWifi) {
        try {
            $mdnsText = Invoke-Lt302AdbPrivate -Arguments @('mdns', 'services') -TimeoutSeconds 10
        } catch {
            throw 'LT302_DEVICE_UNAVAILABLE'
        }
        $services = @()
        foreach ($line in (([string]$mdnsText).TrimEnd("`r", "`n") -split "`r?`n")) {
            $entry = $line.Trim()
            if (-not $entry) { continue }
            if ($entry -ceq 'List of discovered mdns services') { continue }
            $parts = @($entry -split '\s+')
            if ($parts.Count -ne 3 -or
                $parts[1] -cnotin @('_adb._tcp', '_adb-tls-pairing._tcp', '_adb-tls-connect._tcp')) {
                throw 'LT302_DEVICE_UNAVAILABLE'
            }
            $ip = $null; $port = 0
            if ($parts[0] -notmatch '^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.?$' -or
                $parts[2] -notmatch '^([0-9]{1,3}(?:\.[0-9]{1,3}){3}):([0-9]{1,5})$' -or
                -not [System.Net.IPAddress]::TryParse($Matches[1], [ref]$ip) -or
                $ip.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or
                -not [int]::TryParse($Matches[2], [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
                throw 'LT302_DEVICE_UNAVAILABLE'
            }
            $services += [pscustomobject]@{ Instance=$parts[0]; Type=$parts[1]; Endpoint=$parts[2] }
        }
        $tlsServices = @($services | Where-Object { $_.Type -ceq '_adb-tls-connect._tcp' })
        $wifi = @()
        foreach ($device in $samsung) {
            $serial = $device.Serial
            $matchesTls = @($tlsServices | Where-Object {
                [string]::Equals($serial, $_.Endpoint, [StringComparison]::Ordinal)
            })
            if ($matchesTls.Count -gt 1) { throw 'LT302_DEVICE_UNAVAILABLE' }
            if ($matchesTls.Count -eq 1) { $wifi += $device }
        }
        if ($wifi.Count -ne 1 -or $samsung.Count -gt 2) { throw 'LT302_DEVICE_UNAVAILABLE' }
        $selected = $wifi[0]
        $serialNo = Invoke-Lt302AdbPrivate -Arguments @('-s', $selected.Serial, 'shell', 'getprop', 'ro.serialno') -TimeoutSeconds 10
        $sn = ConvertFrom-Lt302HardwareId ([string]$serialNo)
        if (-not $sn -or $selected.ModelValue -notmatch '^[\p{L}\p{N} _().+\-]+$') { throw 'LT302_DEVICE_UNAVAILABLE' }
        if ($samsung.Count -eq 2) {
            $other = @($samsung | Where-Object { $_.Serial -cne $selected.Serial })
            if ($other.Count -ne 1 -or @($tlsServices | Where-Object {
                [string]::Equals($other[0].Serial, $_.Endpoint, [StringComparison]::Ordinal)
            }).Count -gt 0) { throw 'LT302_DEVICE_UNAVAILABLE' }
            $otherSn = Invoke-Lt302AdbPrivate -Arguments @('-s', $other[0].Serial, 'shell', 'getprop', 'ro.serialno') -TimeoutSeconds 10
            $otherHardwareId = ConvertFrom-Lt302HardwareId ([string]$otherSn)
            if (-not $otherHardwareId -or $otherHardwareId -cne $sn -or
                $other[0].Serial -cne $sn -or $other[0].ModelValue -cne $selected.ModelValue) {
                throw 'LT302_DEVICE_UNAVAILABLE'
            }
        }
        return [pscustomobject]@{ Serial = $selected.Serial }
    }
    if ($samsung.Count -ne 1) { throw 'LT302_DEVICE_UNAVAILABLE' }
    return [pscustomobject]@{ Serial = $samsung[0].Serial }
}
