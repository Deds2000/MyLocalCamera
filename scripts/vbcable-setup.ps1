# vbcable-setup.ps1 - detecta o VB-CABLE (driver de terceiros, VB-Audio) para o audio da Fase 8 (F8-T02).
# Somente detecta: NAO instala, baixa, desinstala, altera registro/servico/UAC ou exige elevacao.
# Uso:  pwsh -NoProfile -File scripts/vbcable-setup.ps1 -Status
# Saida: JSON em stdout: { installed, renderEndpoint, captureEndpoint }. Sem caminhos pessoais.
# renderEndpoint: endpoint de renderizacao do VB-CABLE (nome contem "VB-Audio Virtual Cable" e nao
#   contem "CABLE Output" nem "16 Ch"). Neste Windows pt-BR: "Alto-falantes (VB-Audio Virtual Cable)".
# captureEndpoint: "CABLE Output (VB-Audio Virtual Cable)" (microfone usado pelos apps de chamada).
# Nao depende do literal "CABLE Input" (nao aparece em pt-BR). Prazo: Get-PnpDevice tem timeout proprio;
# o chamador deve aplicar timeout (ferramenta: 60000 ms).
[CmdletBinding()]
param([switch]$Status)

$ErrorActionPreference = 'Stop'
if (-not $Status) {
    [Console]::Error.WriteLine('Uso: vbcable-setup.ps1 -Status (unico modo suportado).')
    exit 2
}

$marker = 'VB-Audio Virtual Cable'
$devices = @()
try {
    $devices = @(Get-PnpDevice -Class AudioEndpoint -PresentOnly -ErrorAction Stop |
        Where-Object { $_.FriendlyName -like "*$marker*" -and $_.Status -eq 'OK' } |
        ForEach-Object { $_.FriendlyName })
} catch {
    $devices = @()
}

$captureName = $devices | Where-Object { $_ -like 'CABLE Output (*' } | Select-Object -First 1
$renderName = $devices | Where-Object { $_ -notlike 'CABLE Output*' -and $_ -notlike '*16 Ch*' } | Select-Object -First 1

$result = [ordered]@{
    installed      = [bool]($captureName -and $renderName)
    renderEndpoint = if ($renderName) { $renderName } else { $null }
    captureEndpoint = if ($captureName) { $captureName } else { $null }
}
$result | ConvertTo-Json -Compress
exit 0
