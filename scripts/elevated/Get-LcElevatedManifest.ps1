# Get-LcElevatedManifest.ps1 - NÃO elevado. Imprime o manifesto (SHA-256 + nome de cada arquivo
# que Install-LcElevatedTask.ps1 instala) e o SHA-256 do manifesto, valor a passar em
# -ExpectedManifestSha256. Só lê arquivos; não altera nada.
#   pwsh -NoProfile -File scripts\elevated\Get-LcElevatedManifest.ps1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
# Mesma lista do instalador.
$InstallNames = @('Invoke-LcElevated.ps1', 'LcElevated.Common.ps1', 'LcElevated.Actions.ps1',
    'Uninstall-LcElevatedTask.ps1', 'Set-LcPinnedDll.ps1', 'LcElevated.Camera.ps1')

# --- Manifesto (texto idêntico em Get-LcElevatedManifest.ps1) ---
# Linhas "<sha256 minúsculo><2 espaços><nome>\n" em ordem ordinal do nome; UTF-8 sem BOM.
function Get-LcManifest([string]$Dir, [string[]]$Names) {
    $sorted = [string[]]@($Names)
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    $sb = New-Object Text.StringBuilder
    foreach ($n in $sorted) {
        $h = (Get-FileHash -LiteralPath (Join-Path $Dir $n) -Algorithm SHA256).Hash.ToLowerInvariant()
        [void]$sb.Append($h).Append('  ').Append($n).Append("`n")
    }
    $text = $sb.ToString()
    $alg = [Security.Cryptography.SHA256]::Create()
    try { $digest = $alg.ComputeHash((New-Object Text.UTF8Encoding($false)).GetBytes($text)) } finally { $alg.Dispose() }
    return @{ text = $text; sha256 = (-join ($digest | ForEach-Object { $_.ToString('x2') })) }
}
# --- fim do manifesto ---

$m = Get-LcManifest $PSScriptRoot $InstallNames
Write-Host -NoNewline $m.text
Write-Host "SHA-256 do manifesto: $($m.sha256)"
