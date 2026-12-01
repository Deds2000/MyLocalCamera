# Helpers sourceables do LT-3.02. Não registram serial, argumentos, saída ADB ou URI.

. (Join-Path $PSScriptRoot 'F3T10LT302.Selection.ps1')

function Invoke-Lt302AdbPrivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]] $Arguments,
        [ValidateRange(1, 120)][int] $TimeoutSeconds = 10,
        [int[]] $AllowedExitCodes = @(0),
        [switch] $IncludeExitCode
    )

    $adb = Get-Command 'adb.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $adb) { throw 'LT302_ADB_UNAVAILABLE' }

    $process = [System.Diagnostics.Process]::new()
    $process.StartInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $process.StartInfo.FileName = $adb.Source
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.CreateNoWindow = $true
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    foreach ($argument in $Arguments) {
        [void]$process.StartInfo.ArgumentList.Add($argument)
    }
    try {
        if (-not $process.Start()) { throw 'LT302_ADB_FAILED' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            # Install callers must set a hard timeout of at most 90 seconds.
            # Kill only this adb.exe child tree; never kill the shared adb server.
            try { $process.Kill($true) } catch { }
            $terminated = $false
            try { $terminated = $process.WaitForExit(1000) -and $process.HasExited } catch { }
            if (-not $terminated) {
                $script:lt302AdbResidualPid = $process.Id
                throw 'LT302_ADB_CLEANUP_FAILED'
            }
            throw 'LT302_ADB_TIMEOUT'
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        if ($process.ExitCode -notin $AllowedExitCodes) { throw 'LT302_ADB_FAILED' }
        if ($IncludeExitCode) {
            return [pscustomobject]@{ Output = $stdout; ExitCode = $process.ExitCode }
        }
        return $stdout
    } catch {
        if ($_.Exception.Message -like 'LT302_*') { throw }
        throw 'LT302_ADB_FAILED'
    } finally {
        $process.Dispose()
    }
}

function ConvertTo-Lt302IPv4 {
    param([Parameter(Mandatory)][string] $Address)
    $parsed = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$parsed) -or
        $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
        return $null
    }
    return ,$parsed.GetAddressBytes()
}

function Test-Lt302BytePrefix {
    param(
        [Parameter(Mandatory)][byte[]] $Left,
        [Parameter(Mandatory)][byte[]] $Right,
        [Parameter(Mandatory)][ValidateRange(0, 32)][int] $PrefixLength
    )
    if ($Left.Length -ne 4 -or $Right.Length -ne 4) { return $false }
    $remaining = $PrefixLength
    for ($i = 0; $i -lt 4; $i++) {
        $bits = [Math]::Min(8, $remaining)
        if ($bits -le 0) { break }
        # Keep the shifted value as an integer and clip to one octet before casting.
        $mask = [byte]((0xFF -shl (8 - $bits)) -band 0xFF)
        if (($Left[$i] -band $mask) -ne ($Right[$i] -band $mask)) { return $false }
        $remaining -= $bits
    }
    return $true
}

<#
.SYNOPSIS
Returns the unique Samsung device and its global IPv4 addresses/prefixes.
.DESCRIPTION
User-authorized read-only identification must find exactly one Samsung.
All failures are generic; neither serial nor command output is emitted.
Returns an in-memory object and never queries IP on another device.
#>
function Get-Lt302AndroidDevice {
    [CmdletBinding()]
    param([ValidateSet('Wifi','Usb')][string]$AdbTransport = 'Wifi')

    $addressArgs = @('ip', '-o', '-4', 'addr', 'show')
    if ($AdbTransport -eq 'Usb') {
        $selection = Select-Lt302SamsungUsb
        $addressArgs += @('dev', 'wlan0')
    } else {
        $selection = Select-Lt302Samsung -RequireWifi
    }
    $serial = $selection.Serial
    try {
        $addresses = Invoke-Lt302AdbPrivate -Arguments (@('-s', $serial, 'shell') + $addressArgs + @('scope', 'global'))
    } catch {
        if ($_.Exception.Message -ceq 'LT302_ADB_FAILED') { throw 'LT302_DEVICE_ADDRESS_QUERY_FAILED' }
        throw
    }
    $found = @()
    foreach ($line in ($addresses -split "`r?`n")) {
        if ($line -match '\binet\s+([0-9.]+)/([0-9]{1,2})\b') {
            $ip = ConvertTo-Lt302IPv4 $Matches[1]
            $prefix = 0
            if ($ip -and [int]::TryParse($Matches[2], [ref]$prefix) -and $prefix -le 32) {
                $found += [pscustomobject]@{ Ip = $Matches[1]; PrefixLength = $prefix }
            }
        }
    }
    if (-not $found.Count) { throw 'LT302_DEVICE_ADDRESS_UNAVAILABLE' }
    return [pscustomobject]@{
        Serial = $serial
        Addresses = @($found | Sort-Object Ip, PrefixLength -Unique)
    }
}

<#
.SYNOPSIS
Selects one unambiguous local IPv4 route to a phone address.
.DESCRIPTION
Interfaces are Tauri `{ip,isVirtual}` objects; phoneAddresses are IPv4 strings
or objects with an `ip` property. Uses local PrefixLength and byte-wise prefix
comparison; ambiguity or missing route fails closed. Returns hostIp/peerIp.
#>
function Get-Lt302PairingRoute {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]] $Interfaces,
        [Parameter(Mandatory)][object[]] $PhoneAddresses
    )
    $peers = @()
    foreach ($item in $PhoneAddresses) {
        $text = if ($item -is [string]) { $item } else { [string]$item.Ip }
        $bytes = ConvertTo-Lt302IPv4 $text
        $prefix = if ($item -is [string]) { 32 } else { [int]$item.PrefixLength }
        if ($bytes -and $prefix -ge 1 -and $prefix -le 32) {
            $peers += [pscustomobject]@{ Ip = $text; Bytes = $bytes; PrefixLength = $prefix }
        }
    }
    if (-not $peers.Count) { throw 'LT302_ROUTE_UNAVAILABLE' }

    $routes = @()
    foreach ($interface in $Interfaces) {
        if ($interface.isVirtual -eq $true) { continue }
        $hostText = [string]$interface.ip
        $hostBytes = ConvertTo-Lt302IPv4 $hostText
        if (-not $hostBytes) { continue }
        $local = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $hostText -ErrorAction SilentlyContinue)
        foreach ($entry in $local) {
            $prefix = [int]$entry.PrefixLength
            if ($prefix -lt 1 -or $prefix -gt 32) { continue }
            foreach ($peer in $peers) {
                # On-link is determined solely by the Windows interface subnet.
                # Android's advertised prefix describes its own network, not this route.
                if (Test-Lt302BytePrefix $hostBytes $peer.Bytes $prefix) {
                    $routes += [pscustomobject]@{
                        HostIp = $hostText; PeerIp = $peer.Ip; PrefixLength = $prefix
                    }
                }
            }
        }
    }
    if (-not $routes.Count) { throw 'LT302_ROUTE_UNAVAILABLE' }
    $bestPrefix = ($routes | Measure-Object PrefixLength -Maximum).Maximum
    $best = @($routes | Where-Object PrefixLength -eq $bestPrefix |
        Sort-Object HostIp, PeerIp -Unique)
    if ($best.Count -ne 1) { throw 'LT302_ROUTE_AMBIGUOUS' }
    return [pscustomobject]@{ HostIp = $best[0].HostIp; PeerIp = $best[0].PeerIp }
}

function Assert-Lt302WifiRoute([string]$Serial, [object]$Route) {
    $result = Invoke-Lt302AdbPrivate -Arguments @(
        '-s', $Serial, 'shell', 'ip', '-4', 'route', 'get', $Route.HostIp, 'from', $Route.PeerIp
    )
    if ($result -cnotmatch '(?:^|\s)dev\s+wlan0(?:\s|$)') { throw 'LT302_MEDIA_ROUTE_NOT_WIFI' }
}

function Assert-Lt302WifiMediaConnection([object]$Route, [int]$Port) {
    $connections = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpConnections() |
        Where-Object { $_.State -eq 'Established' -and $_.LocalEndPoint.Port -eq $Port })
    if ($connections.Count -ne 1 -or $connections[0].LocalEndPoint.Address.ToString() -cne $Route.HostIp -or
        $connections[0].RemoteEndPoint.Address.ToString() -cne $Route.PeerIp) {
        throw 'LT302_MEDIA_SOCKET_NOT_ON_WIFI_ROUTE'
    }
}

<#
.SYNOPSIS
Reads Android battery temperature and health without returning raw dumpsys text.
.DESCRIPTION
Temperature is returned in Celsius (dumpsys deci-Celsius divided by ten);
health is the numeric Android health code. Temperature is sanity-checked against
a deliberately broad -40..100 C plausibility range, not a thermal pass criterion.
Both must be present; health must be 1..7.
This sample alone does not prove load; the driver must verify simultaneous stream/frame.
#>
function Get-Lt302BatterySample {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Serial)

    if ([string]::IsNullOrWhiteSpace($Serial) -or $Serial -match '\s') {
        throw 'LT302_BATTERY_SAMPLE_INVALID'
    }
    $raw = Invoke-Lt302AdbPrivate -Arguments @('-s', $Serial, 'shell', 'dumpsys', 'battery')
    $temperature = $null
    $health = $null
    $temperatureSeen = $false
    $healthSeen = $false
    foreach ($line in ($raw -split "`r?`n")) {
        if ($line -match '^\s*temperature:\s*(-?[0-9]+)\s*$') {
            if ($temperatureSeen) { throw 'LT302_BATTERY_SAMPLE_INVALID' }
            $temperatureSeen = $true
            $temperature = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) / 10.0
        } elseif ($line -match '^\s*health:\s*([0-9]+)\s*$') {
            if ($healthSeen) { throw 'LT302_BATTERY_SAMPLE_INVALID' }
            $healthSeen = $true
            $health = [int]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
        }
    }
    # BatteryManager exposes health codes 1 (unknown) through 7 (cold).
    # Broad plausibility guard only; this does not assert acceptable operating temperature.
    if (-not $temperatureSeen -or -not $healthSeen -or $health -lt 1 -or $health -gt 7 -or
        [double]::IsNaN($temperature) -or [double]::IsInfinity($temperature) -or
        $temperature -lt -40 -or $temperature -gt 100) {
        throw 'LT302_BATTERY_SAMPLE_INVALID'
    }
    return [pscustomobject]@{ TemperatureC = $temperature; HealthCode = $health }
}

<#
.SYNOPSIS
Checks app/test APK installation and that neither package is already running.
.DESCRIPTION
Uses bounded `pm path` and `pidof` ADB calls. Returns only generic booleans;
never returns or writes package paths, process IDs, serials, or raw command output.
False installation or any pre-existing app/test process is a fail-closed result.
#>
function Test-Lt302AndroidPackages {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Serial)

    if ([string]::IsNullOrWhiteSpace($Serial) -or $Serial -match '\s') {
        throw 'LT302_PACKAGE_CHECK_INVALID'
    }
    $packages = @('com.localcamera.app', 'com.localcamera.app.test')
    $installed = @{}
    $running = @{}
    foreach ($package in $packages) {
        $pathResult = Invoke-Lt302AdbPrivate -Arguments @(
            '-s', $Serial, 'shell', 'pm', 'path', $package
        ) -IncludeExitCode
        $installed[$package] = ($pathResult.ExitCode -eq 0 -and
            $pathResult.Output -match "(?m)^\s*package:\S+\s*$")
        $pidResult = Invoke-Lt302AdbPrivate -Arguments @(
            '-s', $Serial, 'shell', 'pidof', $package
        ) -AllowedExitCodes @(0, 1) -IncludeExitCode
        if ($pidResult.ExitCode -eq 1 -and
            -not [string]::IsNullOrWhiteSpace($pidResult.Output)) {
            throw 'LT302_PACKAGE_CHECK_FAILED'
        }
        $running[$package] = ($pidResult.ExitCode -eq 0 -and
            -not [string]::IsNullOrWhiteSpace($pidResult.Output))
    }
    $allInstalled = [bool]($installed['com.localcamera.app'] -and
        $installed['com.localcamera.app.test'])
    $anyRunning = [bool]($running['com.localcamera.app'] -or
        $running['com.localcamera.app.test'])
    return [pscustomobject]@{
        PackagesInstalled = $allInstalled
        PreexistingProcess = $anyRunning
        SafeToStart = [bool]($allInstalled -and -not $anyRunning)
    }
}
