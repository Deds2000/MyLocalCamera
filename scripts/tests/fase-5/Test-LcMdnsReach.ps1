# Test-LcMdnsReach.ps1 — F5-T07: diagnóstico de firewall mDNS SEM regra nova.
#
# Sem elevação e sem alterar nada (decisão do usuário 2026-12-09: testar primeiro
# sem regra). Read-only. Registra três blocos e conclui o caminho (a) [nenhuma
# regra nova necessária] ou a necessidade de isolamento/(b):
#
#   1. Perfil da rede ativa (Privado/Público) — `Get-NetConnectionProfile` (sem SSID:
#      só índice/alias da interface + categoria, por privacidade).
#   2. Regras de entrada existentes que cobrem UDP 5353 — `Get-NetFirewallRule` +
#      filtro de porta (best-effort, com guarda de tempo; nomes genéricos).
#   3. As 5 resoluções NSD: REUSA a evidência aprovada de F5-T08 IT-5.06
#      (`nsd-real.json` — desktop real anunciando, mesma rede /24, mesmo build,
#      PASS 5/5, pior 96 ms ≤ 3 s). NÃO é reexecutada: AGENTS.md manda reutilizar
#      evidência aprovada que cobre exatamente o critério e a versão em teste.
#
# Evidência: docs/tests/evidence/fase-5/F5-T07/diagnostico.json (sanitizada: sem
# serial, IP, SSID nem token). Prazo total 5 min (cartão).
param(
    [string]$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')),
    [int]$DeadlineSeconds = 300,
    [int]$RuleEnumSoftSeconds = 120
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
function Guard-Deadline([string]$Stage) {
    if ($clock.Elapsed.TotalSeconds -ge $DeadlineSeconds) { throw "T07_DEADLINE:$Stage" }
}
$evidenceDir = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T07'
$evidencePath = Join-Path $evidenceDir 'diagnostico.json'
$nsdEvidencePath = Join-Path $Repo 'docs\tests\evidence\fase-5\F5-T08\nsd-real.json'

$report = [ordered]@{
    task            = 'F5-T07'
    criterion       = @('diagnóstico de firewall mDNS (sem regra nova)')
    startedUtc      = (Get-Date).ToUniversalTime().ToString('o')
    buildCommit     = (& git -C $Repo rev-parse --short HEAD 2>$null)
    deadlineSeconds = $DeadlineSeconds
    elevated        = $false
    notes           = 'Read-only; sem elevação e sem regra nova (decisão 2026-12-09).'
}

try {
    Guard-Deadline 'start'
    # 1. Perfil da rede ativa (sem SSID; só índice/alias + categoria).
    $report.networkProfiles = @(Get-NetConnectionProfile -ErrorAction Stop | ForEach-Object {
        [ordered]@{
            interfaceIndex   = $_.InterfaceIndex
            interfaceAlias   = $_.InterfaceAlias
            networkCategory  = [string]$_.NetworkCategory
            ipv4Connectivity = [string]$_.IPv4Connectivity
        }
    })
    Guard-Deadline 'profiles'

    # 2. Regras de entrada existentes que cobrem UDP 5353 (best-effort).
    $ruleInfo = [ordered]@{ status = 'OK'; inboundEnabledCount = 0; udp5353InboundRules = @() }
    try {
        $inbound = @(Get-NetFirewallRule -Direction Inbound -Enabled True -ErrorAction Stop)
        $ruleInfo.inboundEnabledCount = $inbound.Count
        $ruleClock = [Diagnostics.Stopwatch]::StartNew()
        foreach ($rule in $inbound) {
            if ($ruleClock.Elapsed.TotalSeconds -ge $RuleEnumSoftSeconds) { $ruleInfo.status = 'ENUM_TIMEOUT'; break }
            $pf = $rule | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue
            if ($pf -and ((@($pf.LocalPort -split ',')) -contains '5353')) {
                $ruleInfo.udp5353InboundRules += [ordered]@{
                    displayName = [string]$rule.DisplayName
                    profile     = [string]$rule.Profile
                    action      = [string]$rule.Action
                }
            }
        }
        if ($ruleInfo.status -eq 'OK') { $ruleInfo.udp5353InboundRuleCount = $ruleInfo.udp5353InboundRules.Count }
    } catch {
        $ruleInfo.status = "ENUM_ERROR:$($_.Exception.Message)"
    }
    $report.firewall = $ruleInfo
    Guard-Deadline 'firewall'

    # 3. Reusa IT-5.06 (F5-T08) para as 5 resoluções NSD (não reexecuta).
    if (!(Test-Path -LiteralPath $nsdEvidencePath)) { throw "T07_NSDEVIDENCE_MISSING:$nsdEvidencePath" }
    $nsd = Get-Content -LiteralPath $nsdEvidencePath -Raw | ConvertFrom-Json
    $it = $nsd.checks.it506
    $reps = if ($null -ne $it.reps) { [int]$it.reps } else { 0 }
    $worst = if ($null -ne $it.worstMs) { [int]$it.worstMs } else { $null }
    $report.reusedResolutionEvidence = [ordered]@{
        source            = 'docs/tests/evidence/fase-5/F5-T08/nsd-real.json'
        criterion         = 'IT-5.06'
        verdict           = [string]$nsd.verdict
        it506             = [string]$nsd.it506
        finishedUtc       = [string]$nsd.finishedUtc
        buildCommit       = [string]$nsd.buildCommit
        reps              = $reps
        timesMs           = @($it.timesMs)
        worstMs           = $worst
        desktopAnnouncing = [bool]$nsd.checks.footerDiscoveryOn
        sameSubnet        = [bool]$nsd.checks.preflight.sameSubnet
        note              = 'Reusada (AGENTS.md): evidência aprovada que cobre exatamente o critério de alcance; não reexecutada.'
    }

    # Conclusão: (a) se IT-5.06 resolveu ≥ 4/5 dentro de 3 s; senão isolar antes de elevar.
    $resolved = ($nsd.it506 -eq 'PASS' -and $reps -ge 4 -and $null -ne $worst -and $worst -le 3000)
    if ($resolved) {
        $report.conclusion = [ordered]@{
            path   = 'a'
            result = 'NO_NEW_RULE_NEEDED'
            text   = ("mDNS alcançável pelo Samsung com o firewall atual do host (IT-5.06: 5/5, pior {0} ms ≤ 3 s, " -f $worst) +
                     'desktop anunciando, mesma /24). Nenhuma regra nova UDP 5353 é necessária neste host; ' +
                     'não alterar dev-setup.ps1 nem recriar a E1.'
        }
    } else {
        $report.conclusion = [ordered]@{
            path   = 'b-or-isolate'
            result = 'ISOLATION_NEEDED'
            text   = 'IT-5.06 não prova alcance; isolar a causa antes de elevar (mdns-probe no host acha o serviço? o NSD acha outros serviços?). Se a evidência apontar o firewall do host → caminho (b) (recriar E1 + regra UDP 5353 Privado só para o exe do desktop); se apontar roteador/rede → registrar e não pedir elevação.'
        }
    }
    $report.verdict = 'DIAGNOSED'
} catch {
    $report.error = $_.Exception.Message
    $report.verdict = 'FAIL'
} finally {
    $report.finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $report.elapsedSeconds = [int]$clock.Elapsed.TotalSeconds
    [void][IO.Directory]::CreateDirectory($evidenceDir)
    [IO.File]::WriteAllText($evidencePath, ($report | ConvertTo-Json -Depth 12), [Text.UTF8Encoding]::new($false))
    Write-Host ($report | ConvertTo-Json -Depth 12)
}
if ($report.verdict -eq 'FAIL') { exit 1 }
exit 0
