<#
.SYNOPSIS
Separates software development readiness from Fase 3 release prerequisites.
Does not execute tests/GPU or approve a phase.
#>
[CmdletBinding()]
param(
    [ValidateSet('Development', 'Release')][string]$Mode = 'Development',
    [string]$RepositoryRoot = (Join-Path $PSScriptRoot '../..')
)
$ErrorActionPreference = 'Stop'
$problems = [Collections.Generic.List[string]]::new()
$progress = Get-Content -LiteralPath (Join-Path $RepositoryRoot 'PROGRESS.md')
$states = @{}
foreach ($line in $progress) {
    if ($line -match '^\|\s*\[([ x~!])\]\s*\|\s*(F3-[A-Za-z0-9-]+)\s*\|') {
        $id = $Matches[2]
        if ($states.ContainsKey($id)) {
            $problems.Add("Duplicate task ID in PROGRESS.md: $id")
            continue
        }
        $states[$id] = $Matches[1]
    }
}

$required = if ($Mode -eq 'Development') {
    @('F3-T07-SW')
} else {
    @('F3-T07', 'F3-T14c', 'F3-T17')
}
foreach ($id in $required) {
    if ($states[$id] -ne 'x') {
        $problems.Add("$id is not complete; software readiness cannot approve GPU or the gate.")
    }
}

$decoderTests = Get-Content -Raw -LiteralPath (
    Join-Path $RepositoryRoot 'desktop/src-tauri/tests/decode.rs'
)
if ($decoderTests -notmatch '(?s)#\[ignore\s*=\s*"IT-3\.04[^"]*"\]\s*fn it_3_04_hardware_and_software_luma_match') {
    $problems.Add('IT-3.04 must remain explicit opt-in with a documented reason.')
}
$composeCard = Get-Content -Raw -LiteralPath (
    Join-Path $RepositoryRoot 'docs/tasks/fase-3/F3-T08.md'
)
if ($composeCard -notmatch '\*\*Depende de:\*\*\s*F3-T07-SW\b') {
    $problems.Add('F3-T08 must depend on the verified software milestone.')
}

if ($Mode -eq 'Release') {
    foreach ($file in @(
        'docs/tests/fase-3.md',
        'docs/perf/fase-3.md',
        'docs/composition.md'
    )) {
        if (-not (Test-Path -LiteralPath (Join-Path $RepositoryRoot $file) -PathType Leaf)) {
            $problems.Add("Required gate artifact is missing: $file")
        }
    }
}
if ($problems.Count -gt 0) {
    Write-Output "Fase 3 $Mode prerequisites: BLOCKED"
    foreach ($problem in $problems) { Write-Output "- $problem" }
    exit 1
}
Write-Output "Fase 3 $Mode prerequisites: READY"
Write-Output 'This checks prerequisites only; it does not certify GPU, accept deviations or approve the phase.'
exit 0
