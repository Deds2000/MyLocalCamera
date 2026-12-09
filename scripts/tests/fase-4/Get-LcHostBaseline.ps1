<#
.SYNOPSIS
Linha de base SOMENTE LEITURA da pilha de camera do host (antes/depois de cada teste da Fase 4).
.DESCRIPTION
Nao altera nada: nao instala, remove, inicia servicos nem escreve no registro. Nao exige elevacao.
Sem -Compare: emite um objeto JSON (stdout ou -OutFile) e sai com 0.
Com -Compare <baseline.json>: captura o estado atual, compara com a base (ignora capturedUtc)
e emite {equal, differences}. Saida 0 se igual; 3 se diferente.
#>
[CmdletBinding()]
param(
    [string]$OutFile,
    [string]$Compare,
    [string]$RepositoryRoot = (Join-Path $PSScriptRoot '../../..')
)
$ErrorActionPreference = 'Continue'
$notes = [Collections.Generic.List[string]]::new()

# Le o GUID de CLSID_LocalCameraMediaSource do cabecalho C++ (sem valor fixo no script).
function Get-LcClsid {
    $header = Join-Path $RepositoryRoot 'virtualcam/include/localcamera/camera_ids.h'
    if (-not (Test-Path -LiteralPath $header)) { $notes.Add('camera_ids.h ausente'); return $null }
    $text = Get-Content -LiteralPath $header -Raw
    $pattern = 'CLSID_LocalCameraMediaSource\s*\{\s*0x([0-9a-fA-F]{8})\s*,\s*0x([0-9a-fA-F]{4})\s*,\s*0x([0-9a-fA-F]{4})\s*,\s*\{\s*((?:0x[0-9a-fA-F]{2}\s*,?\s*){8})\}'
    $m = [regex]::Match($text, $pattern)
    if (-not $m.Success) { $notes.Add('GUID nao encontrado em camera_ids.h'); return $null }
    $tail = (([regex]::Matches($m.Groups[4].Value, '0x([0-9a-fA-F]{2})')) | ForEach-Object { $_.Groups[1].Value }) -join ''
    $tail = $tail.ToLower()
    return ('{0}-{1}-{2}-{3}-{4}' -f $m.Groups[1].Value.ToLower(), $m.Groups[2].Value.ToLower(),
        $m.Groups[3].Value.ToLower(), $tail.Substring(0, 4), $tail.Substring(4))
}

# Dispositivos de camera/imagem: apenas nome, status, classe e presenca (sem InstanceId).
function Get-LcCameras {
    try {
        return @(Get-PnpDevice -Class Camera, Image -ErrorAction SilentlyContinue | ForEach-Object {
            [ordered]@{ friendlyName = [string]$_.FriendlyName; status = [string]$_.Status
                        class = [string]$_.Class; present = [bool]$_.Present }
        })
    } catch {
        $notes.Add("Get-PnpDevice: $($_.Exception.Message)")
        return $null
    }
}

# Servicos FrameServer e FrameServerMonitor; ausente = "absent", erro de acesso = null.
function Get-LcFrameServer {
    $r = [ordered]@{}
    foreach ($name in 'FrameServer', 'FrameServerMonitor') {
        try {
            $s = Get-Service -Name $name -ErrorAction Stop
            $r[$name] = [ordered]@{ status = [string]$s.Status; startType = [string]$s.StartType }
        } catch {
            if ($_.CategoryInfo.Category -eq 'ObjectNotFound') {
                $r[$name] = [ordered]@{ status = 'absent'; startType = 'absent' }
            } else {
                $notes.Add("Get-Service ${name}: $($_.Exception.Message)")
                $r[$name] = $null
            }
        }
    }
    return $r
}

# Artefatos do LocalCamera; cada teste de acesso sem permissao devolve null com nota.
function Get-LcArtifacts {
    $clsid = Get-LcClsid
    $a = [ordered]@{ clsidPresent = $null; programFilesDirPresent = $null
                     firewallRulePresent = $null; elevatedTaskPresent = $null }
    if ($clsid) {
        try { $a.clsidPresent = [bool](Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\{$clsid}") }
        catch { $notes.Add("Registro CLSID: $($_.Exception.Message)") }
    }
    try { $a.programFilesDirPresent = [bool](Test-Path -LiteralPath 'C:\Program Files\LocalCamera') }
    catch { $notes.Add("Program Files: $($_.Exception.Message)") }
    try {
        $rules = @(Get-NetFirewallRule -DisplayName 'LocalCamera*' -ErrorAction Stop)
        $a.firewallRulePresent = ($rules.Count -gt 0)
    } catch { $notes.Add("Firewall: $($_.Exception.Message)") }
    try {
        $null = Get-ScheduledTask -TaskName 'LocalCamera-DevElevated' -ErrorAction Stop
        $a.elevatedTaskPresent = $true
    } catch {
        if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { $a.elevatedTaskPresent = $false }
        else { $notes.Add("Scheduled task: $($_.Exception.Message)") }
    }
    return $a
}

function Get-LcState {
    $notes.Clear()
    $cams = Get-LcCameras
    $state = [ordered]@{
        capturedUtc = (Get-Date).ToUniversalTime().ToString('o')
        cameras = $cams
        cameraCount = if ($null -eq $cams) { $null } else { $cams.Count }
        frameServer = Get-LcFrameServer
        localCameraArtifacts = Get-LcArtifacts
    }
    $state['notes'] = @($notes)
    return $state
}

# Compara cameras (nome+status), contagem, FrameServer e artefatos; devolve lista de diferencas.
function Compare-LcState($base, $cur) {
    $d = [Collections.Generic.List[string]]::new()
    $keys = {
        param($list)
        @($list | ForEach-Object { "$($_.friendlyName)|$($_.status)" } | Sort-Object)
    }
    $bk = & $keys $base.cameras
    $ck = & $keys $cur.cameras
    if (($bk -join "`n") -ne ($ck -join "`n")) {
        $d.Add("cameras: base=[$($bk -join ', ')] atual=[$($ck -join ', ')]")
    }
    if ($base.cameraCount -ne $cur.cameraCount) { $d.Add("cameraCount: base=$($base.cameraCount) atual=$($cur.cameraCount)") }
    foreach ($svc in 'FrameServer', 'FrameServerMonitor') {
        $b = $base.frameServer.$svc | ConvertTo-Json -Compress
        $c = $cur.frameServer.$svc | ConvertTo-Json -Compress
        if ($b -ne $c) { $d.Add("frameServer.${svc}: base=$b atual=$c") }
    }
    foreach ($k in 'clsidPresent', 'programFilesDirPresent', 'firewallRulePresent', 'elevatedTaskPresent') {
        if ($base.localCameraArtifacts.$k -ne $cur.localCameraArtifacts.$k) {
            $d.Add("localCameraArtifacts.${k}: base=$($base.localCameraArtifacts.$k) atual=$($cur.localCameraArtifacts.$k)")
        }
    }
    return $d.ToArray()
}

$current = Get-LcState
if ($Compare) {
    $base = Get-Content -LiteralPath $Compare -Raw | ConvertFrom-Json
    $diffs = Compare-LcState $base $current
    $result = [ordered]@{ equal = ($diffs.Count -eq 0); differences = @($diffs) }
    $code = if ($result.equal) { 0 } else { 3 }
} else {
    $result = $current
    $code = 0
}
$json = $result | ConvertTo-Json -Depth 6
if ($OutFile) { Set-Content -LiteralPath $OutFile -Value $json -Encoding utf8 } else { $json }
exit $code
