[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'F3T10LT302.Monitor.ps1')

$checks = 0
function Assert-Equal([object]$Actual, [object]$Expected, [string]$Name) {
    if ($Actual -cne $Expected) { throw "VERIFY_FAILED_$Name" }
    $script:checks++
}
function Assert-Fails([string]$Transport, [string]$Device, [string]$Code, [string]$Name) {
    try {
        Assert-Lt302MonitorTransport -TransportSerial $Transport -DeviceSerial $Device
    } catch {
        Assert-Equal ([string]$_.Exception.Message) $Code $Name
        return
    }
    throw "VERIFY_FAILED_$Name"
}

# Pure identity behavior; no ADB, device, logcat, or filesystem transport.
Assert-Lt302MonitorTransport -TransportSerial '192.0.2.10:5555' -DeviceSerial '192.0.2.10:5555'
$checks++
Assert-Fails $null '192.0.2.10:5555' 'ANDROID_LOG_MONITOR_TRANSPORT_MISSING' 'MISSING'
Assert-Fails '192.0.2.10:5555' '192.0.2.11:5555' 'ANDROID_LOG_MONITOR_TRANSPORT_MISMATCH' 'MISMATCH'
Assert-Fails 'Device-A' 'device-a' 'ANDROID_LOG_MONITOR_TRANSPORT_MISMATCH' 'CASE_MISMATCH'
Assert-Fails "bad`nserial" 'badserial' 'ANDROID_LOG_MONITOR_TRANSPORT_INVALID' 'INVALID'

$lt = Get-Content (Join-Path $root 'LT-3.02.ps1') -Raw
$boot = Get-Content (Join-Path $root 'F3T10LT302.Bootstrap.ps1') -Raw
$wrapper = Get-Content (Join-Path $root '..\F3-T09\Invoke-LocalCameraBounded.ps1') -Raw
$runner = Get-Content (Join-Path $root 'Run-LT302.ps1') -Raw
$capture = $lt.IndexOf('$monitorTransportSerial=$env:LOCALCAMERA_LOGCAT_TRANSPORT')
$remove = $lt.IndexOf('Remove-Item Env:LOCALCAMERA_LOGCAT_TRANSPORT')
$runCreation = $lt.IndexOf('$run=Join-Path $PSScriptRoot')
$bootstrap = $lt.IndexOf("F3T10LT302.Bootstrap.ps1")
if ($capture -lt 0 -or $remove -le $capture -or $runCreation -le $remove -or
    $bootstrap -le $remove -or $bootstrap -le $runCreation) {
    throw 'VERIFY_FAILED_EARLY_CAPTURE_AND_REMOVE'
}
$selection = $boot.IndexOf('$androidDevice=Get-Lt302AndroidDevice')
$comparison = $boot.IndexOf('Assert-Lt302MonitorTransport')
$packageCheck = $boot.IndexOf('Test-Lt302AndroidPackages -Serial')
$install = $boot.IndexOf("'install'")
if ($selection -lt 0 -or $comparison -le $selection -or $packageCheck -le $comparison -or
    $install -le $comparison) { throw 'VERIFY_FAILED_PREFLIGHT_ORDER' }
if ($wrapper -notmatch "\`$psi\.Environment\['LOCALCAMERA_LOGCAT_TRANSPORT'\]\s*=\s*\`$MonitorSerial" -or
    $wrapper -match 'LOCALCAMERA_LOGCAT_TRANSPORT.{0,120}(Write-Output|Write-Host|Set-Content|WriteAllText)') {
    throw 'VERIFY_FAILED_PRIVATE_HANDOFF'
}
if ($lt -match 'LOCALCAMERA_LOGCAT_TRANSPORT.{0,160}(metrics|Write-Output|Set-Content|WriteAllText)') {
    throw 'VERIFY_FAILED_TRANSPORT_PRIVACY'
}

# Static source checks only; they do not establish runtime execution behavior.
$deviceSelection = [regex]::Match($runner, '(?m)^\s*\$androidDevice\s*=\s*Get-Lt302AndroidDevice -AdbTransport \$AdbTransport\s*$')
$serialAssignment = [regex]::Match($runner, '(?m)^\s*\$monitorSerial\s*=\s*\[string\]\$androidDevice\.Serial\s*$')
$serialGuard = [regex]::Match($runner, '(?m)^\s*if\s*\(\[string\]::IsNullOrWhiteSpace\(\$monitorSerial\)\s*-or\s*\$monitorSerial\s*-match\s*''\\s''\)\s*\{\s*$')
$tokens = $null
$parseErrors = $null
$runnerAst = [System.Management.Automation.Language.Parser]::ParseInput($runner, [ref]$tokens, [ref]$parseErrors)
$wrapperCalls = @($runnerAst.FindAll({
    param($node)
    $node -is [System.Management.Automation.Language.CommandAst] -and
        $node.InvocationOperator -eq 'Ampersand' -and
        $node.CommandElements[0].Extent.Text -ceq '$wrapper'
}, $true))
if ($parseErrors.Count -ne 0 -or $wrapperCalls.Count -ne 1 -or
    -not $deviceSelection.Success -or -not $serialAssignment.Success -or -not $serialGuard.Success -or
    $deviceSelection.Index -ge $serialAssignment.Index -or
    $serialAssignment.Index -ge $serialGuard.Index -or
    $serialGuard.Index -ge $wrapperCalls[0].Extent.StartOffset) {
    throw 'VERIFY_FAILED_RUNNER_SELECTION_BEFORE_WRAPPER'
}
$wrapperCall = $wrapperCalls[0].Extent
if ($wrapperCall.Text -notmatch '(?m)^[ \t]*-MonitorSerial[ \t]+\$monitorSerial[ \t]*`?\r?$') {
    throw 'VERIFY_FAILED_RUNNER_MONITOR_SERIAL_ARGUMENT'
}
# Use a single-quoted pattern so PowerShell treats $PSScriptRoot literally.
if ($runner -notmatch '(?m)^\s*\$wrapper\s*=\s*Join-Path\s+\$PSScriptRoot\s+''\.\.\\F3-T09\\Invoke-LocalCameraBounded\.ps1''\s*$') {
    throw 'VERIFY_FAILED_RUNNER_WRAPPER_PATH'
}
if ($wrapperCall.Text -notmatch '(?m)^[ \t]*-MonitorHostLogcat[ \t]*\r?$') {
    throw 'VERIFY_FAILED_RUNNER_CHILD_ARGUMENTS'
}
if ($wrapperCall.Text -notmatch '(?m)^[ \t]*-MaxSeconds[ \t]+\$wrapperHardSeconds[ \t]+`[ \t]*\r?$' -or
    $runner -notmatch '(?m)^\s*\$childHardSeconds\s*=.+else\s*\{\s*840\s*\}\s*$' -or
    $runner -notmatch '\$wrapperHardSeconds\s*=\s*if\s*\(\$Scenario\s*-eq\s*''Cycles''\)\s*\{\s*870\s*\}\s*else\s*\{\s*\$childHardSeconds\s*\+\s*15\s*\}' -or
    $wrapperCall.Text -notmatch '(?m)^[ \t]*-IdleSeconds[ \t]+90[ \t]+`[ \t]*\r?$' -or
    $lt -notmatch '\[int\]\$HardTimeoutSeconds\s*=\s*840\b' -or
    $wrapper -notmatch '\[ValidateRange\(1,\s*4200\)\]\[int\]\$MaxSeconds\b') {
    throw 'VERIFY_FAILED_RUNNER_WATCHDOG_BUDGET'
}
$argumentListLines = [regex]::Matches($wrapperCall.Text, '(?m)^[ \t]*-ArgumentList\b[^\r\n]*')
$expectedArgumentList = "        -ArgumentList @('-NoProfile', '-File', (Join-Path `$PSScriptRoot 'LT-3.02.ps1'), '-Repo', `$Repo, '-AdbTransport', `$AdbTransport, '-Scenario', `$Scenario, '-HardTimeoutSeconds', [string]`$childHardSeconds) ``"
if ($argumentListLines.Count -ne 1 -or
    $argumentListLines[0].Value -cne $expectedArgumentList -or
    $argumentListLines[0].Value -match '\$monitorSerial|MonitorSerial') {
    throw 'VERIFY_FAILED_RUNNER_SERIAL_IN_ARGUMENT_LIST'
}
$lastExitLine = [regex]::Match($runner, '(?m)^\s*\$wrapperExitCode\s*=\s*\[int\]\$LASTEXITCODE\s*$')
$exitLine = [regex]::Match($runner, '(?m)^\s*exit\s+\$wrapperExitCode\s*$')
if (-not $lastExitLine.Success -or -not $exitLine.Success -or
    $lastExitLine.Index -lt $wrapperCall.EndOffset -or $exitLine.Index -le $lastExitLine.Index) {
    throw 'VERIFY_FAILED_RUNNER_EXIT_CODE'
}
# Bounded static privacy check for common direct output/file-write commands;
# aliases, indirect invocation and splatting are outside this check's guarantee.
if ($runner -match '(?im)^\s*(Write-Output|Write-Host|Set-Content|WriteAllText|WriteAllBytes|Add-Content)\b.*\$monitorSerial' -or
    $runner -match '(?im)^\s*\$monitorSerial\b.*\b(Write-Output|Write-Host|Set-Content|WriteAllText|WriteAllBytes|Add-Content)\b') {
    throw 'VERIFY_FAILED_RUNNER_SERIAL_EMISSION'
}
$checks += 7
Write-Output "offline monitor transport verifier: PASS checks=$checks (static source checks; no runtime claim)"
