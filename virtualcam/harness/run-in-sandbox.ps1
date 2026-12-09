param(
    [string]$InputRoot = 'C:\LocalCamera\Input',
    [string]$OutputRoot = 'C:\LocalCamera\Output'
)

$ErrorActionPreference = 'Stop'
$clsid = '{B9F21301-DF91-4F89-AA49-94484F37218E}'
$friendlyName = 'LocalCamera-F4-T01-Sandbox'
$installRoot = Join-Path $env:ProgramFiles 'LocalCamera\F4-T01'
$dllName = 'LocalCameraMediaSource.dll'
$harnessName = 'localcamera_virtualcam_harness.exe'
$dllPath = Join-Path $installRoot $dllName
$harnessPath = Join-Path $installRoot $harnessName
$clsidPath = "HKLM:\SOFTWARE\Classes\CLSID\$clsid\InprocServer32"
$frameServerProvider = '{9E22A3ED-7B32-4B99-B6C2-21DD6ACE01E1}'
$kernelProcessProvider = '{22FB2CD6-0E7B-422B-A0C7-2FAD1FD0E716}'
$kernelFileProvider = '{EDD08927-9CC4-4E65-B970-C2560FB5C289}'
$frameTraceName = 'LocalCameraF4FrameServer'
$fileTraceName = 'LocalCameraF4FileIO'
$imageTraceName = 'LocalCameraF4ImageLoad'
$frameTracePath = Join-Path $OutputRoot 'frameserver.etl'
$fileTracePath = Join-Path $OutputRoot 'fileio.etl'
$imageTracePath = Join-Path $OutputRoot 'image.etl'
$moduleEvidencePath = Join-Path $OutputRoot 'frameserver-module-evidence.txt'
$profileRoot = $env:USERPROFILE.TrimEnd('\') + '\'
$startedFrameTrace = $false
$startedFileTrace = $false
$startedImageTrace = $false
$harnessExitCode = 1
$cleanupVerified = $false
$frameServerModuleObserved = $false
$frameServerProviderMatched = $false
$staticInspectionPassed = $false
$fileTraceSupported = $false
$fileTraceParsed = $false
$fileTraceNonEmpty = $false
$fileTraceFoundProfileIo = $false
$failure = $null
$failureStage = $null
$runStartedUtc = [DateTime]::UtcNow
$pnpCameraCountBefore = 0
$pnpCameraCountAfter = 0
$frameServerServiceStateBefore = 'unknown'
$frameServerServiceStateAfter = 'unknown'
$consentWebcamHklmValue = 'absent'
$consentWebcamHkcuValue = 'absent'
$imageLoadObserved = $false
$removeFailed = $false
$stagingArtifactsRemoved = $false
$trackedProcessIds = [System.Collections.Generic.HashSet[int]]::new()
$frameServerServiceProcessIds = [System.Collections.Generic.HashSet[int]]::new()

New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
Start-Transcript -Path (Join-Path $OutputRoot 'sandbox-transcript.txt') -Force | Out-Null

function Write-ResultLine([string]$Message) {
    Write-Output $Message
    Add-Content -LiteralPath (Join-Path $OutputRoot 'run.log') -Value $Message
}

function Invoke-TraceStart([string]$Name, [string]$Provider, [string]$Path) {
    $keywords = if ($Name -eq $frameTraceName) { '0xC000000000000000' } else { '0xFFFFFFFF' }
    $level = if ($Name -eq $imageTraceName) { '4' } else { '5' }
    if ($Name -eq $imageTraceName) { $keywords = '0x40' }
    $commandOutput = & logman.exe start $Name -ets -o $Path -p $Provider $keywords $level 2>&1
    $exitCode = $LASTEXITCODE
    $commandOutput | Add-Content -LiteralPath (Join-Path $OutputRoot 'trace-start.log')
    return ($exitCode -eq 0)
}

function Save-ServiceState([string]$Path) {
    $states = @()
    foreach ($name in @('FrameServer', 'FrameServerMonitor')) {
        try {
            "=== $name ===" | Add-Content -LiteralPath $Path
            $scOutput = & sc.exe query $name 2>&1
            ($scOutput | Out-String) | Add-Content -LiteralPath $Path
            $svc = Get-CimInstance Win32_Service -Filter "Name='$name'" -ErrorAction Stop
            "StartName=$($svc.StartName) ProcessId=$($svc.ProcessId) State=$($svc.State)" |
                Add-Content -LiteralPath $Path
            $states += "$name=$($svc.State)"
        } catch { "SERVICE_QUERY_FAILED $name $($_.Exception.GetType().Name)" | Add-Content -LiteralPath $Path }
    }
    return ($states -join ',')
}

function Get-FrameServerServicePids {
    $pids = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($name in @('FrameServer', 'FrameServerMonitor')) {
        try {
            $service = Get-CimInstance Win32_Service -Filter "Name='$name'" -ErrorAction Stop
            if ($service.ProcessId -gt 0) { $null = $pids.Add([int]$service.ProcessId) }
        } catch { }
    }
    try {
        Get-CimInstance Win32_Process -Filter "Name='svchost.exe'" -ErrorAction Stop |
            Where-Object { $_.CommandLine -match '(?i)-k\s+(Camera|CameraMonitor)\b' } |
            ForEach-Object { if ($_.ProcessId -gt 0) { $null = $pids.Add([int]$_.ProcessId) } }
    } catch { }
    return @($pids)
}

function Save-PnpCamera([string]$Path) {
    try {
        $devices = @(Get-PnpDevice -Class Camera -ErrorAction Stop |
            Select-Object Status, FriendlyName, InstanceId)
        $devices | Format-Table -AutoSize | Out-String | Set-Content -LiteralPath $Path
        return $devices.Count
    } catch {
        "PNP_QUERY_FAILED $($_.Exception.GetType().Name)" | Set-Content -LiteralPath $Path
        return 0
    }
}

function Observe-FrameServerModule {
    foreach ($processId in (Get-FrameServerServicePids)) {
        $null = $frameServerServiceProcessIds.Add([int]$processId)
    }
    $observed = $false
    foreach ($processId in @($frameServerServiceProcessIds)) {
        $null = $trackedProcessIds.Add([int]$processId)
        try {
            $serviceProcess = Get-Process -Id $processId -ErrorAction Stop
            $module = @($serviceProcess.Modules | Where-Object {
                $_.FileName -and [string]::Equals($_.FileName, $dllPath, [StringComparison]::OrdinalIgnoreCase)
            })
            if ($module.Count -gt 0) {
                $line = "OBSERVED serviceProcess=$($serviceProcess.ProcessName) pid=$processId dll=$($module[0].FileName)"
                if (-not (Test-Path -LiteralPath $moduleEvidencePath) -or
                    -not (Select-String -LiteralPath $moduleEvidencePath -SimpleMatch "pid=$processId" -Quiet)) {
                    Add-Content -LiteralPath $moduleEvidencePath -Value $line
                }
                $observed = $true
            }
        } catch {
            Add-Content -LiteralPath $moduleEvidencePath -Value "MODULE_ENUMERATION_UNAVAILABLE pid=$processId error=$($_.Exception.GetType().Name)"
        }
    }
    return $observed
}

function Test-AttributedFrameServerEvents([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        $rawXml = Get-Content -LiteralPath $Path -Raw
        $rawXml = $rawXml -replace '^\uFEFF', ''
        $rawXml = $rawXml -replace '^\s*<\?xml[^?]*\?>\s*', ''
        if ($rawXml -match '^\s*<Event(?:\s|>)' -and $rawXml -notmatch '^\s*<Events(?:\s|>)') {
            $rawXml = "<Events>$rawXml</Events>"
        }
        [xml]$document = $rawXml
        foreach ($eventNode in $document.SelectNodes("//*[local-name()='Event']")) {
            if ($eventNode.OuterXml -notmatch 'LocalCamera-F4-T01-Sandbox|B9F21301-DF91-4F89-AA49-94484F37218E|LocalCameraMediaSource\.dll') { continue }
            $execution = $eventNode.SelectSingleNode(".//*[local-name()='Execution']")
            $timeCreated = $eventNode.SelectSingleNode(".//*[local-name()='TimeCreated']")
            $processId = 0
            $timeText = if ($null -ne $timeCreated) { $timeCreated.GetAttribute('SystemTime') } else { '' }
            $eventTimeOffset = [DateTimeOffset]::MinValue
            $hasExplicitZone = $timeText -match '(?:Z|[+-]\d{2}:\d{2})$'
            $timeValid = $hasExplicitZone -and
                [DateTimeOffset]::TryParse($timeText, [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::None, [ref]$eventTimeOffset) -and
                $eventTimeOffset.UtcDateTime -ge $runStartedUtc
            $pidAssigned = $null -ne $execution -and
                [int]::TryParse($execution.GetAttribute('ProcessID'), [ref]$processId) -and
                $frameServerServiceProcessIds.Contains($processId)
            if ($pidAssigned -and $timeValid) {
                $script:frameServerProviderMatched = $true
                Add-Content -LiteralPath (Join-Path $OutputRoot 'frameserver-events.txt') -Value "ATTRIBUTED pid=$processId $($eventNode.OuterXml)"
            } elseif (-not $timeValid) {
                Add-Content -LiteralPath (Join-Path $OutputRoot 'frameserver-events.txt') -Value "STALE_OR_UNTIMED pid=$processId timestamp=$timeText $($eventNode.OuterXml)"
            } else {
                Add-Content -LiteralPath (Join-Path $OutputRoot 'frameserver-events.txt') -Value "UNATTRIBUTED $($eventNode.OuterXml)"
            }
        }
    } catch {
        Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') -Value "FRAME_EVENT_PARSE_FAILED $($_.Exception.GetType().Name)"
    }
}

function Invoke-Harness([string[]]$Arguments, [int]$TimeoutSeconds = 120) {
    $stdout = Join-Path $OutputRoot ('harness-' + ($Arguments -join '-').Replace('--', '') + '.out.txt')
    $stderr = Join-Path $OutputRoot ('harness-' + ($Arguments -join '-').Replace('--', '') + '.err.txt')
    $startParameters = @{
        FilePath = $harnessPath
        WorkingDirectory = $installRoot
        PassThru = $true
        RedirectStandardOutput = $stdout
        RedirectStandardError = $stderr
    }
    if ($Arguments.Count -gt 0) {
        $startParameters.ArgumentList = $Arguments
    }
    $harnessProc = Start-Process @startParameters
    $null = $trackedProcessIds.Add([int]$harnessProc.Id)
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    while (-not $harnessProc.HasExited -and [DateTime]::UtcNow -lt $deadline) {
        if ($Arguments.Count -eq 0 -and (Observe-FrameServerModule)) {
            $script:frameServerModuleObserved = $true
        }
        Start-Sleep -Milliseconds 200
        $harnessProc.Refresh()
    }
    if (-not $harnessProc.HasExited) {
        Write-ResultLine "TIMEOUT harness pid=$($harnessProc.Id) after ${TimeoutSeconds}s" | Out-Null
        Stop-Process -Id $harnessProc.Id -Force -ErrorAction SilentlyContinue
        return 124
    }
    $harnessProc.WaitForExit()
    $hasExitedBeforeRefresh = $harnessProc.HasExited
    $harnessProc.Refresh()
    $hasExitedAfterRefresh = $harnessProc.HasExited
    try {
        Write-ResultLine "PROCESS_DIAGNOSTIC type=$($harnessProc.GetType().FullName) HasExitedBeforeRefresh=$hasExitedBeforeRefresh HasExitedAfterRefresh=$hasExitedAfterRefresh"
    } catch { }
    foreach ($timeProperty in @('StartTime', 'ExitTime')) {
        try { Write-ResultLine "PROCESS_DIAGNOSTIC $timeProperty=$($harnessProc.$timeProperty.ToUniversalTime().ToString('o'))" }
        catch { Write-ResultLine "PROCESS_DIAGNOSTIC $timeProperty unavailable=$($_.Exception.GetType().Name)" }
    }
    $exitCode = $null
    try { $exitCode = $harnessProc.ExitCode }
    catch { Write-ResultLine "PROCESS_DIAGNOSTIC ExitCodeReadFailed=$($_.Exception.GetType().Name)" }
    try {
        $stdoutBytes = (Get-Item -LiteralPath $stdout -ErrorAction Stop).Length
    } catch { $stdoutBytes = 0 }
    try {
        $stderrBytes = (Get-Item -LiteralPath $stderr -ErrorAction Stop).Length
    } catch { $stderrBytes = 0 }
    Write-ResultLine "PROCESS_DIAGNOSTIC stdoutBytes=$stdoutBytes stderrBytes=$stderrBytes"
    if ($null -eq $exitCode) {
        Write-ResultLine "PROCESS_EXIT_CODE_UNAVAILABLE pid=$($harnessProc.Id)"
        throw "Process exit code was unavailable after WaitForExit (pid=$($harnessProc.Id))."
    }
    return [int]$exitCode
}

function Convert-TraceToXml([string]$TracePath, [string]$XmlPath) {
    if (-not (Test-Path -LiteralPath $TracePath)) {
        return $false
    }
    $commandOutput = & tracerpt.exe $TracePath -o $XmlPath -of XML -y 2>&1
    $exitCode = $LASTEXITCODE
    $commandOutput | Add-Content -LiteralPath (Join-Path $OutputRoot 'trace-convert.log')
    return ($exitCode -eq 0 -and (Test-Path -LiteralPath $XmlPath))
}

try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Sandbox LogonCommand is not elevated; refusing to write HKLM camera registration.'
    }

    $sourceFiles = Get-ChildItem -LiteralPath (Join-Path $InputRoot 'source') `
        -Recurse -File | Where-Object { $_.Extension -in @('.cpp', '.h') }
    $forbiddenApi = '\b(CreateFile[AW]?|DeleteFile[AW]?|MoveFile[AW]?|CopyFile[AW]?|FindFirstFile[AW]?|_wfopen|fopen|std::filesystem|std::fstream|SHGetKnownFolderPath|SHGetFolderPath|GetEnvironmentVariable[AW]?|FOLDERID_Profile|CSIDL_PROFILE)\b'
    $profileReferences = '(?i)(%USERPROFILE%|%APPDATA%|FOLDERID_Profile|CSIDL_PROFILE|\\Users\\[^\\]+\\(AppData|Documents|Desktop))'
    $violations = @()
    foreach ($file in $sourceFiles) {
        $hits = Select-String -LiteralPath $file.FullName -Pattern $forbiddenApi, $profileReferences
        if ($hits) {
            $violations += $hits
        }
    }
    if ($violations.Count -gt 0) {
        $violations | ForEach-Object {
            Write-ResultLine "STATIC_INSPECTION_FAIL $($_.Path):$($_.LineNumber): $($_.Line.Trim())"
        }
        throw 'Static profile-I/O inspection found a forbidden API/reference.'
    }
    $staticInspectionPassed = $true
    Write-ResultLine "STATIC_INSPECTION_PASS files=$($sourceFiles.Count) forbiddenFileApi=0 profilePathReference=0"

    $harnessSource = Join-Path $InputRoot 'LocalCameraMediaSource.dll'
    $harnessSourcePath = Join-Path $InputRoot $harnessName
    if (-not (Test-Path -LiteralPath $harnessSource) -or
        -not (Test-Path -LiteralPath $harnessSourcePath)) {
        throw 'Staged DLL or harness executable is missing.'
    }

    New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
    Copy-Item -LiteralPath $harnessSource -Destination $dllPath -Force
    Copy-Item -LiteralPath $harnessSourcePath -Destination $harnessPath -Force
    New-Item -Path $clsidPath -Force | Out-Null
    Set-Item -LiteralPath $clsidPath -Value $dllPath
    New-ItemProperty -LiteralPath $clsidPath -Name ThreadingModel -PropertyType String `
        -Value 'Both' -Force | Out-Null
    Write-ResultLine "COM registration staged in disposable Sandbox only: $clsidPath -> $dllPath"

    $aclBeforePath = Join-Path $OutputRoot 'acl-before.txt'
    foreach ($aclPath in @($installRoot, $dllPath)) {
        "=== $aclPath ===" | Add-Content -LiteralPath $aclBeforePath
        & icacls.exe $aclPath 2>&1 | Add-Content -LiteralPath $aclBeforePath
    }
    $grantOutput = & icacls.exe $installRoot /grant '*S-1-5-19:(OI)(CI)RX' '*S-1-1-0:(OI)(CI)RX' /T /C 2>&1
    if ($LASTEXITCODE -ne 0) { Write-ResultLine "ACL_GRANT_FAILED $grantOutput" }
    $aclAfterPath = Join-Path $OutputRoot 'acl-after.txt'
    foreach ($aclPath in @($installRoot, $dllPath)) {
        "=== $aclPath ===" | Add-Content -LiteralPath $aclAfterPath
        & icacls.exe $aclPath 2>&1 | Add-Content -LiteralPath $aclAfterPath
    }
    $frameServerServiceStateBefore = Save-ServiceState (Join-Path $OutputRoot 'services-before.txt')
    foreach ($serviceName in @('FrameServer', 'FrameServerMonitor')) {
        try { Start-Service -Name $serviceName -ErrorAction Stop; Write-ResultLine "SERVICE_START_OK $serviceName" }
        catch { Write-ResultLine "SERVICE_START_FAILED $serviceName $($_.Exception.GetType().Name)" }
    }
    $servicePids = @(Get-FrameServerServicePids)
    foreach ($servicePid in $servicePids) { $null = $frameServerServiceProcessIds.Add([int]$servicePid) }
    "SERVICE_PIDS=$($servicePids -join ',')" | Add-Content -LiteralPath (Join-Path $OutputRoot 'services-before.txt')
    $pnpCameraCountBefore = Save-PnpCamera (Join-Path $OutputRoot 'pnp-camera-before.txt')
    $consentPath = Join-Path $OutputRoot 'consent-store.txt'
    foreach ($key in @(
        'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam',
        'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam',
        'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam\NonPackaged',
        'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam\NonPackaged',
        'HKLM\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy',
        'HKCU\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy',
        'HKLM\SOFTWARE\Policies\Microsoft\Windows\Camera'
    )) {
        $previousErrorActionPreference = $ErrorActionPreference
        $code = -1
        try {
            $ErrorActionPreference = 'Continue'
            $out = & reg.exe query $key /s 2>&1
            $code = $LASTEXITCODE
        } catch {
            $out = @("INVOCATION_ERROR $($_.Exception.GetType().Name)")
            "INVOCATION_ERROR $($_.Exception.GetType().Name)" |
                Add-Content -LiteralPath $consentPath
        } finally {
            $ErrorActionPreference = $previousErrorActionPreference
        }
        "=== $key exit=$code ===" | Add-Content -LiteralPath $consentPath
        if ($code -ne 0) { 'NOT_FOUND_OR_QUERY_FAILED' | Add-Content -LiteralPath $consentPath }
        $out | Add-Content -LiteralPath $consentPath
        if ($key -eq 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam' -and $code -eq 0) {
            $consentWebcamHklmValue = if (($out -join "`n") -match 'Value\s+REG_SZ\s+(Allow|Deny)') { $Matches[1] } else { 'absent' }
        }
        if ($key -eq 'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam' -and $code -eq 0) {
            $consentWebcamHkcuValue = if (($out -join "`n") -match 'Value\s+REG_SZ\s+(Allow|Deny)') { $Matches[1] } else { 'absent' }
        }
    }

    $startedFrameTrace = Invoke-TraceStart $frameTraceName $frameServerProvider $frameTracePath
    Write-ResultLine "FRAME_ETW_STARTED=$startedFrameTrace"
    $startedFileTrace = Invoke-TraceStart $fileTraceName $kernelFileProvider $fileTracePath
    $fileTraceSupported = $startedFileTrace
    Write-ResultLine "KERNEL_FILE_ETW_STARTED=$startedFileTrace"
    $startedImageTrace = Invoke-TraceStart $imageTraceName $kernelProcessProvider $imageTracePath
    Write-ResultLine "IMAGE_ETW_STARTED=$startedImageTrace"

    $failureStage = 'harness'
    $harnessExitCode = Invoke-Harness -Arguments @() -TimeoutSeconds 120
    Write-ResultLine "HARNESS_EXIT_CODE=$harnessExitCode"
    if ($harnessExitCode -ne 0) {
      throw "Camera harness failed with exit code $harnessExitCode."
    }

    $absentExitCode = Invoke-Harness -Arguments @('--verify-absent') -TimeoutSeconds 30
    $cleanupVerified = $absentExitCode -eq 0
    Write-ResultLine "CAMERA_CLEANUP_VERIFIED=$cleanupVerified"
    if (-not $cleanupVerified) {
        $failureStage = 'cleanup'
        throw 'The test camera remained enumerated after cleanup/recovery.'
    }
} catch {
    $failure = $_.Exception.Message
    Write-ResultLine "RUN_FAILURE=$failure"
} finally {
    try {
    if (-not $cleanupVerified -and (Test-Path -LiteralPath $harnessPath)) {
        try {
            $recoveryExitCode = Invoke-Harness -Arguments @('--remove-existing') -TimeoutSeconds 30
            Write-ResultLine "FINAL_RECOVERY_REMOVE_EXIT_CODE=$recoveryExitCode"
        } catch {
            $failure = "RECOVERY_FAILED remove-existing: $($_.Exception.GetType().Name)"
            $failureStage = 'cleanup'
            Write-ResultLine $failure
        }
        try {
            $verifyExitCode = Invoke-Harness -Arguments @('--verify-absent') -TimeoutSeconds 30
            $cleanupVerified = $verifyExitCode -eq 0
            Write-ResultLine "FINAL_CAMERA_CLEANUP_VERIFIED=$cleanupVerified"
        } catch {
            $cleanupVerified = $false
            $failure = "RECOVERY_FAILED verify-absent: $($_.Exception.GetType().Name)"
            $failureStage = 'cleanup'
            Write-ResultLine $failure
        }
    }

    if ($startedFrameTrace) {
        & logman.exe stop $frameTraceName -ets 2>&1 | ForEach-Object { Write-Output $_ }
    }
    if ($startedFileTrace) {
        & logman.exe stop $fileTraceName -ets 2>&1 | ForEach-Object { Write-Output $_ }
    }
    if ($startedImageTrace) { & logman.exe stop $imageTraceName -ets 2>&1 | ForEach-Object { Write-Output $_ } }

    if (Test-Path -LiteralPath $frameTracePath) {
        $frameXml = Join-Path $OutputRoot 'frameserver.xml'
        if (Convert-TraceToXml $frameTracePath $frameXml) {
            Test-AttributedFrameServerEvents $frameXml
        }
    }
    if (Test-Path -LiteralPath $fileTracePath) {
        $fileTraceNonEmpty = (Get-Item -LiteralPath $fileTracePath).Length -gt 0
        $fileXml = Join-Path $OutputRoot 'fileio.xml'
        if (Convert-TraceToXml $fileTracePath $fileXml) {
            try {
                [xml]$fileTraceDocument = Get-Content -LiteralPath $fileXml -Raw
                $traceEvents = $fileTraceDocument.SelectNodes("//*[local-name()='Event']")
                $fileTraceParsed = $false
                $matchedEvents = 0
                foreach ($traceEvent in $traceEvents) {
                    $execution = $traceEvent.SelectSingleNode(".//*[local-name()='Execution']")
                    if ($null -eq $execution) {
                        continue
                    }
                    $processId = 0
                    if (-not [int]::TryParse($execution.GetAttribute('ProcessID'), [ref]$processId) -or
                        -not $trackedProcessIds.Contains($processId)) {
                        continue
                    }
                    $matchedEvents++
                    $eventXml = $traceEvent.OuterXml
                    if ($eventXml.IndexOf($profileRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                        $fileTraceFoundProfileIo = $true
                        Add-Content -LiteralPath (Join-Path $OutputRoot 'profile-fileio-events.txt') `
                            -Value "pid=$processId $eventXml"
                    }
                }
                Add-Content -LiteralPath (Join-Path $OutputRoot 'fileio-summary.txt') `
                    -Value "parsedEvents=$($traceEvents.Count) trackedProcessEvents=$matchedEvents profileRoot=$profileRoot"
                $fileTraceParsed = ($traceEvents.Count -gt 0) -and ($matchedEvents -gt 0) -and $fileTraceNonEmpty
            } catch {
                Add-Content -LiteralPath (Join-Path $OutputRoot 'fileio-summary.txt') `
                    -Value "TRACE_PARSE_FAILED=$($_.Exception.GetType().Name)"
                $fileTraceParsed = $false
            }
        }
    }
    if (Test-Path -LiteralPath $imageTracePath) {
        $imageXml = Join-Path $OutputRoot 'image.xml'
        if (Convert-TraceToXml $imageTracePath $imageXml) {
            try {
                [xml]$doc = Get-Content -LiteralPath $imageXml -Raw
                $nodes = $doc.SelectNodes("//*[local-name()='Event']")
                foreach ($node in $nodes) {
                    $eventXml = $node.OuterXml
                    if ($eventXml -match '(?i)LocalCameraMediaSource\.dll') {
                        $imageLoadObserved = $true
                        $exec = $node.SelectSingleNode(".//*[local-name()='Execution']")
                        $timeNode = $node.SelectSingleNode(".//*[local-name()='TimeCreated']")
                        $processIdText = if ($null -ne $exec) { $exec.GetAttribute('ProcessID') } else { 'unknown' }
                        $timestamp = if ($null -ne $timeNode) { $timeNode.GetAttribute('SystemTime') } else { 'unknown' }
                        $matchText = [regex]::Match($eventXml, '(?i).{0,80}LocalCameraMediaSource\.dll.{0,80}').Value
                        Add-Content -LiteralPath (Join-Path $OutputRoot 'image-loads.txt') -Value "pid=$processIdText timestamp=$timestamp match=$matchText"
                    }
                }
            } catch { Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') -Value "IMAGE_PARSE_FAILED $($_.Exception.GetType().Name)" }
        }
    }

    if (Test-Path -LiteralPath $clsidPath) {
        try { Remove-Item -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\$clsid" -Recurse -Force }
        catch { $removeFailed = $true; $failure = "REMOVE_FAILED CLSID: $($_.Exception.GetType().Name)"; Write-ResultLine $failure }
    }
    if (Test-Path -LiteralPath $installRoot) {
        try { Remove-Item -LiteralPath $installRoot -Recurse -Force }
        catch { $removeFailed = $true; $failure = "REMOVE_FAILED installRoot: $($_.Exception.GetType().Name)"; Write-ResultLine $failure }
    }
    $clsidRoot = "HKLM:\SOFTWARE\Classes\CLSID\$clsid"
    $clsidRemains = Test-Path -LiteralPath $clsidRoot
    $installRootRemains = Test-Path -LiteralPath $installRoot
    $stagingArtifactsRemoved = -not $clsidRemains -and -not $installRootRemains
    if ($clsidRemains) {
        $removeFailed = $true
        $failure = "REMOVE_FAILED CLSID remains: $clsidRoot"
        Write-ResultLine $failure
    }
    if ($installRootRemains) {
        $removeFailed = $true
        $failure = "REMOVE_FAILED installRoot remains: $installRoot"
        Write-ResultLine $failure
    }
    if ($removeFailed) { $failureStage = 'cleanup'; $cleanupVerified = $false }
    $pnpCameraCountAfter = Save-PnpCamera (Join-Path $OutputRoot 'pnp-camera-after.txt')
    $frameServerServiceStateAfter = Save-ServiceState (Join-Path $OutputRoot 'services-after.txt')

    foreach ($channel in @(
        'Microsoft-Windows-MF-FrameServer/Camera_FrameServer',
        'Microsoft-Windows-MF-FrameServer/Camera_DeviceMFT'
    )) {
        try {
            $safeName = $channel.Split('/')[-1]
            Get-WinEvent -LogName $channel -MaxEvents 200 -ErrorAction Stop |
                Select-Object TimeCreated, Id, ProcessId, Message |
                Format-List | Out-String |
                Set-Content -LiteralPath (Join-Path $OutputRoot "$safeName-events.txt")
        } catch {
            Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') `
                -Value "$channel unavailable: $($_.Exception.GetType().Name)"
        }
        try {
            $safeName = $channel.Split('/')[-1]
            $rawChannelPath = Join-Path $OutputRoot "$safeName-xml.txt"
            & wevtutil.exe qe $channel /f:xml /c:200 2>&1 | Set-Content -LiteralPath $rawChannelPath
            if ($channel -eq 'Microsoft-Windows-MF-FrameServer/Camera_FrameServer') {
                Test-AttributedFrameServerEvents $rawChannelPath
            }
        } catch { Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') -Value "WEVTUTIL_FAILED $channel $($_.Exception.GetType().Name)" }
    }
    foreach ($logName in @('System', 'Application')) {
        try {
            Get-WinEvent -FilterHashtable @{ LogName=$logName; StartTime=$runStartedUtc; Level=@(1,2,3) } -ErrorAction Stop |
                Select-Object ProviderName, Id, TimeCreated, Message |
                Format-List | Out-String | Set-Content -LiteralPath (Join-Path $OutputRoot "$($logName.ToLower())-errors.txt")
        } catch { Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') -Value "$logName query failed: $($_.Exception.GetType().Name)" }
    }

    $result = [ordered]@{
        harnessExitCode = $harnessExitCode
        cameraCleanupVerified = $cleanupVerified
        frameServerModuleObserved = $frameServerModuleObserved
        frameServerProviderMatched = $frameServerProviderMatched
        frameServerActivationEvidence = $frameServerModuleObserved -or $frameServerProviderMatched
        frameServerEvidenceFile = (Test-Path -LiteralPath $moduleEvidencePath)
        staticInspectionPassed = $staticInspectionPassed
        kernelFileTraceSupported = $fileTraceSupported -and $fileTraceParsed
        fileTraceNonEmpty = $fileTraceNonEmpty
        stagingArtifactsRemoved = $stagingArtifactsRemoved
        profileFileIoFound = $fileTraceFoundProfileIo
        profileRoot = $profileRoot
        failure = $failure
        timestampUtc = [DateTime]::UtcNow.ToString('o')
        frameServerEtwKeywords = '0xC000000000000000'
        imageLoadObserved = $imageLoadObserved
        frameServerServiceStateBefore = $frameServerServiceStateBefore
        frameServerServiceStateAfter = $frameServerServiceStateAfter
        consentWebcamHklmValue = $consentWebcamHklmValue
        consentWebcamHkcuValue = $consentWebcamHkcuValue
        pnpCameraCountBefore = $pnpCameraCountBefore
        pnpCameraCountAfter = $pnpCameraCountAfter
        failureStage = $failureStage
    }
    $resultPath = Join-Path $OutputRoot 'result.json'
    $result | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $resultPath -Encoding UTF8
    $complete = ($failure -eq $null) -and $cleanupVerified -and
        ($frameServerModuleObserved -or $frameServerProviderMatched) -and
        $staticInspectionPassed -and
        $fileTraceSupported -and $fileTraceParsed -and
        $fileTraceNonEmpty -and
        $stagingArtifactsRemoved -and
        -not $fileTraceFoundProfileIo
    Set-Content -LiteralPath (Join-Path $OutputRoot 'DONE.txt') `
        -Value ($(if ($complete) { 'COMPLETED' } else { 'INCOMPLETE' })) -Encoding ASCII
    Stop-Transcript | Out-Null
    } catch {
        $failure = "FINALLY_DIAGNOSTIC_FAILED $($_.Exception.GetType().Name)"
        try {
            Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') -Value $failure
            $fallbackResult = [ordered]@{
                harnessExitCode = $harnessExitCode
                cameraCleanupVerified = $false
                stagingArtifactsRemoved = $false
                failure = $failure
                failureStage = 'cleanup'
                timestampUtc = [DateTime]::UtcNow.ToString('o')
            }
            $fallbackResult | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $OutputRoot 'result.json') -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $OutputRoot 'DONE.txt') -Value 'INCOMPLETE' -Encoding ASCII
        } catch { }
        try { Stop-Transcript | Out-Null } catch { }
    } finally {
        try { shutdown.exe /s /t 3 /c 'LocalCamera F4-T01 automated Sandbox run completed.' }
        catch { Add-Content -LiteralPath (Join-Path $OutputRoot 'eventlog-notes.txt') -Value "SHUTDOWN_FAILED $($_.Exception.GetType().Name)" }
    }
}
