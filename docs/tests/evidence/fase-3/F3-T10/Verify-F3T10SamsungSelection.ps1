[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'F3T10LT302.Device.ps1')

$script:adbCalls = [Collections.Generic.List[object]]::new()
$script:completedCases = 0
$script:adbScenario = $null
function Invoke-Lt302AdbPrivate {
    param([string[]]$Arguments, [int]$TimeoutSeconds = 10, [int[]]$AllowedExitCodes = @(0), [switch]$IncludeExitCode)
    $script:adbCalls.Add([pscustomobject]@{ Arguments = @($Arguments) })
    $argsKey = $Arguments -join '|'
    if ($argsKey -eq 'devices|-l') { return $script:adbScenario.Listing }
    if ($argsKey -eq 'mdns|services') {
        if ($script:adbScenario.FailMdns) { throw 'LT302_ADB_FAILED' }
        return $script:adbScenario.MdnsServices
    }
    if ($Arguments.Count -eq 5 -and $Arguments[0] -eq '-s' -and
        $Arguments[2] -eq 'shell' -and $Arguments[3] -eq 'getprop') {
        $serial = $Arguments[1]
        $prop = $Arguments[4]
        $script:adbScenario.RequestedProperties.Add([pscustomobject]@{ Serial=$serial; Property=$prop })
        if ($script:adbScenario.FailSerial -eq $serial) { throw 'LT302_ADB_FAILED' }
        if ($prop -eq 'ro.serialno') { return $script:adbScenario.Devices[$serial].SerialNo }
        if ($prop -eq 'ro.product.manufacturer') { return $script:adbScenario.Devices[$serial].Manufacturer }
        if ($prop -eq 'ro.product.model') { return $script:adbScenario.Devices[$serial].Model }
    }
    throw 'UNEXPECTED_ADB_CALL'
}

function Assert-Selection([scriptblock]$Action, [string]$Name, [bool]$ShouldPass, [string]$ExpectedSerial = '') {
    $script:adbCalls.Clear()
    $script:adbScenario.RequestedProperties.Clear()
    $caught = $null
    $selected = $null
    try { $selected = & $Action } catch { $caught = $_.Exception.Message }
    if ($ShouldPass) {
        if ($caught -or $selected.Serial -cne $ExpectedSerial) { throw "ASSERT_$Name" }
    } else {
        if ($caught -ne 'LT302_DEVICE_UNAVAILABLE') { throw "ASSERT_$Name" }
        $visible = ($caught + ($selected | Out-String))
        foreach ($secret in @('SERIAL-SYNTH', 'MODEL-SYNTH')) {
            if ($visible.Contains($secret)) { throw "ASSERT_PRIVACY_$Name" }
        }
    }
    if (@($script:adbCalls | Where-Object {
        ($_.Arguments -join '|') -match '(^|\|)(ip|pm|install|instrument|package)(\||$)'
    }).Count) {
        throw "ASSERT_FORBIDDEN_CALL_$Name"
    }
    $script:completedCases++
}

$script:adbScenario = @{
    Listing = "List of devices attached`nSERIAL-SYNTH device product:x`nOTHER device product:y`n"
    MdnsServices = "List of discovered mdns services`n"
    RequestedProperties = [Collections.Generic.List[object]]::new()
    Devices = @{
        'SERIAL-SYNTH' = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
        'OTHER' = @{ Manufacturer='Google'; Model='Pixel' }
    }
}
Assert-Selection { Select-Lt302Samsung } 'ONE_SAMSUNG' $true 'SERIAL-SYNTH'
$script:adbScenario.Devices['SERIAL-SYNTH'].Manufacturer = 'Google'
Assert-Selection { Select-Lt302Samsung } 'ZERO_SAMSUNG' $false
$script:adbScenario.Devices['SERIAL-SYNTH'].Manufacturer = 'Samsung'
$script:adbScenario.Devices['OTHER'].Manufacturer = 'samsung'
Assert-Selection { Select-Lt302Samsung } 'TWO_SAMSUNG' $false
$script:adbScenario.Devices['OTHER'].Manufacturer = 'Google'
$script:adbScenario.Devices['SERIAL-SYNTH'].Model = ''
Assert-Selection { Select-Lt302Samsung } 'EMPTY_MODEL' $false
$script:adbScenario.Devices['SERIAL-SYNTH'].Model = 'MODEL-SYNTH'
$script:adbScenario.Devices['SERIAL-SYNTH'].Manufacturer = "`n"
Assert-Selection { Select-Lt302Samsung } 'EMPTY_MANUFACTURER' $false
$script:adbScenario.Devices['SERIAL-SYNTH'].Manufacturer = "Samsung`nGoogle"
Assert-Selection { Select-Lt302Samsung } 'AMBIGUOUS_MANUFACTURER' $false
$script:adbScenario.Devices['SERIAL-SYNTH'].Manufacturer = 'Samsung'
$script:adbScenario.FailSerial = 'OTHER'
Assert-Selection { Select-Lt302Samsung } 'IDENTIFICATION_ERROR' $false
$script:adbScenario.FailSerial = $null
$script:adbScenario.Listing = "List of devices attached`n" + ((1..9 | ForEach-Object { "SYNTH-$_ device`n" }) -join '')
Assert-Selection { Select-Lt302Samsung } 'DEVICE_LIMIT' $false
$script:adbScenario.Listing = "List of devices attached`n192.168.1.20:5555 device product:x`n"
$script:adbScenario.Devices['192.168.1.20:5555'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'LEGACY_5555_REJECTED' $false
$script:adbScenario.Listing = "List of devices attached`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['192.168.1.20:37123'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'TLS_ENDPOINT_EXACT' $true '192.168.1.20:37123'
$script:adbScenario.Listing = "List of devices attached`n192.168.1.20:5555 device product:x`n"
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.21:37123`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'IPV4_WITHOUT_ANNOUNCEMENT' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb._tcp 192.168.1.20:5555`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'LEGACY_ANNOUNCEMENT' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`n"
$script:adbScenario.Listing = "List of devices attached`nSERIAL-SYNTH device product:x`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'SERIAL-SYNTH'
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'USB_WIFI_SAME_PHONE' $true '192.168.1.20:37123'
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'OTHER-SYNTH'
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'USB_WIFI_MISMATCH' $false
$script:adbScenario.Listing = "List of devices attached`nphone._adb-tls-connect._tcp. device product:x`n"
$script:adbScenario.Devices['phone._adb-tls-connect._tcp.'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'INSTANCE_SERIAL_REJECTED' $false
$script:adbScenario.Listing = "List of devices attached`n192.168.1.22:37123 device product:x`n"
$script:adbScenario.Devices['192.168.1.22:37123'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.21:37123`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'TLS_SERVICE_MISMATCH' $false
$script:adbScenario.MdnsServices = "malformed service data`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'MDNS_MALFORMED' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`n"
$script:adbScenario.FailMdns = $true
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'MDNS_COMMAND_ERROR' $false
$script:adbScenario.FailMdns = $false
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'SERIAL-SYNTH'
$script:adbScenario.Devices['192.168.1.20:5555'].SerialNo = 'SERIAL-SYNTH'
$script:adbScenario.Listing = "List of devices attached`nUSB-LISTED-ID device product:x`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['USB-LISTED-ID'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'LISTED_ID_MISMATCH' $false
$script:adbScenario.Listing = "List of devices attached`nSERIAL-SYNTH device product:x`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'unknown'
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'UNKNOWN_HARDWARE_ID' $false
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'SERIAL-SYNTH'
$script:adbScenario.Listing = "List of devices attached`nSERIAL-SYNTH device product:x`nOTHER device product:y`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['OTHER'].Manufacturer = 'Motorola'
$script:adbScenario.Devices['OTHER'].Model = 'Moto'
$script:adbScenario.Devices['OTHER'].SerialNo = 'MOTOROLA-SYNTH'
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'MOTOROLA_NO_HW_ID_QUERY' $true '192.168.1.20:37123'
if (@($script:adbScenario.RequestedProperties | Where-Object { $_.Serial -eq 'OTHER' -and $_.Property -eq 'ro.serialno' }).Count) {
    throw 'ASSERT_MOTOROLA_HW_ID_QUERY'
}
$allowed = @('ro.product.manufacturer', 'ro.product.model', 'ro.serialno')
if (@($script:adbScenario.RequestedProperties | Where-Object { $_.Property -notin $allowed }).Count) {
    throw 'ASSERT_PROPERTY_ALLOWLIST'
}
$script:adbScenario.Listing = "List of devices attached`nSERIAL-SYNTH device product:x`n"
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'NO_WIFI' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-pairing._tcp 192.168.1.20:37123`n"
$script:adbScenario.Listing = "List of devices attached`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['192.168.1.20:37123'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'MDNS_PAIRING_NOT_CONNECT' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`n"
$script:adbScenario.Listing = "List of devices attached`nSERIAL-SYNTH device product:x`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'SERIAL-SYNTH'
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'USB_MDNS_SAME_PHONE' $true '192.168.1.20:37123'
$script:adbScenario.Devices['SERIAL-SYNTH'].SerialNo = 'OTHER-SYNTH'
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'USB_MDNS_MISMATCH' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`nphone2 _adb-tls-connect._tcp 192.168.1.21:37123`n"
$script:adbScenario.Listing = "List of devices attached`n192.168.1.20:37123 device product:x`n192.168.1.21:37123 device product:x`n"
$script:adbScenario.Devices['192.168.1.21:37123'] = @{ Manufacturer='Samsung'; Model='MODEL-SYNTH'; SerialNo='SERIAL-SYNTH' }
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'TWO_WIFI' $false
$script:adbScenario.MdnsServices = "List of discovered mdns services`nphone _adb-tls-connect._tcp 192.168.1.20:37123`n"
$script:adbScenario.Listing = "List of devices attached`n192.168.1.20:37123 device product:x`n"
$script:adbScenario.Devices['192.168.1.20:37123'].SerialNo = ''
Assert-Selection { Select-Lt302Samsung -RequireWifi } 'MISSING_SERIALNO' $false
$expectedCases = 27
if ($script:completedCases -ne $expectedCases) {
    throw "ASSERT_CASE_COUNT expected=$expectedCases actual=$script:completedCases"
}
Write-Output "F3T10_SAMSUNG_SELECTION_OFFLINE_CASES=$script:completedCases"
