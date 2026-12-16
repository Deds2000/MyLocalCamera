#Requires -Version 7
<#
F6-GATE: auditoria estática da matriz da Fase 6 (docs/tests/fase-6.md) e do PROGRESS.md.
Não executa testes nem toca em aparelho/serviços. Verifica: 53 IDs únicos, estados válidos, retirados
como RETIRADO, DESVIO ACEITO só nas simulações aceitas e no desvio decidido, nenhum PENDENTE,
evidência não vazia, links de evidência existentes, contagens do resumo iguais às da matriz,
F6-T01a–T12 marcadas [x]. Saída 0 = consistente (a aprovação da fase é decisão registrada à parte).
#>
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$matrix = Join-Path $repo 'docs\tests\fase-6.md'
$text = Get-Content -Raw -LiteralPath $matrix -Encoding UTF8
$errors = [Collections.Generic.List[string]]::new()
function Fail([string]$m) { $script:errors.Add($m) }

$matrixPart = $text.Substring(0, $text.IndexOf('## Pendentes e limitações exatas'))
$retired = 'LT-6.01', 'LT-6.02', 'FT-6.05'
$userDeviations = 'FT-6.08', 'PT-6.03'
$simulations = 'IT-6.03', 'AT-6.06', 'AT-6.07', 'AT-6.11', 'FT-6.01', 'FT-6.02', 'FT-6.06', 'PT-6.04'
$labels = [ordered]@{
    'PASS (real)' = 'PASS (real)'; 'PASS (unitário)' = 'PASS (unitário)'
    'DESVIO ACEITO (simulação)' = 'DESVIO ACEITO (simulação)'; 'DESVIO ACEITO (usuário)' = 'DESVIO ACEITO (usuário)'
    'PENDENTE' = 'PENDENTE'; 'RETIRADO' = 'RETIRADO'
}
$rows = foreach ($l in $matrixPart -split "`r?`n") {
    if ($l -match '^\| ((?:UT|IT|AT|FT|PT|ST|LT)-6\.\d+) \|(.*)\|\s*$') {
        $cells = ($l.Trim('|') -split '\|').ForEach({ $_.Trim() })
        $raw = $cells[-1]
        $state = switch -Regex ($raw) {
            '^PASS \(real' { 'PASS (real)'; break }
            '^PASS \((unitário|mock)' { 'PASS (unitário)'; break }
            '^DESVIO ACEITO \(simulação' { 'DESVIO ACEITO (simulação)'; break }
            '^DESVIO ACEITO \(usuário' { 'DESVIO ACEITO (usuário)'; break }
            '^PENDENTE' { 'PENDENTE'; break }
            '^RETIRADO' { 'RETIRADO'; break }
            default { $null }
        }
        [pscustomobject]@{ Id = $cells[0]; Evidence = $cells[3]; Raw = $cells[-1]; State = $state }
    }
}
$rows = @($rows)
if ($rows.Count -ne 53) { Fail "esperados 53 IDs na matriz, achados $($rows.Count)" }
foreach ($d in @($rows | Group-Object Id | Where-Object Count -gt 1)) { Fail "ID duplicado: $($d.Name)" }
foreach ($r in $rows) {
    if (-not $r.State) { Fail "$($r.Id): estado inválido '$($r.Raw)'"; continue }
    if ($r.State -eq 'PENDENTE') { Fail "$($r.Id): PENDENTE sem decisão" }
    if ([string]::IsNullOrWhiteSpace($r.Evidence) -or $r.Evidence -eq '—') { Fail "$($r.Id): sem evidência/justificativa" }
    if (($r.Id -in $retired) -ne ($r.State -eq 'RETIRADO')) { Fail "$($r.Id): RETIRADO só para os IDs retirados por decisão registrada" }
    if ($r.State -eq 'DESVIO ACEITO (usuário)' -and $r.Id -notin $userDeviations) { Fail "$($r.Id): desvio do usuário fora da lista decidida" }
    if ($r.State -in 'RETIRADO', 'DESVIO ACEITO (usuário)' -and $r.Evidence -notmatch '[Dd]ecis|[Rr]etirad|aceit') { Fail "$($r.Id): $($r.State) sem referência à decisão" }
    if ($r.State -eq 'DESVIO ACEITO (simulação)' -and $r.Id -notin $simulations) { Fail "$($r.Id): desvio fora das simulações aceitas" }
    foreach ($m in [regex]::Matches($r.Evidence, '\]\((evidence/[^)#\s]+)\)')) {
        $p = Join-Path (Split-Path $matrix) $m.Groups[1].Value
        if (!(Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -eq 0) { Fail "$($r.Id): evidência ausente/vazia $($m.Groups[1].Value)" }
    }
}
$counts = $rows | Group-Object State -AsHashTable -AsString
$c = [ordered]@{}
foreach ($k in $labels.Keys) {
    $n = if ($counts -and $counts.ContainsKey($k)) { @($counts[$k]).Count } else { 0 }
    $c[$k] = $n
    if ($text -notmatch ('\| ' + [regex]::Escape($labels[$k]) + ' \| ' + $n + ' \|')) { Fail "resumo diverge para $k (matriz: $n)" }
}
$progress = Get-Content -Raw -LiteralPath (Join-Path $repo 'PROGRESS.md') -Encoding UTF8
foreach ($suffix in @('01a', '01b') + (2..12 | ForEach-Object { '{0:d2}' -f $_ })) {
    $id = "F6-T$suffix"
    if ($progress -notmatch ('(?m)^\| \[x\] \| ' + $id + ' \|')) { Fail "$id não está [x] em PROGRESS.md" }
}
Write-Host ("F6-GATE ids={0} " -f $rows.Count + (($c.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' '))
if ($errors.Count) { $errors | ForEach-Object { Write-Host "ERRO: $_" }; Write-Host 'F6-GATE INCONSISTENTE'; exit 1 }
Write-Host 'F6-GATE matriz consistente (a aprovação da fase é decisão registrada à parte)'
exit 0
