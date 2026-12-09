#Requires -Version 7
<# Cria (ou recria) o atalho "LocalCamera (dev)" na área de trabalho do usuário atual. Não precisa de administrador. #>
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$pwsh = (Get-Command pwsh -CommandType Application -ErrorAction Stop).Source
$icon = Join-Path $repo 'desktop\src-tauri\icons\icon.ico'
$lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'LocalCamera (dev).lnk'
$sh = New-Object -ComObject WScript.Shell
$l = $sh.CreateShortcut($lnkPath)
$l.TargetPath = $pwsh
$l.Arguments = '-NoProfile -WindowStyle Hidden -File "' + (Join-Path $repo 'scripts\Start-LocalCamera.ps1') + '"'
$l.WorkingDirectory = $repo
$l.Description = 'Abre o aplicativo desktop do LocalCamera (modo desenvolvimento)'
if (Test-Path -LiteralPath $icon) { $l.IconLocation = $icon }
$l.WindowStyle = 7
$l.Save()
Write-Host "Atalho criado: $lnkPath"
