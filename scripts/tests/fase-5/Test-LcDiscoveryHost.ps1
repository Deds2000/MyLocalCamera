# Test-LcDiscoveryHost.ps1 — F5-T06: ST-5.01, PT-5.04, AT-5.10, AT-5.13 + critério de saída.
# ST-5.01: desktop REAL anunciando; `mdns-probe` (papel do cliente; NSD do Samsung só em F5-T08)
#           captura TXT/IP/porta e prova que não há token/chave/ticket (os 4 campos do TXT são
#           todos explicáveis por v/id/name/port — sem espaço para segredo).
# AT-5.10: CDP lê "Visível na rede" com o anúncio ligado; com o anúncio PARADO lê
#           "Descoberta indisponível". O estado parado é real: `appDirectoriesOverride.data`
#           aponta para um ARQUIVO existente => `TrustStore::open` (create_dir_all) falha =>
#           `start_server` erro => servidor None => `discovery.sync(None)` => indicador off
#           (o Tauri 2.12 só RESOLVE o caminho de app-data, não cria — confirmado no fonte).
# PT-5.04: CPU do processo `desktop` em repouso por 60 s: anúncio ligado (A) vs servidor fora
#           (B, sem anúncio). Meta ≈ 0% de diferença (operacionalizada: |diff| ≤ 1,0 p.p.).
# AT-5.13: adaptadores virtuais do host (nomes genéricos, IPs mascarados); o anúncio não usa
#           IPs virtuais (provado com o probe real); o QR mantém `pairing_hosts` (comportamento
#           pré-existente preservado pela restrição do cartão, passo 3) — se incluir IPs
#           virtuais, o achado é REGISTRADO (veredito PARCIAL, não é defeito do F5-T06).
# Saída: o anúncio some ao fechar o app (probe de 5 s após o processo morrer não acha nada).
# Prazo total 300 s (cartão); o chamador usa watchdog externo. Sem aparelho, sem segredos.
param([string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')), [int]$DeadlineSeconds = 300)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcDeadlineSeconds = $DeadlineSeconds
$work = Join-Path ([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Temp\opencode'))) ('F5T06-' + [guid]::NewGuid().ToString('N'))
$report = [ordered]@{
    criterion = @('ST-5.01', 'PT-5.04', 'AT-5.10', 'AT-5.13', 'EXIT-GOODBYE'); task = 'F5-T06'
    startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $Repo rev-parse --short HEAD 2>$null)
    stages = [System.Collections.Generic.List[string]]::new()
    checks = [ordered]@{}
    st501 = 'NOT_RUN'
    pt504 = [ordered]@{ cpuOnSeconds = $null; cpuOffSeconds = $null; diffPp = $null; result = 'NOT_RUN' }
    at510 = [ordered]@{ on = 'NOT_RUN'; off = 'NOT_RUN' }
    at513 = [ordered]@{ result = 'NOT_RUN'; finding = $null }
    exitGoodbye = 'NOT_RUN'
    cleanup = $null
}
$checks = $report.checks
. (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T09\Cdp.ps1')
$script:CdpPort = 9241
Add-Type -Path (Join-Path $Repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
$evidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T06\discovery-host.json'
$desktopExe = Join-Path $Repo 'target\release\desktop.exe'
$probeExe = Join-Path $Repo 'target\release\mdns-probe.exe'
function Write-Evidence {
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $evidencePath))
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
}
function Add-Stage([string]$Name) {
    if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'LC_TOTAL_DEADLINE' }
    $report.stages.Add("$Name@$([int]$clock.Elapsed.TotalSeconds)s"); Write-Host "STAGE $Name t=$([int]$clock.Elapsed.TotalSeconds)s"
}
function Wait-LcUntil([scriptblock]$Condition, [int]$Seconds, [string]$Failure) {
    $until = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($clock.Elapsed.TotalSeconds -ge $script:LcDeadlineSeconds) { throw 'LC_TOTAL_DEADLINE' }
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
# IPs mascarados na evidência (2 primeiros octetos); o comparação usa os reais em memória.
function Mask-Hosts([string]$Hosts) {
    if (-not $Hosts) { return $null }
    ($Hosts -split ',') | ForEach-Object {
        if ($_ -match '^(\d+\.\d+)\.\d+\.\d+$') { "$($matches[1]).x.x" } else { 'masked' }
    }
}
function Mask-Ips([string[]]$Ips) { @($Ips | ForEach-Object { Mask-Hosts $_ }) }
# Avaliação CDP com diagnóstico (mesmo padrão do F5-T04): registra exceptionDetails real.
function Invoke-PageJs([string]$Expression, [string]$Step, [int]$Attempts = 4) {
    $last = $null
    for ($i = 1; $i -le $Attempts; $i++) {
        try {
            $ans = Invoke-PreviewCdp 'Runtime.evaluate' @{ expression = $Expression; awaitPromise = $true; returnByValue = $true }
            $ex = $ans.result.exceptionDetails
            if ($ex) { $last = "[$Step] exceptionDetails: $($ex.text) | $($ex.exception.description)" }
            else { return $ans.result.result.value }
        } catch { $last = "[$Step] $($_.Exception.Message)" }
        Start-Sleep -Milliseconds 500
    }
    throw $last
}
function Wait-PageJs([string]$Expression, [string]$Step, [int]$Seconds, [string]$Failure) {
    $script:WaitPageJsValue = $null
    Wait-LcUntil {
        try { $script:WaitPageJsValue = Invoke-PageJs $Expression $Step 1; [bool]$script:WaitPageJsValue } catch { $false }
    } $Seconds $Failure
    return $script:WaitPageJsValue
}
# Sobe o desktop release em perfil isolado (gate + owned-job). $DataOverride vira
# `appDirectoriesOverride` (string = Root no Tauri 2). Retorna nada; usa $script:Job.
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
    $null = $proc.StandardOutput.ReadToEndAsync()
    $null = $proc.StandardError.ReadToEndAsync()
    $script:Job.AssignProcess($proc)
    [IO.File]::WriteAllText((Join-Path $work "gate-$Tag"), 'go', [Text.UTF8Encoding]::new($false))
    Wait-LcUntil {
        if ($proc.HasExited) { throw "DISCOVERY_LAUNCHER_EXITED:$($proc.ExitCode)" }
        @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -gt 0
    } 120 'DISCOVERY_CDP_TIMEOUT'
}
function Stop-LcDesktop {
    $jobOk = $false
    if ($script:Job) { $jobOk = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null }
    $portFree = [bool](Wait-Soft {
        @(Get-NetTCPConnection -State Listen -LocalPort 9241 -ErrorAction SilentlyContinue).Count -eq 0 -and
        @(Get-NetTCPConnection -State Listen -LocalPort 1420 -ErrorAction SilentlyContinue).Count -eq 0 -and
        !(Get-Process desktop -ErrorAction SilentlyContinue)
    } 25)
    return ($jobOk -and $portFree)
}
function Start-Probe([string]$Tag, [int]$Seconds) {
    $out = Join-Path $work "probe-$Tag.json"
    $p = Start-Process -FilePath $probeExe -ArgumentList @('--timeout', "$Seconds", '--json', $out) -PassThru -NoNewWindow `
        -RedirectStandardOutput (Join-Path $work "probe-$Tag.out") -RedirectStandardError (Join-Path $work "probe-$Tag.err")
    [pscustomobject]@{ P = $p; Out = $out; Sw = [Diagnostics.Stopwatch]::StartNew() }
}
function Wait-Probe($h, [int]$MaxSeconds) {
    $rest = [int][Math]::Max(1000, ($MaxSeconds * 1000) - $h.Sw.ElapsedMilliseconds)
    if (!$h.P.WaitForExit($rest)) { try { $h.P.Kill() } catch { }; throw 'DISCOVERY_PROBE_TIMEOUT' }
    if (Test-Path -LiteralPath $h.Out) { return Get-Content -Raw -LiteralPath $h.Out | ConvertFrom-Json }
    return $null
}
function Get-DesktopCpuSeconds {
    $p = Get-Process -Name desktop -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $p) { return $null }
    [pscustomobject]@{ Pid = $p.Id; Seconds = $p.TotalProcessorTime.TotalSeconds }
}
function Measure-DesktopCpu([int]$Seconds) {
    $t0 = Get-DesktopCpuSeconds
    if (-not $t0) { throw 'DISCOVERY_NO_DESKTOP_PROCESS' }
    Start-Sleep -Seconds $Seconds
    $t1 = Get-DesktopCpuSeconds
    if (-not $t1) { throw 'DISCOVERY_DESKTOP_DIED_IN_WINDOW' }
    if ($t1.Pid -ne $t0.Pid) { throw 'DISCOVERY_PID_CHANGED_IN_WINDOW' }
    [Math]::Round($t1.Seconds - $t0.Seconds, 3)
}
$exitCode = 0
$script:Job = $null
$probeA = $null
try {
    Add-Stage 'preflight'
    if (!(Test-Path -LiteralPath $desktopExe)) { throw 'DISCOVERY_DESKTOP_MISSING' }
    if (!(Test-Path -LiteralPath $probeExe)) { throw 'DISCOVERY_PROBE_MISSING' }
    if (Get-Process desktop -ErrorAction SilentlyContinue) { throw 'DISCOVERY_DESKTOP_RUNNING' }
    foreach ($p in 1420, 48650, 9241) { if (Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue) { throw "DISCOVERY_PORT_BUSY:$p" } }
    [void][IO.Directory]::CreateDirectory($work)

    Add-Stage 'stage-a'
    # Probe ANTES do app (browse-first: o anúncio multicast one-shot só chega a quem já
    # entrou no grupo). Janela 90 s cobre o boot do app (registro ~40-60 s após o probe).
    $probeA = Start-Probe 'a' 90
    $dataA = Join-Path $work 'profile-a\app-data'
    [void][IO.Directory]::CreateDirectory($dataA)
    Start-LcDesktop 'a' $dataA
    $checks.footerDiscoveryOn = Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=discovery]')?.textContent || '').trim(); return /Visível na rede|Visible on the network/.test(t) ? t : null; })()" 'footerOn' 30 'DISCOVERY_FOOTER_ON_TIMEOUT'
    $checks.footerServerOn = Invoke-PageJs "(() => (document.querySelector('[data-kind=server]')?.textContent || '').trim())()" 'serverOn' 2
    $report.at510.on = 'PASS'
    # Estado real do app: porta efetiva, interfaces (name/isVirtual/ip) e hosts do QR.
    # O qrcode_uri contém token — só `hosts`/`port` saem; o token NUNCA é lido nem gravado.
    $infoJson = Invoke-PageJs "window.__TAURI_INTERNALS__.invoke('get_connection_info').then(r => JSON.stringify({ effectivePort: r.effectivePort, pcId: r.pcId, name: r.name, interfaces: r.interfaces, hosts: (String(r.qrcodeUri).match(/hosts=([^&]*)/) || [])[1] || null }))" 'connInfo' 4
    $info = $infoJson | ConvertFrom-Json
    $checks.connInfo = [ordered]@{
        effectivePort = $info.effectivePort; pcId = $info.pcId; name = $info.name
        qrHostsMasked = Mask-Hosts $info.hosts
        interfaces = @($info.interfaces | ForEach-Object { [ordered]@{ name = $_.name; isVirtual = $_.isVirtual; ipMasked = (Mask-Hosts $_.ip) } })
    }
    $virtualIps = @($info.interfaces | Where-Object { $_.isVirtual } | ForEach-Object { $_.ip })
    $realIps = @($info.interfaces | Where-Object { -not $_.isVirtual } | ForEach-Object { $_.ip })
    # PT-5.04 janela A (anúncio ligado): 60 s de repouso, CPU do processo desktop.
    $cpuA = Measure-DesktopCpu 60
    $checks.desktopStoppedA = Stop-LcDesktop
    # Critério de saída: processo morto => probe de 5 s não acha o serviço (goodbye/sumiço ≤ 5 s).
    $exitProbe = Start-Probe 'exit' 5
    $exitJson = Wait-Probe $exitProbe 20
    $checks.exitProbeCount = if ($null -ne $exitJson) { $exitJson.count } else { -1 }
    $report.exitGoodbye = if ($checks.exitProbeCount -eq 0) { 'PASS' } else { 'FAIL' }
    # ST-5.01: analisa o probe A (já concluído — janela 90 s < tempo dos estágios).
    $probeAJson = Wait-Probe $probeA 100; $probeA = $null
    $svc = $null
    if ($null -ne $probeAJson -and $probeAJson.count -gt 0) {
        $svc = @($probeAJson.services | Where-Object { $_.txt.id -eq $info.pcId }) | Select-Object -First 1
    }
    if ($null -eq $svc) { throw "DISCOVERY_ST501_NOT_FOUND (matched=$($probeAJson.matched) count=$($probeAJson.count))" }
    $checks.st501Service = [ordered]@{
        instance = $svc.instance; hostname = $svc.hostname; port = $svc.port
        addressesMasked = Mask-Ips $svc.addresses
        txt = [ordered]@{ v = $svc.txt.v; id = $svc.txt.id; name = $svc.txt.name; port = $svc.txt.port }
    }
    # TXT sem segredos: os 4 campos são todos explicáveis (v/id/name/port) => sem espaço para
    # token/chave/ticket; + heurística anti-segredo (nada base64-like ≥ 40 chars nas values).
    $txtOk = ($svc.txt.v -eq '1') -and ($svc.txt.id -eq $info.pcId) -and ($svc.txt.port -eq [string]$info.effectivePort) -and ($svc.txt.name -eq $info.name)
    $secretLike = @($svc.txt.PSObject.Properties.Value | Where-Object { $_ -and ($_ -match '[A-Za-z0-9+/]{40,}={0,2}' -or $_ -match 'token|ticket|deviceKey') })
    $portOk = ($svc.port -eq $info.effectivePort)
    $addrList = @($svc.addresses)
    $ipsRealOk = @($addrList | Where-Object { $realIps -contains $_ }).Count -eq $addrList.Count
    $ipsVirtualLeak = @($addrList | Where-Object { $virtualIps -contains $_ })
    $st501Fail = @()
    if (-not $txtOk) { $st501Fail += 'txt-campos' }
    if ($secretLike.Count -gt 0) { $st501Fail += 'txt-segredo-heuristica' }
    if (-not $portOk) { $st501Fail += 'porta' }
    if (-not $ipsRealOk) { $st501Fail += 'ips-reais' }
    if ($ipsVirtualLeak.Count -gt 0) { $st501Fail += 'ip-virtual-no-anuncio' }
    $report.st501 = if ($st501Fail.Count -eq 0) { 'PASS' } else { "FAIL:$($st501Fail -join ',')" }
    # AT-5.13: anúncio sem IPs virtuais; QR = comportamento pré-existente (achado registrado).
    $checks.at513 = [ordered]@{
        virtualAdapters = @($info.interfaces | Where-Object { $_.isVirtual } | ForEach-Object { [ordered]@{ name = $_.name; ipMasked = (Mask-Hosts $_.ip) } })
        announcedUsesVirtual = ($ipsVirtualLeak.Count -gt 0)
    }
    $qrHostList = @(($info.hosts -split ',') | Where-Object { $_ })
    $qrVirtualLeak = @($qrHostList | Where-Object { $virtualIps -contains $_ })
    if (-not $checks.at513.announcedUsesVirtual) {
        if ($qrVirtualLeak.Count -gt 0) {
            $report.at513.result = 'PARCIAL_REGISTRADO'
            $report.at513.finding = "O anúncio não usa IPs virtuais; o QR (pairing_hosts) inclui $($qrVirtualLeak.Count) IP(s) virtual(is) — comportamento pré-existente preservado pela restrição do cartão (passo 3: 'não mudar o comportamento do QR'). Decisão sobre o QR é escopo futuro."
        } else { $report.at513.result = 'PASS' }
    } else { $report.at513.result = 'FAIL_ANUNCIO_USA_VIRTUAL' }

    Add-Stage 'stage-b'
    # Estado "anúncio parado" REAL: app-data aponta para um ARQUIVO => TrustStore::open falha
    # => servidor fora => sync(None) => indicador off (nada de mock; é o caminho de falha real
    # que o health "failed"/"server_down" já cobre).
    $blocker = Join-Path $work 'profile-b\app-data-blocker'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $blocker))
    Set-Content -LiteralPath $blocker -Value 'blocker' -Encoding utf8
    Start-LcDesktop 'b' $blocker
    $checks.footerDiscoveryOff = Wait-PageJs "(() => { const t = (document.querySelector('[data-kind=discovery]')?.textContent || '').trim(); return /Descoberta indisponível|Discovery unavailable/.test(t) ? t : null; })()" 'footerOff' 30 'DISCOVERY_FOOTER_OFF_TIMEOUT'
    $checks.footerServerOff = Invoke-PageJs "(() => (document.querySelector('[data-kind=server]')?.textContent || '').trim())()" 'serverOff' 2
    $report.at510.off = 'PASS'
    $cpuB = Measure-DesktopCpu 60
    $checks.desktopStoppedB = Stop-LcDesktop
    # PT-5.04: comparação em segundos de CPU (60 s de parede cada); meta ≈ 0% de diferença.
    $diffPp = [Math]::Round([Math]::Abs($cpuA - $cpuB) / 60 * 100, 3)
    $report.pt504.cpuOnSeconds = $cpuA; $report.pt504.cpuOffSeconds = $cpuB; $report.pt504.diffPp = $diffPp
    $report.pt504.result = if ($diffPp -le 1.0) { 'PASS' } else { "FORA_META:diff=${diffPp}pp" }
} catch {
    $report.error = $_.Exception.Message
    $exitCode = if ($_.Exception.Message -eq 'LC_TOTAL_DEADLINE') { 2 } else { 1 }
} finally {
    $cleanup = [ordered]@{}
    try {
        if ($script:Job) { $cleanup.jobTerminated = $script:Job.TerminateAndWait(20000); $script:Job.Dispose(); $script:Job = $null }
    } catch { $cleanup.jobError = $_.Exception.Message }
    try { if ($probeA) { $probeA.P | Stop-Process -Force -ErrorAction SilentlyContinue } } catch { }
    try {
        $stopped = [bool](Wait-Soft { !(Get-Process desktop -ErrorAction SilentlyContinue) } 20)
        $cleanup.desktopStopped = $stopped
    } catch { $cleanup.desktopCheckError = $_.Exception.Message }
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
    if ($report.st501 -ne 'PASS') { $exitCode = 1 }
    if ($report.at510.on -ne 'PASS' -or $report.at510.off -ne 'PASS') { $exitCode = 1 }
    if ($report.exitGoodbye -ne 'PASS') { $exitCode = 1 }
    if ($report.pt504.result -notlike 'PASS') { $exitCode = 1 }
    if ($report.at513.result -notin @('PASS', 'PARCIAL_REGISTRADO')) { $exitCode = 1 }
    foreach ($name in @('desktopStoppedA', 'desktopStoppedB', 'profileRemoved')) {
        if ($checks.Contains($name) -and !$checks[$name]) { $exitCode = 1 }
    }
    if ($exitCode -eq 0 -and -not $report.Contains('error')) { $report.verdict = 'PASS' }
    elseif ($exitCode -eq 2) { $report.verdict = 'INCOMPLETE' }
    else { $report.verdict = 'FAIL' }
    Write-Evidence
    Write-Host ($report | ConvertTo-Json -Depth 10)
}
exit $exitCode