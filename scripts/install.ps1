<#
.SYNOPSIS
Condutor do ciclo instalar -> conferir -> desinstalar do LocalCamera (F9-T04).
.DESCRIPTION
-Action Status (padrao): somente leitura, sem elevacao. Resíduos + estado do FrameServer + contagem de cameras.
-Action Install -Setup <setup.exe>: confere o SHA-256 contra installer.json (F9-T03), recusa se ha residuo
   ANTES, e lanca o instalador com /S via 'runas'. QUEM APROVA O UAC E O USUARIO; este script nunca aprova nada.
-Action Uninstall: acha uninstall.exe pela chave de desinstalacao do NSIS em HKLM (caminho literal do registro,
   validado dentro de Program Files\LocalCamera) e o lanca igual (UAC do usuario, /S).
Nunca reinicia Windows/FrameServer, nao mexe em servico, sem bcdedit. Saida: JSON sem caminhos de usuario.
Codigos de saida: 0 ok, 2 uso, 3 recusado (pre-condicao), 4 UAC_DECLINED (sem repetir), 5 TIMEOUT, 6 falha do instalador.
-SnapshotFile: retrato injetado do verificador (testes); dispensa a coleta real e o FrameServer.
#>
[CmdletBinding()]
param(
    [ValidateSet('Status', 'Install', 'Uninstall')][string]$Action = 'Status',
    [string]$Setup,
    [int]$DeadlineSeconds = 300,
    [string]$InstallerJson = (Join-Path $PSScriptRoot '..\docs\tests\evidence\fase-9\F9-T03\installer.json'),
    [string]$SnapshotFile
)
$ErrorActionPreference = 'Stop'
# O dot-source redefine o param do verificador no mesmo escopo: preserva o parametro deste script.
$lcSnapshotArg = $SnapshotFile
. (Join-Path $PSScriptRoot 'Test-LcResidue.ps1')
$SnapshotFile = $lcSnapshotArg

function Out-LcJson($obj, [int]$code) { $obj | ConvertTo-Json -Depth 6; exit $code }

function Get-LcStatus {
    $snap = if ($SnapshotFile) { Get-Content -LiteralPath $SnapshotFile -Raw | ConvertFrom-Json } else { Get-LcResidueSnapshot }
    $verdict = Get-LcResidueVerdict $snap
    $fs = $null; $camCount = $null
    if (-not $SnapshotFile) {
        $baseline = Join-Path $PSScriptRoot 'tests\fase-4\Get-LcHostBaseline.ps1'
        $job = Start-Job -ScriptBlock { param($b) & pwsh -NoProfile -File $b } -ArgumentList $baseline
        if (Wait-Job $job -Timeout 60) {
            try {
                $b = (Receive-Job $job | Out-String | ConvertFrom-Json)
                $fs = $b.frameServer; $camCount = $b.cameraCount
            } catch { }
        } else { Stop-Job $job }
        Remove-Job $job -Force
    }
    return [ordered]@{ residue = $verdict; frameServer = $fs; cameraCount = $camCount }
}

# Lanca o executavel com UAC do usuario e espera com prazo. Nunca repete; nunca mata o processo elevado.
function Invoke-LcElevated([string]$Exe, [string]$Label) {
    try {
        $p = Start-Process -FilePath $Exe -ArgumentList '/S' -Verb RunAs -PassThru
    } catch {
        $e = $_.Exception
        while ($e -and -not ($e -is [ComponentModel.Win32Exception])) { $e = $e.InnerException }
        if ($e -and $e.NativeErrorCode -eq 1223) {
            Out-LcJson ([ordered]@{ action = $Label; result = 'UAC_DECLINED' }) 4
        }
        Out-LcJson ([ordered]@{ action = $Label; result = 'LAUNCH_FAILED'; error = $_.Exception.GetType().Name }) 6
    }
    if (-not $p.WaitForExit($DeadlineSeconds * 1000)) {
        Out-LcJson ([ordered]@{ action = $Label; result = 'TIMEOUT'; deadlineSeconds = $DeadlineSeconds }) 5
    }
    $code = $p.ExitCode
    $status = Get-LcStatus
    Out-LcJson ([ordered]@{ action = $Label; result = $(if ($code -eq 0) { 'OK' } else { 'INSTALLER_FAILED' })
        exitCode = $code; after = $status }) $(if ($code -eq 0) { 0 } else { 6 })
}

switch ($Action) {
    'Status' { Out-LcJson (Get-LcStatus) 0 }
    'Install' {
        if (-not $Setup -or -not (Test-Path -LiteralPath $Setup -PathType Leaf)) {
            Out-LcJson ([ordered]@{ action = 'Install'; result = 'SETUP_MISSING' }) 2
        }
        if (-not (Test-Path -LiteralPath $InstallerJson)) {
            Out-LcJson ([ordered]@{ action = 'Install'; result = 'INSTALLER_JSON_MISSING' }) 3
        }
        $meta = Get-Content -LiteralPath $InstallerJson -Raw | ConvertFrom-Json
        $actual = (Get-FileHash -LiteralPath $Setup -Algorithm SHA256).Hash
        if ($actual -ne ([string]$meta.sha256).ToUpperInvariant() -or (Split-Path $Setup -Leaf) -ne $meta.name) {
            Out-LcJson ([ordered]@{ action = 'Install'; result = 'SHA256_MISMATCH' }) 3
        }
        $before = Get-LcStatus
        if (-not $before.residue.clean) {
            Out-LcJson ([ordered]@{ action = 'Install'; result = 'BASE_NOT_CLEAN'; before = $before }) 3
        }
        Invoke-LcElevated (Resolve-Path -LiteralPath $Setup).ProviderPath 'Install'
    }
    'Uninstall' {
        $key = Get-ChildItem -LiteralPath 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction Stop |
            Where-Object { $_.PSChildName -like 'LocalCamera*' } | Select-Object -First 1
        if (-not $key) { Out-LcJson ([ordered]@{ action = 'Uninstall'; result = 'NOT_INSTALLED' }) 3 }
        $raw = [string]$key.GetValue('UninstallString')
        $exe = if ($raw -match '^\s*"([^"]+)"') { $Matches[1] } else { $raw.Trim() }
        $root = [IO.Path]::GetFullPath((Join-Path $env:ProgramFiles 'LocalCamera')).TrimEnd('\') + '\'
        $full = if ($exe) { [IO.Path]::GetFullPath($exe) } else { '' }
        if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or
            (Split-Path $full -Leaf) -ne 'uninstall.exe' -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
            Out-LcJson ([ordered]@{ action = 'Uninstall'; result = 'UNINSTALLER_UNTRUSTED' }) 3
        }
        Invoke-LcElevated $full 'Uninstall'
    }
}
