# UT-9.07: logica pura do verificador de residuos + idempotencia de install.ps1 -Action Status (coleta injetada).
# Nao toca o sistema: usa so diretorio temporario. Uso: pwsh -NoProfile -File scripts/tests/fase-9/Test-LcResidue.test.ps1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\..'
. (Join-Path $scripts 'Test-LcResidue.ps1')
$fail = 0
function Check($name, $cond) {
    if ($cond) { Write-Host "PASS $name" } else { Write-Host "FAIL $name"; $script:fail++ }
}
function New-Snap($o) {
    $b = [ordered]@{ clsidKey = $false; productKey = $false; installDirExists = $false; installDirFiles = 0
        firewallRules = @(); elevatedTask = $false; uninstallKeys = @(); startMenuShortcut = $false; cameras = @() }
    foreach ($k in $o.Keys) { $b[$k] = $o[$k] }
    return [pscustomobject]$b
}
$v = Get-LcResidueVerdict (New-Snap @{})
Check 'limpo' ($v.clean -eq $true -and $v.unknown -eq 0)
$v = Get-LcResidueVerdict (New-Snap @{ cameras = @('LocalCamera') })
$cam = $v.items | Where-Object name -eq 'virtual-camera'
Check 'so camera orfa' ($v.clean -eq $false -and $cam.present -eq $true -and @($v.items | Where-Object present).Count -eq 1)
$v = Get-LcResidueVerdict (New-Snap @{ installDirExists = $true; installDirFiles = 2; firewallRules = @('LocalCamera-TCP-48650') })
Check 'arquivo restante + firewall' ($v.clean -eq $false -and @($v.items | Where-Object present).Count -eq 2)
$v = Get-LcResidueVerdict (New-Snap @{ clsidKey = $null })
Check 'desconhecido nao e limpo' ($v.clean -eq $false -and $v.unknown -eq 1)

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("lcres-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $snapFile = Join-Path $tmp 'snap.json'
    New-Snap @{ installDirExists = $true; installDirFiles = 3 } | ConvertTo-Json | Set-Content -LiteralPath $snapFile
    $a = & pwsh -NoProfile -File (Join-Path $scripts 'install.ps1') -Action Status -SnapshotFile $snapFile | Out-String
    $b = & pwsh -NoProfile -File (Join-Path $scripts 'install.ps1') -Action Status -SnapshotFile $snapFile | Out-String
    Check 'Status idempotente' ($a.Length -gt 20 -and $a -eq $b)
    $j = $a | ConvertFrom-Json
    Check 'Status aponta residuo' ($j.residue.clean -eq $false)
    Check 'saida sem caminho de usuario' ($a -notmatch [regex]::Escape($env:USERNAME) -and $a -notmatch 'S-1-5-')
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
if ($fail) { Write-Host "$fail falha(s)"; exit 1 }
Write-Host 'todos verdes'
