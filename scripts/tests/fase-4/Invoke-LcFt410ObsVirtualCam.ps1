# Invoke-LcFt410ObsVirtualCam.ps1 - FT-4.10 (F4-T10): ausência de colisão entre a câmera virtual
# LocalCamera e o OBS VirtualCam no host (OBS 33.0.3; DLLs em core\win-dshow\data).
# Sequência: instala a câmera via ações E1 (install-files → register-clsid → create-camera) →
# status → install-obs-virtualcam → registro (CLSIDs distintos coexistentes) → probe LocalCamera →
# remove-obs-virtualcam → registro + probe → remove-camera → unregister-clsid → remove-files →
# status final (base restaurada). Sem UAC: tudo via tarefa E1 (Request-LcElevated).
# Notas de execução (2026-12-09): runs 1–3 arquivadas em evidence/fase-4/F4-T10/ (run1: câmera
# ausente; run2: defeito de captura do regsvr32, corrigido em 569203a; run3: DEST_IN_USE transitório
# do Frame Server após o probe). remove-files retenta até 6× com 30 s de intervalo por causa desse
# lock transitório. O veredito das ações E1 usa o registro como autoritativo.
$ErrorActionPreference = 'Stop'
$repo = 'D:\Repositorios\MyLocalCamera'
$ev = Join-Path $repo 'docs\tests\evidence\fase-4\F4-T10'
New-Item -ItemType Directory -Path $ev -Force | Out-Null
$log = Join-Path $ev 'ft-4.10-run.log'
function L([string]$m) {
    $line = '{0} {1}' -f [DateTime]::UtcNow.ToString('HH:mm:ss'), $m
    Add-Content -LiteralPath $log -Value $line
    Write-Host $line
}
Set-Content -LiteralPath $log -Value ('start ' + [DateTime]::UtcNow.ToString('o'))

$LcClsid = '{B9F21301-DF91-4F89-AA49-94484F37218E}'
$ObsClsid = '{A3FCE0F5-3493-419F-958A-ABA1250EC20B}'
$summary = [ordered]@{ schema = 'lc-ft410/2'; startedUtc = [DateTime]::UtcNow.ToString('o'); steps = [ordered]@{} }

function Save-Json($Name, $Obj) {
    $Obj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $ev $Name) -Encoding utf8
    L ("saved $Name")
}
function Get-ClsidView([string]$Clsid, [Microsoft.Win32.RegistryView]$View) {
    $b = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $View)
    try {
        $k = $b.OpenSubKey("SOFTWARE\Classes\CLSID\$Clsid")
        if ($null -eq $k) { return @{ present = $false } }
        $r = @{ present = $true }
        $ip = $k.OpenSubKey('InprocServer32')
        try { if ($ip) { $r.inproc = [string]$ip.GetValue('') } } finally { if ($ip) { $ip.Dispose() } }
        $k.Dispose()
        return $r
    } finally { $b.Dispose() }
}
function Get-ClsidState {
    return [ordered]@{
        localCamera = [ordered]@{
            v64 = Get-ClsidView $LcClsid ([Microsoft.Win32.RegistryView]::Registry64)
        }
        obsVirtualCam = [ordered]@{
            v64 = Get-ClsidView $ObsClsid ([Microsoft.Win32.RegistryView]::Registry64)
            v32 = Get-ClsidView $ObsClsid ([Microsoft.Win32.RegistryView]::Registry32)
        }
    }
}
$script:reqN = 0
function Invoke-Req([string]$Action) {
    $script:reqN++
    $tag = "{0:d2}-{1}" -f $script:reqN, $Action
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $outF = Join-Path $env:TEMP "lc-req-$tag.out"; $errF = Join-Path $env:TEMP "lc-req-$tag.err"
    $p = Start-Process pwsh -ArgumentList '-NoProfile', '-File', (Join-Path $repo 'scripts\elevated\Request-LcElevated.ps1'), '-Action', $Action, '-TimeoutSec', '120' -NoNewWindow -PassThru -RedirectStandardOutput $outF -RedirectStandardError $errF
    if (-not $p.WaitForExit(150000)) { try { $p.Kill($true) } catch {}; throw "REQ_TIMEOUT:$Action" }
    $out = Get-Content $outF -Raw -ErrorAction SilentlyContinue
    $err = Get-Content $errF -Raw -ErrorAction SilentlyContinue
    $parsed = $null
    try { $parsed = $out | ConvertFrom-Json } catch {
        foreach ($ln in (@($out) | Select-Object -Last 5)) { try { $parsed = $ln | ConvertFrom-Json; break } catch { } }
    }
    $rec = [ordered]@{ action = $Action; exitCode = $p.ExitCode; elapsedMs = [int]$sw.ElapsedMilliseconds; result = $parsed }
    Save-Json "ft-4.10-req-$tag.json" $rec
    L ("req $Action exit=$($p.ExitCode) ms=$($rec.elapsedMs) code=$($parsed.code)")
    return $rec
}
function Invoke-Probe([string]$Tag) {
    $probeJson = Join-Path $ev "ft-4.10-probe-$Tag.json"
    $pp = Start-Process (Join-Path $repo 'target\release\vcam-probe.exe') -ArgumentList '--name', 'LocalCamera', '--frames', '60', '--timeout-s', '25', '--json', $probeJson -NoNewWindow -PassThru
    if (-not $pp.WaitForExit(45000)) { try { $pp.Kill($true) } catch {}; throw "PROBE_TIMEOUT:$Tag" }
    $pp.WaitForExit(2000)
    $probe = if (Test-Path $probeJson) { Get-Content -Raw $probeJson | ConvertFrom-Json } else { $null }
    # 'frames' no JSON do probe é a contagem escalar de quadros entregues.
    $frames = [int]$probe.frames
    $kinds = @($probe.segments | ForEach-Object { $_.kind } | Select-Object -Unique)
    $rec = [ordered]@{ exitCode = $pp.ExitCode; pass = $probe.pass; frames = $frames; kinds = $kinds; errors = $probe.errors }
    L ("probe $Tag exit=$($pp.ExitCode) frames=$frames kinds=$($kinds -join '>')")
    return $rec
}
function Get-StatusCounts($ReqRec) {
    $d = $ReqRec.result.data
    return [ordered]@{ cameraCount = $d.cameraCount; clsidPresent = $d.clsid.present; installDirPresent = $d.installDirPresent; interfaces = @($d.virtualCameraInterfaces).Count }
}

try {
    # 0) Registro base.
    $summary.steps.registryBase = Get-ClsidState
    # 1) Instala a camera LocalCamera via E1 (mesma sequencia do Invoke-LcWithCamera).
    foreach ($a in @('install-files', 'register-clsid', 'create-camera')) {
        $r = Invoke-Req $a
        if ($r.exitCode -ne 0 -or -not $r.result.ok) { throw "CAMERA_INSTALL_FAILED:$a" }
    }
    $summary.steps.cameraInstall = 'ok'
    # 2) Status com camera instalada.
    $st0 = Invoke-Req 'status'
    $summary.steps.statusCameraInstalled = Get-StatusCounts $st0
    if ($summary.steps.statusCameraInstalled.cameraCount -lt 1) { throw 'CAMERA_NOT_ENUMERATED' }
    # 3) Instala o OBS VirtualCam via E1.
    $rInst = Invoke-Req 'install-obs-virtualcam'
    $summary.steps.obsInstall = [ordered]@{ exitCode = $rInst.exitCode; ok = $rInst.result.ok; code = $rInst.result.code; steps = $rInst.result.data.steps }
    # 4) Registro: coexistencia (CLSIDs distintos, ambos presentes).
    $summary.steps.registryDuring = Get-ClsidState
    # 5) DLLs/hashes (rastreabilidade da versao OBS).
    $dllDir = 'C:\Program Files\obs-studio\core\win-dshow\data'
    $summary.obs = [ordered]@{
        version = (Get-Item 'C:\Program Files\obs-studio\bin\64bit\obs64.exe').VersionInfo.FileVersion
        dll64Sha256 = (Get-FileHash (Join-Path $dllDir 'obs-virtualcam-module64.dll') -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
        dll32Sha256 = (Get-FileHash (Join-Path $dllDir 'obs-virtualcam-module32.dll') -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
    }
    # 6) Probe 1: LocalCamera entregue video com o OBS VirtualCam registrado.
    $summary.steps.probeDuring = Invoke-Probe 'during'
    # 7) Remove o OBS VirtualCam via E1.
    $rRem = Invoke-Req 'remove-obs-virtualcam'
    $summary.steps.obsRemove = [ordered]@{ exitCode = $rRem.exitCode; ok = $rRem.result.ok; code = $rRem.result.code; steps = $rRem.result.data.steps }
    # 8) Registro apos remocao + Probe 2: LocalCamera segue funcional.
    $summary.steps.registryAfterRemove = Get-ClsidState
    $summary.steps.probeAfterRemove = Invoke-Probe 'after-remove'
    # 9) Restaura a base do host: remove camera, CLSID e arquivos (ordem inversa da instalacao).
    # remove-files pode encontrar DEST_IN_USE transitorio (Frame Server segurando a DLL logo
    # apos o probe; observado em 2026-12-09): retenta ate 6x com 30 s de intervalo.
    foreach ($a in @('remove-camera', 'unregister-clsid')) {
        $r = Invoke-Req $a
        if ($r.exitCode -ne 0 -or -not $r.result.ok) { throw "CAMERA_CLEANUP_FAILED:$a" }
    }
    $remFiles = $null
    for ($try = 1; $try -le 6; $try++) {
        $remFiles = Invoke-Req 'remove-files'
        if ($remFiles.exitCode -eq 0 -and $remFiles.result.ok) { break }
        if ($remFiles.result.code -ne 'DEST_IN_USE') { throw "CAMERA_CLEANUP_FAILED:remove-files:$($remFiles.result.code)" }
        L "remove-files DEST_IN_USE (tentativa $try); aguardando 30 s"
        Start-Sleep -Seconds 30
    }
    if (-not ($remFiles.exitCode -eq 0 -and $remFiles.result.ok)) { throw 'CAMERA_CLEANUP_FAILED:remove-files-retries' }
    $summary.steps.cameraCleanup = 'ok'
    $st1 = Invoke-Req 'status'
    $summary.steps.statusFinal = Get-StatusCounts $st1
    # 10) Veredito objetivo.
    $during = $summary.steps.registryDuring
    $after = $summary.steps.registryAfterRemove
    $summary.verdict = [ordered]@{
        cameraInstalledDuring = ($summary.steps.statusCameraInstalled.cameraCount -ge 1 -and $summary.steps.statusCameraInstalled.clsidPresent)
        obsInstallOk = ($rInst.exitCode -eq 0 -and $rInst.result.ok -and $rInst.result.code -in @('OK', 'ALREADY_PRESENT'))
        obs64RegisteredDuring = $during.obsVirtualCam.v64.present
        obs32RegisteredDuring = $during.obsVirtualCam.v32.present
        localCameraIntactDuring = $during.localCamera.v64.present
        probeDuringOk = ($summary.steps.probeDuring.exitCode -eq 0 -and $summary.steps.probeDuring.pass -and $summary.steps.probeDuring.frames -ge 30)
        obsRemoveOk = ($rRem.exitCode -eq 0 -and $rRem.result.ok)
        obsGoneAfterRemove = (-not $after.obsVirtualCam.v64.present -and -not $after.obsVirtualCam.v32.present)
        localCameraIntactAfterRemove = $after.localCamera.v64.present
        probeAfterRemoveOk = ($summary.steps.probeAfterRemove.exitCode -eq 0 -and $summary.steps.probeAfterRemove.pass -and $summary.steps.probeAfterRemove.frames -ge 30)
        baselineRestored = ($summary.steps.statusFinal.cameraCount -eq 0 -and -not $summary.steps.statusFinal.clsidPresent -and -not $summary.steps.statusFinal.installDirPresent)
    }
    $v = $summary.verdict
    $ok = $v.cameraInstalledDuring -and $v.obsInstallOk -and $v.obs64RegisteredDuring -and $v.localCameraIntactDuring -and
          $v.probeDuringOk -and $v.obsRemoveOk -and $v.obsGoneAfterRemove -and $v.localCameraIntactAfterRemove -and
          $v.probeAfterRemoveOk -and $v.baselineRestored
    $summary.ok = [bool]$ok
    $summary.endedUtc = [DateTime]::UtcNow.ToString('o')
    Save-Json 'ft-4.10-summary.json' $summary
    L ("RESULT $(if ($ok) { 'OK' } else { 'FAIL' })")
    exit $(if ($ok) { 0 } else { 1 })
}
catch {
    $summary.error = $_.Exception.Message
    $summary.endedUtc = [DateTime]::UtcNow.ToString('o')
    Save-Json 'ft-4.10-summary.json' $summary
    L ("EXCEPTION $($_.Exception.Message)")
    L 'RESULT FAIL exception'
    exit 1
}
