# LcInstalled.Common.ps1 - helpers do F9-T07 (dot-sourceable): sessao do app INSTALADO com o Samsung.
# Reusa LcF6.Common.ps1 (Samsung por USB, CDP, Stop-LcF6Session). Diferencas em relacao a Start-LcF6Session:
#  - lanca %ProgramFiles%\LocalCamera\desktop.exe (nao `tauri dev`); CDP e perfil do WebView2 so no ambiente do filho;
#  - o exe instalado NAO aceita `appDirectoriesOverride` (config embutida no build): os dados do app ficam em
#    %APPDATA%\com.localcamera.desktop (e %LOCALAPPDATA%\...); por isso faz copia antes e espelha de volta depois.
# Regras: nunca `adb kill-server`; serial so em memoria (4 caracteres); sem elevacao; so processos proprios.
. (Join-Path $PSScriptRoot '..\fase-6\LcF6.Common.ps1')

$script:LcInstExe = Join-Path $env:ProgramFiles 'LocalCamera\desktop.exe'
$script:LcInstWork = Join-Path ([IO.Path]::GetTempPath()) 'LocalCamera-F9T07'       # fora do repo (pode ter nomes)
$script:LcInstBackup = Join-Path $script:LcInstWork 'appdata-backup'
$script:LcInstRoots = [ordered]@{
    roaming = (Join-Path $env:APPDATA 'com.localcamera.desktop')
    local   = (Join-Path $env:LOCALAPPDATA 'com.localcamera.desktop') }
$script:LcInstMaxBytes = 20MB

# CDP do app de release: a pagina e https?://tauri.localhost/ (nao http://localhost:1420 do dev). Substitui a do F3-T09.
function Invoke-PreviewCdp {
    param([string]$Method, [hashtable]$Params = @{})
    $page = @(Invoke-RestMethod "http://127.0.0.1:$script:CdpPort/json" -TimeoutSec 3 |
        Where-Object { $_.type -eq 'page' -and $_.url -match '^(https?://(tauri\.)?localhost|tauri://)' })
    if ($page.Count -ne 1) { throw 'INST_CDP_PAGE_COUNT' }
    $uri = [uri]$page[0].webSocketDebuggerUrl
    if ($uri.Host -notin @('127.0.0.1', 'localhost')) { throw 'INST_CDP_NOT_LOOPBACK' }
    $ws = [Net.WebSockets.ClientWebSocket]::new(); $cts = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(8))
    try {
        [void]$ws.ConnectAsync($uri, $cts.Token).GetAwaiter().GetResult()
        $id = [Random]::Shared.Next(1, [int]::MaxValue)
        $bytes = [Text.Encoding]::UTF8.GetBytes((@{ id = $id; method = $Method; params = $Params } | ConvertTo-Json -Depth 12 -Compress))
        [void]$ws.SendAsync([ArraySegment[byte]]::new($bytes), [Net.WebSockets.WebSocketMessageType]::Text, $true, $cts.Token).GetAwaiter().GetResult()
        $buffer = [byte[]]::new(65536)
        while (!$cts.IsCancellationRequested) {
            $body = [IO.MemoryStream]::new()
            try {
                do {
                    $part = $ws.ReceiveAsync([ArraySegment[byte]]::new($buffer), $cts.Token).GetAwaiter().GetResult()
                    if ($part.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) { throw 'INST_CDP_CLOSED' }
                    $body.Write($buffer, 0, $part.Count)
                } while (!$part.EndOfMessage)
                $answer = [Text.Encoding]::UTF8.GetString($body.ToArray()) | ConvertFrom-Json
                if ($answer.id -eq $id) { if ($answer.error) { throw 'INST_CDP_METHOD_FAILED' }; return $answer }
            } finally { $body.Dispose() }
        }
        throw 'INST_CDP_TIMEOUT'
    } finally { $ws.Dispose(); $cts.Dispose() }
}

# --- Dados do app: copia antes, espelho depois (so %APPDATA%/%LOCALAPPDATA%\com.localcamera.desktop) -----------
function Get-LcTreeSig([string]$Root) {
    $sig = @{}
    if (Test-Path -LiteralPath $Root) {
        foreach ($f in Get-ChildItem -LiteralPath $Root -Recurse -File -Force -ErrorAction SilentlyContinue) {
            if (Test-LcSkipPath $f.FullName.Substring($Root.Length)) { continue }
            $sig[$f.FullName.Substring($Root.Length)] = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
        }
    }
    return $sig
}
# Cache do WebView2 do app (EBWebView): nao e dado do usuario e o teste usa WEBVIEW2_USER_DATA_FOLDER proprio;
# fica fora da copia, da comparacao e do espelhamento (centenas de MB).
#
# trust.json (loja de pareamento/credenciais; o servidor grava via trust.json.tmp + rename) NUNCA volta atras:
# o celular guarda as credenciais emitidas/rotacionadas durante o teste, e restaurar um trust.json antigo faz o PC
# recusa-lo como `revoked` (incidente de 2026-12-16). Fica fora da copia, da comparacao e do espelhamento.
function Test-LcSkipPath([string]$Rel) { return ($Rel -match '^\\EBWebView(\\|$)') -or ($Rel -match '^\\trust\.json(\.tmp)?$') }
function Backup-LcAppData {
    if (Test-Path -LiteralPath $script:LcInstBackup) { throw 'INST_STALE_APPDATA_BACKUP' }   # rode -CleanupOnly antes
    [void][IO.Directory]::CreateDirectory($script:LcInstBackup)
    $manifest = [ordered]@{}
    foreach ($k in $script:LcInstRoots.Keys) {
        $root = $script:LcInstRoots[$k]; $existed = Test-Path -LiteralPath $root; $manifest[$k] = $existed
        if (-not $existed) { continue }
        $files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { -not (Test-LcSkipPath $_.FullName.Substring($root.Length)) })
        $bytes = ($files | Measure-Object Length -Sum).Sum
        if ($bytes -gt $script:LcInstMaxBytes) { Remove-Item -LiteralPath $script:LcInstBackup -Recurse -Force; throw 'INST_APPDATA_TOO_BIG' }
        $dst = Join-Path $script:LcInstBackup $k; [void][IO.Directory]::CreateDirectory($dst)
        Get-ChildItem -LiteralPath $root -Force | Where-Object { $_.Name -ne 'EBWebView' -and $_.Name -notmatch '^trust\.json(\.tmp)?$' } | Copy-Item -Destination $dst -Recurse -Force
    }
    [IO.File]::WriteAllText((Join-Path $script:LcInstBackup 'manifest.json'), ($manifest | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
}
# Devolve contagens (sem nomes): arquivos novos, alterados e removidos pelo app em relacao a copia; depois restaura.
function Restore-LcAppData {
    $mf = Join-Path $script:LcInstBackup 'manifest.json'
    if (-not (Test-Path -LiteralPath $mf)) { return [ordered]@{ restored = $false; reason = 'NO_BACKUP' } }
    $manifest = Get-Content -LiteralPath $mf -Raw | ConvertFrom-Json
    $out = [ordered]@{ restored = $true }
    foreach ($k in $script:LcInstRoots.Keys) {
        $root = $script:LcInstRoots[$k]; $bk = Join-Path $script:LcInstBackup $k
        $now = Get-LcTreeSig $root; $was = if ($manifest.$k) { Get-LcTreeSig $bk } else { @{} }
        $new = @($now.Keys | Where-Object { -not $was.ContainsKey($_) }).Count
        $chg = @($now.Keys | Where-Object { $was.ContainsKey($_) -and $was[$_] -ne $now[$_] }).Count
        $gone = @($was.Keys | Where-Object { -not $now.ContainsKey($_) }).Count
        $out[$k] = [ordered]@{ existedBefore = [bool]$manifest.$k; newFiles = $new; changedFiles = $chg; missingFiles = $gone }
        if ($manifest.$k) {
            if ($new + $chg + $gone -gt 0) { & robocopy.exe $bk $root /MIR /XD EBWebView /XF trust.json trust.json.tmp /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null; if ($LASTEXITCODE -ge 8) { $out.restored = $false } }
        } elseif (Test-Path -LiteralPath $root) { Get-ChildItem -LiteralPath $root -Force | Where-Object { $_.Name -notmatch '^trust\.json(\.tmp)?$' } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
        $out[$k].equalAfter = ((Get-LcTreeSig $root).Count -eq $was.Count) -and (@((Get-LcTreeSig $root).GetEnumerator() | Where-Object { $was[$_.Key] -ne $_.Value }).Count -eq 0)
        if (-not $out[$k].equalAfter) { $out.restored = $false }
    }
    if ($out.restored) { Remove-Item -LiteralPath $script:LcInstBackup -Recurse -Force -ErrorAction SilentlyContinue }
    return $out
}

# --- Sessao do app instalado ---------------------------------------------------------------------------------
# Preflight, backup dos dados, lanca o exe instalado (CDP + WebView2 isolado so no filho), USB via adb_connect.
# Preenche $script:LcF6 cedo para Stop-LcF6Session limpar em qualquer falha. Devolve o hashtable da sessao.
function Start-LcInstalledSession([int]$CdpPort = 9239, [switch]$HardwareDecode) {
    $script:CdpPort = $CdpPort
    $work = Join-Path $script:LcInstWork ('run-' + [guid]::NewGuid().ToString('N')); $checks = [ordered]@{}
    if (-not (Test-Path -LiteralPath $script:LcInstExe)) { throw 'INST_EXE_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'INST_DESKTOP_RUNNING' }
    foreach ($p in 48650, $CdpPort) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "INST_PORT_BUSY:$p" } }
    $phone = Get-Lt302AndroidDevice -AdbTransport Usb
    $checks.serialShort = $phone.Serial.Substring([Math]::Max(0, $phone.Serial.Length - 4))
    $script:LcF6 = @{ Repo = $script:LcF6Root; CdpPort = $CdpPort; Work = $work; Job = $null; Phone = $phone; Port = $null
        SerialShort = $checks.serialShort; Checks = $checks; Stages = @(); DesktopExe = $script:LcInstExe }
    $state = Test-Lt302AndroidPackages -Serial $phone.Serial
    if (!$state.PackagesInstalled) { throw 'INST_APP_MISSING' }
    if ($state.PreexistingProcess) { throw 'INST_APP_RUNNING' }
    [void](Clear-PhoneStreamPrefs)
    Backup-LcAppData; $script:LcF6.AppDataBackedUp = $true
    $profile = Join-Path $work 'webview2'; [void][IO.Directory]::CreateDirectory($profile)
    Add-Type -Path (Join-Path $script:LcF6Root 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
    $job = [F3T10OwnedJob]::CreateKillOnClose(); $script:LcF6.Job = $job
    $psi = [Diagnostics.ProcessStartInfo]::new($script:LcInstExe)
    $psi.WorkingDirectory = Split-Path $script:LcInstExe; $psi.UseShellExecute = $false
    # -HardwareDecode: decodificador da GPU, como o app do usuario (2026-12-16: os testes so usavam o de software).
    if (-not $HardwareDecode) { $psi.Environment['LOCALCAMERA_FORCE_SW_DECODE'] = '1' }
    $psi.Environment['WEBVIEW2_USER_DATA_FOLDER'] = $profile
    $psi.Environment['WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS'] = "--remote-debugging-port=$CdpPort --remote-debugging-address=127.0.0.1"
    $proc = [Diagnostics.Process]::Start($psi); $job.AssignProcess($proc); $script:LcF6.Proc = $proc
    Wait-Until { if ($proc.HasExited) { throw "INST_EXE_EXITED:$($proc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort $CdpPort -ErrorAction SilentlyContinue | Where-Object LocalAddress -in @('127.0.0.1', '::1')).Count -gt 0 } 60 'INST_CDP_TIMEOUT'
    $power = (Invoke-PhoneAdb @('shell', 'dumpsys', 'power') 10) -join "`n"
    if ($power -notmatch 'mWakefulness=Awake') { [void](Invoke-PhoneAdb @('shell', 'input', 'keyevent', '224') 10); Start-Sleep -Seconds 2 }
    Wait-Until { $snap = Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('adb_devices')"
        @(@($snap.devices) | Where-Object { $_.serialShort -eq $checks.serialShort -and $_.state -eq 'device' }).Count -gt 0 } 60 'INST_TRACKER_NOT_READY'
    $port = [int](Invoke-PreviewJS "window.__TAURI_INTERNALS__.invoke('get_connection_info')").effectivePort
    $checks.port = $port; $script:LcF6.Port = $port
    $script:LcF6.WifiDisabled = $true; $checks.wifiDisabled = Set-PhoneWifi $false   # so o tunel USB (igual a Fase 6)
    Wait-Until { try { [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=titlebar]')") } catch { $false } } 30 'INST_UI_NOT_MOUNTED'
    Start-Sleep -Milliseconds 500
    $f0 = Get-Frames
    Invoke-PreviewJS "(() => { window.__lcConnectError = null; window.__TAURI_INTERNALS__.invoke('adb_connect', { serialShortId: '$($checks.serialShort)' }).catch(e => { window.__lcConnectError = String((e && e.message) || e); }); return true; })()" | Out-Null
    Wait-Until { $f = Get-Frames; ($f -gt $f0) -or ($f -ge 1 -and $f -lt $f0) } 45 'INST_NO_PREVIEW'
    $rev = Invoke-PhoneAdb @('reverse', '--list')
    $checks.usbReverse = [bool]($rev -match "tcp:$port")
    $checks.noApprovalDialog = -not [bool](Invoke-PreviewJS "!!document.querySelector('[data-testid=approval-dialog]')")
    $checks.connectError = Invoke-PreviewJS 'window.__lcConnectError'
    return $script:LcF6
}

# Fecha o app como o usuario (CloseMainWindow); devolve segundos ate sair, ou $null se foi preciso forcar.
function Close-LcInstalledApp([int]$Seconds = 15) {
    $p = $script:LcF6.Proc
    if (-not $p -or $p.HasExited) { return 0 }
    [void]$p.CloseMainWindow()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if ($p.WaitForExit($Seconds * 1000)) { return [math]::Round($sw.Elapsed.TotalSeconds, 1) }
    return $null
}
