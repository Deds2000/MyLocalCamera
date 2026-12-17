# Build-LcRelease.ps1 - gera o instalador NSIS (F9-T03). Nao recompila a DLL; nao executa o instalador.
# Prazo total 900 s com watchdog da arvore de processos iniciada aqui.
[CmdletBinding()]
param([int]$TimeoutSeconds = 900)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$dll = Join-Path $root 'build\virtualcam-vs2022\Release\LocalCameraMediaSource.dll'
if (-not (Test-Path -LiteralPath $dll)) { Write-Error "DLL ausente: $dll (compile o virtualcam antes)."; exit 2 }
$newestSrc = Get-ChildItem -LiteralPath (Join-Path $root 'virtualcam\src'), (Join-Path $root 'virtualcam\include') -Recurse -File |
    Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if ((Get-Item -LiteralPath $dll).LastWriteTimeUtc -lt $newestSrc.LastWriteTimeUtc) {
    Write-Error "A DLL e mais antiga que $($newestSrc.Name); recompile o virtualcam (CMake) antes."; exit 2
}
$pnpm = (Get-Command pnpm.cmd -ErrorAction Stop).Source
# O icone e embutido no desktop.exe pelo build script do Tauri, que o cargo incremental nao reexecuta
# quando so os icones mudam (visto em 2026-12-16: exe novo com o icone antigo). Se algum icone for mais
# novo que o exe, limpa so o pacote desktop para forcar o recurso a ser refeito.
$exeOut = Join-Path $root 'target\release\desktop.exe'
$newestIcon = Get-ChildItem -LiteralPath (Join-Path $root 'desktop\src-tauri\icons') -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ((Test-Path -LiteralPath $exeOut) -and $newestIcon -and $newestIcon.LastWriteTime -gt (Get-Item -LiteralPath $exeOut).LastWriteTime) {
    & cargo clean -p desktop --release 2>&1 | Out-Null
}
$proc = Start-Process -FilePath $pnpm -ArgumentList @('--filter', 'desktop', 'tauri', 'build', '--bundles', 'nsis') `
    -WorkingDirectory $root -NoNewWindow -PassThru
$sw = [Diagnostics.Stopwatch]::StartNew()
while (-not $proc.HasExited) {
    if ($sw.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
        & "$env:SystemRoot\System32\taskkill.exe" /PID $proc.Id /T /F | Out-Null
        Write-Error "Prazo de $TimeoutSeconds s vencido; build interrompido (INCOMPLETO)."; exit 124
    }
    Start-Sleep -Milliseconds 500
}
if ($proc.ExitCode -ne 0) { Write-Error "tauri build falhou (codigo $($proc.ExitCode))."; exit 1 }
$dir = Join-Path $root 'target\release\bundle\nsis'
$exe = Get-ChildItem -LiteralPath $dir -Filter '*-setup.exe' -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
if (-not $exe) { Write-Error "Nenhum *-setup.exe em $dir"; exit 1 }
$sha = (Get-FileHash -LiteralPath $exe.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
$commit = (git -C $root rev-parse --short HEAD).Trim()
$outDir = Join-Path $root 'docs\tests\evidence\fase-9\F9-T03'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$meta = [ordered]@{ name = $exe.Name; bytes = $exe.Length; sha256 = $sha; commit = $commit }
$meta | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $outDir 'installer.json') -Encoding UTF8
"{0}  {1} bytes  sha256={2}" -f $exe.Name, $exe.Length, $sha
