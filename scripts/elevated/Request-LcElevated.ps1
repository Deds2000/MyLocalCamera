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
        'firewall-add', 'firewall-remove', 'restart-frameserver', 'etw-start', 'etw-stop', 'cleanup-all', 'create-camera', 'remove-camera',
        'install-obs-virtualcam', 'remove-obs-virtualcam')]
    [string]$Action,
    [ValidateRange(5, 900)]
    [int]$TimeoutSec = 600,
    # Apaga um request.json antigo deixado por uma execução que não chegou a rodar.
    [switch]$ReplaceStale,
    # Uso interno: marca a instância relançada fora de um pacote MSIX (ver abaixo).
    [switch]$Unpackaged
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
# Erros de uso vão para stderr com [Console]::Error: Write-Error com 'Stop' encerraria com código 1
# antes do exit documentado (2, 3, 4).
$taskName = 'LocalCamera-DevElevated'

# Dentro de um app empacotado (MSIX, ex.: um agente rodando no Claude Desktop), a escrita em
# %LOCALAPPDATA% é redirecionada para Packages\<pacote>\LocalCache e o executor SYSTEM não vê o
# pedido (REQUEST_MISSING). Nesse caso o cliente se relança fora do pacote via WMI
# (Win32_Process.Create, mesmo usuário, sem elevação) e repassa a saída e o código de saída.
if (-not $Unpackaged) {
    Add-Type -Namespace LcPkg -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern int GetCurrentPackageFullName(ref int length, System.Text.StringBuilder name);
'@
    $pkgLen = 0
    $packaged = ([LcPkg.Native]::GetCurrentPackageFullName([ref]$pkgLen, $null) -ne 15700) # 15700 = sem pacote
    if ($packaged) {
        $relayDir = Join-Path ([IO.Path]::GetTempPath()) ('lc-elevated-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $relayDir | Out-Null
        $outPath = Join-Path $relayDir 'out.txt'
        $codePath = Join-Path $relayDir 'code.txt'
        $ps = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
        $cmd = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
        $childArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Action $Action -TimeoutSec $TimeoutSec -Unpackaged"
        if ($ReplaceStale) { $childArgs += ' -ReplaceStale' }
        $line = "`"$cmd`" /d /v:on /c `"`"$ps`" $childArgs >`"$outPath`" 2>&1 & (echo !errorlevel!)>`"$codePath`"`""
        $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
        $created = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
            CommandLine = $line; ProcessStartupInformation = $startup }
        if ($created.ReturnValue -ne 0) {
            Remove-Item -LiteralPath $relayDir -Recurse -Force -ErrorAction SilentlyContinue
            [Console]::Error.WriteLine("Win32_Process.Create falhou (código $($created.ReturnValue)).")
            exit 4
        }
        $childPid = $created.ProcessId
        # Prazo da instância relançada + margem para o PowerShell iniciar e gravar a saída.
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        while (Get-CimInstance Win32_Process -Filter "ProcessId=$childPid") {
            if ($deadline.Elapsed.TotalSeconds -ge ($TimeoutSec + 30)) {
                # Só encerra o próprio filho: confere a linha de comando antes do Terminate.
                $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$childPid"
                if ($proc -and $proc.CommandLine -and $proc.CommandLine.Contains($codePath)) {
                    Invoke-CimMethod -InputObject $proc -MethodName Terminate | Out-Null
                }
                $timeout = [ordered]@{ action = $Action; ok = $false; code = 'CLIENT_TIMEOUT'; timeoutSec = $TimeoutSec; relay = 'unpackaged' }
                ConvertTo-Json -InputObject $timeout
                exit 124
            }
            Start-Sleep -Milliseconds 250
        }
        $exitCode = 2
        if (Test-Path -LiteralPath $outPath) { [Console]::Out.Write([IO.File]::ReadAllText($outPath)) }
        if (Test-Path -LiteralPath $codePath) {
            $parsed = 0
            if ([int]::TryParse(([IO.File]::ReadAllText($codePath)).Trim(), [ref]$parsed)) { $exitCode = $parsed }
        }
        Remove-Item -LiteralPath $relayDir -Recurse -Force -ErrorAction SilentlyContinue
        exit $exitCode
    }
}

$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Write-Warning 'Este cliente deve rodar sem elevação; a elevação é da tarefa agendada.' }

# O executor deriva a pasta do perfil (ProfileList), não de variáveis: avisar se divergir.
$dir = Join-Path $env:LOCALAPPDATA 'LocalCamera\elevated'
$expectedLocal = Join-Path $env:USERPROFILE 'AppData\Local'
if (-not [string]::Equals($env:LOCALAPPDATA.TrimEnd('\'), $expectedLocal, 'OrdinalIgnoreCase')) {
    [Console]::Error.WriteLine('LOCALAPPDATA difere de <perfil>\AppData\Local; o executor não encontraria o pedido.')
    exit 2
}
if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

$requestPath = Join-Path $dir 'request.json'
if (Test-Path -LiteralPath $requestPath) {
    if (-not $ReplaceStale) {
        [Console]::Error.WriteLine('Já existe request.json pendente (use -ReplaceStale se ele for de uma execução abandonada).')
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
# MultipleInstances=IgnoreNew: um disparo enquanto a instância anterior ainda sai (ela já gravou o
# resultado) é descartado em silêncio. Espera ela terminar (até 30 s) e, se o disparo não iniciar
# a tarefa (LastRunTime inalterado e sem instância rodando), dispara de novo uma vez.
$idle = [Diagnostics.Stopwatch]::StartNew()
while ((Get-ScheduledTask -TaskName $taskName -ErrorAction Stop).State -eq 'Running' -and $idle.Elapsed.TotalSeconds -lt 30) {
    Start-Sleep -Milliseconds 200
}
$lastRunBefore = (Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction Stop).LastRunTime
for ($attempt = 1; $attempt -le 2; $attempt++) {
    $runOutput = & $schtasks /run /tn $taskName 2>&1
    if ($LASTEXITCODE -ne 0) { break }
    $started = $false
    $check = [Diagnostics.Stopwatch]::StartNew()
    while (-not $started -and $check.Elapsed.TotalSeconds -lt 5) {
        $started = ((Get-ScheduledTaskInfo -TaskName $taskName).LastRunTime -ne $lastRunBefore) -or
            ((Get-ScheduledTask -TaskName $taskName).State -eq 'Running') -or
            -not (Test-Path -LiteralPath $requestPath)
        if (-not $started) { Start-Sleep -Milliseconds 200 }
    }
    if ($started) { break }
}
if ($LASTEXITCODE -ne 0) {
    Remove-Item -LiteralPath $requestPath -Force -ErrorAction SilentlyContinue
    [Console]::Error.WriteLine("schtasks /run falhou (código $LASTEXITCODE): $($runOutput -join ' ')")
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
