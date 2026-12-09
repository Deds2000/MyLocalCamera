# Request-LcElevated.ps1 - cliente NÃO elevado da tarefa E1 (docs/planning/fase-4-execucao.md §3.3).
# Grava %LOCALAPPDATA%\LocalCamera\elevated\request.json, dispara a tarefa com
#   schtasks /run /tn LocalCamera-DevElevated
# e espera C:\Program Files\LocalCameraDev\elevated\results\result-<id>.json (pasta protegida,
# só leitura para Usuários; o executor poda resultados com mais de 24 h). A fonte autoritativa
# é o log em C:\Program Files\LocalCameraDev\elevated\log\ e o Event Log.
# Saída: JSON do resultado em stdout. Códigos: 0 ok; 1 ação falhou; 2 uso/ambiente;
# 3 pedido pendente; 4 disparo falhou; 124 sem resultado no prazo (classificar como interrompido).
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('status', 'install-files', 'remove-files', 'register-clsid', 'unregister-clsid',
        'firewall-add', 'firewall-remove', 'restart-frameserver', 'etw-start', 'etw-stop', 'cleanup-all', 'create-camera', 'remove-camera')]
    [string]$Action,
    [ValidateRange(5, 900)]
    [int]$TimeoutSec = 600,
    # Apaga um request.json antigo deixado por uma execução que não chegou a rodar.
    [switch]$ReplaceStale
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$taskName = 'LocalCamera-DevElevated'

$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Write-Warning 'Este cliente deve rodar sem elevação; a elevação é da tarefa agendada.' }

# O executor deriva a pasta do perfil (ProfileList), não de variáveis: avisar se divergir.
$dir = Join-Path $env:LOCALAPPDATA 'LocalCamera\elevated'
$expectedLocal = Join-Path $env:USERPROFILE 'AppData\Local'
if (-not [string]::Equals($env:LOCALAPPDATA.TrimEnd('\'), $expectedLocal, 'OrdinalIgnoreCase')) {
    Write-Error 'LOCALAPPDATA difere de <perfil>\AppData\Local; o executor não encontraria o pedido.'
    exit 2
}
if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

$requestPath = Join-Path $dir 'request.json'
if (Test-Path -LiteralPath $requestPath) {
    if (-not $ReplaceStale) {
        Write-Error 'Já existe request.json pendente (use -ReplaceStale se ele for de uma execução abandonada).'
        exit 3
    }
    Remove-Item -LiteralPath $requestPath -Force
}

$id = [guid]::NewGuid().ToString()
$resultPath = Join-Path 'C:\Program Files\LocalCameraDev\elevated\results' "result-$id.json"
$json = '{"id":"' + $id + '","action":"' + $Action + '","params":{}}'
# Gravação atômica: arquivo temporário na mesma pasta e renomeação.
$tmpPath = Join-Path $dir "request-$id.tmp"
[IO.File]::WriteAllText($tmpPath, $json, (New-Object Text.UTF8Encoding($false)))
[IO.File]::Move($tmpPath, $requestPath)

$schtasks = Join-Path ([Environment]::SystemDirectory) 'schtasks.exe'
$runOutput = & $schtasks /run /tn $taskName 2>&1
if ($LASTEXITCODE -ne 0) {
    Remove-Item -LiteralPath $requestPath -Force -ErrorAction SilentlyContinue
    Write-Error "schtasks /run falhou (código $LASTEXITCODE): $($runOutput -join ' ')"
    exit 4
}

$sw = [Diagnostics.Stopwatch]::StartNew()
$result = $null
while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
    if (Test-Path -LiteralPath $resultPath) {
        try {
            $text = [IO.File]::ReadAllText($resultPath)
            $result = ConvertFrom-Json -InputObject $text -ErrorAction Stop
            break
        } catch { $result = $null }  # ainda sendo gravado: tentar de novo
    }
    Start-Sleep -Milliseconds 500
}

if ($null -eq $result) {
    # Sem consumidor, o pedido não pode ficar para uma execução futura.
    Remove-Item -LiteralPath $requestPath -Force -ErrorAction SilentlyContinue
    $timeout = [ordered]@{ id = $id; action = $Action; ok = $false; code = 'CLIENT_TIMEOUT'; timeoutSec = $TimeoutSec }
    ConvertTo-Json -InputObject $timeout
    exit 124
}

ConvertTo-Json -InputObject $result -Depth 8
if ($result.id -cne $id) { exit 2 }
if ($result.ok -eq $true) { exit 0 } else { exit 1 }
