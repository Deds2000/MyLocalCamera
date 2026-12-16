<#
.SYNOPSIS
Verificador de residuos do LocalCamera, SOMENTE LEITURA (F9-T04). Sem elevacao.
.DESCRIPTION
Imprime JSON { clean, unknown, items[], cameraCount }. Cada item: { name, present, detail }.
Saida sem caminhos de usuario nem SID: so nomes fixos e contagens.
-SnapshotFile <json>: usa um retrato injetado (testes) em vez de coletar do sistema.
Sai com 0 se limpo, 1 se ha residuo ou item desconhecido.
#>
[CmdletBinding()]
param([string]$SnapshotFile)

$LcClsid = '{B9F21301-DF91-4F89-AA49-94484F37218E}'

# Funcao pura: decide a partir de um retrato. Valor $null em um campo = nao foi possivel verificar.
function Get-LcResidueVerdict($Snapshot) {
    $items = [Collections.Generic.List[object]]::new()
    $add = {
        param($name, $present, $detail)
        $items.Add([ordered]@{ name = $name; present = $present; detail = $detail })
    }
    $s = $Snapshot
    & $add 'clsid-com' $s.clsidKey $null
    & $add 'hklm-localcamera' $s.productKey $null
    $files = $s.installDirFiles
    $dirPresent = if ($null -eq $s.installDirExists) { $null } else { [bool]($s.installDirExists) }
    & $add 'install-dir' $dirPresent $(if ($null -ne $files) { "files=$files" } else { $null })
    $fw = @($s.firewallRules); $fwNull = ($null -eq $s.firewallRules)
    & $add 'firewall-rules' $(if ($fwNull) { $null } else { $fw.Count -gt 0 }) $(if ($fw) { ($fw | Group-Object | Sort-Object Name | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join '; ' } else { $null })
    & $add 'scheduled-task' $s.elevatedTask $null
    $un = @($s.uninstallKeys); $unNull = ($null -eq $s.uninstallKeys)
    & $add 'uninstall-entry' $(if ($unNull) { $null } else { $un.Count -gt 0 }) $(if ($un) { ($un | Sort-Object) -join ',' } else { $null })
    & $add 'start-menu-shortcut' $s.startMenuShortcut $null
    $cams = @($s.cameras); $camsNull = ($null -eq $s.cameras)
    & $add 'virtual-camera' $(if ($camsNull) { $null } else { $cams.Count -gt 0 }) $(if ($cams) { "count=$($cams.Count)" } else { $null })
    $present = @($items | Where-Object { $_.present -eq $true })
    $unknown = @($items | Where-Object { $null -eq $_.present })
    return [ordered]@{
        clean = ($present.Count -eq 0 -and $unknown.Count -eq 0)
        unknown = $unknown.Count
        items = @($items)
    }
}

# Coleta real, somente leitura. Erro de acesso devolve $null no campo (desconhecido).
function Get-LcResidueSnapshot {
    $snap = [ordered]@{}
    $probe = { param($sb) try { & $sb } catch { $null } }
    $snap.clsidKey = & $probe { Test-Path -LiteralPath "HKLM:\SOFTWARE\Classes\CLSID\$LcClsid" -ErrorAction Stop }
    $snap.productKey = & $probe { Test-Path -LiteralPath 'HKLM:\SOFTWARE\LocalCamera' -ErrorAction Stop }
    $dir = Join-Path $env:ProgramFiles 'LocalCamera'
    $snap.installDirExists = & $probe { Test-Path -LiteralPath $dir -ErrorAction Stop }
    $snap.installDirFiles = if ($snap.installDirExists -eq $true) {
        & $probe { @(Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction Stop).Count } } else { 0 }
    $snap.firewallRules = & $probe { ,@(Get-NetFirewallRule -DisplayName 'LocalCamera*' -ErrorAction SilentlyContinue |
        ForEach-Object { $_.DisplayName }) }
    $snap.elevatedTask = & $probe {
        try { $null = Get-ScheduledTask -TaskName 'LocalCamera-DevElevated' -ErrorAction Stop; $true }
        catch { if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { $false } else { throw } } }
    $snap.uninstallKeys = & $probe { ,@(Get-ChildItem -LiteralPath 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction Stop |
        Where-Object { $_.PSChildName -like 'LocalCamera*' } | ForEach-Object { $_.PSChildName }) }
    $snap.startMenuShortcut = & $probe {
        $roots = @((Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
                   (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'))
        [bool](@($roots | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object {
            Get-ChildItem -LiteralPath $_ -Filter 'LocalCamera*' -Force -ErrorAction Stop }).Count -gt 0) }
    # A camera do produto e um dispositivo de software SWD\VCAMDEVAPI ("Windows Virtual Camera Device");
    # o nome "LocalCamera" so existe na interface KSCATEGORY_VIDEO_CAMERA. Leitura (sem elevacao) pelas
    # mesmas funcoes do modulo E1, num processo filho para nao poluir este escopo.
    $snap.cameras = & $probe {
        $mods = Join-Path $PSScriptRoot 'elevated'
        $code = ". '$mods\LcElevated.Common.ps1'; . '$mods\LcElevated.Camera.ps1'; @(Get-LcVirtualCameraDiag | Where-Object { `$_.matches } | ForEach-Object { `$_.name }) | ConvertTo-Json -Compress"
        $out = & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -Command $code 2>$null
        if ($LASTEXITCODE -ne 0) { throw 'leitura das cameras virtuais falhou' }
        ,@(if ([string]::IsNullOrWhiteSpace("$out")) { } else { "$out" | ConvertFrom-Json })
    }
    return $snap
}

# Permite dot-source nos testes sem executar a coleta.
if ($MyInvocation.InvocationName -eq '.') { return }
$ErrorActionPreference = 'Stop'
$snapshot = if ($SnapshotFile) { Get-Content -LiteralPath $SnapshotFile -Raw | ConvertFrom-Json } else { Get-LcResidueSnapshot }
$verdict = Get-LcResidueVerdict $snapshot
$verdict | ConvertTo-Json -Depth 5
exit $(if ($verdict.clean) { 0 } else { 1 })
