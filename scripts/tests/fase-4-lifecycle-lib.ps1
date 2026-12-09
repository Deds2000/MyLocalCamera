# F4-T09: helper dot-sourced por fase-4-lifecycle.ps1 (cadeia desktop release + mock-sender + probe).
# Baseado no lancador de fase-4-vcam-integration.ps1 (F4-T12). Compartilha o escopo do chamador.
function Stage([string]$n) { $script:stage = $n; Write-Output ("STAGE {0} t={1}s" -f $n, [int]$clock.Elapsed.TotalSeconds) }
function Left-Seconds { [Math]::Max(0, $BudgetSeconds - [int]$clock.Elapsed.TotalSeconds) }
function Sanitize([string]$t, [int]$max = 200) {
    if (!$t) { return $null }
    $t = [regex]::Replace($t, '(?i)[0-9a-f]{16,}', '<hex>')
    $t = [regex]::Replace($t, '\d{1,3}(\.\d{1,3}){3}(:\d+)?', '<ip>')
    $t = [regex]::Replace($t, '(?i)token[=:]\S+', 'token=<x>')
    $t = [regex]::Replace($t, '[A-Za-z]:\\Users\\[^\\\s]+', '<home>')
    $t = ($t -replace '\s+', ' ').Trim()
    if ($t.Length -gt $max) { $t = $t.Substring(0, $max) }
    return $t
}
function Find-Exe([string[]]$rel) {
    foreach ($r in $rel) { $p = Join-Path $Repo $r; if (Test-Path -LiteralPath $p) { return (Resolve-Path $p).Path } }
    return $null
}
function Start-Owned([string]$Path, [string[]]$Arguments, [switch]$NeedsInput, [switch]$DesktopEnv) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Path; $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = [bool]$NeedsInput
    if ($DesktopEnv) {
        $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
        $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
        $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] =
            '--remote-debugging-port=9230 --remote-debugging-address=127.0.0.1'
    }
    foreach ($a in $Arguments) { [void]$psi.ArgumentList.Add($a) }
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi
    [void]$p.Start()
    $script:allIds += $p.Id
    $script:job.AssignProcess($p)
    return $p
}
function Initialize-Chain {
    Stage 'preflight'
    $script:desktopExe = Find-Exe @('target\release\desktop.exe', 'desktop\src-tauri\target\release\desktop.exe')
    $script:mockExe = Find-Exe @('target\debug\mock-sender.exe', 'target\release\mock-sender.exe')
    $script:probeExe = Find-Exe @('target\release\vcam-probe.exe', 'target\debug\vcam-probe.exe')
    $script:fixture = Join-Path $Repo 'fixtures\pattern1080.h264'
    if (!$desktopExe -or !$mockExe -or !$probeExe -or !(Test-Path -LiteralPath $fixture)) { throw 'PREREQ_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'DESKTOP_ALREADY_RUNNING' }
    if (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object LocalPort -in @(1420, 48650, 9230)) { throw 'PORT_OCCUPIED' }
    $report.desktopExeUtc = (Get-Item $desktopExe).LastWriteTimeUtc.ToString('o')
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $script:job = [F3T10OwnedJob]::CreateKillOnClose()
}
function Start-Desktop {
    Stage 'start-desktop'
    $script:desktop = Start-Owned $desktopExe @() -DesktopEnv
    $w = [Diagnostics.Stopwatch]::StartNew(); $ready = $false
    while ($w.Elapsed.TotalSeconds -lt 60 -and (Left-Seconds) -gt 5) {
        if ($desktop.HasExited) { throw 'DESKTOP_EXITED_EARLY' }
        $desktop.Refresh()
        if ($desktop.MainWindowHandle -ne [IntPtr]::Zero) {
            try { if ([bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=preview-empty-state]')")) { $ready = $true; break } } catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    if (!$ready) { throw 'DESKTOP_NOT_READY' }
    $script:hwnd = [IntPtr]$desktop.MainWindowHandle
}
# Pareia um mock; aprova "So desta vez" por UIA. -NoDialogOk: segue se nao houver dialogo (aparelho ja aprovado).
function Start-Mock([int]$Seconds = 120, [switch]$NoDialogOk) {
    Stage 'pairing-and-mock'
    $pairing = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')"
    $query = [Web.HttpUtility]::ParseQueryString(([uri]$pairing.qrcodeUri).Query)
    $token = $query['token']; $port = 0
    if ($token -notmatch '^[0-9a-fA-F]{32}$' -or ![int]::TryParse($query['port'], [ref]$port) -or $port -lt 1) { throw 'PAIRING_INVALID' }
    $deviceId = 'F4-T09-' + [guid]::NewGuid().ToString('N')
    $m = Start-Owned $mockExe @('--host', '127.0.0.1', '--port', [string]$port, '--token-stdin',
        '--device-id', $deviceId, '--name', $deviceId, '--file', $fixture, '--loop', '--fps', '30',
        '--seconds', [string][int][Math]::Min($Seconds, [Math]::Max(10, (Left-Seconds) - 15))) -NeedsInput
    $m.StandardInput.WriteLine($token); $m.StandardInput.Close()
    $token = $null; $pairing = $null; $query = $null
    $script:mockOut = $m.StandardOutput.ReadToEndAsync(); $script:mockErr = $m.StandardError.ReadToEndAsync()
    $script:mock = $m; $script:lastMockApproval = 'dialog'
    $dialogSeen = Wait-PreviewJS "!!document.querySelector('[role=alertdialog]')" 15
    if (!$dialogSeen -and $NoDialogOk) { $script:lastMockApproval = 'none'; }
    else {
        if (!$dialogSeen) { throw 'APPROVAL_DIALOG_MISSING' }
        $dialog = [string](Invoke-PreviewJS "document.querySelector('[role=alertdialog]').textContent")
        if (([regex]::Matches($dialog, [regex]::Escape($deviceId))).Count -ne 1) { throw 'APPROVAL_DIALOG_MISMATCH' }
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $root = [Windows.Automation.AutomationElement]::FromHandle($hwnd); $btn = $null
        $uw = [Diagnostics.Stopwatch]::StartNew()
        while (!$btn -and $uw.Elapsed.TotalSeconds -lt 10) {
            foreach ($label in @("S$([char]0x00F3) desta vez", 'Just this time')) {
                $cond = [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, $label)
                $btn = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $cond)
                if ($btn) { break }
            }
            if (!$btn) { Start-Sleep -Milliseconds 300 }
        }
        if (!$btn) { throw 'APPROVE_BUTTON_MISSING' }
        $btn.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    [void](Wait-PreviewJS "(() => { const c=document.querySelector('[data-testid=preview-image]'); return !!c && Number(c.dataset.previewFrames)>=30; })()" 20)
}
function Get-ProbeArgs([int]$Frames, [int]$TimeoutS, [string]$Json) {
    [string[]]$a = if ($Target -eq 'Pipe') { @('--pipe') } else { @('--name', 'LocalCamera') }
    $a + @('--frames', [string]$Frames, '--timeout-s', [string]$TimeoutS, '--max-jitter-ms', '1000', '--json', $Json)
}
# Executa o probe ate o fim (prazo duro). Retorna exit, wall ms e relatorio.
function Invoke-Probe([int]$Frames, [int]$TimeoutS = 20) {
    $json = Join-Path $profileRoot ('p' + [guid]::NewGuid().ToString('N') + '.json')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Owned $probeExe (Get-ProbeArgs $Frames $TimeoutS $json)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    $killed = $false
    if (!$p.WaitForExit(($TimeoutS + 8) * 1000)) { try { $p.Kill($true) } catch { }; $killed = $true }
    $rep = $null
    if (Test-Path -LiteralPath $json) { try { $rep = Get-Content -Raw $json | ConvertFrom-Json } catch { }; Remove-Item $json -Force -ErrorAction SilentlyContinue }
    [pscustomobject]@{ exit = $(if ($killed) { -999 } else { $p.ExitCode }); ms = [int]$sw.ElapsedMilliseconds; report = $rep; killed = $killed }
}
# Inicia probe de longa duracao sem esperar (para phone-drop / desktop-restart).
function Start-ProbeAsync([int]$Frames, [int]$TimeoutS) {
    $json = Join-Path $profileRoot ('a' + [guid]::NewGuid().ToString('N') + '.json')
    $p = Start-Owned $probeExe (Get-ProbeArgs $Frames $TimeoutS $json)
    [pscustomobject]@{ proc = $p; json = $json; out = $p.StandardOutput.ReadToEndAsync(); err = $p.StandardError.ReadToEndAsync(); sw = [Diagnostics.Stopwatch]::StartNew() }
}
function Get-AsyncResult($h) {
    $rep = $null
    if (Test-Path -LiteralPath $h.json) { try { $rep = Get-Content -Raw $h.json | ConvertFrom-Json } catch { } }
    [pscustomobject]@{ exit = $(if ($h.proc.HasExited) { $h.proc.ExitCode } else { $null }); ms = [int]$h.sw.ElapsedMilliseconds; report = $rep }
}
function Get-DesktopMetrics {
    $p = Get-Process -Id $desktop.Id -ErrorAction SilentlyContinue
    if (!$p) { return $null }
    [ordered]@{ handles = $p.HandleCount; workingSetMB = [Math]::Round($p.WorkingSet64 / 1MB, 1); threads = $p.Threads.Count }
}
function Stop-Chain {
    Stage 'cleanup'
    $token = $null
    if ($mock -and $mock.HasExited) { $report.mockExit = $mock.ExitCode }
    if ($job) {
        try {
            $ok = $job.TerminateAndWait(8000) -and $job.ActiveProcessCount -eq 0
            $job.Dispose(); $report.cleanupConfirmed = [bool]$ok
        } catch { $report.cleanupConfirmed = $false }
    } else { $report.cleanupConfirmed = $true }
    $ids = @($allIds)
    $cw = [Diagnostics.Stopwatch]::StartNew()
    do {
        $left = @(Get-Process desktop, mock-sender, vcam-probe -ErrorAction SilentlyContinue | Where-Object { $_.Id -in $ids })
        if ($left.Count) { Start-Sleep -Milliseconds 250 }
    } while ($left.Count -and $cw.Elapsed.TotalSeconds -lt 8)
    $report.leftoverProcesses = $left.Count
    if ($left.Count) { $report.cleanupConfirmed = $false }
    try {
        $full = [IO.Path]::GetFullPath($profileRoot)
        if ($full.StartsWith([IO.Path]::GetFullPath([IO.Path]::GetTempPath())) -and (Split-Path $full -Leaf) -like 'F4T09-*') {
            for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $full); $i++) {
                try { Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop } catch { Start-Sleep -Milliseconds 300 }
            }
        }
    } catch { }
}
