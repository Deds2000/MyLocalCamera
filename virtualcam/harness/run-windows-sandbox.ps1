param(
    [string]$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [int]$TimeoutMinutes = 10
)

$ErrorActionPreference = 'Stop'
$buildRoot = Join-Path $RepositoryRoot 'build\virtualcam-vs2022'
$inputRootBase = Join-Path $env:LOCALAPPDATA 'Temp\opencode\localcamera-f4-t01'
$runId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$runRoot = Join-Path $inputRootBase $runId
$inputRoot = Join-Path $runRoot 'input'
$outputRoot = Join-Path $runRoot 'evidence'
$wsbPath = Join-Path $runRoot 'scenario.wsb'
$sandboxRunner = Join-Path $PSScriptRoot 'run-in-sandbox.ps1'
$sandboxExecutable = Join-Path $env:windir 'System32\WindowsSandbox.exe'

if (-not (Test-Path -LiteralPath $sandboxExecutable)) {
    throw 'Windows Sandbox is not installed.'
}
if ($TimeoutMinutes -lt 1 -or $TimeoutMinutes -gt 30) {
    throw 'TimeoutMinutes must be between 1 and 30.'
}

New-Item -ItemType Directory -Path $inputRoot -Force | Out-Null
New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
Start-Transcript -Path (Join-Path $runRoot 'host-run.txt') -Force | Out-Null

$releaseRoot = Join-Path $buildRoot 'Release'
$dllPath = Join-Path $releaseRoot 'LocalCameraMediaSource.dll'
$harnessPath = Join-Path $releaseRoot 'localcamera_virtualcam_harness.exe'
foreach ($requiredFile in @($dllPath, $harnessPath, $sandboxRunner)) {
    if (-not (Test-Path -LiteralPath $requiredFile)) {
        throw "Required Sandbox input is missing: $requiredFile"
    }
}

Copy-Item -LiteralPath $dllPath -Destination $inputRoot -Force
Copy-Item -LiteralPath $harnessPath -Destination $inputRoot -Force
Copy-Item -LiteralPath $sandboxRunner -Destination $inputRoot -Force
$sourceRoot = Join-Path $inputRoot 'source'
New-Item -ItemType Directory -Path $sourceRoot -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $RepositoryRoot 'virtualcam\include') `
    -Destination $sourceRoot -Recurse -Force
Copy-Item -LiteralPath (Join-Path $RepositoryRoot 'virtualcam\src') `
    -Destination $sourceRoot -Recurse -Force

$utilityModuleManifest = Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1'
if (-not (Test-Path -LiteralPath $utilityModuleManifest)) {
    throw "Windows PowerShell Utility module manifest is missing: $utilityModuleManifest"
}
Import-Module -Name $utilityModuleManifest -ErrorAction Stop

$manifest = [ordered]@{
    timestampUtc = [DateTime]::UtcNow.ToString('o')
    architecture = 'x64'
    configuration = 'Release'
    sdk = 'Windows 10.0.22621.0'
    clsid = '{B9F21301-DF91-4F89-AA49-94484F37218E}'
    dllSha256 = (Get-FileHash -LiteralPath $dllPath -Algorithm SHA256).Hash
    harnessSha256 = (Get-FileHash -LiteralPath $harnessPath -Algorithm SHA256).Hash
}
$manifest | ConvertTo-Json -Depth 3 |
    Set-Content -LiteralPath (Join-Path $outputRoot 'host-manifest.json') -Encoding UTF8

$escapedInput = [System.Security.SecurityElement]::Escape($inputRoot)
$escapedOutput = [System.Security.SecurityElement]::Escape($outputRoot)
$configuration = @"
<Configuration>
  <VGpu>Disable</VGpu>
  <Networking>Disable</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <PrinterRedirection>Disable</PrinterRedirection>
  <AudioInput>Disable</AudioInput>
  <VideoInput>Disable</VideoInput>
  <MappedFolders>
    <MappedFolder>
      <HostFolder>$escapedInput</HostFolder>
      <SandboxFolder>C:\LocalCamera\Input</SandboxFolder>
      <ReadOnly>true</ReadOnly>
    </MappedFolder>
    <MappedFolder>
      <HostFolder>$escapedOutput</HostFolder>
      <SandboxFolder>C:\LocalCamera\Output</SandboxFolder>
      <ReadOnly>false</ReadOnly>
    </MappedFolder>
  </MappedFolders>
  <LogonCommand>
    <Command>powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\LocalCamera\Input\run-in-sandbox.ps1</Command>
  </LogonCommand>
</Configuration>
"@
Set-Content -LiteralPath $wsbPath -Value $configuration -Encoding UTF8
Write-Output "SANDBOX_RUN_ROOT=$runRoot"
Write-Output "SANDBOX_OUTPUT=$outputRoot"
Write-Output "ISOLATION: Networking, vGPU, clipboard, printer, audio input and video input disabled."

$sandboxProcess = Start-Process -FilePath $sandboxExecutable `
    -ArgumentList "`"$wsbPath`"" -PassThru
$deadline = [DateTime]::UtcNow.AddMinutes($TimeoutMinutes)
$lastProgress = [DateTime]::UtcNow
while (-not (Test-Path -LiteralPath (Join-Path $outputRoot 'DONE.txt')) -and
       [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Seconds 5
    if (([DateTime]::UtcNow - $lastProgress).TotalSeconds -ge 15) {
        $lastProgress = [DateTime]::UtcNow
        $runLog = Join-Path $outputRoot 'run.log'
        if (Test-Path -LiteralPath $runLog) {
            $lastLine = Get-Content -LiteralPath $runLog -Tail 1
            Write-Output "SANDBOX_PROGRESS=$lastLine"
        } else {
            Write-Output 'SANDBOX_PROGRESS=waiting for LogonCommand startup'
        }
    }
}

$donePath = Join-Path $outputRoot 'DONE.txt'
if (-not (Test-Path -LiteralPath $donePath)) {
    $sandboxProcess.Refresh()
    $guestLog = Join-Path $outputRoot 'sandbox-transcript.txt'
    $lastGuestLines = if (Test-Path -LiteralPath $guestLog) {
        (Get-Content -LiteralPath $guestLog -Tail 20) -join "`n"
    } else {
        'No Sandbox LogonCommand transcript was produced.'
    }
    if (-not $sandboxProcess.HasExited) {
        $sandboxProcess.Kill()
        $sandboxProcess.WaitForExit(10000) | Out-Null
    }
    Set-Content -LiteralPath (Join-Path $outputRoot 'host-timeout.txt') `
        -Value "Timed out after $TimeoutMinutes minutes.`n$lastGuestLines"
    Stop-Transcript | Out-Null
    throw "Windows Sandbox did not finish within $TimeoutMinutes minutes. Evidence: $outputRoot"
}

$completion = (Get-Content -LiteralPath $donePath -Raw).Trim()
Write-Output "SANDBOX_COMPLETION=$completion"
if (Test-Path -LiteralPath (Join-Path $outputRoot 'result.json')) {
    Get-Content -LiteralPath (Join-Path $outputRoot 'result.json') -Raw
}
Write-Output "EVIDENCE_PATH=$outputRoot"
Stop-Transcript | Out-Null
if ($completion -ne 'COMPLETED') {
    throw "Sandbox test did not meet all evidence gates. Review $outputRoot"
}
