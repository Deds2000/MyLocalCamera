# LcF6.Common.ps1 — funções comuns dos harnesses da Fase 6 (dot-sourceable; nada roda além da init).
# Lógica copiada/adaptada de scripts/tests/fase-5/Test-LcUsbVcam.ps1, Test-LcForgetPc.ps1,
# scripts/tests/fase-4/LcSamsungSession.ps1 e docs/tests/evidence/fase-3/F3-T09/Cdp.ps1.
# Regras: nunca `adb kill-server`, nunca `uiautomator dump`. Serial só com 4 caracteres.
# Uso: . (Join-Path <repo> 'scripts\tests\fase-6\LcF6.Common.ps1'); depois $s = Start-LcF6Session; ... ; Stop-LcF6Session.

$script:LcF6Root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$script:LcF6 = $null
$script:PhoneCdpPort = 9333
# LcSamsungSession.ps1 exige $Repo e $script:LcDeadlineSeconds no escopo; Wait-LcUntil/Add-Stage leem $clock.
$Repo = $script:LcF6Root
$script:LcDeadlineSeconds = [int]::MaxValue
$clock = [Diagnostics.Stopwatch]::StartNew()
. (Join-Path $script:LcF6Root 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
. (Join-Path $script:LcF6Root 'scripts\tests\fase-4\LcSamsungSession.ps1')

# JS no desktop (o chamador deve ter $script:CdpPort = 9239; Start-LcF6Session já define).
function Invoke-Pc([string]$Js) { return Invoke-PreviewJS $Js }

# Contador de quadros desenhados no preview.
function Get-Frames { [int](Invoke-PreviewJS "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)") }

# Taxa de desenho medida do preview (PreviewCanvas publica previewFps/previewDrops no dataset a cada 1 s).
# Só evidencia — não entra em critério: registra a taxa real para leitura da flutuação do delta de quadros.
function Get-PreviewRate {
    $r = Invoke-PreviewJS "(() => { const c = document.querySelector('[data-testid=preview-image]'); return JSON.stringify({ fps: c ? (c.dataset.previewFps ?? null) : null, drops: c ? (c.dataset.previewDrops ?? '0') : '0' }); })()"
    if (-not $r -or $r -eq 'null') { return [pscustomobject]@{ fps = $null; drops = $null } }
    return ($r | ConvertFrom-Json)
}

# ADB no Samsung da sessão atual.
function Invoke-PhoneAdb([string[]]$Arguments, [int]$TimeoutSeconds = 8) {
    Invoke-Lt302AdbPrivate -Arguments (@('-s', $script:LcF6.Phone.Serial) + $Arguments) -TimeoutSeconds $TimeoutSeconds
}

# Liga/desliga o Wi-Fi do celular (controle ambiental dos cenários USB da Fase 6).
# `svc wifi` é assíncrono: confirma via `settings get global wifi_on` (1=ligado,
# 0=desligado). Nunca lança; devolve $true se o estado foi confirmado no prazo.
function Set-PhoneWifi([bool]$On, [int]$TimeoutSeconds = 10) {
    $cmd = if ($On) { 'enable' } else { 'disable' }
    try { [void](Invoke-PhoneAdb @('shell', 'svc', 'wifi', $cmd) 10) } catch { }
    $want = if ($On) { '1' } else { '0' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        try {
            $v = ((Invoke-PhoneAdb @('shell', 'settings', 'get', 'global', 'wifi_on') 5) -join '').Trim()
            if ($v -eq $want) { return $true }
        }
        catch { }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

# Apaga as preferências de captura do app (F6-T10): cada sessão de harness começa do padrão.
function Clear-PhoneStreamPrefs {
    try { [void](Invoke-PhoneAdb @('shell', 'run-as', 'com.localcamera.app', 'rm', '-f', 'files/stream-prefs.json') 10); return $true } catch { return $false }
}

# Espera com prazo (wrapper de Wait-LcUntil).
function Wait-Until([scriptblock]$Block, [int]$Seconds, [string]$Code) { Wait-LcUntil $Block $Seconds $Code }

# Sobe o desktop release isolado (perfil temporário), seleciona o Samsung por USB, conecta via
# adb reverse e espera o primeiro quadro no preview. Retorna $script:LcF6. Códigos RS_* = originais.
# -TauriFeatures: features cargo opcionais do `tauri dev` (F6-T08: 'test-hooks'); vazio = build normal.
function Start-LcF6Session([string]$Repo = $script:LcF6Root, [int]$CdpPort = 9239, [string]$TauriFeatures = '') {
    $script:CdpPort = $CdpPort
    $script:LcF6 = $null
    $work = Join-Path ([IO.Path]::GetTempPath()) ('F6RE-' + [guid]::NewGuid().ToString('N'))
    $checks = [ordered]@{}
    $stages = [Collections.Generic.List[string]]::new()
    $job = $null; $phone = $null; $port = $null
    try {
        $stages.Add('preflight')
        if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'RS_DESKTOP_RUNNING' }
        foreach ($p in 1420, 48650, 9239, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "RS_PORT_BUSY:$p" } }
        $phone = Get-Lt302AndroidDevice -AdbTransport Usb
        $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4))
        # Disponível já aqui: Invoke-PhoneAdb/Get-PackageProcessId leem Phone daqui e o bloco
        # de wakefulness (abaixo) usa Invoke-PhoneAdb antes do fim da função.
        $script:LcF6 = @{ Repo = $Repo; CdpPort = $CdpPort; Work = $work; Job = $null; Phone = $phone
            Port = $null; SerialShort = $checks.serialShort; Checks = $checks; Stages = $stages
            DesktopExe = (Join-Path $Repo 'target\release\desktop.exe') }
        $state = Test-Lt302AndroidPackages -Serial $phone.Serial
        if (!$state.PackagesInstalled) { throw 'RS_APP_MISSING' }
        if ($state.PreexistingProcess) { throw 'RS_APP_RUNNING' }
        [void](Clear-PhoneStreamPrefs)
        [void][IO.Directory]::CreateDirectory($work)
        $profileRoot = Join-Path $work 'profile'
        [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'app-data')); [void][IO.Directory]::CreateDirectory((Join-Path $profileRoot 'webview2'))
        $configPath = Join-Path $work 'tauri-config.json'
        (@{ app = @{ appDirectoriesOverride = (Join-Path $profileRoot 'app-data') } } | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $configPath -Encoding utf8
        $launcherPath = Join-Path $work 'launch.ps1'; $launcherLog = Join-Path $work 'launcher.log'
        # F6-T08: feature cargo opcional para o `tauri dev`, expandida na geração do launch.ps1.
        $featuresArg = if ($TauriFeatures) { "--features=$TauriFeatures" } else { '' }
        @"
param([string]`$Gate,[string]`$Repo,[string]`$Config,[string]`$Log)
while (!(Test-Path -LiteralPath `$Gate)) { Start-Sleep -Milliseconds 25 }
Set-Location -LiteralPath `$Repo
& pnpm --filter desktop tauri dev --release --no-watch $featuresArg --config `$Config 2>&1 | Out-File -FilePath `$Log -Encoding utf8
exit `$LASTEXITCODE
"@ | Set-Content -LiteralPath $launcherPath -Encoding utf8
        Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
        $job = [F3T10OwnedJob]::CreateKillOnClose()
        $script:LcF6.Job = $job
        $stages.Add('launch')
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = (Get-Command pwsh -ErrorAction Stop).Source; $psi.WorkingDirectory = $Repo; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1'
        $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $profileRoot 'webview2'
        $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = "--remote-debugging-port=$CdpPort --remote-debugging-address=127.0.0.1"
        foreach ($arg in @('-NoProfile', '-File', $launcherPath, '-Gate', (Join-Path $work 'gate'), '-Repo', $Repo, '-Config', $configPath, '-Log', $launcherLog)) { [void]$psi.ArgumentList.Add($arg) }
        $launcherProc = [Diagnostics.Process]::new(); $launcherProc.StartInfo = $psi; [void]$launcherProc.Start()
        $null = $launcherProc.StandardOutput.ReadToEndAsync(); $null = $launcherProc.StandardError.ReadToEndAsync()
        $job.AssignProcess($launcherProc)
        [IO.File]::WriteAllText((Join-Path $work 'gate'), 'go', [Text.UTF8Encoding]::new($false))
        Wait-Until {
            if ($launcherProc.HasExited) { throw "RS_LAUNCHER_EXITED:$($launcherProc.ExitCode)" }
            @(Get-NetTCPConnection -State Listen -LocalPort $CdpPort -ErrorAction SilentlyContinue | Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0
        } 150 'RS_CDP_TIMEOUT'
        # Garante a tela acordada antes de tocar/ler o app pelo CDP.
        $power = Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10
        $checks.wakefulness = if ($power -match 'mWakefulness=(\w+)') { $Matches[1] } else { 'unknown' }
        if ($checks.wakefulness -ne 'Awake') {
            [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', '224') 10)
            Start-Sleep -Seconds 2
            $power = Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10
            if ($power -match 'mWakefulness=(\w+)') { $checks.wakefulness = $Matches[1] }
        }
        Wait-Until {
            $snap = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_devices')"
            @(@($snap.devices) | Where-Object { $_.serialShort -eq $checks.serialShort -and $_.state -eq 'device' }).Count -gt 0
        } 60 'RS_TRACKER_NOT_READY'
        $port = [int](Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')").effectivePort
        $checks.port = $port
        $script:LcF6.Port = $port
        $stages.Add('connect-usb')
        # Controle ambiental (cenário USB do cartão): desliga o Wi-Fi do celular.
        # O app prefere a LAN via Wi-Fi (F2-T16) e o NSD descobre o PC na rede,
        # abrindo uma 2ª conexão LAN em paralelo ao túnel USB. Quando essa conexão
        # sobra fecha, o servidor emite ConnectionClosed e a UI do desktop reverte
        # para idle SEM discriminar a sessão (events_pump.rs:187 + connection.ts:76
        # — ver PROGRESS/Observações): o preview morre e o harness vê RS_NO_PREVIEW
        # intermitente. Com Wi-Fi desligado o NSD falha (~3 s), os hosts salvos de
        # LAN falham rápido (sem rota) e a ReconnectChain cai no fallback 127.0.0.1
        # (túnel USB): só existe a conexão LOOP, exatamente o cenário do cartão.
        # Stop-LcF6Session religa o Wi-Fi (restaura o estado do aparelho).
        $script:LcF6.WifiDisabled = $true
        $checks.wifiDisabled = Set-PhoneWifi $false
        # A UI precisa estar montada antes do adb_connect: eventos Tauri não são
        # reproduzidos. Se o SessionStarted sair antes de o React montar e
        # registrar os listeners (useTauriEvents assina após o mount), a UI fica
        # em home para sempre e o preview nunca conta quadros — o RS_NO_PREVIEW
        # intermitente do T03 (o app conecta em ~2 s, mais rápido que o mount do
        # webview em dev; evidência: DOM vazio no instante do WELCOME).
        Wait-Until {
            try { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=titlebar]')") } catch { $false }
        } 30 'RS_UI_NOT_MOUNTED'
        Start-Sleep -Milliseconds 500   # margem: as 9 assinaturas sequenciais pós-mount
        $f0 = Get-Frames
        Invoke-PreviewJS "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$($checks.serialShort)' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
        Wait-Until { $f = Get-Frames; ($f -gt $f0) -or ($f -ge 1 -and $f -lt $f0) } 45 'RS_NO_PREVIEW'
        $checks.connectError = Invoke-PreviewJS "window.__lcConnectError"
        $rev = Invoke-PhoneAdb @('reverse', '--list')
        $checks.reverseList = (@($rev -split "`n" | Where-Object { $_ -match 'tcp:' } | ForEach-Object { $_.Trim() -replace '^\S+\s+', '' }) -join ' | ')
        $checks.usbReverseTcp48650 = [bool]($rev -match "tcp:$port")
        $checks.noDialog = -not [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')")
        $checks.transportUsb = [bool]($checks.usbReverseTcp48650 -and (@(Get-NetTCPConnection -State Established -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { $_.RemoteAddress -in @('127.0.0.1', '::1') }).Count -gt 0))
        $checks.previewFrames = Get-Frames
    } catch {
        # Sessão falhou: tenta limpeza mínima e propaga o erro (o chamador decide o que gravar).
        try { if ($job) { $job.Dispose() } } catch { }
        try { Get-Process desktop -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq (Join-Path $Repo 'target\release\desktop.exe') } | Stop-Process -Force -ErrorAction SilentlyContinue } catch { }
        throw
    }
    # Campos já atualizados incrementalmente (Phone/Job/Port) — nada a reatribuir.
    return $script:LcF6
}

# Cleanup da sessão (o `finally` de Test-LcUsbVcam.ps1, sem gravar evidência e sem apagar $Work:
# quem chama remove o diretório depois de gravar a evidência). Devolve o hashtable de limpeza.
function Stop-LcF6Session() {
    if (-not $script:LcF6) { return $null }
    $s = $script:LcF6
    $phone = $s.Phone
    $cl = [ordered]@{}
    try { [void](Invoke-PhoneAdb @('reverse', '--remove', "tcp:$($s.Port)")) } catch { }
    try { [void](Invoke-PhoneAdb @('shell', 'am', 'force-stop', 'com.localcamera.app')) } catch { }
    $cl.phonePrefsCleared = Clear-PhoneStreamPrefs
    # Restaura o Wi-Fi que Start-LcF6Session desligou (controle ambiental USB).
    if ($s.WifiDisabled) { try { $cl.wifiRestored = Set-PhoneWifi $true } catch { $cl.wifiRestored = $false } }
    if ($s.Job) { try { $s.Job.Dispose() } catch { } }
    Get-Process desktop -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $s.DesktopExe } | Stop-Process -Force -ErrorAction SilentlyContinue
    # O WebView2 do perfil temporário pode sobreviver ao desktop e segurar a porta do CDP.
    $profileLeaf = Split-Path $s.Work -Leaf
    Get-CimInstance Win32_Process -Filter "Name='msedgewebview2.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($profileLeaf) } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 3
    $cl.desktopGone = -not (Get-Process desktop -ErrorAction SilentlyContinue)
    $cl.appIdle = try { $null -eq (Get-PackageProcessId 'com.localcamera.app') } catch { $null }
    $cl.reverseEmpty = try { -not [bool]((Invoke-PhoneAdb @('reverse', '--list')) -match 'tcp:') } catch { $null }
    $cl.portsFree = -not (Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object LocalPort -in 9239, 9241, 1420, 48650)
    return $cl
}

# Abre o CDP do WebView do celular (adb forward tcp:9333 -> webview_devtools_remote_<pid>).
function Start-PhoneCdp {
    if (-not $script:LcF6) { throw 'F6_PHONE_NO_SESSION' }
    $phone = $script:LcF6.Phone
    $appPid = Get-PackageProcessId 'com.localcamera.app'
    if (-not $appPid) { throw 'F6_PHONE_NO_PID' }
    # Idempotente: "listener 'tcp:...' not found" (exit 1) não é erro — forward pode não existir.
    try { [void](Invoke-PhoneAdb @('forward', '--remove', "tcp:$($script:PhoneCdpPort)")) } catch { }
    [void](Invoke-PhoneAdb @('forward', "tcp:$($script:PhoneCdpPort)", "localabstract:webview_devtools_remote_$appPid"))
    Wait-Until {
        try { $null = Invoke-RestMethod "http://127.0.0.1:$($script:PhoneCdpPort)/json" -TimeoutSec 3; $true } catch { $false }
    } 20 'F6_PHONE_CDP_TIMEOUT'
}

# JS síncrono no WebView do celular (não espera Promise; a expressão devolve o valor na hora).
function Invoke-Phone([string]$Expression) {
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

# Toca num botão pelo critério dado; devolve/lança conforme 'CLICKED'.
function Tap-Phone([string]$FindJs, [string]$Failure) {
    $res = Invoke-Phone $FindJs
    if ($res -ne 'CLICKED') { throw "${Failure}:$res" }
}
