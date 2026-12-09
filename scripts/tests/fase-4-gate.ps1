#Requires -Version 7
<#
F4-GATE: auditoria estática da matriz da Fase 4 (docs/tests/fase-4.md) e do PROGRESS.md.
Não executa testes nem toca em aparelho/serviços. Verifica: 54 IDs únicos, estados válidos, nenhum
PENDENTE, evidência não vazia, links de evidência existentes, retirados fora de PASS, contagens do
resumo iguais às da matriz, RS-S.b/d presentes, F4-T01–T12 marcadas [x]. Saída 0 = consistente.
#>
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$matrix = Join-Path $repo 'docs\tests\fase-4.md'
$text = Get-Content -Raw -LiteralPath $matrix -Encoding UTF8
$errors = [Collections.Generic.List[string]]::new()
function Fail([string]$m) { $script:errors.Add($m) }

$matrixPart = $text.Substring(0, $text.IndexOf('## Pendentes e limitações exatas'))
$valid = 'PASS', 'DESVIO ACEITO', 'RETIRADO', 'PENDENTE'
$rows = foreach ($l in $matrixPart -split "`r?`n") {
    if ($l -match '^\| ((?:UT|IT|AT|FT|PT|ST|LT)-4\.\d+) \|(.*)\|\s*$') {
        $cells = ($l.Trim('|') -split '\|').ForEach({ $_.Trim() })
        [pscustomobject]@{ Id = $cells[0]; Evidence = $cells[3]; State = $cells[-1] }
    }
}
$rows = @($rows)
if ($rows.Count -ne 54) { Fail "esperados 54 IDs na matriz, achados $($rows.Count)" }
$dups = @($rows | Group-Object Id | Where-Object Count -gt 1)
foreach ($d in $dups) { Fail "ID duplicado: $($d.Name)" }
foreach ($r in $rows) {
    if ($r.State -notin $valid) { Fail "$($r.Id): estado inválido '$($r.State)'" }
    if ($r.State -eq 'PENDENTE') { Fail "$($r.Id): PENDENTE" }
    if ([string]::IsNullOrWhiteSpace($r.Evidence) -or $r.Evidence -eq '—') { Fail "$($r.Id): sem evidência/justificativa" }
    if ($r.State -in 'RETIRADO', 'DESVIO ACEITO' -and $r.Evidence -notmatch 'Decisão do usuário|decis[ãa]o|Retirado|aceito|Aceito') {
        Fail "$($r.Id): $($r.State) sem referência à decisão do usuário"
    }
    foreach ($m in [regex]::Matches($r.Evidence, '\]\((evidence/[^)#\s]+)\)')) {
        $p = Join-Path (Split-Path $matrix) $m.Groups[1].Value
        if (!(Test-Path -LiteralPath $p)) { Fail "$($r.Id): link de evidência inexistente $($m.Groups[1].Value)" }
    }
}
$counts = $rows | Group-Object State -AsHashTable -AsString
$summary = @{ 'PASS' = 'PASS'; 'DESVIO ACEITO' = 'DESVIO ACEITO \(usuário\)'; 'RETIRADO' = 'RETIRADO \(decisão do usuário\)'; 'PENDENTE' = 'PENDENTE' }
foreach ($k in $summary.Keys) {
    $n = if ($counts -and $counts.ContainsKey($k)) { @($counts[$k]).Count } else { 0 }
    if ($text -notmatch ('\| ' + $summary[$k] + ' \| ' + $n + ' \|')) { Fail "resumo diverge para $k (matriz: $n)" }
}
foreach ($rs in 'RS-S.b', 'RS-S.d') { if ($text -notmatch [regex]::Escape($rs)) { Fail "$rs ausente" } }

$progress = Get-Content -Raw -LiteralPath (Join-Path $repo 'PROGRESS.md') -Encoding UTF8
foreach ($i in 1..12) {
    $id = 'F4-T{0:d2}' -f $i
    if ($progress -notmatch ('(?m)^\| \[x\] \| ' + $id + ' \|')) { Fail "$id não está [x] em PROGRESS.md" }
}

$c = @{}; foreach ($s in $valid) { $c[$s] = if ($counts -and $counts.ContainsKey($s)) { @($counts[$s]).Count } else { 0 } }
Write-Host ("F4-GATE ids={0} PASS={1} DESVIO={2} RETIRADO={3} PENDENTE={4}" -f $rows.Count, $c['PASS'], $c['DESVIO ACEITO'], $c['RETIRADO'], $c['PENDENTE'])
if ($errors.Count) { $errors | ForEach-Object { Write-Host "ERRO: $_" }; Write-Host 'F4-GATE INCONSISTENTE'; exit 1 }
Write-Host 'F4-GATE matriz consistente (a aprovação da fase é decisão registrada à parte)'
exit 0
