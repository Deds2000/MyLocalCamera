[CmdletBinding()]
param(
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\..')).Path,
    [ValidateSet('Wifi','Usb')][string]$AdbTransport = 'Wifi',
    [ValidateSet('Cycles','Preview','Controls','Resume','Rotate','Mirror','NonSdkTrace','NonSdkTouch')][string]$Scenario = 'Cycles'
)

$ErrorActionPreference = 'Stop'
$androidDevice = $null
$monitorSerial = $null
$wrapperExitCode = 1

try {
    . (Join-Path $PSScriptRoot 'F3T10LT302.Device.ps1')
    Write-Output 'LT302_PREFLIGHT_STARTED'
    $androidDevice = Get-Lt302AndroidDevice -AdbTransport $AdbTransport
    $monitorSerial = [string]$androidDevice.Serial
    if ([string]::IsNullOrWhiteSpace($monitorSerial) -or $monitorSerial -match '\s') {
        throw 'LT302_DEVICE_SERIAL_INVALID'
    }
    Write-Output 'LT302_TARGET_SELECTED'

    $wrapper = Join-Path $PSScriptRoot '..\F3-T09\Invoke-LocalCameraBounded.ps1'
    $pwsh = Get-Command 'pwsh.exe' -CommandType Application -ErrorAction Stop
    $childHardSeconds = if ($Scenario -in @('Controls','Rotate','Mirror','NonSdkTrace','NonSdkTouch')) { 180 } elseif ($Scenario -eq 'Preview') { 315 } elseif ($Scenario -eq 'Resume') { 540 } else { 840 }
    $wrapperHardSeconds = if ($Scenario -eq 'Cycles') { 870 } else { $childHardSeconds + 15 }

    # Invoke the wrapper in this PowerShell process: its own child receives only
    # LT-3.02 arguments, while the selected transport stays in this process.
    & $wrapper `
        -FilePath $pwsh.Source `
        -ArgumentList @('-NoProfile', '-File', (Join-Path $PSScriptRoot 'LT-3.02.ps1'), '-Repo', $Repo, '-AdbTransport', $AdbTransport, '-Scenario', $Scenario, '-HardTimeoutSeconds', [string]$childHardSeconds) `
        -WorkingDirectory $Repo `
        -MaxSeconds $wrapperHardSeconds `
        -IdleSeconds 90 `
        -Label 'LT-3.02' `
        -MonitorSerial $monitorSerial `
        -MonitorHostLogcat

    # The wrapper ends with `exit $exitCode`; PowerShell exposes that script
    # exit as LASTEXITCODE. Do not capture its output, which is independently
    # bounded and drained by the wrapper.
    $wrapperExitCode = [int]$LASTEXITCODE
} finally {
    $monitorSerial = $null
    $androidDevice = $null
}

exit $wrapperExitCode
