# Get-LcElevatedManifest.ps1 - imprime o manifesto (SHA-256 + nome de todo arquivo de scripts\elevated\
# e de scripts\dev-setup.ps1) e o SHA-256 dele, valor de -ExpectedManifestSha256. Só lê arquivos.
# Rodar da cópia de instalação, com o powershell.exe do sistema (ver README):
#   C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File <cópia>\elevated\Get-LcElevatedManifest.ps1
[CmdletBinding()]
param()

# Preâmbulo (antes de qualquer cmdlet): módulos só do diretório do sistema (caminho via API, não
# por variável de ambiente), sem autoload, e importação explícita por caminho completo.
$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"
$PSModuleAutoLoadingPreference = 'None'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use o Windows PowerShell 5.1 (powershell.exe).' }
foreach ($LcMod in @('Microsoft.PowerShell.Utility', 'Microsoft.PowerShell.Management')) {
    Import-Module "$env:PSModulePath\$LcMod\$LcMod.psd1" -ErrorAction Stop
}
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
# Manifesto completo (texto idêntico em Get-LcElevatedManifest.ps1): todo arquivo de scripts\elevated\
# mais scripts\dev-setup.ps1, com nomes relativos a scripts\.
$ManifestNames = @('dev-setup.ps1', 'elevated\Get-LcElevatedManifest.ps1', 'elevated\Install-LcElevatedTask.ps1',
    'elevated\Invoke-LcElevated.ps1', 'elevated\LcElevated.Actions.ps1', 'elevated\LcElevated.Camera.ps1',
    'elevated\LcElevated.Common.ps1', 'elevated\README.md', 'elevated\Request-LcElevated.ps1',
    'elevated\Set-LcPinnedDll.ps1', 'elevated\Test-LcElevatedRequest.ps1', 'elevated\Uninstall-LcElevatedTask.ps1')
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

$m = Get-LcManifest ([IO.Path]::GetDirectoryName($PSScriptRoot)) $ManifestNames
Write-Host -NoNewline $m.text
Write-Host "SHA-256 do manifesto: $($m.sha256)"
