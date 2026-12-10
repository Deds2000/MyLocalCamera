# LcUsbLifecycle.Common.ps1 — helpers compartilhados do harness F5-T05
# (Test-LcUsbLifecycle.ps1). Dot-source no escopo do chamador, que define:
# $Repo, $clock, $report/$checks, $work, $evidenceDir, $script:LcDeadlineSeconds,
# $script:CdpPort (9241), $phone e as expressões JS $script:Js*.
if (-not ('Lc.Win32' -as [type])) {
    Add-Type -Namespace Lc -Name Win32 -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
'@
}
function Write-Json([string]$Path, $Doc) {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path, ($Doc | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
function Wait-Soft([scriptblock]$Condition, [int]$Seconds) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    while ($w.Elapsed.TotalSeconds -lt $Seconds) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 250 }
    return $false
}
function Invoke-AdbRoot([string[]]$Arguments, [int]$TimeoutSeconds = 10) { Invoke-Lt302AdbPrivate -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds }
function Invoke-PhoneAdb([string[]]$Arguments, [int]$TimeoutSeconds = 8) { Invoke-AdbRoot (@('-s', $phone.Serial) + $Arguments) $TimeoutSeconds }
function Test-AdbState([string]$Output, [string]$Wanted) {
    if (-not $Output) { return $false }
    return [bool]([regex]::IsMatch($Output, '(?m)^\s*' + [regex]::Escape($phone.Serial) + '\s+' + $Wanted + '\s*$'))
}
function Test-ScreenAwake([int]$TimeoutSeconds) {
    return [bool]((Invoke-PhoneAdb @('shell', 'dumpsys', 'power') $TimeoutSeconds) -match 'mWakefulness=Awake')
}
# Avaliação CDP com diagnóstico (mesma função do harness F5-T04): registra o
# exceptionDetails REAL e tenta de novo (o contexto da página pode estar navegando).
function Invoke-PageJs([string]$Expression, [string]$Step, [int]$Attempts = 4) {
    $last = $null
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $ans = Invoke-PreviewCdp 'Runtime.evaluate' @{ expression = $Expression; awaitPromise = $true; returnByValue = $true }
            $ex = $ans.result.exceptionDetails
            if ($ex) { $last = "[$Step] exceptionDetails: $($ex.text) | $($ex.exception.description) | line=$($ex.lineNumber)" }
            else { return $ans.result.result.value }
        } catch { $last = "[$Step] $($_.Exception.Message)" }
        Start-Sleep -Milliseconds 500
    }
    throw $last
}
# Desktop release em perfil isolado; CDP 9241; árvore no job com kill-on-close.
function Start-LcDesktop([string]$Tag) {
    $profileRoot = Join-Path $work ("profile-$Tag")
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data'))
    [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
    $configPath = Join-Path $work "tauri-$Tag.json"
    (@{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
    $launcherPath = Join-Path $work "launch-$Tag.ps1"
    @"
param([string]`$Gate,[string]`$Repo,[string]`$Config,[string]`$Log)
while (!(Test-Path -LiteralPath `$Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath `$Repo
& pnpm --filter desktop tauri dev --release --no-watch --config `$Config 2>&1 | Out-File -FilePath `$Log -Encoding utf8
exit `$LASTEXITCODE
"@ | Set-Content -LiteralPath $launcherPath -Encoding utf8
    if (!$script:Job) { $script:Job = [F3T10OwnedJob]::CreateKillOnClose() }
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source; $psi.WorkingDirectory = $Repo
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
    $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = '--remote-debugging-port=9241 --remote-debugging-address=127.0.0.1'
    $log = Join-Path $work "launcher-$Tag.log"
    foreach ($a in @('-NoProfile', '-File', $launcherPath, '-Gate', (Join-Path $work "gate-$Tag"), '-Repo', $Repo, '-Config', $configPath, '-Log', $log)) { [void]$psi.ArgumentList.Add($a) }
    $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi
    [void]$proc.Start()
    $null = $proc.StandardOutput.ReadToEndAsync(); $null = $proc.StandardError.ReadToEndAsync()
    $script:Job.AssignProcess($proc)
    [IO.File]::WriteAllText((Join-Path $work "gate-$Tag"), 'go', [Text.UTF8Encoding]::new($false))
    Wait-LcUntil {
        if ($proc.HasExited) { throw "FT05_LAUNCHER_EXITED:$($proc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -gt 0
    } 150 'FT05_CDP_TIMEOUT'
}
# Encerramento GRACIOSO: WM_CLOSE faz o Tauri rodar RunEvent::Exit (remove_all_at_exit,
# tracker.stop); só depois mata a árvore restante do job (TerminateJobObject não roda
# handlers de saída).
function Stop-LcDesktop {
    foreach ($d in @(Get-Process desktop -ErrorAction SilentlyContinue)) {
        if ($d.MainWindowHandle -ne [IntPtr]::Zero) { [void][Lc.Win32]::PostMessage($d.MainWindowHandle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }
    }
    $graceful = [bool](Wait-Soft { @(Get-Process desktop -ErrorAction SilentlyContinue).Count -eq 0 } 20)
    $jobOk = $false
    if ($script:Job) { $jobOk = $script:Job.TerminateAndWait(15000); $script:Job.Dispose(); $script:Job = $null }
    $portsFree = [bool](Wait-Soft {
            @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -eq 0 -and
            @(Get-NetTCPConnection -State Listen -LocalPort 1420 -ErrorAction SilentlyContinue).Count -eq 0
        } 20)
    return ($graceful -and $jobOk -and $portsFree)
}
function Wait-RowReady([int]$Seconds, [string]$Failure) {
    Wait-LcUntil {
        $ok = $false
        try { $ok = [bool](Invoke-PageJs $script:JsRowReady 'rowReady' 1) } catch { $ok = $false }
        $ok
    } $Seconds $Failure
}
function Wait-SessionActive([int]$Seconds) {
    return [bool](Wait-Soft { try { [bool](Invoke-PageJs $script:JsSessionActive 'sess' 1) } catch { $false } } $Seconds)
}
function Click-Connect([string]$Step) {
    $res = Invoke-PageJs $script:JsClickConnect $Step 2
    if ($res -ne 'clicked') { throw "FT05_CLICK_${Step}:$res" }
}
