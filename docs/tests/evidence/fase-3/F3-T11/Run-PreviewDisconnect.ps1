[CmdletBinding()]
param(
    [string]$Repo,
    [string]$EvidencePath,
    [ValidateSet('FT304','AT304','PT306')][string]$Mode = 'FT304'
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Repo)) {
    $Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\..')).Path
}
if ([string]::IsNullOrWhiteSpace($EvidencePath)) {
    $EvidencePath = Join-Path $env:LOCALAPPDATA (
        'Temp\opencode\F3T11-disconnect-' + [guid]::NewGuid().ToString('N') + '.json')
}
$Repo = [IO.Path]::GetFullPath($Repo)
$t10 = Join-Path $PSScriptRoot '..\F3-T10'
. (Join-Path $t10 'F3T10LT302.Device.ps1')
. (Join-Path $PSScriptRoot 'F3T11Disconnect.ps1')

$report = [ordered]@{
    schema = 'F3T11-FT304-v1'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'
    elapsedMs = 0; stages = [Collections.Generic.List[string]]::new()
    usbSamsungSelected = $false; packagesInstalled = $false; packagesIdleBefore = $false
    appInstalledSha256 = $null; testInstalledSha256 = $null
    appMatchesLocal = $false; testMatchesLocal = $false
    brokerServed = $false; dialogPeerMatched = $false; dialogNameObserved = $false
    previewSocketOwned = $false
    appProcessObserved = $false; appProcessStarted = $false
    instrumentationStarted = $false; cutIssued = $false
    instrumentationAliveBeforeCut = $false; instrumentationFailedBeforeCut = $false
    collectionInterruptedByDesign = $true; junitPassRequired = $false
    desktopSha256 = $null
    profileProof = [ordered]@{
        tauriProfileVerified = $false
        webViewProfileVerified = $false
        loopbackCdpOwned = $false
    }
    androidCleanupConfirmed = $false; disconnect = $null
}
if ($Mode -eq 'AT304') {
    $report.schema = 'F3T17-AT304-v1'
    $report.failure = 'NOT_STARTED'
    $report.collectionInterruptedByDesign = $false
    $report.junitPassRequired = $true
    $report.at304 = $null
    $report.at304JUnit = 'NOT_STARTED'
    . (Join-Path $PSScriptRoot '..\F3-T17\F3T17Acceptance.ps1')
}
if ($Mode -eq 'PT306') {
    $report.schema = 'F3T17-PT306-v1'
    $report.failure = 'NOT_STARTED'
    $report.collectionInterruptedByDesign = $false
    $report.junitPassRequired = $true
    $report.pt306 = [ordered]@{ status='INCOMPLETE'; failure='NOT_STARTED'; decodeMode='SOFTWARE_FORCED'; gpu=$null; latency=$null; framesDrawn=$null }
    $report.at304JUnit = 'NOT_STARTED'
    . (Join-Path $PSScriptRoot '..\F3-T17\F3T17Performance.ps1')
}
$clock = [Diagnostics.Stopwatch]::StartNew()
$phone = $null; $broker = $null; $androidTest = $null
$capture = $null; $stderrTask = $null
$ownedAppPid = $null
$adbPath = $null

function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge 285) { throw 'FT304_TOTAL_DEADLINE' }
    if ($Name -notmatch '^[a-z0-9-]{1,48}$') { throw 'FT304_STAGE_INVALID' }
    $report.stages.Add($Name)
    Write-Host "STAGE $Name"
}
try {
    Add-Stage 'usb-selection'
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $report.usbSamsungSelected = $true
    $adbPath = (Get-Command adb.exe -CommandType Application -ErrorAction Stop).Source
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    if (!$state.PackagesInstalled -or $state.PreexistingProcess -or !$state.SafeToStart) {
        throw 'FT304_PACKAGES_NOT_INSTALLED_OR_IDLE'
    }
    $report.packagesInstalled = $true; $report.packagesIdleBefore = $true
    $appApk = Join-Path $Repo 'mobile\android\app\build\outputs\apk\debug\app-debug.apk'
    $testApk = Join-Path $Repo 'mobile\android\app\build\outputs\apk\androidTest\debug\app-debug-androidTest.apk'
    if (!(Test-Path -LiteralPath $appApk -PathType Leaf) -or
        !(Test-Path -LiteralPath $testApk -PathType Leaf)) {
        throw 'FT304_LOCAL_APK_UNAVAILABLE'
    }
    $localAppHash = (Get-FileHash -LiteralPath $appApk -Algorithm SHA256).Hash
    $localTestHash = (Get-FileHash -LiteralPath $testApk -Algorithm SHA256).Hash
    $report.appInstalledSha256 = Get-InstalledPackageSha256 'com.localcamera.app'
    $report.testInstalledSha256 = Get-InstalledPackageSha256 'com.localcamera.app.test'
    $report.appMatchesLocal = $report.appInstalledSha256 -ceq $localAppHash
    $report.testMatchesLocal = $report.testInstalledSha256 -ceq $localTestHash
    if (!$report.appMatchesLocal -or !$report.testMatchesLocal) {
        throw 'FT304_INSTALLED_APK_MISMATCH'
    }

    if (-not ('F3T10PairingBroker' -as [type])) {
        Add-Type -Path (Join-Path $t10 'F3T10PairingBroker.cs')
    }
    if (-not ('F3T10InstrumentationCapture' -as [type])) {
        Add-Type -Path (Join-Path $t10 'F3T10InstrumentationCapture.cs')
    }
    try {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
    } catch {
        throw 'FT304_UIAUTOMATION_UNAVAILABLE'
    }
    $runtimeFile = Join-Path $PSScriptRoot 'F3T11SyntheticRuntime.ps1'
    . $runtimeFile
    if (-not (Get-Command Invoke-F3T11Runtime -ErrorAction SilentlyContinue)) {
        throw 'FT304_OWNED_RUNTIME_UNAVAILABLE'
    }
    $errorMessages = @(
        foreach ($locale in @('pt-BR','en')) {
            $localeFile = Join-Path $Repo ("packages\shared\src\i18n\$locale.json")
            $translation = Get-Content -LiteralPath $localeFile -Raw | ConvertFrom-Json
            [string]$translation.common.errors.connection_lost
        }
    )
    if ($errorMessages.Count -ne 2 -or $errorMessages.Where({ [string]::IsNullOrWhiteSpace($_) }).Count) {
        throw 'FT304_TRANSLATION_LOOKUP_FAILED'
    }

    $verify = {
        param($desktop,$hwnd)
        $script:ownedDesktop = $desktop
        if (!$desktop -or [IntPtr]$hwnd -eq [IntPtr]::Zero -or
            $desktop.Id -le 0 -or $desktop.HasExited) { throw 'FT304_DESKTOP_OWNERSHIP_INVALID' }
        $script:window = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$hwnd)
        if (!$script:window -or $script:window.Current.ProcessId -ne $desktop.Id) {
            throw 'FT304_WINDOW_OWNERSHIP_INVALID'
        }
        $desktopHash = [string]$desktop.F3T11Sha256
        $proof = $desktop.F3T11ProfileProof
        if ($desktopHash -notmatch '^[A-Fa-f0-9]{64}$' -or !$proof) {
            throw 'FT304_DESKTOP_PROFILE_PROOF_INVALID'
        }
        $report.desktopSha256 = $desktopHash.ToUpperInvariant()
        $report.profileProof.tauriProfileVerified = [bool]$proof.tauriProfileVerified
        $report.profileProof.webViewProfileVerified = [bool]$proof.webViewProfileVerified
        $report.profileProof.loopbackCdpOwned = [bool]$proof.loopbackCdpOwned
        if (!$report.profileProof.tauriProfileVerified -or
            !$report.profileProof.webViewProfileVerified -or
            !$report.profileProof.loopbackCdpOwned) { throw 'FT304_DESKTOP_PROFILE_PROOF_INCOMPLETE' }

        Add-Stage 'pairing-broker'
        $pair = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
        $route = Get-Lt302PairingRoute -Interfaces @($pair.interfaces) -PhoneAddresses @($phone.Addresses)
        Assert-Lt302WifiRoute $phone.Serial $route
        $script:broker = [F3T10PairingBroker]::new(
            [string]$pair.qrcodeUri,[string]$route.HostIp,[string]$route.PeerIp)
        $brokerAddress = '{0}:{1}' -f $route.HostIp,$broker.Port
        $runner = 'com.localcamera.app.test/androidx.test.runner.AndroidJUnitRunner'
        Start-AndroidInstrumentation @(
            '-s',$phone.Serial,'shell','am','instrument','-w','-r',
            '-e','class','com.localcamera.app.DeepLinkDispatchTest#actionView_deliversAndRedactsPairingData',
            '-e','pairingBroker',$brokerAddress,'-e','holdStreamingMs','60000',
            '-e','expectOneTimeApproval','true',$runner)

        Wait-Local { [bool]$broker.RequestServed } 45 'FT304_PAIRING_BROKER_TIMEOUT'
        $report.brokerServed = $true
        $broker.Dispose(); $script:broker = $null
        $report.instrumentationStarted = !$androidTest.HasExited
        if (!$report.instrumentationStarted -or $capture.Failed) { throw 'FT304_INSTRUMENTATION_NOT_RUNNING' }

        Add-Stage 'approval-and-stream-correlation'
        $escapedIp = ConvertTo-Json -Compress -InputObject ([string]$route.PeerIp)
        Wait-Local {
            [bool](Invoke-PreviewJS "(()=>{const d=document.querySelector('[data-testid=approval-dialog]'),b=document.querySelector('[data-testid=approval-body]');return !!d&&!!b&&b.textContent.includes($escapedIp)})()")
        } 45 'FT304_DIALOG_PEER_MISMATCH'
        $dialogProof = Invoke-PreviewJS "(()=>{const d=document.querySelector('[data-testid=approval-dialog]'),b=document.querySelector('[data-testid=approval-body]'),n=document.querySelector('[data-testid=approval-title]');return {peer:!!d&&!!b&&b.textContent.includes($escapedIp),name:!!n&&!!n.textContent.trim()}})()"
        if (!$dialogProof.peer -or !$dialogProof.name) { throw 'FT304_DIALOG_IDENTITY_INCOMPLETE' }
        $report.dialogPeerMatched = [bool]$dialogProof.peer
        $report.dialogNameObserved = [bool]$dialogProof.name
        if (!(Test-PreviewSocketOwned $desktop $pair $route)) {
            throw 'FT304_PREVIEW_SOCKET_NOT_OWNED'
        }
        $report.previewSocketOwned = $true
        $button = $null
        foreach ($label in @('Só desta vez','Just this time')) {
            $button = $script:window.FindFirst(
                [System.Windows.Automation.TreeScope]::Descendants,
                [System.Windows.Automation.PropertyCondition]::new(
                    [System.Windows.Automation.AutomationElement]::NameProperty,$label))
            if ($button) { break }
        }
        if (!$button) { throw 'FT304_APPROVE_ONCE_NOT_FOUND' }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        $candidateAppPid = Get-PackageProcessId 'com.localcamera.app'
        if (!$candidateAppPid) { throw 'FT304_APP_PROCESS_NOT_STARTED' }
        $report.appProcessObserved = $true
        Wait-Local {
            [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") -ge 3
        } 45 'FT304_PREVIEW_NOT_DRAWING'
        if ($androidTest.HasExited -or $capture.Failed) {
            $report.instrumentationFailedBeforeCut = [bool]($androidTest.HasExited -or $capture.Failed)
            throw 'FT304_OWNED_STREAM_NOT_ACTIVE_BEFORE_CUT'
        }
        Assert-Lt302WifiRoute $phone.Serial $route
        $confirmedSocket = @(Get-NetTCPConnection -State Established -LocalPort ([int]$pair.effectivePort) -ErrorAction Stop |
            Where-Object { $_.LocalAddress -ceq $route.HostIp -and $_.RemoteAddress -ceq $route.PeerIp })
        if ($confirmedSocket.Count -ne 1 -or $confirmedSocket[0].OwningProcess -ne $desktop.Id -or
            (Get-PackageProcessId 'com.localcamera.app') -ne $candidateAppPid) {
            throw 'FT304_OWNED_SESSION_NOT_CONFIRMED'
        }
        # Ownership starts only after approval, app PID, real draw, route and owned socket all agree.
        $script:ownedAppPid = $candidateAppPid
        $report.appProcessStarted = $true

        if ($Mode -in @('AT304','PT306')) {
            if ($Mode -eq 'AT304') {
                Add-Stage 'at304-observation'
                $report.at304 = Invoke-F3T17AT304Observation
            } else {
                Add-Stage 'pt306-gpu-sample'
                Invoke-F3T17PerformanceObservation -Desktop $desktop -Result $report.pt306
            }
            Add-Stage 'junit-natural-completion'
            $report.at304JUnit = 'UNAVAILABLE'
            if (!$androidTest) { throw 'AT304_JUNIT_RESULT_UNAVAILABLE' }
            if (!$androidTest.HasExited -and !$androidTest.WaitForExit(65000)) {
                $report.at304JUnit = 'NOT_FINISHED_NATURALLY'
                throw 'AT304_JUNIT_NOT_FINISHED_NATURALLY'
            }
            if ($androidTest.ExitCode -ne 0 -or !$capture.Success -or $capture.Failed) {
                $report.at304JUnit = 'INVALID'
                throw 'AT304_JUNIT_RESULT_INVALID'
            }
            $report.at304JUnit = 'PASS'
            if ($Mode -eq 'AT304' -and $report.at304.status -ne 'PASS') { throw $report.at304.failure }
            return
        }
        Add-Stage 'abrupt-app-cut'
        if ($androidTest.HasExited -or $capture.Failed -or
            (Get-PackageProcessId 'com.localcamera.app') -ne $ownedAppPid) {
            $report.instrumentationFailedBeforeCut = [bool]($androidTest.HasExited -or $capture.Failed)
            throw 'FT304_OWNED_STREAM_NOT_ACTIVE_BEFORE_CUT'
        }
        $report.instrumentationAliveBeforeCut = $true
        $disconnectDiagnostics = @{}
        $report.disconnect = $disconnectDiagnostics
        $result = Test-F3T11Disconnect -ExpectedErrorMessages $errorMessages -Diagnostics $disconnectDiagnostics -CutOwnedSession {
            if ($androidTest.HasExited -or $capture.Failed) {
                throw 'FT304_INSTRUMENTATION_NOT_ACTIVE_AT_CUT'
            }
            Assert-Lt302WifiRoute $phone.Serial $route
            if (!(Test-PreviewSocketOwned $desktop $pair $route)) {
                throw 'FT304_WIFI_SOCKET_NOT_OWNED_AT_CUT'
            }
            if ((Get-PackageProcessId 'com.localcamera.app') -ne $ownedAppPid) {
                throw 'FT304_APP_PID_OWNERSHIP_CHANGED'
            }
            [void](Invoke-Lt302AdbPrivate -Arguments @(
                '-s',$phone.Serial,'shell','am','force-stop','com.localcamera.app'
            ) -TimeoutSeconds 8)
            $report.cutIssued = $true
        }
        $disconnectDiagnostics.result = $result
    }

    Add-Stage 'owned-desktop-runtime'
    Invoke-F3T11Runtime -Repo $Repo -Verify $verify
    if ($Mode -eq 'PT306' -and $report.pt306.failure) {
        $report.status = 'INCOMPLETE'
        $report.failure = [string]$report.pt306.failure
    } else {
        $report.status = 'PASS'; $report.failure = 'NONE'
    }
} catch {
    $message = [string]$_.Exception.Message
    $report.failure = if ($message -match '^(FT304|AT304|LT302)_[A-Z0-9_]+$') { $message } else { 'FT304_RUNNER_FAILED' }
} finally {
    try { if ($broker) { $broker.Dispose(); $broker = $null } } catch { $report.failure = 'FT304_BROKER_CLEANUP_FAILED' }
    if ($Mode -in @('AT304','PT306') -and $androidTest -and $report.at304JUnit -eq 'NOT_STARTED') {
        try {
            if (!$androidTest.HasExited -and !$androidTest.WaitForExit(65000)) {
                $report.at304JUnit = 'NOT_FINISHED_NATURALLY'
            } elseif ($androidTest.ExitCode -ne 0 -or !$capture.Success -or $capture.Failed) {
                $report.at304JUnit = 'INVALID'
            } else { $report.at304JUnit = 'PASS' }
        } catch { $report.at304JUnit = 'UNAVAILABLE' }
    }
    if ($phone -and $adbPath) {
        $appGone = $false
        $appCleanupFailure = $null
        try {
            # Never stop an app process unless its exact in-memory PID is still the owned one.
            try {
                $currentAppPid = Get-PackageProcessId 'com.localcamera.app'
                $appGone = ($null -eq $currentAppPid)
            } catch {
                $currentAppPid = $null
                $appCleanupFailure = 'FT304_APP_PID_OWNERSHIP_UNVERIFIED'
            }
            if ($null -ne $currentAppPid) {
                if (!$ownedAppPid) {
                    $appCleanupFailure = 'FT304_APP_CLEANUP_OWNERSHIP_UNCONFIRMED'
                } elseif ($currentAppPid -ne $ownedAppPid) {
                    $appCleanupFailure = 'FT304_APP_PID_OWNERSHIP_CHANGED'
                } else {
                    [void](Invoke-Lt302AdbPrivate -Arguments @(
                        '-s',$phone.Serial,'shell','am','force-stop','com.localcamera.app'
                    ) -TimeoutSeconds 8)
                    try { $appGone = ($null -eq (Get-PackageProcessId 'com.localcamera.app')) }
                    catch { $appCleanupFailure = 'FT304_APP_PID_OWNERSHIP_UNVERIFIED' }
                    if (!$appGone -and !$appCleanupFailure) { $appCleanupFailure = 'FT304_APP_CLEANUP_NOT_CONFIRMED' }
                }
            }
            $post = Test-Lt302AndroidPackages -Serial $phone.Serial
            $report.androidCleanupConfirmed = !$post.PreexistingProcess -and
                (!$androidTest -or $androidTest.HasExited) -and $appGone
            if (!$report.androidCleanupConfirmed) {
                $report.status = 'INCOMPLETE'
                $report.failure = if ($appCleanupFailure) { $appCleanupFailure } else { 'FT304_ANDROID_CLEANUP_UNCONFIRMED' }
            }
        } catch {
            $report.status = 'INCOMPLETE'
            $report.failure = if ($_.Exception.Message -match '^FT304_PACKAGE_PID_') {
                'FT304_APP_PID_OWNERSHIP_UNVERIFIED'
            } else { 'FT304_ANDROID_CLEANUP_FAILED' }
        }
    }
    if ($androidTest) {
        try {
            if (!$androidTest.HasExited -and $Mode -eq 'FT304') { [void]$androidTest.WaitForExit(5000) }
            if (!$androidTest.HasExited -and $Mode -eq 'FT304') { $androidTest.Kill($true); [void]$androidTest.WaitForExit(3000) }
            if (!$androidTest.HasExited) { throw 'FT304_ADB_CHILD_CLEANUP_FAILED' }
        } catch { $report.status = 'INCOMPLETE'; $report.failure = 'FT304_ADB_CHILD_CLEANUP_FAILED' }
        $androidTest.Dispose()
    }
    $report.elapsedMs = $clock.ElapsedMilliseconds
    if ($clock.Elapsed.TotalSeconds -ge 300) {
        $report.status = 'INCOMPLETE'; $report.failure = 'FT304_CALLER_DEADLINE_EXCEEDED'
    }
    try {
        $parent = Split-Path -Parent $EvidencePath
        [void][IO.Directory]::CreateDirectory($parent)
        $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $EvidencePath -Encoding utf8
    } catch { $report.status = 'INCOMPLETE'; $report.failure = 'FT304_EVIDENCE_WRITE_FAILED' }
}
$report
if ($report.status -ne 'PASS') { throw "FT-3.04 incomplete: $($report.failure)" }
