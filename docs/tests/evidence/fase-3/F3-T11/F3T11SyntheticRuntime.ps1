function Invoke-F3T11Runtime {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][scriptblock]$Verify,
        [switch]$Synthetic,
        [scriptblock]$PreStream,
        [string[]]$MockExtraArgs = @(),
        [string]$MockSeconds = '100',
        [string]$FixtureName = 'pattern1080.h264'
    )
    $ErrorActionPreference = 'Stop'
    . (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')
    $repoPath = [IO.Path]::GetFullPath($Repo)
    $desktopPath = Join-Path $repoPath 'target\release\desktop.exe'
    $mockPath = Join-Path $repoPath 'target\debug\mock-sender.exe'
    $fixture = Join-Path $repoPath (Join-Path 'fixtures' $FixtureName)
    $startedUtc = [DateTime]::UtcNow
    $profileId = [guid]::NewGuid().ToString('N')
    $approvedTemp = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))
    $profileRoot = Join-Path $approvedTemp ('F3T11-' + $profileId)
    $ownerMarker = Join-Path $profileRoot '.f3t11-owner'
    $gate = Join-Path $profileRoot 'runtime.gate'
    $configPath = Join-Path $profileRoot 'tauri-config.json'
    $launcherPath = Join-Path $profileRoot 'launch-runtime.ps1'
    $deviceId = 'F3-T11-' + [guid]::NewGuid().ToString('N')
    $job = $null; $runtime = $null; $desktop = $null; $mock = $null
    $cleanupConfirmed = $false; $profileOwned = $false

    function Stage([string]$Name) {
        if ($Name -notmatch '^[a-z0-9-]{1,48}$') { throw 'Invalid stage label' }
        Write-Output "STAGE $Name"
    }
    function Start-Owned([string]$Path, [string[]]$Arguments, [switch]$NeedsInput, [switch]$DesktopEnv) {
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $Path; $psi.WorkingDirectory = $repoPath
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = [bool]$NeedsInput
        if ($DesktopEnv) {
            $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
            $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
            $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
                '--remote-debugging-port=9230 --remote-debugging-address=127.0.0.1'
        }
        foreach ($arg in $Arguments) { [void]$psi.ArgumentList.Add($arg) }
        $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi
        [void]$p.Start()
        try {
            # Drain credential-capable streams, never persist or emit their contents.
            $null = $p.StandardOutput.ReadToEndAsync()
            $null = $p.StandardError.ReadToEndAsync()
            if ($job) { $job.AssignProcess($p) }
        } catch {
            try { if (!$p.HasExited) { $p.Kill($true); [void]$p.WaitForExit(5000) } } catch {}
            $p.Dispose()
            throw 'Could not establish ownership for a test process'
        }
        return $p
    }
    function Assert-Ancestor([int]$ProcessId, [int]$AncestorId) {
        $seen = [Collections.Generic.HashSet[int]]::new()
        $current = $ProcessId
        for ($i=0; $i -lt 32 -and $current -gt 0; $i++) {
            if ($current -eq $AncestorId) { return }
            if (!$seen.Add($current)) { break }
            $record = Get-CimInstance Win32_Process -Filter "ProcessId=$current" -ErrorAction Stop
            $current = [int]$record.ParentProcessId
        }
        throw 'Process ancestry was not owned by this test'
    }
    function Assert-CdpOwned([int]$DesktopPid) {
        $listeners = @(Get-NetTCPConnection -State Listen -ErrorAction Stop |
            Where-Object LocalPort -eq 9230)
        if (!$listeners -or @($listeners | Where-Object LocalAddress -notin @('127.0.0.1','::1')).Count) {
            throw 'CDP loopback listener unavailable'
        }
        foreach ($listener in $listeners) {
            Assert-Ancestor ([int]$listener.OwningProcess) $DesktopPid
        }
    }
    try {
        Stage 'preflight'
        if (!(Test-Path -LiteralPath $desktopPath) -or
            ($Synthetic -and (!(Test-Path -LiteralPath $mockPath) -or !(Test-Path -LiteralPath $fixture)))) {
            throw 'Required runtime/mock/fixture missing'
        }
        if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'Desktop already running' }
        if (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
            Where-Object LocalPort -in @(1420,48650,9230)) { throw 'Required port already occupied' }
        if (Test-Path -LiteralPath $profileRoot) { throw 'F3T11_PROFILE_PATH_COLLISION' }
        [void][IO.Directory]::CreateDirectory($profileRoot)
        $marker = [IO.File]::Open($ownerMarker,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        $marker.Dispose()
        $profileOwned = $true
        [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data'))
        [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
        $config = @{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } |
            ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($configPath, $config, [Text.UTF8Encoding]::new($false))
        $launcher = @'
param([string]$Gate,[string]$Repo,[string]$Config)
while (!(Test-Path -LiteralPath $Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath $Repo
& pnpm --filter desktop tauri dev --release --no-watch --config $Config
exit $LASTEXITCODE
'@
        [IO.File]::WriteAllText($launcherPath, $launcher, [Text.UTF8Encoding]::new($false))
        Add-Type -Path (Join-Path $PSScriptRoot '..\F3-T10\F3T10OwnedJob.cs')
        $job = [F3T10OwnedJob]::CreateKillOnClose()

        Stage 'start-runtime-gated'
        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        $runtime = Start-Owned $pwsh @('-NoProfile','-File',$launcherPath,
            '-Gate',$gate,'-Repo',$repoPath,'-Config',$configPath) -DesktopEnv
        [IO.File]::WriteAllText($gate, 'go', [Text.UTF8Encoding]::new($false))

        Stage 'wait-desktop-ready'
        $wait = [Diagnostics.Stopwatch]::StartNew()
        $nextHeartbeat = 5
        while ($wait.Elapsed.TotalSeconds -lt 150) {
            if ($runtime.HasExited) { throw 'Runtime launcher exited before readiness' }
            if ($wait.Elapsed.TotalSeconds -ge $nextHeartbeat) {
                Stage 'startup-wait'
                $nextHeartbeat += 5
            }
            $apps = @(Get-Process desktop -ErrorAction SilentlyContinue | Where-Object {
                $_.Path -eq $desktopPath -and $_.StartTime.ToUniversalTime() -ge $startedUtc
            })
            if ($apps.Count -gt 1) { throw 'Owned desktop process ambiguous' }
            if ($apps.Count -eq 1) {
                $candidate = $apps[0]
                Assert-Ancestor $candidate.Id $runtime.Id
                $hwndCandidate = [IntPtr]$candidate.MainWindowHandle
                if ($hwndCandidate -ne [IntPtr]::Zero) {
                    try {
                        Assert-CdpOwned $candidate.Id
                        $emptyReady = [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]')")
                        if ($emptyReady) { $desktop = $candidate; break }
                    } catch { }
                }
            }
            Start-Sleep -Milliseconds 200
        }
        if (!$desktop) { throw 'Desktop target, loopback CDP, HWND, or empty preview not ready in 150s' }
        Assert-Ancestor $desktop.Id $runtime.Id
        Assert-CdpOwned $desktop.Id
        $hwnd = [IntPtr]$desktop.MainWindowHandle
        if ($hwnd -eq [IntPtr]::Zero) { throw 'Owned desktop HWND unavailable' }
        Stage 'verify-private-profile'
        $tauriTrust = Join-Path (Join-Path $profileRoot 'app-data') 'trust.json'
        if (!(Test-Path -LiteralPath $tauriTrust -PathType Leaf)) {
            throw 'F3T11_PROFILE_GATE_TAURI_MISSING'
        }
        $webviewFiles = @(Get-ChildItem -LiteralPath (Join-Path $profileRoot 'webview2') `
            -File -Force -Recurse -ErrorAction Stop | Select-Object -First 1)
        if ($webviewFiles.Count -eq 0) { throw 'F3T11_PROFILE_GATE_WEBVIEW_EMPTY' }
        $profileProof = [pscustomobject]@{
            tauriProfileVerified = $true
            webViewProfileVerified = $true
            loopbackCdpOwned = $true
        }
        if ($Synthetic) {
        if ($PreStream) { Stage 'pre-stream'; & $PreStream }
        Stage 'read-memory-pairing'
        $pairing = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
        $uri = [uri]$pairing.qrcodeUri
        $query = [Web.HttpUtility]::ParseQueryString($uri.Query)
        $token = $query['token']; $port = 0
        if ($token -notmatch '^[0-9a-fA-F]{32}$' -or
            ![int]::TryParse($query['port'], [ref]$port) -or $port -lt 1) {
            throw 'Pairing data invalid'
        }
        Stage 'start-owned-mock'
        $mock = Start-Owned $mockPath @('--host','127.0.0.1','--port',[string]$port,
            '--token-stdin','--device-id',$deviceId,'--name',$deviceId,
            '--file',$fixture,'--loop','--fps','30','--seconds',$MockSeconds + $MockExtraArgs) -NeedsInput
        $script:F3T11Mock = $mock
        Assert-Ancestor $mock.Id $PID
        $mock.StandardInput.WriteLine($token)
        $mock.StandardInput.Close()
        $token = $null; $pairing = $null; $uri = $null; $query = $null
        if ($mock.HasExited) { throw 'Owned mock exited before pairing' }

        Stage 'wait-owned-approval'
        [void](Wait-PreviewJS "!!document.querySelector('[role=alertdialog]')" 20)
        $dialog = [string](Invoke-PreviewJS "document.querySelector('[role=alertdialog]').textContent")
        if (([regex]::Matches($dialog,[regex]::Escape($deviceId))).Count -ne 1) {
            throw 'Approval dialog did not identify exactly this mock'
        }
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        Assert-Ancestor $desktop.Id $runtime.Id
        Assert-Ancestor $mock.Id $PID
        if ($mock.HasExited) { throw 'Owned mock exited before UIA approval' }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($hwnd)
        $button = $null
        foreach ($label in @('Só desta vez','Just this time')) {
            $condition = [System.Windows.Automation.PropertyCondition]::new(
                [System.Windows.Automation.AutomationElement]::NameProperty,$label)
            $button = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$condition)
            if ($button) { break }
        }
        if (!$button) { throw 'Owned mock one-time approval unavailable' }
        $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        Stage 'wait-preview-draw'
        [void](Wait-PreviewJS @'
(() => { const c=document.querySelector('[data-testid=preview-image]');
 return !!c && Number(c.dataset.previewFrames)>=30; })()
'@ 20)
        Assert-Ancestor $desktop.Id $runtime.Id
        Assert-CdpOwned $desktop.Id
        }
        $hash = (Get-FileHash -LiteralPath $desktopPath -Algorithm SHA256).Hash
        Add-Member -InputObject $desktop -NotePropertyName F3T11Sha256 -NotePropertyValue $hash -Force
        Add-Member -InputObject $desktop -NotePropertyName F3T11ProfileProof -NotePropertyValue $profileProof -Force
        Stage 'verify'
        & $Verify $desktop $hwnd
    } finally {
        $token = $null; $pairing = $null; $uri = $null; $query = $null
        Stage 'cleanup-owned-job'
        if ($job) {
            try {
                if (!$job.TerminateAndWait(5000) -or $job.ActiveProcessCount -ne 0) {
                    throw 'F3T11_CLEANUP_JOB_PROCESSES_REMAIN'
                }
                foreach ($p in @($mock,$runtime)) {
                    if ($p -and (!$p.WaitForExit(1000) -or !$p.HasExited)) {
                        throw 'F3T11_CLEANUP_OWNED_PROCESS_REMAINS'
                    }
                }
                Stage 'cleanup-job-processes-confirmed'
                $job.Dispose()
                $job = $null
                $cleanupConfirmed = $true
                Stage 'cleanup-job-confirmed'
            } catch {
                $cleanupConfirmed = $false
                $cleanupFailureCode = if ($_.Exception.Message -match '^F3T11_CLEANUP_[A-Z_]+$') {
                    $_.Exception.Message
                } else { 'F3T11_CLEANUP_JOB_FAILED' }
                try { if ($job) { $job.Dispose(); $job = $null } } catch {
                    $cleanupFailureCode = 'F3T11_CLEANUP_JOB_CLOSE_FAILED'
                }
            }
        } else { $cleanupConfirmed = ($null -eq $runtime -and $null -eq $mock) }
        if ($cleanupConfirmed) {
            foreach ($p in @($mock,$runtime)) { if ($p) { $p.Dispose() } }
            if ($profileOwned) {
                $expectedParent = [IO.Path]::GetFullPath($approvedTemp).TrimEnd('\') + '\'
                $actualPath = [IO.Path]::GetFullPath($profileRoot)
                if (!$actualPath.StartsWith($expectedParent,[StringComparison]::OrdinalIgnoreCase) -or
                    [IO.Path]::GetFileName($actualPath) -cne "F3T11-$profileId" -or
                    !(Test-Path -LiteralPath $ownerMarker -PathType Leaf)) {
                    throw 'F3T11_CLEANUP_PROFILE_OWNERSHIP_INVALID'
                }
                Stage 'cleanup-profile-start'
                $removeClock = [Diagnostics.Stopwatch]::StartNew()
                $removed = $false
                try {
                    do {
                        try {
                            Remove-Item -LiteralPath $actualPath -Recurse -Force -ErrorAction Stop
                            $removed = !(Test-Path -LiteralPath $actualPath)
                            if (!$removed) { throw 'F3T11_CLEANUP_PROFILE_STILL_EXISTS' }
                        } catch {
                            if (!(Test-Path -LiteralPath $actualPath)) { $removed = $true; break }
                            $hresult = $_.Exception.HResult -band 0xffff
                            $transientShare = $hresult -in @(32,33)
                            if (!$transientShare -or $removeClock.ElapsedMilliseconds -ge 2000) {
                                throw 'F3T11_CLEANUP_PROFILE_REMOVE_FAILED'
                            }
                            Stage 'cleanup-profile-retry'
                            Start-Sleep -Milliseconds 100
                        }
                    } while (!$removed -and $removeClock.ElapsedMilliseconds -lt 2000)
                    if (!$removed) { throw 'F3T11_CLEANUP_PROFILE_REMOVE_FAILED' }
                } catch {
                    Stage 'cleanup-profile-unconfirmed-retained'
                    throw 'F3T11_CLEANUP_PROFILE_REMOVE_FAILED'
                }
                Stage 'cleanup-profile-confirmed'
            }
            Stage 'cleanup-confirmed'
        } else {
            Stage 'cleanup-unconfirmed-retained'
            throw $cleanupFailureCode
        }
    }
}

function Invoke-F3T11SyntheticRuntime {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][scriptblock]$Verify
    )
    Invoke-F3T11Runtime -Repo $Repo -Verify $Verify -Synthetic
}
