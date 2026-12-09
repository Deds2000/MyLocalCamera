#Requires -Version 7
<#
Atalho de desenvolvimento: abre o aplicativo desktop do LocalCamera (Tauri em modo release, com o
frontend servido pelo Vite). Uso normal: o atalho "LocalCamera (dev)" da área de trabalho, criado por
scripts/New-LocalCameraShortcut.ps1. Log da última execução: %LOCALAPPDATA%\LocalCamera\dev-launch.log.
Não instala a câmera virtual (isso exige administrador e a tarefa E1, já removida).
#>
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$logDir = Join-Path $env:LOCALAPPDATA 'LocalCamera'
[void][IO.Directory]::CreateDirectory($logDir)
$log = Join-Path $logDir 'dev-launch.log'
Set-Location -LiteralPath $repo
if (Get-Process desktop -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq (Join-Path $repo 'target\release\desktop.exe') }) {
    "[$(Get-Date -Format o)] o app já está aberto" | Set-Content -LiteralPath $log -Encoding utf8
    exit 0
}
"[$(Get-Date -Format o)] iniciando: pnpm --filter desktop tauri dev --release --no-watch" | Set-Content -LiteralPath $log -Encoding utf8
& pnpm --filter desktop tauri dev --release --no-watch *>> $log
exit $LASTEXITCODE
