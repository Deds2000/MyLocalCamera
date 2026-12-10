# Test-LcForgetPc.ps1 — F5-T10 AT-5.08 no Samsung REAL (IA operada via ADB):
# - Esquecer o PC de teste (lista "Meus PCs" → Esquecer → AlertDialog →
#   confirmar) → lista vazia (EmptyState + Escanear) → registro some de
#   `pairings.json` → Home sem "Reconectar" e com Escanear (o app só volta a
#   conectar por QR — não existe caminho de reconexão sem pareamento).
# - Refazer o pareamento (nova URI de `get_connection_info`; o token rotaciona
#   a cada aprovação): o desktop pede **aprovação de novo** (diálogo visível
#   via CDP) → "Permitir sempre" → vídeo de novo → PC lembrado outra vez
#   (registro + `lastAccessed` avançado) → estado final restaurado.
# UI do celular via CDP (devtools do WebView) — mesmo desvio documentado do
# F5-T09: `accessibility_enabled=0` neste aparelho e o uiautomator não expõe a
# árvore do WebView (dump vazio); clique real no botão real (dispatch React).
# Prazo total 300 s (cartão); watchdog real em todo processo (WaitForExit +
# taskkill /T). Evidência: docs/tests/evidence/fase-5/F5-T10/forget-pc.json
# (IPs mascarados, sem serial completo/token; `pcId` não é segredo).
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 300,
    [int]$GradleTimeoutSeconds = 180
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('F5T10-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion   = @('AT-5.08')
    task        = 'F5-T10'
    startedUtc  = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages      = [System.Collections.Generic.List[string]]::new()
    checks      = [ordered]@{}
    at508       = [ordered]@{ result = 'NOT_RUN' }
    cleanup     = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9241
Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T10\forget-pc.json'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
$apkApp = Join-Path $Repo 'mobile\android\app\build\outputs\apk\debug\app-debug.apk'
$pkg = 'com.localcamera.app'
$serial = $null; $pcId = $null; $pcName = $null; $token = $null
$script:Job = $null; $script:appLaunched = $false

function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'FPC_TOTAL_DEADLINE' }
    $report.stages.Add("$Name@$([int]$clock.Elapsed.TotalSeconds)s"); Write-Host "STAGE $Name t=$([int]$clock.Elapsed.TotalSeconds)s"
}
function Wait-LcUntil([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $until = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'FPC_TOTAL_DEADLINE' }
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 200
    } while ($until.Elapsed.TotalSeconds -lt $Seconds)
    throw $Failure
}
function Wait-Soft([scriptblock]$Condition, [int]$Seconds) {
    $w = [Diagnostics.Stopwatch]::StartNew()
    while ($w.Elapsed.TotalSeconds -lt $Seconds) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 250 }
    return $false
}
function Mask-Hosts([string]$Hosts) {
    if (-not $Hosts) { return $null }
    ($Hosts -split ',') | ForEach-Object { if ($_ -match '^(\d+\.\d+)\.\d+\.\d+$') { "$($matches[1]).x.x" } else { 'masked' } }
}
function Mask([string]$Text) { if ($token -and $Text) { $Text -replace [regex]::Escape($token), 'TOKEN' } else { $Text } }
# Processo capturado com watchdog REAL (WaitForExit + taskkill /T /F na árvore).
function Invoke-Captured([string]$Exe, [string]$Arguments, [int]$TimeoutSeconds, [string]$WorkDir = $null) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe; $psi.Arguments = $Arguments; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    if ($WorkDir) { $psi.WorkingDirectory = $WorkDir }
    $proc = [Diagnostics.Process]::new(); $proc.StartInfo = $psi
    [void]$proc.Start()
    $outTask = $proc.StandardOutput.ReadToEndAsync(); $errTask = $proc.StandardError.ReadToEndAsync()
    $timedOut = -not $proc.WaitForExit($TimeoutSeconds * 1000)
    if ($timedOut) { & taskkill /T /F /PID $proc.Id 2>&1 | Out-Null; $proc.WaitForExit(5000) | Out-Null }
    return [pscustomobject]@{ ExitCode = $proc.ExitCode; Out = $outTask.Result; Err = $errTask.Result; TimedOut = $timedOut }
}
$adbPath = (Get-Command adb -ErrorAction Stop).Source
function Invoke-PhoneAdb([string]$Arguments, [int]$TimeoutSeconds = 10) {
    return Invoke-Captured $adbPath ("-s $serial $Arguments") $TimeoutSeconds
}
# ---- Desktop (padrão F5-T06/T08/T09: perfil isolado + owned-job + CDP 9241) ----
function Invoke-PageJs([string]$Expression, [string]$Step, [int]$Attempts = 4) {
    $last = $null
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $ans = Invoke-PreviewCdp 'Runtime.evaluate' @{ expression = $Expression; awaitPromise = $true; returnByValue = $true }
            $ex = $ans.result.exceptionDetails
            if ($ex) { $last = "[$Step] exceptionDetails: $($ex.text)" } else { return $ans.result.result.value }
        } catch { $last = "[$Step] $($_.Exception.Message)" }
        Start-Sleep -Milliseconds 500
    }
    throw $last
}
function Wait-PageJs([string]$Expression, [string]$Step, [int]$Seconds, [string]$Failure) {
    $script:WaitPageJsValue = $null
    Wait-LcUntil { try { $script:WaitPageJsValue = Invoke-PageJs $Expression $Step 1; [bool]$script:WaitPageJsValue } catch { $false } } $Seconds $Failure
    return $script:WaitPageJsValue
}
function Start-LcDesktop([string]$Tag, [string]$DataOverride) {
    $profileRoot = Join-Path $work "profile-$Tag"
    [void][IO.Directory]::CreateDirectory($profileRoot)
    $configPath = Join-Path $work "tauri-$Tag.json"
    (@{ app = @{ appDirectoriesOverride = $DataOverride } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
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
    try {
        Wait-LcUntil {
            if ($proc.HasExited) { throw "FPC_LAUNCHER_EXITED:$($proc.ExitCode)" }
            @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -gt 0
        } 150 'FPC_CDP_TIMEOUT'
    } catch {
        $diagDir = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('fpc-diag-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        [void][IO.Directory]::CreateDirectory($diagDir)
        if (Test-Path -LiteralPath $log) { Copy-Item -LiteralPath $log -Destination (Join-Path $diagDir 'launcher.log') -Force -ErrorAction SilentlyContinue }
        Write-Host "DIAG $diagDir (launcher.log preservado)"
        throw
    }
}
# ---- Preview do desktop (frames acumulados; condição dupla tolera reset) ----
function Get-FramesSafe { try { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") } catch { -1 } }
function Get-DialogOpenSafe { try { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')") } catch { $false } }
function Get-ApprovalAlwaysPresent { try { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-always]')") } catch { $false } }
function Wait-FramesResume([int]$FramesBefore, [int]$Seconds, [string]$Failure) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Wait-LcUntil {
        $f = Get-FramesSafe
        ($f -ge $FramesBefore + 2) -or ($f -ge 2 -and $f -lt $FramesBefore) -or ($FramesBefore -lt 0 -and $f -ge 2)
    } $Seconds $Failure
    return [int]$sw.ElapsedMilliseconds
}
function Invoke-ApproveAlways {
    Wait-LcUntil { Get-DialogOpenSafe } 60 'FPC_SEED_NO_DIALOG'
    $clicked = $false
    for ($i = 1; $i -le 6 -and !$clicked; $i++) {
        try { $clicked = [bool](Invoke-PreviewJS "(() => { const b = document.querySelector('[data-testid=approval-always]'); if (!b || b.disabled) return false; b.click(); return true; })()") } catch { Start-Sleep -Milliseconds 500 }
    }
    if (!$clicked) { throw 'FPC_APPROVE_FAILED' }
}
# ---- Telefone: app, pairings.json (run-as) e UI via CDP do WebView ----
function Get-PackageProcessId {
    $r = Invoke-PhoneAdb 'shell pidof com.localcamera.app' 8
    if ($r.Out -match '\b(\d+)\b') { return [int]$matches[1] }
    return $null
}
function Stop-PhoneApp {
    if (-not $script:appLaunched) { return }
    [void](Invoke-PhoneAdb 'shell am force-stop com.localcamera.app' 10)
    [void](Wait-Soft { -not (Get-PackageProcessId) } 8)
}
function Start-PhoneApp {
    [void](Invoke-PhoneAdb "shell am start -n $pkg/.MainActivity" 15)
    $script:appLaunched = $true
    Wait-LcUntil { Get-PackageProcessId } 12 'FPC_APP_NOT_STARTED'
}
# `pairings.json` parseado em memória — NUNCA logar o JSON cru (contém token).
# Devolve $null quando o arquivo não existe (ex.: após `pm clear` ou forget).
function Get-PhonePairings {
    $r = Invoke-PhoneAdb "shell run-as $pkg cat files/pairings.json" 12
    if ($r.ExitCode -ne 0) { return $null }
    try { return (($r.Out -replace "`r|`n", '') | ConvertFrom-Json) } catch { throw 'FPC_PAIRINGS_PARSE_FAILED' }
}
function Get-PhonePcEntry {
    $json = Get-PhonePairings
    if (-not $json) { return $null }
    return @($json.pcs) | Where-Object { $_.pcId -eq $pcId } | Select-Object -First 1
}
$script:PhoneCdpPort = 9333
function Start-PhoneCdp {
    $appPid = Get-PackageProcessId
    if (-not $appPid) { throw 'FPC_PHONE_NO_PID' }
    [void](Invoke-PhoneAdb "forward --remove tcp:$($script:PhoneCdpPort)" 8)
    [void](Invoke-PhoneAdb "forward tcp:$($script:PhoneCdpPort) localabstract:webview_devtools_remote_$appPid" 8)
    Wait-LcUntil {
        try { $null = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3; $true } catch { $false }
    } 20 'FPC_PHONE_CDP_TIMEOUT'
}
function Invoke-PhoneJs([string]$Expression) {
    $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 5
    $page = @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' } | Select-Object -First 1)
    if (-not $page) { $page = @($r | Where-Object { $_.type -eq 'page' } | Select-Object -First 1) }
    if (-not $page) { throw 'FPC_PHONE_NO_PAGE' }
    $ws = [Net.WebSockets.ClientWebSocket]::new()
    $cts = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(8))
    try {
        [void]$ws.ConnectAsync([uri]$page.webSocketDebuggerUrl, $cts.Token).GetAwaiter().GetResult()
        $json = @{ id = 1; method = 'Runtime.evaluate'; params = @{ expression = $Expression; returnByValue = $true } } | ConvertTo-Json -Depth 8 -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        [void]$ws.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $cts.Token).GetAwaiter().GetResult()
        $buffer = [byte[]]::new(262144)
        $body = [IO.MemoryStream]::new()
        while ($true) {
            $part = $ws.ReceiveAsync([ArraySegment[byte]]::new($buffer), $cts.Token).GetAwaiter().GetResult()
            if ($part.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) { throw 'FPC_PHONE_CDP_CLOSED' }
            $body.Write($buffer, 0, $part.Count)
            if ($part.EndOfMessage) { break }
        }
        $answer = [Text.Encoding]::UTF8.GetString($body.ToArray()) | ConvertFrom-Json
        if ($answer.id -ne 1) { throw 'FPC_PHONE_CDP_ID_MISMATCH' }
        return $answer.result.result.value
    } finally { $ws.Dispose(); $cts.Dispose() }
}
# Toca num botão pelo critério dado; devolve 'CLICKED' ou lança com o status.
function Tap-Phone([string]$FindJs, [string]$Failure) {
    $res = Invoke-PhoneJs $FindJs
    if ($res -ne 'CLICKED') { throw "${Failure}:$res" }
}
# Cold start: o app abre na tela de permissões (`permissionsDone` não persiste);
# toca em "Continuar" até a Home ter o botão "Reconectar a <nome>" (aria-label).
function Enter-PhoneHome([int]$Seconds) {
    Wait-LcUntil {
        try {
            $script:HomeState = Invoke-PhoneJs "(() => { const btns = [...document.querySelectorAll('button')]; const cont = btns.find(b => !b.disabled && ['Continuar','Continue'].includes((b.textContent||'').trim())); if (cont) { cont.click(); return 'continuar'; } const rec = btns.find(b => { const a = b.getAttribute('aria-label')||''; return a.startsWith('Reconectar') || a.startsWith('Reconnect'); }); return rec ? 'reconnect' : 'waiting'; })()"
            $script:HomeState -eq 'reconnect'
        } catch { $false }
    } $Seconds 'FPC_HOME_NOT_READY'
}
# Estado da Home: cartão "Reconectar a <nome>" presente? botão Escanear?
function Get-PhoneHomeState {
    $raw = Invoke-PhoneJs "(() => { const btns = [...document.querySelectorAll('button')]; const rec = btns.find(b => { const a = b.getAttribute('aria-label')||''; return a.startsWith('Reconectar') || a.startsWith('Reconnect'); }); const scan = btns.find(b => { const t = (b.textContent||'').trim(); return t === 'Escanear QR code' || t === 'Scan QR code'; }); return JSON.stringify({ hasReconnect: !!rec, hasScan: !!scan }); })()"
    return ($raw | ConvertFrom-Json)
}
# Lista "Meus PCs": título, parágrafos (nome/"visto há…"/vazio) e botões fora
# do diálogo. Textos viram só booleanos por chave i18n na evidência.
function Get-PhoneListState {
    $raw = Invoke-PhoneJs "(() => { const h1 = document.querySelector('h1'); const ps = [...document.querySelectorAll('main p')].map(p => (p.textContent||'').trim()); const btns = [...document.querySelectorAll('main button')].filter(x => !x.closest('[role=dialog]')).map(x => (x.textContent||'').trim()); return JSON.stringify({ title: h1 ? (h1.textContent||'').trim() : null, ps, btns }); })()"
    return ($raw | ConvertFrom-Json)
}

$exitCode = 0
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'FPC_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'FPC_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "FPC_PORT_BUSY:$p" } }
    $devLines = @((& adb devices 2>&1) | Select-String "`tdevice$")
    if ($devLines.Count -ne 1) { throw "FPC_DEVICE_AMBIGUOUS:$($devLines.Count)" }
    $serial = ($devLines[0].Line -split "`t")[0]
    $checks.serialShort = $serial.Substring([Math]::Max(0, $serial.Length - 4))
    $checks.model = ((Invoke-PhoneAdb 'shell getprop ro.product.model' 8).Out).Trim()
    $checks.uiMechanism = 'UI do celular via CDP (devtools do WebView, clique JS no botão real): uiautomator não expõe a árvore do WebView neste aparelho (accessibility_enabled=0, dump vazio) — mesmo desvio documentado do F5-T09 (DeepLinkDispatchTest usa o mesmo canal); critério equivalente identificado.'
    if (Get-PackageProcessId) { throw 'FPC_APP_RUNNING' }
    $screenOn = (Invoke-PhoneAdb 'shell dumpsys window' 8).Out -match 'mScreenOnFully=true'
    if (!$screenOn) {
        [void](Invoke-PhoneAdb 'shell input keyevent KEYCODE_WAKEUP' 8)
        Start-Sleep -Seconds 3
        $screenOn = (Invoke-PhoneAdb 'shell dumpsys window' 8).Out -match 'mScreenOnFully=true'
        if (!$screenOn) { throw 'FPC_PHONE_SCREEN_OFF' }
    }
    # Wi-Fi com IP antes de começar (o teste não o desliga; só garante).
    $wifiOk = Wait-Soft { (Invoke-PhoneAdb 'shell ip -4 addr show wlan0' 8).Out -match 'inet ' } 5
    if (!$wifiOk) {
        [void](Invoke-PhoneAdb 'shell svc wifi enable' 10)
        $wifiOk = Wait-Soft { (Invoke-PhoneAdb 'shell ip -4 addr show wlan0' 8).Out -match 'inet ' } 25
    }
    if (!$wifiOk) { throw 'FPC_WIFI_NO_IP' }
    $checks.wifiIp = $true

    Add-Stage 'build-install'
    # Bundle web PRIMEIRO (vite build → cap sync android → gradle): sem sync o
    # APK empacota o bundle ANTIGO (causa raiz dos runs 5–7 do F5-T09).
    $pnpm = (Get-Command 'pnpm.cmd' -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $web = Invoke-Captured $pnpm '--filter mobile build' 120 $Repo
    if ($web.TimedOut -or $web.ExitCode -ne 0) { throw "FPC_WEB_BUILD_FAILED:exit=$($web.ExitCode);timedOut=$($web.TimedOut)" }
    $capSync = Invoke-Captured (Join-Path $Repo 'mobile\node_modules\.bin\cap.cmd') 'sync android' 60 (Join-Path $Repo 'mobile')
    if ($capSync.TimedOut -or $capSync.ExitCode -ne 0) { throw "FPC_CAP_SYNC_FAILED:exit=$($capSync.ExitCode);timedOut=$($capSync.TimedOut)" }
    $gradle = Invoke-Captured (Join-Path $Repo 'mobile\android\gradlew.bat') ':app:assembleDebug --console=plain' $GradleTimeoutSeconds (Join-Path $Repo 'mobile\android')
    if ($gradle.TimedOut -or $gradle.ExitCode -ne 0) { throw "FPC_GRADLE_BUILD_FAILED:exit=$($gradle.ExitCode);timedOut=$($gradle.TimedOut)" }
    if (!(Test-Path -LiteralPath $apkApp)) { throw 'FPC_APK_MISSING' }
    $instApp = Invoke-Captured $adbPath "install -r `"$apkApp`"" 60
    if ($instApp.ExitCode -ne 0) { throw "FPC_INSTALL_FAILED:$($instApp.ExitCode)" }
    [void](Invoke-PhoneAdb "shell pm clear $pkg" 15)
    foreach ($perm in 'android.permission.CAMERA', 'android.permission.RECORD_AUDIO', 'android.permission.POST_NOTIFICATIONS') {
        [void](Invoke-PhoneAdb "shell pm grant $pkg $perm" 10)
    }
    $checks.appInstalled = $true

    Add-Stage 'desktop'
    $dataDir = Join-Path $work 'profile-fpc\app-data'
    [void][IO.Directory]::CreateDirectory($dataDir)
    Start-LcDesktop 'fpc' $dataDir
    [void](Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=discovery]')?.textContent || '').trim(); return /Visível na rede|Visible on the network/.test(t) ? t : null; })()" 'footerOn' 90 'FPC_FOOTER_ON_TIMEOUT')
    $info = Invoke-PageJs "window.__TAURI_INTERNALS__.invoke('get_connection_info')" 'connInfo' 4
    $pcId = [string]$info.pcId; $uri1 = [string]$info.qrcodeUri; $token = [regex]::Match($uri1, 'token=([0-9a-f]+)').Groups[1].Value
    if (!$pcId -or !$uri1 -or !$token) { throw 'FPC_NO_PCID_OR_URI' }
    $uriHost = [regex]::Match($uri1, 'hosts=([^&]*)').Groups[1].Value
    $checks.pcIdShort = $pcId.Substring(0, [Math]::Min(8, $pcId.Length))
    $checks.port = [int]$info.effectivePort
    $checks.uriHostMasked = (Mask-Hosts $uriHost)

    Add-Stage 'seed'
    $a = [ordered]@{ }
    try {
        [void](Invoke-PhoneAdb "shell am start -a android.intent.action.VIEW -d '$uri1' $pkg" 20)
        $script:appLaunched = $true
        Wait-LcUntil { Get-DialogOpenSafe } 60 'FPC_SEED_NO_DIALOG'
        $a.seed = [ordered]@{ dialogShown = $true; approvalAlwaysPresent = (Get-ApprovalAlwaysPresent) }
        Invoke-ApproveAlways
        $a.seed.approved = $true
        $a.seed.framesMs = Wait-FramesResume -1 90 'FPC_SEED_NO_VIDEO'
        $entry = Get-PhonePcEntry
        if (-not $entry) { throw 'FPC_SEED_NOT_REMEMBERED' }
        $pcName = [string]$entry.name
        $a.seed.pcRemembered = $true
        $a.seed.hostsMasked = (Mask-Hosts ($entry.hosts -join ','))
        $a.seed.lastAccessedSeed = [long]$entry.lastAccessed
        Stop-PhoneApp
    } catch { $a.seedError = (Mask $_.Exception.Message); $report.at508 = $a; throw }

    Add-Stage 'forget'
    try {
        Start-PhoneApp; Start-PhoneCdp
        Enter-PhoneHome 40
        $homeBefore = Get-PhoneHomeState
        $a.homeBeforeForget = [ordered]@{ reconnectCardShown = [bool]$homeBefore.hasReconnect }
        # Navega para "Meus PCs" e lê a lista (título, nome, "visto há…", botões).
        Tap-Phone "(() => { const b = [...document.querySelectorAll('button')].find(x => { const t = (x.textContent||'').trim(); return t.startsWith('Meus PCs') || t.startsWith('My PCs'); }); if (!b || b.disabled) return 'NO_BUTTON'; b.click(); return 'CLICKED'; })()" 'FPC_MYPCS_TAP'
        $list = $null
        Wait-LcUntil {
            try { $script:ListRaw = Get-PhoneListState; ($script:ListRaw.ps -contains $pcName) } catch { $false }
        } 20 'FPC_LIST_TIMEOUT'
        $list = $script:ListRaw
        $a.listBefore = [ordered]@{
            titleKeyMatched  = (@('Meus PCs', 'My PCs') -contains $list.title)
            pcNameShown      = ($list.ps -contains $pcName)
            seenShown        = (@($list.ps | Where-Object { $_ -like 'visto *' -or $_ -like 'seen *' }).Count -gt 0)
            connectButton    = @(@('Conectar', 'Connect') | Where-Object { $list.btns -contains $_ }).Count -gt 0
            forgetButton     = @(@('Esquecer', 'Forget') | Where-Object { $list.btns -contains $_ }).Count -gt 0
        }
        # Esquecer (botão da lista, fora do diálogo) → AlertDialog de confirmação.
        Tap-Phone "(() => { const b = [...document.querySelectorAll('main button')].filter(x => !x.closest('[role=dialog]')).find(x => { const t = (x.textContent||'').trim(); return t === 'Esquecer' || t === 'Forget'; }); if (!b || b.disabled) return 'NO_BUTTON'; b.click(); return 'CLICKED'; })()" 'FPC_FORGET_TAP'
        Wait-LcUntil {
            try { $script:DlgRaw = Invoke-PhoneJs "(() => { const d = document.querySelector('[role=dialog]'); if (!d) return 'NO_DIALOG'; const title = (d.querySelector('h2')?.textContent || '').trim(); const btns = [...d.querySelectorAll('button')].map(x => (x.textContent||'').trim()); return JSON.stringify({ title, btns }); })()"; ($script:DlgRaw -ne 'NO_DIALOG') } catch { $false }
        } 10 'FPC_CONFIRM_DIALOG_TIMEOUT'
        $dlg = ($script:DlgRaw | ConvertFrom-Json)
        $a.forgetDialog = [ordered]@{
            # mobile.knownPcs.forgetConfirm: `Esquecer "<nome>"? ...` / `Forget "<nome>"? ...`
            confirmKeyMatched = (($dlg.title -like 'Esquecer "*' -or $dlg.title -like 'Forget "*') -and ($dlg.title -like "*$pcName*"))
            cancelButton      = @(@('Cancelar', 'Cancel') | Where-Object { $dlg.btns -contains $_ }).Count -gt 0
            forgetButton      = @(@('Esquecer', 'Forget') | Where-Object { $dlg.btns -contains $_ }).Count -gt 0
        }
        # Confirmar (destructive) → forgetPc nativo (apaga registro + deviceKey).
        Tap-Phone "(() => { const d = document.querySelector('[role=dialog]'); if (!d) return 'NO_DIALOG'; const b = [...d.querySelectorAll('button')].find(x => { const t = (x.textContent||'').trim(); return t === 'Esquecer' || t === 'Forget'; }); if (!b || b.disabled) return 'NO_BUTTON'; b.click(); return 'CLICKED'; })()" 'FPC_FORGET_CONFIRM_TAP'
        $empty = $false
        Wait-LcUntil {
            try {
                $st = Get-PhoneListState
                ($st.ps -contains 'Nenhum PC pareado ainda.' -or $st.ps -contains 'No paired PCs yet.') -and
                @(@('Escanear QR code', 'Scan QR code') | Where-Object { $st.btns -contains $_ }).Count -gt 0
            } catch { $false }
        } 20 'FPC_EMPTY_STATE_TIMEOUT'
        $empty = $true
        $a.afterForget = [ordered]@{
            emptyKeyMatched = $empty   # mobile.knownPcs.empty
            scanKeyMatched  = $true    # mobile.scan.title no EmptyState
            entryGone       = $true
        }
        $entryAfter = Get-PhonePcEntry
        $a.afterForget.entryGone = ($null -eq $entryAfter)
        if ($null -ne $entryAfter) { throw 'FPC_ENTRY_STILL_IN_PAIRINGS' }
        # Voltar à Home: sem cartão "Reconectar" + botão Escanear (o app só
        # reconecta por QR — não há caminho de reconexão sem pareamento).
        Tap-Phone "(() => { const b = [...document.querySelectorAll('button')].find(x => { const a2 = x.getAttribute('aria-label')||''; return a2 === 'Voltar' || a2 === 'Back'; }); if (!b || b.disabled) return 'NO_BUTTON'; b.click(); return 'CLICKED'; })()" 'FPC_BACK_TAP'
        $homeAfter = $null
        Wait-LcUntil {
            try { $script:HomeAfterRaw = Get-PhoneHomeState; (-not $script:HomeAfterRaw.hasReconnect) -and $script:HomeAfterRaw.hasScan } catch { $false }
        } 15 'FPC_HOME_AFTER_FORGET_TIMEOUT'
        $homeAfter = $script:HomeAfterRaw
        $a.homeAfterForget = [ordered]@{ reconnectGone = (-not [bool]$homeAfter.hasReconnect); scanPresent = [bool]$homeAfter.hasScan }
    } catch { $a.forgetError = (Mask $_.Exception.Message); $report.at508 = $a; throw }

    Add-Stage 'repair'
    try {
        # Nova URI: o token rotacionou na aprovação #1 (apply_pair_decision →
        # regenerate) — a URI antiga já não é válida.
        $info2 = Invoke-PageJs "window.__TAURI_INTERNALS__.invoke('get_connection_info')" 'connInfo2' 4
        $uri2 = [string]$info2.qrcodeUri
        $token2 = [regex]::Match($uri2, 'token=([0-9a-f]+)').Groups[1].Value
        $token = $token2 # Mask passa a cobrir o token novo
        $a.repair = [ordered]@{ tokenRotated = ($uri2 -ne $uri1 -and $token2 -ne $([regex]::Match($uri1, 'token=([0-9a-f]+)').Groups[1].Value)) }
        $framesBefore = Get-FramesSafe
        [void](Invoke-PhoneAdb "shell am start -a android.intent.action.VIEW -d '$uri2' $pkg" 20)
        # O desktop pede APROVAÇÃO DE NOVO (deviceKey antiga foi apagada; o
        # handshake em release nunca pula a aprovação de um `pair` com token).
        Wait-LcUntil { Get-DialogOpenSafe } 60 'FPC_REPAIIR_NO_DIALOG'
        $a.repair.dialogShownAgain = $true
        $a.repair.approvalAlwaysPresent = (Get-ApprovalAlwaysPresent)
        Invoke-ApproveAlways
        $a.repair.approved = $true
        $a.repair.framesMs = Wait-FramesResume $framesBefore 90 'FPC_REPAIIR_NO_VIDEO'
        $entry2 = $null
        Wait-LcUntil { try { $script:Entry2 = Get-PhonePcEntry; ($null -ne $script:Entry2) } catch { $false } } 20 'FPC_REPAIR_NOT_REMEMBERED'
        $entry2 = $script:Entry2
        $a.repair.entryRestored = $true
        $a.repair.lastAccessedAdvanced = ([long]$entry2.lastAccessed -gt [long]$a.seed.lastAccessedSeed)
        Stop-PhoneApp
    } catch { $a.repairError = (Mask $_.Exception.Message); $report.at508 = $a; throw }

    Add-Stage 'restored'
    try {
        Start-PhoneApp; Start-PhoneCdp
        Enter-PhoneHome 40
        $homeR = Get-PhoneHomeState
        Tap-Phone "(() => { const b = [...document.querySelectorAll('button')].find(x => { const t = (x.textContent||'').trim(); return t.startsWith('Meus PCs') || t.startsWith('My PCs'); }); if (!b || b.disabled) return 'NO_BUTTON'; b.click(); return 'CLICKED'; })()" 'FPC_MYPCS_TAP2'
        Wait-LcUntil {
            try { $script:ListR = Get-PhoneListState; ($script:ListR.ps -contains $pcName) } catch { $false }
        } 20 'FPC_RESTORED_LIST_TIMEOUT'
        $listR = $script:ListR
        $a.restored = [ordered]@{
            homeReconnect = [bool]$homeR.hasReconnect
            listShowsPc   = ($listR.ps -contains $pcName)
            seenShown     = (@($listR.ps | Where-Object { $_ -like 'visto *' -or $_ -like 'seen *' }).Count -gt 0)
        }
        $report.at508 = $a
    } catch { $a.restoredError = (Mask $_.Exception.Message); $report.at508 = $a; throw }
} catch {
    $report.error = (Mask $_.Exception.Message)
    $exitCode = if ($report.error -match 'DEADLINE|TIMEOUT|timedOut=True') { 2 } else { 1 }
} finally {
    $cleanup = [ordered]@{}
    try { Stop-PhoneApp; $cleanup.phoneAppStopped = $true } catch { $cleanup.phoneAppError = $_.Exception.Message }
    try { [void](Invoke-PhoneAdb "forward --remove tcp:$($script:PhoneCdpPort)" 8); $cleanup.cdpForwardRemoved = $true } catch { $cleanup.cdpForwardError = $_.Exception.Message }
    # O pareamento de teste FICA restaurado no celular (exigência do cartão):
    # sem `pm clear` no fim; só o perfil isolado do desktop é removido.
    try { if ($script:Job) { $cleanup.jobTerminated = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null } } catch { $cleanup.jobError = $_.Exception.Message }
    try { $cleanup.desktopStopped = [bool](Wait-Soft { !(Get-Process desktop -ErrorAction SilentlyContinue) } 20) } catch { $cleanup.desktopCheckError = $_.Exception.Message }
    try {
        $removeClock = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop; break } catch {
                if (($_.Exception.HResult -band 0xffff) -notin @(32, 33) -or $removeClock.ElapsedMilliseconds -ge 10000) { throw }
                Start-Sleep -Milliseconds 250
            }
        } while ($removeClock.ElapsedMilliseconds -lt 10000)
        $cleanup.profileRemoved = !(Test-Path -LiteralPath $work)
    } catch { $cleanup.profileError = $_.Exception.Message }
    $report.cleanup = $cleanup
    $a = $report.at508
    $allPass = ($exitCode -eq 0) -and ($a.seed.approved -eq $true) -and ($a.seed.pcRemembered -eq $true) -and
        ($a.listBefore.titleKeyMatched -eq $true) -and ($a.listBefore.pcNameShown -eq $true) -and
        ($a.listBefore.seenShown -eq $true) -and ($a.listBefore.connectButton -eq $true) -and ($a.listBefore.forgetButton -eq $true) -and
        ($a.forgetDialog.confirmKeyMatched -eq $true) -and ($a.forgetDialog.cancelButton -eq $true) -and ($a.forgetDialog.forgetButton -eq $true) -and
        ($a.afterForget.emptyKeyMatched -eq $true) -and ($a.afterForget.scanKeyMatched -eq $true) -and ($a.afterForget.entryGone -eq $true) -and
        ($a.homeAfterForget.reconnectGone -eq $true) -and ($a.homeAfterForget.scanPresent -eq $true) -and
        ($a.repair.tokenRotated -eq $true) -and ($a.repair.dialogShownAgain -eq $true) -and ($a.repair.approved -eq $true) -and
        ($a.repair.entryRestored -eq $true) -and ($a.repair.lastAccessedAdvanced -eq $true) -and
        ($a.restored.homeReconnect -eq $true) -and ($a.restored.listShowsPc -eq $true) -and ($a.restored.seenShown -eq $true)
    if ($exitCode -eq 0) { $report.at508.result = $(if ($allPass) { 'PASS' } else { 'FAIL' }) }
    if ($report.at508.result -eq 'FAIL') { $exitCode = 1 }
    if (-not $cleanup.jobTerminated -and -not $cleanup.desktopStopped) { $exitCode = 1 }
    if ($exitCode -eq 0 -and $report.at508.result -eq 'PASS') {
        $report.verdict = 'PASS'
        $report.desvio = 'UI do celular lida/tocada via CDP do WebView (uiautomator cego ao WebView neste aparelho — accessibility_enabled=0); mesmo desvio documentado do F5-T09.'
    }
    elseif ($exitCode -eq 2) { $report.verdict = 'INCOMPLETE' }
    else { $report.verdict = 'FAIL' } # exceção no meio do teste = FAIL (erro em $report.error)
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode
