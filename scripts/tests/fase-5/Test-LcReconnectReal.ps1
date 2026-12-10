# Test-LcReconnectReal.ps1 — F5-T09 no Samsung REAL (IA operada via ADB):
# - PT-5.03: 20 chamadas de `Discovery.find` (instrumentação `Discovery20Test`),
#   meta ≥ 19/20, desktop anunciando.
# - PT-5.02 ×5 + AT-5.05 (**simulação S** — técnica de `F5-CARDS.md`: rota de
#   debug grava `hosts` inválido): veneno → app novo → tocar "Reconectar"
#   (uiautomator) → vídeo no preview do desktop ≤ 4 s; nenhum QR/diálogo de
#   aprovação; IP real no topo de `hosts` depois (promoteHost).
# - FT-5.05 (**simulação S**): transmissão Wi-Fi com `hosts` inválido →
#   `svc wifi disable/enable` → reconexão automática pela cadeia.
# - FT-5.06: topologia real registrada (desktop Ethernet/Wi-Fi × celular Wi-Fi).
# Prazo total 900 s (cada etapa ≤ 10 min); watchdog real em gradle/adb
# (WaitForExit + taskkill /T). Evidência: docs/tests/evidence/fase-5/F5-T09/
# reconnect-real.json (IPs mascarados, sem serial completo/token; `pcId` não é
# segredo). Samsung alvo: exatamente um `device`, selecionado sem ambiguidade.
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 900,
    [int]$GradleTimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('F5T09-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion   = @('PT-5.02', 'AT-5.05', 'PT-5.03', 'FT-5.05', 'FT-5.06')
    task        = 'F5-T09'
    startedUtc  = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages      = [System.Collections.Generic.List[string]]::new()
    checks      = [ordered]@{}
    simulation  = [ordered]@{ 'PT-5.02' = 'simulação (S)'; 'AT-5.05' = 'simulação (S)'; 'FT-5.05' = 'simulação (S)' }
    pt503       = 'NOT_RUN'
    pt502       = [ordered]@{ result = 'NOT_RUN'; reps = [System.Collections.Generic.List[object]]::new() }
    at505       = [ordered]@{ result = 'NOT_RUN'; dialogNeverSeen = $null; hostsTopReal = $null }
    ft505       = [ordered]@{ result = 'NOT_RUN' }
    ft506       = $null
    cleanup     = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9241
Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T09\reconnect-real.json'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
$apkApp = Join-Path $Repo 'mobile\android\app\build\outputs\apk\debug\app-debug.apk'
$apkTest = Join-Path $Repo 'mobile\android\app\build\outputs\apk\androidTest\debug\app-debug-androidTest.apk'
$pkg = 'com.localcamera.app'
$runner = "$pkg.test/androidx.test.runner.AndroidJUnitRunner"
$poisonHost = '203.0.113.9' # TEST-NET-3 (RFC 5737): host inválido de propósito
$serial = $null; $pcId = $null; $desktopIp = $null; $uriHost = $null; $token = $null
$script:Job = $null; $script:appLaunched = $false

function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'REC_TOTAL_DEADLINE' }
    $report.stages.Add("$Name@$([int]$clock.Elapsed.TotalSeconds)s"); Write-Host "STAGE $Name t=$([int]$clock.Elapsed.TotalSeconds)s"
}
function Wait-LcUntil([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $until = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'REC_TOTAL_DEADLINE' }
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
# Instrumentação (`am instrument -w`): sucesso = numtests=1 sem FAILURES!!!/shortMsg.
function Invoke-AmInstrument([string]$Class, [string[]]$ExtraArgs, [int]$TimeoutSeconds) {
    $extras = ($ExtraArgs | ForEach-Object { " $_" }) -join ''
    $r = Invoke-PhoneAdb "shell am instrument -w -e class $Class$extras $runner" $TimeoutSeconds
    $failed = ($r.Out -match 'FAILURES!!!') -or ($r.Out -match 'shortMsg=') -or ($r.Out -match 'INSTRUMENTATION_STATUS_CODE: -2')
    # Runner moderno: "OK (1 test)"; antigo: "numtests=1". Qualquer um = teste rodou.
    $ran = ($r.Out -match 'numtests=1') -or ($r.Out -match 'OK \(\d+ tests?')
    return [pscustomobject]@{ Ok = ($r.ExitCode -eq 0 -and -not $r.TimedOut -and $ran -and -not $failed); TimedOut = $r.TimedOut; Out = (Mask $r.Out) }
}
# ---- Desktop (padrão F5-T06/T08: perfil isolado + owned-job + CDP 9241) ----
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
            if ($proc.HasExited) { throw "REC_LAUNCHER_EXITED:$($proc.ExitCode)" }
            @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -gt 0
        } 180 'REC_CDP_TIMEOUT'
    } catch {
        $diagDir = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('rec-diag-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        [void][IO.Directory]::CreateDirectory($diagDir)
        if (Test-Path -LiteralPath $log) { Copy-Item -LiteralPath $log -Destination (Join-Path $diagDir 'launcher.log') -Force -ErrorAction SilentlyContinue }
        Write-Host "DIAG $diagDir (launcher.log preservado)"
        throw
    }
}
# ---- Preview do desktop (frames acumulados; condção dupla tolera reset) ----
function Get-FramesSafe { try { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") } catch { -1 } }
function Get-DialogOpenSafe { try { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')") } catch { $false } }
function Wait-FramesResume([int]$FramesBefore, [int]$Seconds, [string]$Failure) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Wait-LcUntil {
        $f = Get-FramesSafe
        ($f -ge $FramesBefore + 2) -or ($f -ge 2 -and $f -lt $FramesBefore) -or ($FramesBefore -lt 0 -and $f -ge 2)
    } $Seconds $Failure
    return [int]$sw.ElapsedMilliseconds
}
# ---- Telefone: app, UI (CDP do WebView) e pairings.json (run-as) ----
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
    Wait-LcUntil { Get-PackageProcessId } 12 'REC_APP_NOT_STARTED'
}
# `hosts` do pcId em pairings.json — NUNCA logar o JSON cru (contém token).
# ATENÇÃO: callers devem embrulhar com @() — função que retorna array de 1
# elemento o desdobra em escalar no pipeline (`$hosts[0]` viraria 1º caractere).
function Get-PhoneHosts {
    $r = Invoke-PhoneAdb "shell run-as $pkg cat files/pairings.json" 12
    if ($r.ExitCode -ne 0) { throw 'REC_PAIRINGS_READ_FAILED' }
    try { $json = ($r.Out -replace "`r|`n", '') | ConvertFrom-Json } catch { throw 'REC_PAIRINGS_PARSE_FAILED' }
    $entry = @($json.pcs) | Where-Object { $_.pcId -eq $pcId } | Select-Object -First 1
    if (-not $entry) { throw 'REC_PC_NOT_IN_PAIRINGS' }
    return @($entry.hosts)
}
# ---- UI do celular via CDP (devtools do WebView) ----
# O cartão cita uiautomator; neste aparelho (`accessibility_enabled=0`) o
# uiautomator NÃO expõe a árvore do WebView (dump vazio, nó NAF) — mecanismo
# substituído por CDP sobre `localabstract:webview_devtools_remote_<pid>`,
# já usado pelo `DeepLinkDispatchTest` do projeto. Critério equivalente:
# clique real no botão real (dispatch React real); registrado na evidência.
$script:PhoneCdpPort = 9333
function Start-PhoneCdp {
    $appPid = Get-PackageProcessId
    if (-not $appPid) { throw 'REC_PHONE_NO_PID' }
    [void](Invoke-PhoneAdb "forward --remove tcp:$($script:PhoneCdpPort)" 8)
    [void](Invoke-PhoneAdb "forward tcp:$($script:PhoneCdpPort) localabstract:webview_devtools_remote_$appPid" 8)
    Wait-LcUntil {
        try { $null = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3; $true } catch { $false }
    } 20 'REC_PHONE_CDP_TIMEOUT'
}
function Invoke-PhoneJs([string]$Expression) {
    $r = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 5
    $page = @($r | Where-Object { $_.type -eq 'page' -and $_.url -match '^https?://localhost' } | Select-Object -First 1)
    if (-not $page) { $page = @($r | Where-Object { $_.type -eq 'page' } | Select-Object -First 1) }
    if (-not $page) { throw 'REC_PHONE_NO_PAGE' }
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
            if ($part.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) { throw 'REC_PHONE_CDP_CLOSED' }
            $body.Write($buffer, 0, $part.Count)
            if ($part.EndOfMessage) { break }
        }
        $answer = [Text.Encoding]::UTF8.GetString($body.ToArray()) | ConvertFrom-Json
        if ($answer.id -ne 1) { throw 'REC_PHONE_CDP_ID_MISMATCH' }
        return $answer.result.result.value
    } finally { $ws.Dispose(); $cts.Dispose() }
}
# Cold start pós-veneno: o app abre na tela de permissões (`permissionsDone`
# não persiste — selectScreen §3.1); toca em "Continuar" até a Home ter o
# botão "Reconectar a <nome>" (aria-label). Pt-BR e en.
function Enter-PhoneHome([int]$Seconds) {
    Wait-LcUntil {
        try {
            $script:HomeState = Invoke-PhoneJs "(() => { const btns = [...document.querySelectorAll('button')]; const cont = btns.find(b => !b.disabled && ['Continuar','Continue'].includes((b.textContent||'').trim())); if (cont) { cont.click(); return 'continuar'; } const rec = btns.find(b => { const a = b.getAttribute('aria-label')||''; return a.startsWith('Reconectar') || a.startsWith('Reconnect'); }); return rec ? 'reconnect' : 'waiting'; })()"
            $script:HomeState -eq 'reconnect'
        } catch { $false }
    } $Seconds 'REC_HOME_NOT_READY'
}
function Tap-PhoneReconnect {
    $res = Invoke-PhoneJs "(() => { const b = [...document.querySelectorAll('button')].find(x => { const a = x.getAttribute('aria-label')||''; return a.startsWith('Reconectar') || a.startsWith('Reconnect'); }); if (!b || b.disabled) return 'NO_BUTTON'; b.click(); return 'CLICKED'; })()"
    if ($res -ne 'CLICKED') { throw "REC_RECONNECT_TAP_FAILED:$res" }
}
# Etapa da cadeia lida da UI (cartão: texto da etapa; via CDP — ver uiMechanism).
$script:StagePatterns = @(
    @{ code = 'discovery'; pt = 'Procurando o PC na rede'; en = 'Looking for your PC' }
    @{ code = 'lastAddresses'; pt = 'Tentando os últimos endereços'; en = 'Trying the last known' }
    @{ code = 'failed'; pt = 'Não encontramos o PC'; en = "We couldn't find your PC" }
)
function Get-OverlayStages {
    $found = [System.Collections.Generic.List[string]]::new()
    try {
        # O parágrafo [role=status] (sr-only) traz só a etapa ATIVA; o
        # textContent do dialog traz as três (a lista renderiza concluído/
        # ativa/pendente) — usado só como fallback.
        $txt = [string](Invoke-PhoneJs "(() => { const s = document.querySelector('[role=dialog] [role=status]'); if (s) return (s.textContent || ''); const d = document.querySelector('[role=dialog]'); return d ? (d.textContent || '') : ''; })()")
        foreach ($p in $script:StagePatterns) {
            if (($txt -like "*$($p.pt)*") -or ($txt -like "*$($p.en)*")) { $found.Add($p.code) }
        }
    } catch { }
    return , @($found) # vírgula: não desdobrar lista de 1 elemento no pipeline
}
# ---- Veneno (passo 6): hosts inválido para o pcId, com app parado ----
function Invoke-PoisonCycle {
    Stop-PhoneApp
    $inst = Invoke-AmInstrument 'com.localcamera.app.debug.DebugHostsPoisonTest' @('-e', 'pcId', $pcId, '-e', 'host', $poisonHost) 60
    if (!$inst.Ok) { throw 'REC_POISON_INSTRUMENT_FAILED' }
    $hosts = @(Get-PhoneHosts)
    if ($hosts.Count -ne 1 -or $hosts[0] -ne $poisonHost) { throw "REC_POISON_NOT_APPLIED:count=$($hosts.Count)" }
    Start-PhoneApp
    Start-PhoneCdp
}

$exitCode = 0
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'REC_DESKTOP_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'REC_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "REC_PORT_BUSY:$p" } }
    $devLines = @((& adb devices 2>&1) | Select-String "`tdevice$")
    if ($devLines.Count -ne 1) { throw "REC_DEVICE_AMBIGUOUS:$($devLines.Count)" }
    $serial = ($devLines[0].Line -split "`t")[0]
    $checks.serialShort = $serial.Substring([Math]::Max(0, $serial.Length - 4))
    $checks.model = ((Invoke-PhoneAdb 'shell getprop ro.product.model' 8).Out).Trim()
    $checks.uiMechanism = 'UI do celular via CDP (devtools do WebView, clique JS no botão real): uiautomator não expõe a árvore do WebView neste aparelho (accessibility_enabled=0, dump vazio) — mesmo padrão do DeepLinkDispatchTest; critério equivalente identificado. Fluxo: Continuar (permissões, permissionsDone não persiste) → Reconectar.'
    if (Get-PackageProcessId) { throw 'REC_APP_RUNNING' }
    $screenOn = (Invoke-PhoneAdb 'shell dumpsys window' 8).Out -match 'mScreenOnFully=true'
    if (!$screenOn) {
        [void](Invoke-PhoneAdb 'shell input keyevent KEYCODE_WAKEUP' 8)
        Start-Sleep -Seconds 3
        $screenOn = (Invoke-PhoneAdb 'shell dumpsys window' 8).Out -match 'mScreenOnFully=true'
        if (!$screenOn) { throw 'REC_PHONE_SCREEN_OFF' }
    }
    # FT-5.06 — topologia real: adaptador físico Up do desktop × wlan0 do celular.
    $desktopIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceAlias -notmatch 'Loopback|vEthernet|Tailscale|WSL|Default Switch' -and $_.PrefixOrigin -ne 'WellKnown' } |
        Select-Object -First 1).IPAddress
    $phoneIpLine = ((Invoke-PhoneAdb 'shell ip -4 addr show wlan0' 8).Out | Select-String 'inet ((?:\d{1,3}\.){3}\d{1,3})')
    $phoneIp = if ($phoneIpLine) { $phoneIpLine.Matches[0].Groups[1].Value } else { $null }
    $adapter = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up' | Select-Object -First 1
    $sameSubnet = ($desktopIp -and $phoneIp -and
        ($desktopIp -replace '\.\d+$', '') -eq ($phoneIp -replace '\.\d+$', ''))
    $report.ft506 = [ordered]@{
        desktopAdapter  = $adapter.Name; desktopIfDescription = $adapter.InterfaceDescription
        desktopIpMasked = (Mask-Hosts $desktopIp); phoneIface = 'wlan0'; phoneIpMasked = (Mask-Hosts $phoneIp)
        sameSubnet      = [bool]$sameSubnet
    }
    if (-not $sameSubnet) { Write-Host "AVISO: sub-redes diferentes ($($checks.serialShort)) — mDNS pode não atravessar" }

    Add-Stage 'build-install'
    # Bundle web PRIMEIRO: vite build (mobile/dist) → cap sync android
    # (assets/public) → gradle. Sem sync, assembleDebug empacota o bundle
    # ANTIGO (observado em 2026-12-10: assets de 2026-11-30 num APK de
    # 2026-12-10 — a UI no aparelho era pré-F5-T09, sem overlay por etapa).
    $pnpm = (Get-Command 'pnpm.cmd' -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $web = Invoke-Captured $pnpm '--filter mobile build' 240 $Repo
    if ($web.TimedOut -or $web.ExitCode -ne 0) { throw "REC_WEB_BUILD_FAILED:exit=$($web.ExitCode);timedOut=$($web.TimedOut)" }
    $capSync = Invoke-Captured (Join-Path $Repo 'mobile\node_modules\.bin\cap.cmd') 'sync android' 120 (Join-Path $Repo 'mobile')
    if ($capSync.TimedOut -or $capSync.ExitCode -ne 0) { throw "REC_CAP_SYNC_FAILED:exit=$($capSync.ExitCode);timedOut=$($capSync.TimedOut)" }
    $gradle = Invoke-Captured (Join-Path $Repo 'mobile\android\gradlew.bat') ':app:assembleDebug :app:assembleDebugAndroidTest --console=plain' $GradleTimeoutSeconds (Join-Path $Repo 'mobile\android')
    if ($gradle.TimedOut -or $gradle.ExitCode -ne 0) { throw "REC_GRADLE_BUILD_FAILED:exit=$($gradle.ExitCode);timedOut=$($gradle.TimedOut)" }
    foreach ($apk in @($apkApp, $apkTest)) { if (!(Test-Path -LiteralPath $apk)) { throw "REC_APK_MISSING:$([IO.Path]::GetFileName($apk))" } }
    $instApp = Invoke-Captured $adbPath "install -r `"$apkApp`"" 120
    $instTest = Invoke-Captured $adbPath "install -r -t `"$apkTest`"" 120
    if ($instApp.ExitCode -ne 0 -or $instTest.ExitCode -ne 0) { throw "REC_INSTALL_FAILED:$($instApp.ExitCode)/$($instTest.ExitCode)" }
    [void](Invoke-PhoneAdb "shell pm clear $pkg" 15)
    foreach ($perm in 'android.permission.CAMERA', 'android.permission.RECORD_AUDIO', 'android.permission.POST_NOTIFICATIONS') {
        [void](Invoke-PhoneAdb "shell pm grant $pkg $perm" 10)
    }
    $checks.appInstalled = $true

    Add-Stage 'desktop'
    $dataDir = Join-Path $work 'profile-rc\app-data'
    [void][IO.Directory]::CreateDirectory($dataDir)
    Start-LcDesktop 'rc' $dataDir
    $footer = Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=discovery]')?.textContent || '').trim(); return /Visível na rede|Visible on the network/.test(t) ? t : null; })()" 'footerOn' 90 'REC_FOOTER_ON_TIMEOUT'
    $report.ft506.advertising = $footer
    $info = Invoke-PageJs "window.__TAURI_INTERNALS__.invoke('get_connection_info')" 'connInfo' 4
    $pcId = [string]$info.pcId; $uri = [string]$info.qrcodeUri; $port = [int]$info.effectivePort
    if (!$pcId -or !$uri) { throw 'REC_NO_PCID_OR_URI' }
    $token = [regex]::Match($uri, 'token=([0-9a-f]+)').Groups[1].Value
    $uriHost = [regex]::Match($uri, 'hosts=([^&]*)').Groups[1].Value
    # O desktop anuncia vários hosts (Ethernet + adapters virtuais); o IP que o
    # celular conecta vem do mDNS — a comparação usa o conjunto da URI (memória).
    $uriHostList = @($uriHost -split ',')
    $checks.pcIdShort = $pcId.Substring(0, [Math]::Min(8, $pcId.Length))
    $checks.port = $port
    $checks.uriHostMasked = (Mask-Hosts $uriHost)

    Add-Stage 'pt503'
    try {
        [void](Invoke-PhoneAdb 'shell logcat -c' 8)
        $inst = Invoke-AmInstrument 'com.localcamera.app.net.discovery.Discovery20Test' @('-e', 'pcId', $pcId) 240
        $log = (Invoke-PhoneAdb 'shell logcat -d -s Discovery20Test' 10).Out
        $resultLine = ($log -split "`r?`n" | Select-String 'PT-5.03 RESULT' | Select-Object -Last 1)
        $ok = $null; $times = $null
        if ($resultLine -and $resultLine.Line -match 'ok=(\d+)/20 times=\[([\d,\s]*)\]') {
            $ok = [int]$matches[1]
            $times = @($matches[2] -split ',' | Where-Object { $_.Trim() } | ForEach-Object { [int]$_.Trim() })
        }
        $checks.pt503 = [ordered]@{ instOk = $inst.Ok; ok = $ok; of = 20; timesMs = $times; worstMs = $(if ($times) { $times | Measure-Object -Maximum } else { $null }).Maximum }
        if ($inst.Ok -and $ok -ge 19) { $report.pt503 = 'PASS' } else { $report.pt503 = 'FAIL'; $checks.pt503Tail = @(($inst.Out -split "`r?`n") | Select-Object -Last 8) }
    } catch { $report.pt503 = 'FAIL'; $checks.pt503Error = $_.Exception.Message }

    Add-Stage 'seed'
    try {
        [void](Invoke-PhoneAdb "shell am start -a android.intent.action.VIEW -d '$uri' $pkg" 20)
        $script:appLaunched = $true
        Wait-LcUntil { Get-DialogOpenSafe } 60 'REC_SEED_NO_DIALOG'
        $clicked = $false
        for ($i = 1; $i -le 6 -and !$clicked; $i++) {
            try { $clicked = [bool](Invoke-PreviewJS "(() => { const b = document.querySelector('[data-testid=approval-always]'); if (!b || b.disabled) return false; b.click(); return true; })()") } catch { Start-Sleep -Milliseconds 500 }
        }
        if (!$clicked) { throw 'REC_SEED_APPROVE_FAILED' }
        $script:seedElapsedMs = Wait-FramesResume -1 90 'REC_SEED_NO_VIDEO'
        $hostsSeed = @(Get-PhoneHosts)
        $checks.seed = [ordered]@{ approved = $true; framesMs = $script:seedElapsedMs; pcRemembered = ($hostsSeed.Count -gt 0); hostsMasked = (Mask-Hosts ($hostsSeed -join ',')) }
        Stop-PhoneApp
    } catch { $checks.seedError = (Mask $_.Exception.Message); throw }

    Add-Stage 'pt502-at505'
    $reps = $report.pt502.reps
    $dialogNeverSeen = $true; $hostsTopReal = $true
    for ($i = 1; $i -le 5; $i++) {
        try {
            Invoke-PoisonCycle
            Enter-PhoneHome 40
            $framesBefore = Get-FramesSafe
            Tap-PhoneReconnect
            $swTap = [Diagnostics.Stopwatch]::StartNew()
            $script:RepDialog = $false
            Wait-LcUntil {
                if (Get-DialogOpenSafe) { $script:RepDialog = $true }
                $f = Get-FramesSafe
                ($f -ge $framesBefore + 2) -or ($f -ge 2 -and $f -lt $framesBefore) -or ($framesBefore -lt 0 -and $f -ge 2)
            } 15 'REC_RECONNECT_NO_VIDEO'
            $elapsed = [int]$swTap.ElapsedMilliseconds
            $repDialog = [bool]$script:RepDialog
            if ($repDialog) { $dialogNeverSeen = $false }
            $hostsAfter = @(Get-PhoneHosts)
            # AT-5.05: promoteHost pôs no topo um IP real — precisa estar no
            # conjunto de hosts anunciados pelo desktop (URI) e não ser o veneno.
            $topReal = ($hostsAfter.Count -gt 0 -and $hostsAfter[0] -ne $poisonHost -and
                ($uriHostList -contains $hostsAfter[0]))
            if (!$topReal) { $hostsTopReal = $false }
            $reps.Add([ordered]@{ rep = $i; elapsedMs = $elapsed; dialogSeen = $repDialog; hostsTopReal = $topReal; hostsAfterMasked = (Mask-Hosts ($hostsAfter -join ',')) })
            Write-Host "PT-5.02 rep=$i elapsed=${elapsed}ms dialog=$repDialog topReal=$topReal"
        } catch {
            $reps.Add([ordered]@{ rep = $i; error = (Mask $_.Exception.Message) })
            break
        }
    }
    $report.at505.dialogNeverSeen = $dialogNeverSeen
    $report.at505.hostsTopReal = $hostsTopReal
    $allReps = @($reps)
    if ($allReps.Count -eq 5 -and @($allReps | Where-Object { $_.error }).Count -eq 0) {
        $report.pt502.result = $(if (@($allReps | Where-Object { $_.elapsedMs -gt 4000 }).Count -eq 0) { 'PASS' } else { 'PARTIAL' })
        $report.at505.result = $(if ($dialogNeverSeen -and $hostsTopReal) { 'PASS' } else { 'FAIL' })
    } else {
        $report.pt502.result = 'FAIL'
        $report.at505.result = 'FAIL'
    }

    Add-Stage 'ft505'
    try {
        # Transmissão com hosts salvos inválidos (veneno fresco) → Wi-Fi off/on →
        # a cadeia reconecta sozinha pelo mDNS (cartão FT-5.05, simulação S).
        Invoke-PoisonCycle
        Enter-PhoneHome 40
        $framesBefore = Get-FramesSafe
        Tap-PhoneReconnect
        [void](Wait-FramesResume $framesBefore 20 'REC_FT505_NO_STREAM')
        # Baseline DEPOIS do stream ativo: durante a queda os quadros congelam
        # neste valor (framesDrawn só incrementa com quadro recebido); recuperação
        # = superar o baseline (mesma sessão) ou resetar e superar 2 (sessão nova).
        # Guarda: CDP indisponível (-1) falsearia a detecção de recuperação.
        $framesBaseline = -1
        for ($b = 1; $b -le 10 -and $framesBaseline -lt 0; $b++) { $framesBaseline = Get-FramesSafe; if ($framesBaseline -lt 0) { Start-Sleep -Milliseconds 300 } }
        if ($framesBaseline -lt 0) { throw 'REC_FT505_NO_BASELINE' }
        $stageTexts = [System.Collections.Generic.List[string]]::new()
        $ftDialog = $false; $wifiEnabled = $false; $ipDropped = $false; $ipRestored = $false; $recovered = $false
        $ipDroppedAtMs = -1; $wifiEnableAtMs = -1; $wifiBackMs = $null
        $swWifi = [Diagnostics.Stopwatch]::StartNew()
        $lastStageDump = [Diagnostics.Stopwatch]::StartNew()
        [void](Invoke-PhoneAdb 'shell svc wifi disable' 10)
        # Passo único: amostra diálogo/etapas/quadros durante TODA a janela
        # off→on→recuperação (`svc wifi disable/enable` são assíncronos; a
        # recuperação só é contada após confirmar perda do IP do wlan0 e o
        # retorno dele pós-enable — medir antes é falso-positivo, o stream
        # ainda estava fluindo).
        while (-not $recovered -and $swWifi.Elapsed.TotalSeconds -lt 90 -and $clock.Elapsed.TotalSeconds -lt $script:LcDeadlineSeconds) {
            if ($swWifi.Elapsed.TotalSeconds -ge 20 -and !$ipDropped) { throw 'REC_FT505_WIFI_NEVER_DROPPED' }
            $hasIp = (Invoke-PhoneAdb 'shell ip -4 addr show wlan0' 8).Out -match 'inet '
            if (!$ipDropped -and !$hasIp) { $ipDropped = $true; $ipDroppedAtMs = [int]$swWifi.ElapsedMilliseconds }
            # ~2 s.off antes de reabilitar (a cadeia já viu a queda e está em rodadas).
            if ($ipDropped -and !$wifiEnabled -and $swWifi.Elapsed.TotalSeconds * 1000 -ge $ipDroppedAtMs + 2000) {
                [void](Invoke-PhoneAdb 'shell svc wifi enable' 10)
                $wifiEnabled = $true; $wifiEnableAtMs = [int]$swWifi.ElapsedMilliseconds
            }
            if ($wifiEnabled -and !$ipRestored -and $hasIp) { $ipRestored = $true; $wifiBackMs = [int]$swWifi.ElapsedMilliseconds - $wifiEnableAtMs }
            if (Get-DialogOpenSafe) { $ftDialog = $true }
            if ($ipRestored -and !$recovered) {
                $f = Get-FramesSafe
                if (($f -ge $framesBaseline + 2) -or ($f -ge 2 -and $f -lt $framesBaseline)) { $recovered = $true }
            }
            if ($lastStageDump.Elapsed.TotalSeconds -ge 0.7) {
                foreach ($s in (Get-OverlayStages)) { if (-not $stageTexts.Contains($s)) { $stageTexts.Add($s) } }
                $lastStageDump = [Diagnostics.Stopwatch]::StartNew()
            }
            Start-Sleep -Milliseconds 250
        }
        $report.ft505 = [ordered]@{
            result            = $(if ($recovered -and $ipDropped -and $wifiEnabled -and $ipRestored -and -not $ftDialog) { 'PASS' } else { 'FAIL' })
            stagesObserved    = @($stageTexts)
            recoveryMs        = $(if ($recovered) { [int]$swWifi.ElapsedMilliseconds } else { $null })
            recoveryAfterEnableMs = $(if ($recovered -and $wifiEnableAtMs -ge 0) { [int]$swWifi.ElapsedMilliseconds - $wifiEnableAtMs } else { $null })
            enableAfterDropMs = $(if ($wifiEnableAtMs -ge 0 -and $ipDroppedAtMs -ge 0) { $wifiEnableAtMs - $ipDroppedAtMs } else { $null })
            wifiEnabled       = $wifiEnabled
            ipDropped         = $ipDropped
            ipRestored        = $ipRestored
            wifiBackMs        = $wifiBackMs
            dialogSeen        = $ftDialog
            streamedWithPoisonedHosts = $true
        }
        Write-Host "FT-5.05 recovered=$recovered ipDropped=$ipDropped ipRestored=$ipRestored dialog=$ftDialog stages=$($stageTexts -join ',')"
    } catch { $report.ft505.result = 'FAIL'; $checks.ft505Error = (Mask $_.Exception.Message) }
} catch {
    $report.error = (Mask $_.Exception.Message)
    $exitCode = if ($report.error -match 'DEADLINE|TIMEOUT|timedOut=True') { 2 } else { 1 }
} finally {
    $cleanup = [ordered]@{}
    try { Stop-PhoneApp; $cleanup.phoneAppStopped = $true } catch { $cleanup.phoneAppError = $_.Exception.Message }
    try { [void](Invoke-PhoneAdb "forward --remove tcp:$($script:PhoneCdpPort)" 8); $cleanup.cdpForwardRemoved = $true } catch { $cleanup.cdpForwardError = $_.Exception.Message }
    # Espera o IP voltar (svc wifi enable é assíncrono; a checagem única lia false).
    try { [void](Invoke-PhoneAdb 'shell svc wifi enable' 10); $cleanup.wifiOn = [bool](Wait-Soft { (Invoke-PhoneAdb 'shell ip -4 addr show wlan0' 8).Out -match 'inet ' } 25) } catch { $cleanup.wifiError = $_.Exception.Message }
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
    $allPass = ($report.pt503 -eq 'PASS') -and ($report.pt502.result -eq 'PASS') -and
        ($report.at505.result -eq 'PASS') -and ($report.ft505.result -eq 'PASS')
    if ($exitCode -eq 0 -and $allPass) {
        $report.verdict = 'PASS'
        $report.desvio = 'PT-5.02/AT-5.05/FT-5.05 verificados por simulação (S, rota de debug veneno de hosts) — desvio aceito; PT-5.03 e FT-5.06 em aparelho real'
    }
    elseif ($exitCode -eq 0) { $report.verdict = 'FAIL' }
    else { $report.verdict = 'INCOMPLETE' }
    if ($report.verdict -eq 'FAIL') { $exitCode = 1 }
    if (-not $cleanup.jobTerminated -and -not $cleanup.desktopStopped) { $exitCode = 1 }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode
