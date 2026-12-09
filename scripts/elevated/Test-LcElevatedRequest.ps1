# Test-LcElevatedRequest.ps1 - autoteste NÃO elevado da validação de pedido do executor E1.
# Classificação: unitário. Exercita só partes puras ou em pasta temporária própria: validação do
# pedido, leitura com apagar-ao-ler, SID/caminho do perfil, arquivo de resultado, poda, exclusão
# sem seguir link, bootstrap verificado (DACL) e manifesto. Funções do executor/instalador são
# extraídas por AST (nada desses scripts é executado). Não toca em HKLM, Program Files,
# ProgramData, firewall, serviços nem tarefas.
#   pwsh -NoProfile -File scripts\elevated\Test-LcElevatedRequest.ps1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
. "$PSScriptRoot\LcElevated.Common.ps1"
Initialize-LcNative

# Extrai o texto de definições de função de um script sem executá-lo.
function Get-LcFunctionText([string]$File, [string[]]$Names) {
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot\$File", [ref]$tokens, [ref]$errors)
    $defs = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)
    return (($Names | ForEach-Object { $n = $_; ($defs | Where-Object { $_.Name -ceq $n } | Select-Object -First 1).Extent.Text }) -join "`n")
}
$bootNames = @('Test-LcTrustedAcl', 'Test-LcTrustedDir', 'Read-LcVerifiedText')
$bootExec = Get-LcFunctionText 'Invoke-LcElevated.ps1' $bootNames
$bootUninst = Get-LcFunctionText 'Uninstall-LcElevatedTask.ps1' $bootNames
$bootPin = Get-LcFunctionText 'Set-LcPinnedDll.ps1' $bootNames
$bootSetup = Get-LcFunctionText '..\dev-setup.ps1' $bootNames
$manInst = Get-LcFunctionText 'Install-LcElevatedTask.ps1' @('Get-LcManifest')
$manHelper = Get-LcFunctionText 'Get-LcElevatedManifest.ps1' @('Get-LcManifest')
$restartExec = Get-LcFunctionText 'LcElevated.Actions.ps1' @('Test-LcServiceRestarted')
. ([scriptblock]::Create($bootExec))
. ([scriptblock]::Create($manInst))
. ([scriptblock]::Create($restartExec))

$script:failures = 0
$script:count = 0
function Assert-Lc([string]$Name, [bool]$Condition, [string]$Detail = '') {
    $script:count++
    if ($Condition) { Write-Host "PASS $Name" } else { $script:failures++; Write-Host "FAIL $Name $Detail" }
}
function ConvertTo-LcBytes([string]$Text) { (New-Object Text.UTF8Encoding($false)).GetBytes($Text) }
function Test-LcCase([string]$Name, [byte[]]$Bytes, [string]$ExpectedCode, [string]$ExpectedId = $null) {
    $r = ConvertFrom-LcRequestBytes $Bytes
    $ok = ($r.code -ceq $ExpectedCode) -and ($r.ok -eq ($ExpectedCode -ceq 'OK'))
    if ($null -ne $ExpectedId -and $ExpectedId -ne '') { $ok = $ok -and ($r.id -ceq $ExpectedId) }
    Assert-Lc $Name $ok "(obtido: $($r.code))"
}

# --- Cópias idênticas do bootstrap e do manifesto ---
Assert-Lc 'bootstrap-extraido' ($bootExec.Length -gt 500 -and $bootExec -match 'function Read-LcVerifiedText')
Assert-Lc 'bootstrap-identico-uninstall' ($bootExec -ceq $bootUninst)
Assert-Lc 'bootstrap-identico-pin' ($bootExec -ceq $bootPin)
Assert-Lc 'bootstrap-identico-dev-setup' ($bootExec -ceq $bootSetup)

# --- Preâmbulo dos pontos de entrada elevados e resolução de cmdlets numa sessão limpa ---
# Cada ponto de entrada: 1ª instrução redefine PSModulePath; 2ª desliga o autoload; módulos
# importados por caminho. Um powershell.exe filho (sem perfil) reproduz isso e confere se todo
# comando usado (no script e nos módulos que ele carrega) resolve sem autoload.
$ourFunctions = New-Object Collections.Generic.HashSet[string]
$allFiles = @('Invoke-LcElevated.ps1', 'LcElevated.Common.ps1', 'LcElevated.Actions.ps1', 'LcElevated.Camera.ps1',
    'Uninstall-LcElevatedTask.ps1', 'Set-LcPinnedDll.ps1', 'Install-LcElevatedTask.ps1', '..\dev-setup.ps1', 'Get-LcElevatedManifest.ps1')
$astOf = @{}
foreach ($f in $allFiles) {
    $t = $null; $e = $null
    $astOf[$f] = [Management.Automation.Language.Parser]::ParseFile("$PSScriptRoot\$f", [ref]$t, [ref]$e)
    foreach ($d in $astOf[$f].FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { [void]$ourFunctions.Add($d.Name) }
}
$modulesUsed = @('LcElevated.Common.ps1', 'LcElevated.Actions.ps1', 'LcElevated.Camera.ps1')
$entries = @{ 'Invoke-LcElevated.ps1' = $modulesUsed; 'Uninstall-LcElevatedTask.ps1' = $modulesUsed
    'Set-LcPinnedDll.ps1' = @(); 'Install-LcElevatedTask.ps1' = @(); '..\dev-setup.ps1' = $modulesUsed; 'Get-LcElevatedManifest.ps1' = @() }
$childScript = Join-Path ([IO.Path]::GetTempPath()) ('lc-e1-cmdcheck-' + [guid]::NewGuid().ToString('N') + '.ps1')
foreach ($entry in $entries.Keys) {
    $stmts = @($astOf[$entry].EndBlock.Statements)
    $first = $stmts[0].Extent.Text; $second = $stmts[1].Extent.Text
    Assert-Lc "preambulo-$entry" (($first -ceq '$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"') -and
        ($second -ceq '$PSModuleAutoLoadingPreference = ''None'''))
    $importLine = [regex]::Match([IO.File]::ReadAllText("$PSScriptRoot\$entry"), "foreach \(\`$LcMod in @\(([^)]*)\)\)").Groups[1].Value
    $names = New-Object Collections.Generic.HashSet[string]
    foreach ($f in @($entry) + $entries[$entry]) {
        foreach ($c in $astOf[$f].FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
            $n = $c.GetCommandName()
            if ($n -and -not $ourFunctions.Contains($n)) { [void]$names.Add($n) }
        }
    }
    $list = ($names | ForEach-Object { "'$_'" }) -join ','
    $code = '$env:PSModulePath = "$([Environment]::SystemDirectory)\WindowsPowerShell\v1.0\Modules"' + "`n" +
        '$PSModuleAutoLoadingPreference = ''None''' + "`n" +
        "foreach (`$LcMod in @($importLine)) { Import-Module `"`$env:PSModulePath\`$LcMod\`$LcMod.psd1`" -ErrorAction Stop }`n" +
        "`$missing = @(@($list) | Where-Object { -not (Get-Command -Name `$_ -ErrorAction SilentlyContinue) }); [Console]::Out.Write(`$missing -join ',')"
    [IO.File]::WriteAllText($childScript, $code, (New-Object Text.UTF8Encoding($true)))
    $missing = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $childScript
    Assert-Lc "cmdlets-resolvem-$entry" ([string]::IsNullOrWhiteSpace([string]$missing)) "(faltam: $missing)"
}
Remove-Item -LiteralPath $childScript -Force
Assert-Lc 'manifesto-identico-helper' ($manInst.Length -gt 200 -and $manInst -ceq $manHelper)
# Manifesto completo: lista idêntica no instalador e no helper, igual aos arquivos reais de
# scripts\elevated\ + scripts\dev-setup.ps1; os instalados são subconjunto e batem com $LcConst.
$manRe = '(?s)\$ManifestNames = @\((.*?)\)\n'
$mlInst = [regex]::Match([IO.File]::ReadAllText("$PSScriptRoot\Install-LcElevatedTask.ps1").Replace("`r`n", "`n"), $manRe).Groups[1].Value
$mlHelp = [regex]::Match([IO.File]::ReadAllText("$PSScriptRoot\Get-LcElevatedManifest.ps1").Replace("`r`n", "`n"), $manRe).Groups[1].Value
$manNames = @([regex]::Matches($mlInst, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
$realNames = @(@('dev-setup.ps1') + @(Get-ChildItem -LiteralPath $PSScriptRoot -File | ForEach-Object { "elevated\$($_.Name)" }))
$sortedReal = [string[]]$realNames; [Array]::Sort($sortedReal, [StringComparer]::Ordinal)
$sortedMan = [string[]]$manNames; [Array]::Sort($sortedMan, [StringComparer]::Ordinal)
Assert-Lc 'manifesto-lista-identica' ($mlInst.Length -gt 100 -and $mlInst -ceq $mlHelp)
Assert-Lc 'manifesto-cobre-todos-arquivos' (($sortedMan -join ',') -ceq ($sortedReal -join ',')) "(reais: $($sortedReal -join ','))"
$instList = [regex]::Match([IO.File]::ReadAllText("$PSScriptRoot\Install-LcElevatedTask.ps1").Replace("`r`n", "`n"), '(?s)\$InstallNames = @\((.*?)\)\n').Groups[1].Value
$instNames = @([regex]::Matches($instList, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
Assert-Lc 'instalados-subconjunto' ((@($instNames | Where-Object { $manNames -cnotcontains "elevated\$_" }).Count -eq 0) -and
    (($instNames -join ',') -ceq (@($LcConst.ScriptNames) -join ',')))
# --- DACL confiável (descritores sintéticos, nada é aplicado) ---
function New-LcSec([string]$Sddl) { $s = New-Object Security.AccessControl.DirectorySecurity; $s.SetSecurityDescriptorSddlForm($Sddl); $s }
Assert-Lc 'acl-admin-usuarios-leitura' (Test-LcTrustedAcl (New-LcSec 'O:BAD:P(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)(A;OICI;0x1200a9;;;BU)') $true)
Assert-Lc 'acl-usuarios-modify' (-not (Test-LcTrustedAcl (New-LcSec 'O:BAD:P(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;BU)') $true))
Assert-Lc 'acl-generic-write-herdavel' (-not (Test-LcTrustedAcl (New-LcSec 'O:BAD:P(A;OICI;FA;;;BA)(A;OICIIO;GW;;;BU)') $true))
# CREATOR OWNER só de herança (padrão de Program Files) é aceito; aplicado ao objeto, não.
Assert-Lc 'acl-creator-owner-herdavel' (Test-LcTrustedAcl (New-LcSec 'O:BAD:P(A;OICI;FA;;;BA)(A;OICIIO;GA;;;CO)') $true)
Assert-Lc 'acl-creator-owner-objeto' (-not (Test-LcTrustedAcl (New-LcSec 'O:BAD:P(A;OICI;FA;;;BA)(A;OICI;GA;;;CO)') $true))
Assert-Lc 'acl-program-files-herdada' (Test-LcTrustedAcl (New-LcSec 'O:BAD:AI(A;OICIID;FA;;;BA)(A;OICIID;FA;;;SY)(A;OICIID;0x1200a9;;;BU)(A;OICIIOID;GA;;;CO)') $false)
Assert-Lc 'acl-dono-usuarios' (-not (Test-LcTrustedAcl (New-LcSec 'O:BUD:P(A;OICI;FA;;;BA)') $true))
Assert-Lc 'acl-nao-protegida' (-not (Test-LcTrustedAcl (New-LcSec 'O:BAD:(A;OICI;FA;;;BA)') $true))
Assert-Lc 'acl-write-dac' (-not (Test-LcTrustedAcl (New-LcSec 'O:BAD:P(A;;FA;;;BA)(A;;WD;;;WD)') $true))
Assert-Lc 'sha256-hex' ((Test-LcSha256Hex ('a' * 64)) -and -not (Test-LcSha256Hex ('a' * 63)) -and -not (Test-LcSha256Hex ('g' * 64)))

# --- Prova de reinício do FrameServer (decisão pura; nenhum serviço é tocado) ---
$t0 = [datetime]'2026-12-09T19:00:00Z'; $t1 = $t0.AddSeconds(1)
$running12 = @{ present = $true; state = 'Running'; processId = 12 }
$running34 = @{ present = $true; state = 'Running'; processId = 34 }
$stopped = @{ present = $true; state = 'Stopped'; processId = 0 }
Assert-Lc 'restart-pid-novo-e-processo-mais-recente' (Test-LcServiceRestarted $running12 $running34 $t0 $t1)
Assert-Lc 'restart-mesmo-pid' (-not (Test-LcServiceRestarted $running12 $running12 $t0 $t1))
Assert-Lc 'restart-antes-parado' (-not (Test-LcServiceRestarted $stopped $running34 $t0 $t1))
Assert-Lc 'restart-depois-parado' (-not (Test-LcServiceRestarted $running12 $stopped $t0 $t1))
Assert-Lc 'restart-processo-mais-antigo' (-not (Test-LcServiceRestarted $running12 $running34 $t1 $t0))
Assert-Lc 'restart-inicio-processo-desconhecido' (Test-LcServiceRestarted $running12 $running34 $null $null)

# --- OBS VirtualCam (FT-4.10): só partes puras; nenhum regsvr32 é iniciado ---
$obsExec = Get-LcFunctionText 'LcElevated.Actions.ps1' @('Invoke-LcObsRegsvr32')
. ([scriptblock]::Create($obsExec))
Assert-Lc 'obs-acoes-na-lista' (($LcConst.Actions -ccontains 'install-obs-virtualcam') -and ($LcConst.Actions -ccontains 'remove-obs-virtualcam'))
Assert-Lc 'obs-regsvr-caminho-relativo' ((Invoke-LcObsRegsvr32 'regsvr32.exe' 'C:\Windows\System32\regsvr32.exe' $false) -ceq 'REGSVR_UNSAFE')
Assert-Lc 'obs-regsvr-regsvr-ausente' ((Invoke-LcObsRegsvr32 'C:\Windows\missing-regsvr.exe' 'C:\Windows\System32\regsvr32.exe' $false) -ceq 'REGSVR_MISSING')
Assert-Lc 'obs-regsvr-dll-ausente' ((Invoke-LcObsRegsvr32 'C:\Windows\System32\regsvr32.exe' 'C:\Windows\missing.dll' $false) -ceq 'DLL_MISSING')

# --- Validação em memória ---
$good = '{"id":"3f2a9c1e-0b7d-4c55-9e1a-2b3c4d5e6f70","action":"status","params":{}}'
Test-LcCase 'valido-status' (ConvertTo-LcBytes $good) 'OK' '3f2a9c1e-0b7d-4c55-9e1a-2b3c4d5e6f70'
Test-LcCase 'valido-espacos-ordem' (ConvertTo-LcBytes "{ `"params`" : { },`r`n `"action`":`"cleanup-all`", `"id`":`"A-1`" }") 'OK' 'A-1'
Test-LcCase 'valido-bom' ([byte[]](@(0xEF, 0xBB, 0xBF) + (ConvertTo-LcBytes $good))) 'OK'
Test-LcCase 'vazio' ([byte[]]@()) 'REQUEST_EMPTY'
Test-LcCase 'acima-4KB' (ConvertTo-LcBytes ($good + (' ' * 4100))) 'REQUEST_TOO_LARGE'
Test-LcCase 'utf8-invalido' ([byte[]](@(0x7B, 0xC3, 0x28, 0x7D))) 'REQUEST_ENCODING'
Test-LcCase 'nao-ascii' (ConvertTo-LcBytes '{"id":"ação","action":"status","params":{}}') 'REQUEST_CHARSET'
Test-LcCase 'nul' (ConvertTo-LcBytes "{`"id`":`"a`0`",`"action`":`"status`",`"params`":{}}") 'REQUEST_CHARSET'
# Chave com escape JSON (barra invertida + u0064 = 'd'), montada em tempo de execução.
$escaped = '{"i' + [char]92 + 'u0064":"a","action":"status","params":{}}'
Test-LcCase 'escape-chave' (ConvertTo-LcBytes $escaped) 'REQUEST_CHARSET'
Test-LcCase 'traversal-id' (ConvertTo-LcBytes '{"id":"../x","action":"status","params":{}}') 'REQUEST_CHARSET'
Test-LcCase 'array-raiz' (ConvertTo-LcBytes '[{"id":"a","action":"status","params":{}}]') 'REQUEST_CHARSET'
Test-LcCase 'chave-desconhecida' (ConvertTo-LcBytes '{"id":"a","action":"status","params":{},"x":"y"}') 'REQUEST_SCHEMA'
Test-LcCase 'sem-params' (ConvertTo-LcBytes '{"id":"a","action":"status"}') 'REQUEST_SCHEMA'
Test-LcCase 'params-nao-vazio' (ConvertTo-LcBytes '{"id":"a","action":"status","params":{"path":"C"}}') 'REQUEST_SCHEMA'
Test-LcCase 'id-duplicado' (ConvertTo-LcBytes '{"id":"a","id":"b","action":"status","params":{}}') 'REQUEST_SCHEMA'
$dup3 = ConvertFrom-LcRequestBytes (ConvertTo-LcBytes '{"id":"a","id":"b","action":"status"}')
Assert-Lc 'id-duplicado-3-chaves' (-not $dup3.ok) "(obtido: $($dup3.code))"
Test-LcCase 'chave-maiuscula' (ConvertTo-LcBytes '{"ID":"a","action":"status","params":{}}') 'REQUEST_SCHEMA'
Test-LcCase 'json-quebrado' (ConvertTo-LcBytes '{"id":"a","action":"status","params":{}') 'REQUEST_JSON'
Test-LcCase 'id-37' (ConvertTo-LcBytes ('{"id":"' + ('a' * 37) + '","action":"status","params":{}}')) 'REQUEST_BAD_ID'
Test-LcCase 'id-vazio' (ConvertTo-LcBytes '{"id":"","action":"status","params":{}}') 'REQUEST_BAD_ID'
Test-LcCase 'id-numero' (ConvertTo-LcBytes '{"id":123,"action":"status","params":{}}') 'REQUEST_BAD_ID'
Test-LcCase 'id-espaco' (ConvertTo-LcBytes '{"id":"a b","action":"status","params":{}}') 'REQUEST_BAD_ID'
Test-LcCase 'acao-fora-enum' (ConvertTo-LcBytes '{"id":"a","action":"run-command","params":{}}') 'REQUEST_BAD_ACTION' 'a'
Test-LcCase 'acao-caixa' (ConvertTo-LcBytes '{"id":"a","action":"Status","params":{}}') 'REQUEST_BAD_ACTION'
Test-LcCase 'acao-numero' (ConvertTo-LcBytes '{"id":"a","action":1,"params":{}}') 'REQUEST_BAD_ACTION'
Test-LcCase 'params-null' (ConvertTo-LcBytes '{"id":"a","action":"status","params":null}') 'REQUEST_BAD_PARAMS'
Test-LcCase 'params-string' (ConvertTo-LcBytes '{"id":"a","action":"status","params":"x"}') 'REQUEST_BAD_PARAMS'
foreach ($a in $LcConst.Actions) {
    Test-LcCase "acao-$a" (ConvertTo-LcBytes ('{"id":"a","action":"' + $a + '","params":{}}')) 'OK'
}
# O cliente não elevado deve aceitar exatamente as ações da lista fechada do executor.
$reqText = [IO.File]::ReadAllText("$PSScriptRoot\Request-LcElevated.ps1")
foreach ($a in $LcConst.Actions) {
    Assert-Lc "request-aceita-$a" ($reqText -cmatch ("'" + [regex]::Escape($a) + "'"))
}

# --- SID autorizado e pasta derivada do ProfileList (partes puras) ---
Assert-Lc 'sid-usuario' (Test-LcUserSid 'S-1-5-21-1111111111-2222222222-3333333333-1001')
foreach ($bad in @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-21-1-2-3', 'S-1-5-21-1-2-3-4-5', 's-1-5-21-1-2-3-4', '', 'S-1-5-21-1-2-3-4 ')) {
    Assert-Lc "sid-recusado '$bad'" (-not (Test-LcUserSid $bad))
}
function Test-LcDirCase([string]$Name, [string]$Raw, [string]$Drive, [string]$Expected) {
    $got = $null; try { $got = ConvertTo-LcUserElevatedDir $Raw $Drive } catch { $got = 'THROW' }
    Assert-Lc $Name ($got -ceq $Expected) "(obtido: $got)"
}
Test-LcDirCase 'perfil-systemdrive' '%SystemDrive%\Users\PC' 'C:' 'C:\Users\PC\AppData\Local\LocalCamera\elevated'
Test-LcDirCase 'perfil-caixa-variavel' '%systemdrive%\Users\Ana' 'D:' 'D:\Users\Ana\AppData\Local\LocalCamera\elevated'
Test-LcDirCase 'perfil-absoluto' 'C:\Users\PC' 'C:' 'C:\Users\PC\AppData\Local\LocalCamera\elevated'
Test-LcDirCase 'perfil-outra-variavel' '%USERPROFILE%' 'C:' 'THROW'
Test-LcDirCase 'perfil-systemroot' '%SystemRoot%\x' 'C:' 'THROW'
Test-LcDirCase 'perfil-vazio' '' 'C:' 'THROW'
Test-LcDirCase 'perfil-relativo' 'Users\PC' 'C:' 'THROW'
Test-LcDirCase 'perfil-unc' ('\\' + 'srv\share\PC') 'C:' 'THROW'
Test-LcDirCase 'perfil-ponto-ponto' 'C:\Users\..\Windows' 'C:' 'THROW'
Test-LcDirCase 'perfil-ads' 'C:\Users\PC:ads' 'C:' 'THROW'
Test-LcDirCase 'unidade-invalida' '%SystemDrive%\Users\PC' 'C:\' 'THROW'

# --- Leitura do arquivo (pasta temporária própria) ---
$root = Join-Path ([IO.Path]::GetTempPath()) ('lc-e1-selftest-' + [guid]::NewGuid().ToString('N'))
$root = [IO.Path]::GetFullPath($root).TrimEnd('\')
$dir = Join-Path $root 'elevated'
$other = Join-Path $root 'other'
$junction = Join-Path $root 'junction'
New-Item -ItemType Directory -Path $dir, $other | Out-Null
try {
    $req = Join-Path $dir 'request.json'
    [IO.File]::WriteAllText($req, $good)
    $r = Read-LcRequestFile $dir
    Assert-Lc 'arquivo-valido-lido' ($r.ok -and (ConvertFrom-LcRequestBytes $r.bytes).ok) "($($r.code))"
    Assert-Lc 'arquivo-apagado-ao-ler' (-not (Test-Path -LiteralPath $req))
    Assert-Lc 'replay-sem-pedido' ((Read-LcRequestFile $dir).code -ceq 'REQUEST_MISSING')

    [IO.File]::WriteAllText($req, ('x' * 5000))
    $r = Read-LcRequestFile $dir
    Assert-Lc 'arquivo-grande-truncado' ($r.ok -and $r.bytes.Length -eq 4097 -and
        (ConvertFrom-LcRequestBytes $r.bytes).code -ceq 'REQUEST_TOO_LARGE')
    Assert-Lc 'arquivo-grande-apagado' (-not (Test-Path -LiteralPath $req))

    New-Item -ItemType Directory -Path $req | Out-Null
    Assert-Lc 'pedido-diretorio' ((Read-LcRequestFile $dir).code -ceq 'REQUEST_MISSING')
    [IO.Directory]::Delete($req)

    $target = Join-Path $other 'alvo.json'
    [IO.File]::WriteAllText($target, $good)
    New-Item -ItemType HardLink -Path $req -Target $target | Out-Null
    Assert-Lc 'hardlink-rejeitado' ((Read-LcRequestFile $dir).code -ceq 'REQUEST_HARDLINK')
    Assert-Lc 'hardlink-alvo-intacto' (Test-Path -LiteralPath $target)
    [IO.File]::Delete($req)

    New-Item -ItemType Junction -Path $junction -Target $other | Out-Null
    [IO.File]::WriteAllText((Join-Path $other 'request.json'), $good)
    Assert-Lc 'junction-rejeitada' ((Read-LcRequestFile $junction).code -ceq 'REQUEST_UNSAFE_PATH')
    Assert-Lc 'junction-alvo-intacto' (Test-Path -LiteralPath (Join-Path $other 'request.json'))
    Assert-Lc 'caminho-relativo' ((Read-LcRequestFile 'elevated').code -ceq 'REQUEST_UNSAFE_PATH')
    Assert-Lc 'caminho-ponto-ponto' ((Read-LcRequestFile "$dir\..\other").code -ceq 'REQUEST_UNSAFE_PATH')

    # Resultado (a pasta real é protegida; aqui só a lógica): novo, nunca sobrescreve, id validado.
    Write-LcResultFile $dir 'a-1' '{"ok":true}'
    Assert-Lc 'resultado-gravado' ([IO.File]::ReadAllText("$dir\result-a-1.json") -ceq '{"ok":true}')
    $threw = $false; try { Write-LcResultFile $dir 'a-1' 'x' } catch { $threw = $true }
    Assert-Lc 'resultado-nao-sobrescreve' $threw
    $threw = $false; try { Write-LcResultFile $dir '..\x' 'x' } catch { $threw = $true }
    Assert-Lc 'resultado-id-invalido' $threw
    $threw = $false; try { Write-LcResultFile $junction 'b' 'x' } catch { $threw = $true }
    Assert-Lc 'resultado-pasta-junction' ($threw -and -not (Test-Path -LiteralPath "$other\result-b.json"))
    # Poda: só result-*.json antigos.
    [IO.File]::WriteAllText("$dir\result-old.json", 'x'); [IO.File]::SetLastWriteTimeUtc("$dir\result-old.json", [DateTime]::UtcNow.AddHours(-48))
    [IO.File]::WriteAllText("$dir\keep.txt", 'x'); [IO.File]::SetLastWriteTimeUtc("$dir\keep.txt", [DateTime]::UtcNow.AddHours(-48))
    Remove-LcOldResults $dir 24
    Assert-Lc 'poda-antigo' (-not (Test-Path -LiteralPath "$dir\result-old.json"))
    Assert-Lc 'poda-preserva-recente-e-outros' ((Test-Path -LiteralPath "$dir\result-a-1.json") -and (Test-Path -LiteralPath "$dir\keep.txt"))

    # Exclusão sem seguir link (desinstalação): recusa junction e preserva o alvo.
    $threw = $false; try { [LcNative]::DeleteNoFollow($junction, $true) } catch { $threw = $true }
    Assert-Lc 'delete-junction-recusada' ($threw -and (Test-Path -LiteralPath (Join-Path $other 'request.json')))
    [LcNative]::DeleteNoFollow("$dir\keep.txt", $false)
    Assert-Lc 'delete-arquivo' (-not (Test-Path -LiteralPath "$dir\keep.txt"))
    $threw = $false; try { [LcNative]::DeleteNoFollow($dir, $true) } catch { $threw = $true }
    Assert-Lc 'delete-pasta-nao-vazia-recusada' ($threw -and (Test-Path -LiteralPath $dir))

    # Leitura verificada: arquivo do usuário (dono não administrador) é recusado.
    $threw = $false; try { $null = Read-LcVerifiedText "$dir\result-a-1.json" } catch { $threw = $true }
    Assert-Lc 'script-dono-usuario-recusado' $threw

    # Manifesto: formato determinístico, independente da ordem dos nomes.
    [IO.File]::WriteAllText("$root\b.ps1", 'b'); [IO.File]::WriteAllText("$root\a.ps1", 'a')
    $m1 = Get-LcManifest $root @('b.ps1', 'a.ps1'); $m2 = Get-LcManifest $root @('a.ps1', 'b.ps1')
    $ha = (Get-FileHash "$root\a.ps1" -Algorithm SHA256).Hash.ToLowerInvariant()
    $hb = (Get-FileHash "$root\b.ps1" -Algorithm SHA256).Hash.ToLowerInvariant()
    $expectedText = "$ha  a.ps1`n$hb  b.ps1`n"
    $alg = [Security.Cryptography.SHA256]::Create()
    $expectedSha = -join ($alg.ComputeHash([Text.Encoding]::UTF8.GetBytes($expectedText)) | ForEach-Object { $_.ToString('x2') })
    $alg.Dispose()
    Assert-Lc 'manifesto-formato' ($m1.text -ceq $expectedText -and $m1.sha256 -ceq $expectedSha)
    Assert-Lc 'manifesto-ordem' ($m1.sha256 -ceq $m2.sha256)
} finally {
    # Remove primeiro o link (só o link, sem recursão), depois a árvore temporária própria.
    if ([IO.Directory]::Exists($junction)) { [IO.Directory]::Delete($junction, $false) }
    if ([IO.Directory]::Exists($root)) { Remove-Item -LiteralPath $root -Recurse -Force }
}

Write-Host "Total: $script:count; falhas: $script:failures; temp removido: $(-not (Test-Path -LiteralPath $root))"
if ($script:failures -gt 0) { exit 1 } else { exit 0 }
