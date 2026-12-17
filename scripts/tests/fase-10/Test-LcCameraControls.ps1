# Test-LcCameraControls.ps1 - F10-T13: controles de camera ponta a ponta (Samsung real + exe do PC com decodificacao por GPU).
# Criterios (card F10-T13): 1 zoom 0,5->1->3->1 com trocas de lente; 2 EV -2/0/+2 (luma monotonica); 3 foco (tap/locked/auto,
# ultra-wide rejeita locked, tap com giro 90 + espelho = tabela dourada D6); 4 aeLock (STATE). Tudo comandado do PC (send_camera_set).
# Uso: pwsh -NoProfile -File scripts/tests/fase-10/Test-LcCameraControls.ps1 -HardwareDecode [-ExePath <desktop.exe>] [-TimeoutSeconds 540]
# Arquitetura: sem -Child este script e o LAUNCHER/WATCHDOG (prazo absoluto, inatividade por estagio, mata so a arvore propria via
# job object, roda cleanup). O trabalho real roda num pwsh filho (-Child). Codigos de saida: 0 PASS, 1 FAIL, 2 INCOMPLETO/INTERROMPIDO, 3 recusado (pre-condicao).
# Regras: nunca `adb kill-server`; logcat so com filtro LcLens/LcControls; evidencia sem serial/IP; nunca restaura trust.json.
param(
    [string]$ExePath = (Join-Path $PSScriptRoot '..\..\..\target\release\desktop.exe'),
    [switch]$HardwareDecode,                       # obrigatorio (decodificador da GPU, como o app do usuario)
    [int]$TimeoutSeconds = 540,                    # prazo absoluto do launcher (inclui setup e cleanup do filho)
    [int]$InactivitySeconds = 90,                  # sem linha nova no log por este tempo => interrompe (session-start tem 150 s)
    [string]$EvidencePath = (Join-Path $PSScriptRoot '..\..\..\docs\tests\evidence\fase-10\F10-T13\controls.json'),
    [string]$ZoomSteps = '0.5,1,3,1',
    [string]$EvValues = '-2,0,2',
    [double]$MinLumaDelta = 3,                     # sem medicao previa: L(-2) < L(0) < L(+2) com delta minimo (niveis 0..255)
    [double]$EvSettleSeconds = 2,
    [double]$MinFps = 24,
    [int]$MaxFreezeMs = 2000,
    [int]$SwitchMetaMs = 1500,                     # meta AT-6.01 (p95 da troca): so registrada
    # Lentes anunciadas (caps.cameras[active].controls.zoom.lenses). O PC nao expoe as caps ao harness depois do HELLO;
    # default = o aparelho do spike F10-T01 (ultrawide desde 0,5; main desde 1,0; sem tele).
    [string]$LensesJson = '[{"kind":"ultrawide","from":0.5},{"kind":"main","from":1.0}]',
    [switch]$Child, [switch]$CleanupOnly, [string]$RunDir
)
$ErrorActionPreference = 'Stop'
$Inv = [Globalization.CultureInfo]::InvariantCulture
$ExePath = [IO.Path]::GetFullPath($ExePath); $EvidencePath = [IO.Path]::GetFullPath($EvidencePath)
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))

# ====================================================================================================================
# LAUNCHER / WATCHDOG
# ====================================================================================================================
if (-not $Child -and -not $CleanupOnly) {
    if (-not $HardwareDecode) { Write-Host 'RECUSADO: -HardwareDecode e obrigatorio (decodificacao por GPU).'; exit 3 }
    if (-not (Test-Path -LiteralPath $ExePath)) { Write-Host 'RECUSADO: desktop.exe nao encontrado (-ExePath).'; exit 3 }
    $RunDir = Join-Path ([IO.Path]::GetTempPath()) ('LocalCamera-F10T13\run-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($RunDir)
    [IO.File]::WriteAllText((Join-Path $RunDir 'lenses.json'), $LensesJson, [Text.UTF8Encoding]::new($false))
    Add-Type -Path (Join-Path $repo 'docs\tests\evidence\fase-3\F3-T10\F3T10OwnedJob.cs')
    $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
    function New-LcChildPsi([string[]]$Extra) {
        $psi = [Diagnostics.ProcessStartInfo]::new($pwsh); $psi.UseShellExecute = $false; $psi.WorkingDirectory = $repo
        $common = @('-NoProfile', '-File', $PSCommandPath, '-ExePath', $ExePath, '-HardwareDecode', '-TimeoutSeconds', "$TimeoutSeconds", '-InactivitySeconds', "$InactivitySeconds",
            '-EvidencePath', $EvidencePath, '-ZoomSteps', $ZoomSteps, '-EvValues', $EvValues, '-MinLumaDelta', $MinLumaDelta.ToString($Inv), '-EvSettleSeconds', $EvSettleSeconds.ToString($Inv),
            '-MinFps', $MinFps.ToString($Inv), '-MaxFreezeMs', "$MaxFreezeMs", '-SwitchMetaMs', "$SwitchMetaMs", '-RunDir', $RunDir)
        foreach ($a in ($common + $Extra)) { [void]$psi.ArgumentList.Add($a) }
        return $psi
    }
    $logFile = Join-Path $RunDir 'log.txt'; $stageFile = Join-Path $RunDir 'stage.json'
    $job = [F3T10OwnedJob]::CreateKillOnClose()
    $wall = [Diagnostics.Stopwatch]::StartNew(); $interrupted = $null
    $proc = [Diagnostics.Process]::Start((New-LcChildPsi @('-Child'))); $job.AssignProcess($proc)
    Write-Host "LAUNCHER: filho iniciado; prazo absoluto ${TimeoutSeconds}s, inatividade ${InactivitySeconds}s por estagio."
    while (-not $proc.WaitForExit(1000)) {
        $stage = 'start'; $limit = $InactivitySeconds
        if (Test-Path -LiteralPath $stageFile) { try { $sj = Get-Content -LiteralPath $stageFile -Raw | ConvertFrom-Json; $stage = [string]$sj.name; $limit = [int]$sj.inactivitySeconds } catch { } }
        $last = if (Test-Path -LiteralPath $logFile) { (Get-Item -LiteralPath $logFile).LastWriteTimeUtc } else { [DateTime]::UtcNow.AddSeconds(-$wall.Elapsed.TotalSeconds) }
        $idle = ([DateTime]::UtcNow - $last).TotalSeconds
        if ($wall.Elapsed.TotalSeconds -ge $TimeoutSeconds) { $interrupted = 'WATCHDOG_ABSOLUTE'; break }
        if ($idle -ge $limit) { $interrupted = "WATCHDOG_INACTIVITY:$stage"; break }
    }
    if ($interrupted) {
        Write-Host "LAUNCHER: $interrupted - encerrando a arvore do filho."
        try { $proc.Kill($true) } catch { }
        try { [void]$proc.WaitForExit(10000) } catch { }
    }
    $code = if ($interrupted) { 2 } else { $proc.ExitCode }
    $job.Dispose()   # mata qualquer resto da arvore (kill-on-close)
    if ($interrupted -or -not (Test-Path -LiteralPath (Join-Path $RunDir 'cleanup.done'))) {
        Write-Host 'LAUNCHER: cleanup independente (force-stop do app, encerrar exe, restaurar appData); prazo 90 s.'
        $cp = [Diagnostics.Process]::Start((New-LcChildPsi @('-CleanupOnly')))
        if (-not $cp.WaitForExit(90000)) { try { $cp.Kill($true) } catch { }; Write-Host 'LAUNCHER: CLEANUP_TIMEOUT (processo residual possivel; nao iniciar outro teste)'; $code = 2 }
    }
    if ($interrupted) {
        # Evidencia parcial marcada como INTERROMPIDA (nunca verde).
        $partial = Join-Path $RunDir 'partial.json'
        $rep = if (Test-Path -LiteralPath $partial) { Get-Content -LiteralPath $partial -Raw | ConvertFrom-Json } else { [pscustomobject]@{ task = 'F10-T13'; stages = @() } }
        $rep | Add-Member -NotePropertyName status -NotePropertyValue 'INTERRUPTED' -Force
        $rep | Add-Member -NotePropertyName failure -NotePropertyValue $interrupted -Force
        $rep | Add-Member -NotePropertyName cleanupByLauncher -NotePropertyValue (Test-Path -LiteralPath (Join-Path $RunDir 'cleanup.done')) -Force
        [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
        [IO.File]::WriteAllText($EvidencePath, ($rep | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    }
    Write-Host "LAUNCHER: exit=$code elapsed=$([int]$wall.Elapsed.TotalSeconds)s evidencia=$EvidencePath"
    exit $code
}

# ====================================================================================================================
# FILHO (trabalho real) e CLEANUP-ONLY: dot-source dos helpers e override do exe (nao instalado)
# ====================================================================================================================
. (Join-Path $PSScriptRoot 'LcF10.Common.ps1')
$script:LcInstExe = $ExePath          # Start-LcInstalledSession/Stop-LcF6Session usam este caminho (so o exe do build do repo)
$clock = [Diagnostics.Stopwatch]::StartNew()
$script:LcRunDir = $RunDir; $script:LcLogFile = Join-Path $RunDir 'log.txt'
$script:LcDeadlineSeconds = [Math]::Max(60, $TimeoutSeconds - 60)   # margem de 60 s para o cleanup

function Invoke-LcCleanup([bool]$BackedUp, [bool]$AdoptSession) {
    $script:LcDeadlineSeconds = [int]::MaxValue                     # cleanup nao herda o prazo dos estagios (o launcher limita o total)
    $out = [ordered]@{}
    if ($AdoptSession) {                                            # cleanup-only: reconstroi o minimo que Stop-LcF6Session usa
        $phone = try { Get-Lt302AndroidDevice -AdbTransport Usb } catch { @{ Serial = '' } }
        $work = @(Get-ChildItem -LiteralPath $script:LcInstWork -Directory -Filter 'run-*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
        $script:LcF6 = @{ Phone = $phone; Port = 48650; WifiDisabled = $true; Job = $null; DesktopExe = $ExePath
            Work = $(if ($work.Count) { $work[0].FullName } else { Join-Path $script:LcInstWork 'run-none' }) }
    }
    $out.session = try { Stop-LcF6Session } catch { 'STOP_FAILED' }
    $out.appData = try { Restore-LcAppData } catch { [ordered]@{ restored = $false; reason = 'RESTORE_FAILED' } }
    $s = $out.session
    $out.ok = [bool]($s -and $s -is [System.Collections.IDictionary] -and $s.desktopGone -and ($s.appIdle -ne $false) -and $s.portsFree -and ($out.appData.restored -or $out.appData.reason -eq 'NO_BACKUP'))
    [IO.File]::WriteAllText((Join-Path $RunDir 'cleanup.done'), (Get-Date).ToUniversalTime().ToString('o'))
    return $out
}

if ($CleanupOnly) {
    $c = Invoke-LcCleanup $true $true
    Write-Host ("CLEANUP-ONLY: " + ($c | ConvertTo-Json -Depth 6 -Compress)); exit $(if ($c.ok) { 0 } else { 1 })
}

# --- Parametros ---------------------------------------------------------------------------------------------------------
$zooms = @($ZoomSteps -split ',' | ForEach-Object { [double]::Parse($_, $Inv) })
$evs = @($EvValues -split ',' | ForEach-Object { [double]::Parse($_, $Inv) })
$lenses = @(Get-Content -LiteralPath (Join-Path $RunDir 'lenses.json') -Raw | ConvertFrom-Json)
function Get-ExpectedLens([double]$Z) { $k = [string]$lenses[0].kind; foreach ($l in $lenses) { if ($Z -ge [double]$l.from - 0.001) { $k = [string]$l.kind } }; return $k }
$ultra = @($lenses | Where-Object kind -eq 'ultrawide' | Select-Object -First 1)
$ultraZoom = if ($ultra.Count) { [double]$ultra[0].from } else { $null }
$mainL = @($lenses | Where-Object kind -eq 'main' | Select-Object -First 1)
$mainZoom = if ($mainL.Count) { [double]$mainL[0].from } else { 1.0 }

$script:LcReport = [ordered]@{ task = 'F10-T13'; status = 'INCOMPLETE'; failure = 'NOT_STARTED'; startedUtc = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit = (& git -C $repo rev-parse --short HEAD 2>$null); exe = [ordered]@{ file = (Split-Path $ExePath -Leaf); hardwareDecode = $true; notInstalled = ($ExePath -notlike "$env:ProgramFiles*") }
    params = [ordered]@{ zoomSteps = $zooms; evValues = $evs; minLumaDelta = $MinLumaDelta; evSettleSeconds = $EvSettleSeconds; minFps = $MinFps; maxFreezeMs = $MaxFreezeMs
        lenses = ($lenses | ForEach-Object { "$($_.kind)@$($_.from)" }); lensesSource = 'default-or-param (caps nao legivel pelo harness)' }
    stages = [Collections.Generic.List[string]]::new(); criteria = [ordered]@{}; checks = [ordered]@{}; cleanup = $null }
$R = $script:LcReport
$exit = 2; $backedUp = $false
try {
    Set-LcStage 'preflight'
    $pf = Test-LcPhonePreflight
    $R.checks.preflight = [ordered]@{ oneAdbDevice = $true; notices = $pf.notices }
    if (-not $pf.ok) { throw "PREFLIGHT:$($pf.reason)" }

    Set-LcStage 'session-start' 150      # Start-LcInstalledSession tem esperas internas de ate 60 s sem log
    $s = Start-LcInstalledSession -HardwareDecode
    $backedUp = [bool]$script:LcF6.AppDataBackedUp
    $R.checks.session = [ordered]@{ usbReverse = $s.Checks.usbReverse; noApprovalDialog = $s.Checks.noApprovalDialog; connectError = $s.Checks.connectError; hardwareDecode = $true }
    Write-LcLog 'sessao USB ativa com preview'

    Set-LcStage 'probes'
    Install-LcProbes
    Show-LcCameraTab
    Start-Sleep -Seconds 1
    $R.checks.previewFrames = Get-Frames

    # ---- Criterio 1: zoom ---------------------------------------------------------------------------------------
    Set-LcStage 'c1-zoom'
    $st0 = Get-LcLastState; $prevLens = if ($st0 -and $st0.controls) { [string]$st0.controls.lens } else { Get-ExpectedLens 1.0 }
    $steps = @()
    foreach ($z in $zooms) {
        $exp = Get-ExpectedLens $z; $logBefore = @(Get-LcLensLog).Count
        Write-LcLog "zoom -> $z (lente esperada: $exp)"
        $t0 = Send-LcSet 'controls.zoom' $z
        $w = Wait-LcState $t0 "s.controls && Math.abs(s.controls.zoom - $($z.ToString($Inv))) < 0.03 && s.controls.lens === '$exp'" 6000
        $tS = if ($w.ok) { [long]$w.t } else { $t0 + 6000 }
        Start-Sleep -Milliseconds 3200
        $gap = Measure-LcFrames $t0 ($tS + 3000); $fps = Measure-LcFrames $tS ($tS + 3000)
        $new = @(Get-LcLensLog | Select-Object -Skip $logBefore)
        $changed = ($exp -ne $prevLens)
        $logOk = (-not $changed) -or (@($new | Where-Object { $_.lens -eq $exp -and $_.ok }).Count -gt 0)
        $obs = if ($w.ok) { $w.s.controls } else { $l = Get-LcLastState; if ($l) { $l.controls } else { $null } }
        $step = [ordered]@{ target = $z; expectedLens = $exp; observedLens = $obs.lens; observedZoom = $obs.zoom; stateReached = [bool]$w.ok
            activeCamera = $(if ($w.ok) { [string]$w.s.camera.active } else { $null }); lensChangeExpected = $changed
            switchMsAtPc = $(if ($w.ok) { [int]($tS - $t0) } else { $null }); phoneLensMs = $(if ($new.Count) { $new[-1].ms } else { $null }); lcLensLogOk = $logOk
            fpsBest1s = $fps.bestFps1s; maxFrameGapMs = $gap.maxGapMs }
        $step.pass = [bool]($w.ok -and $logOk -and $fps.bestFps1s -ge $MinFps -and $gap.maxGapMs -le $MaxFreezeMs -and $step.activeCamera -eq 'back')
        $steps += $step; $prevLens = $exp
        Write-LcLog ("  state=$($w.ok) fps=$($fps.bestFps1s) gap=$($gap.maxGapMs)ms logOk=$logOk pass=$($step.pass)")
    }
    $swPc = @($steps | Where-Object { $_.lensChangeExpected -and $null -ne $_.switchMsAtPc } | ForEach-Object { [double]$_.switchMsAtPc })
    $swPh = @($steps | Where-Object { $_.lensChangeExpected -and $null -ne $_.phoneLensMs } | ForEach-Object { [double]$_.phoneLensMs })
    $R.criteria.C1_zoom = [ordered]@{ status = $(if (@($steps | Where-Object { -not $_.pass }).Count -eq 0 -and $steps.Count -eq $zooms.Count) { 'PASS' } else { 'FAIL' }); steps = $steps
        switchP95MsAtPc = (Get-LcP95 $swPc); switchP95MsPhone = (Get-LcP95 $swPh); switchSamples = $swPc.Count; switchMetaMs = $SwitchMetaMs
        switchMetaMet = $(if ($swPc.Count) { (Get-LcP95 $swPc) -le $SwitchMetaMs } else { $null }); note = 'meta de troca so registrada (nao reprova); amostras = so passos com troca de lente' }
    Save-LcReport

    # ---- Criterio 2: EV -------------------------------------------------------------------------------------------
    Set-LcStage 'c2-ev'
    $lum = @()
    foreach ($e in $evs) {
        $t0 = Send-LcSet 'controls.ev' $e
        $w = Wait-LcState $t0 "s.controls && Math.abs(s.controls.ev - $($e.ToString($Inv))) < 0.06" 6000
        Start-Sleep -Milliseconds ([int]($EvSettleSeconds * 1000))
        $l = Get-LcLuma 5
        $lum += [ordered]@{ ev = $e; stateEv = $(if ($w.ok) { $w.s.controls.ev } else { $null }); stateReached = [bool]$w.ok; luma = $l }
        Write-LcLog "  ev=$e luma=$l state=$($w.ok)"
    }
    $mono = ($lum.Count -ge 3) -and (@($lum | Where-Object { -not $_.stateReached -or $null -eq $_.luma }).Count -eq 0)
    if ($mono) { for ($i = 1; $i -lt $lum.Count; $i++) { if (($lum[$i].luma - $lum[$i - 1].luma) -lt $MinLumaDelta) { $mono = $false } } }
    $R.criteria.C2_ev = [ordered]@{ status = $(if ($mono) { 'PASS' } else { 'FAIL' }); samples = $lum; minLumaDelta = $MinLumaDelta
        rule = 'estritamente crescente (cada passo >= minLumaDelta); cena estavel assumida' }
    [void](Send-LcSet 'controls.ev' 0.0); Save-LcReport

    # ---- Criterio 3: foco -----------------------------------------------------------------------------------------
    Set-LcStage 'c3-focus'
    $f = [ordered]@{}
    $t0 = Send-LcSet 'controls.focus.tap' '0.5000,0.5000'
    $w = Wait-LcState $t0 "s.controls && s.controls.focus && s.controls.focus.mode === 'tap' && Math.abs(s.controls.focus.x - 0.5) <= 0.02 && Math.abs(s.controls.focus.y - 0.5) <= 0.02"
    $f.tapCenter = [ordered]@{ pass = [bool]$w.ok; observed = $(if ($w.ok) { $w.s.controls.focus } else { $null }) }
    foreach ($m in 'locked', 'auto') {
        $t0 = Send-LcSet 'controls.focus.mode' $m
        $w = Wait-LcState $t0 "s.controls && s.controls.focus && s.controls.focus.mode === '$m'"
        $f["mode_$m"] = [ordered]@{ pass = [bool]$w.ok }
    }
    if ($null -ne $ultraZoom) {
        $t0 = Send-LcSet 'controls.zoom' $ultraZoom
        $w = Wait-LcState $t0 "s.controls && s.controls.lens === 'ultrawide'"
        $t1 = Send-LcSet 'controls.focus.mode' 'locked'
        $rej = Wait-LcState $t1 "(s.rejected || []).some(r => r.key === 'controls.focus.mode' && r.reason === 'unsupported')"
        $last = Get-LcLastState
        $f.ultraLockedRejected = [ordered]@{ pass = [bool]($w.ok -and $rej.ok -and $last.controls.focus.mode -ne 'locked'); onUltrawide = [bool]$w.ok; rejectedUnsupported = [bool]$rej.ok }
        $t0 = Send-LcSet 'controls.zoom' $mainZoom
        [void](Wait-LcState $t0 "s.controls && s.controls.lens === 'main'")
    } else { $f.ultraLockedRejected = [ordered]@{ pass = $true; skipped = 'sem ultrawide nas lentes' } }

    # Tap com giro 90 + espelho: clique real no canvas (mesmo caminho da UI) x tabela dourada D6 (Convert-LcClickToFrame).
    Show-LcCameraTab
    $stNow = Get-LcLastState; $face = [string]$stNow.camera.active
    $userRot0 = [int]$stNow.presentation.rotation.$face; $mir0 = [bool]$stNow.presentation.mirror.$face
    $g0 = Get-LcGeometry
    $rm = [ordered]@{ pass = $false }
    try {
        $t0 = [long](Invoke-Pc 'Date.now()')
        $rm.clickRotation = Invoke-LcRotationClick '90'
        if (-not $mir0) { $rm.clickMirror = Invoke-LcMirrorClick }
        $w = Wait-LcState $t0 "s.presentation && s.presentation.rotation[s.camera.active] === 90 && s.presentation.mirror[s.camera.active] === true" 6000
        $expTotal = ((([int]$g0.rotationTotal - $userRot0 + 90) % 360) + 360) % 360
        $g = $null
        Wait-Until { $script:gg = Get-LcGeometry; [bool]($script:gg -and [int]$script:gg.rotationTotal -eq $expTotal -and [bool]$script:gg.mirror) } 8 'F10_GEOMETRY_NOT_ROTATED'
        $g = $script:gg
        $rect = (Invoke-Pc "(() => { const r = document.querySelector('[data-testid=preview-image]').getBoundingClientRect(); return JSON.stringify({ w: r.width, h: r.height }); })()") | ConvertFrom-Json
        $pick = $null
        foreach ($c in @(@(0.58, 0.42), @(0.42, 0.62), @(0.62, 0.5), @(0.5, 0.38), @(0.7, 0.3))) {
            $gp = Convert-LcClickToFrame ($c[0] * $rect.w) ($c[1] * $rect.h) $rect $g
            if ($gp -and ([Math]::Abs($gp.x - 0.5) -gt 0.05 -or [Math]::Abs($gp.y - 0.5) -gt 0.05)) { $pick = @{ fx = $c[0]; fy = $c[1]; gp = $gp }; break }
        }
        if (-not $pick) { throw 'F10_NO_VALID_TAP_POINT' }
        $t1 = [long](Invoke-Pc "(() => { const c = document.querySelector('[data-testid=preview-image]'); const r = c.getBoundingClientRect(); const t = Date.now(); c.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: r.left + $($pick.fx * $rect.w), clientY: r.top + $($pick.fy * $rect.h) })); return t; })()")
        $gx = $pick.gp.x.ToString('0.0000', $Inv); $gy = $pick.gp.y.ToString('0.0000', $Inv)
        $tw = Wait-LcState $t1 "s.controls && s.controls.focus && s.controls.focus.mode === 'tap' && Math.abs(s.controls.focus.x - $gx) <= 0.02 && Math.abs(s.controls.focus.y - $gy) <= 0.02"
        $obsF = if ($tw.ok) { $tw.s.controls.focus } else { (Get-LcLastState).controls.focus }
        $rm = [ordered]@{ pass = [bool]($w.ok -and $tw.ok); rotationTotal = [int]$g.rotationTotal; mirror = [bool]$g.mirror; cover = [bool]$g.cover; frame = "$($g.frameWidth)x$($g.frameHeight)"
            clickFraction = @($pick.fx, $pick.fy); golden = @([Math]::Round($pick.gp.x, 4), [Math]::Round($pick.gp.y, 4)); observed = $obsF; tolerance = 0.02
            formula = 'desktop/src/features/camera/controls-map.ts displayToFrame via clickToGeometry (useTapFocus.ts), portado em Convert-LcClickToFrame' }
    } finally {
        try {   # restaura rotacao/espelho do inicio
            $t0 = [long](Invoke-Pc 'Date.now()')
            if ($userRot0 -ne 90) { [void](Invoke-LcRotationClick "$userRot0") }
            $cur = Get-LcLastState; if ([bool]$cur.presentation.mirror.$face -ne $mir0) { [void](Invoke-LcMirrorClick) }
            $rr = Wait-LcState $t0 "s.presentation && s.presentation.rotation[s.camera.active] === $userRot0 && s.presentation.mirror[s.camera.active] === $($mir0.ToString().ToLower())" 6000
            $rm.presentationRestored = [bool]$rr.ok
        } catch { $rm.presentationRestored = $false }
    }
    $f.rotatedMirroredTap = $rm
    [void](Send-LcSet 'controls.focus.mode' 'auto')
    $R.criteria.C3_focus = [ordered]@{ status = $(if (@($f.Values | Where-Object { -not $_.pass }).Count -eq 0 -and $rm.presentationRestored) { 'PASS' } else { 'FAIL' }); checks = $f }
    Save-LcReport

    # ---- Criterio 4 (opcional): aeLock -----------------------------------------------------------------------------
    Set-LcStage 'c4-aelock'
    $t0 = Send-LcSet 'controls.aeLock' $true
    $on = Wait-LcState $t0 's.controls && s.controls.aeLock === true'
    $t1 = Send-LcSet 'controls.aeLock' $false
    $off = Wait-LcState $t1 's.controls && s.controls.aeLock === false'
    $R.criteria.C4_aeLock = [ordered]@{ status = $(if ($on.ok -and $off.ok) { 'PASS' } else { 'FAIL' }); stateTrue = [bool]$on.ok; stateFalse = [bool]$off.ok
        note = 'opcional (nao reprova o teste); brilho estavel com mudanca de cena NAO coberto (nao ha automacao segura da cena)' }
    $okAll = ($R.criteria.C1_zoom.status -eq 'PASS' -and $R.criteria.C2_ev.status -eq 'PASS' -and $R.criteria.C3_focus.status -eq 'PASS')
    $R.status = $(if ($okAll) { 'PASS' } else { 'FAIL' }); $R.failure = $(if ($okAll) { $null } else { 'CRITERIA_FAILED' }); $exit = $(if ($okAll) { 0 } else { 1 })
} catch {
    $msg = [string]$_.Exception.Message
    $R.failure = $msg.Substring(0, [Math]::Min(200, $msg.Length))
    if ($msg.StartsWith('PREFLIGHT:')) { $R.status = 'REFUSED'; $exit = 3 } else { $R.status = 'INCOMPLETE'; $exit = 2 }
    Write-LcLog "ERRO: $($R.failure)"
} finally {
    Write-LcLog 'cleanup (force-stop do app, encerrar exe, restaurar appData)'
    try { [void](Send-LcSet 'controls.zoom' 1.0) } catch { }       # melhor esforco; o force-stop abaixo e o cleanup real
    $R.cleanup = try { Invoke-LcCleanup $backedUp $false } catch { [ordered]@{ ok = $false; reason = 'CLEANUP_EXCEPTION' } }
    if (-not $R.cleanup.ok -and $exit -eq 0) { $R.status = 'FAIL'; $R.failure = 'CLEANUP_FAILED'; $exit = 1 }
    $R.finishedUtc = (Get-Date).ToUniversalTime().ToString('o'); $R.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory((Split-Path $EvidencePath))
    [IO.File]::WriteAllText($EvidencePath, ($R | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    Write-LcLog "status=$($R.status) exit=$exit evidencia=$EvidencePath"
}
exit $exit
