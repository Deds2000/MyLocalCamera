$ErrorActionPreference = 'Stop'
$checker = Join-Path $PSScriptRoot 'fase-3-readiness.ps1'
$root = Join-Path $env:LOCALAPPDATA ("Temp/opencode/fase-3-readiness-tests-" + [guid]::NewGuid())
$passed = 0

function Set-Fixture {
    param([string]$Software = 'x', [string]$Hardware = '!')
    @(
        "| [$Hardware] | F3-T07 | GPU | - | card |",
        "| [$Software] | F3-T07-SW | software | - | card |",
        '| [x] | F3-T14c | catalog | - | card |',
        '| [x] | F3-T17 | metrics | - | card |'
    ) | Set-Content -LiteralPath (Join-Path $root 'PROGRESS.md')
    '**Depende de:** F3-T07-SW' | Set-Content -LiteralPath (
        Join-Path $root 'docs/tasks/fase-3/F3-T08.md'
    )
    @'
#[test]
#[ignore = "IT-3.04 blocked GPU; explicit invocation only"]
fn it_3_04_hardware_and_software_luma_match() {}
'@ | Set-Content -LiteralPath (Join-Path $root 'desktop/src-tauri/tests/decode.rs')
}

function Assert-Result {
    param([string]$Name, [string]$Mode, [int]$Expected, [string]$Message)
    $output = & pwsh -NoProfile -File $checker -RepositoryRoot $root -Mode $Mode 2>&1
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne $Expected -or ($output -join "`n") -notlike "*$Message*") {
        throw "$Name failed: exit=$exitCode; $($output -join ' ')"
    }
    $script:passed++
    Write-Output "PASS $Name"
}

try {
    foreach ($directory in @(
        'desktop/src-tauri/tests', 'docs/tasks/fase-3', 'docs/tests', 'docs/perf'
    )) {
        New-Item -ItemType Directory -Path (Join-Path $root $directory) -Force | Out-Null
    }
    foreach ($file in @('docs/tests/fase-3.md', 'docs/perf/fase-3.md', 'docs/composition.md')) {
        'fixture only' | Set-Content -LiteralPath (Join-Path $root $file)
    }

    Set-Fixture
    Assert-Result 'software unblocks development' Development 0 'READY'
    Assert-Result 'GPU still blocks gate' Release 1 'F3-T07 is not complete'

    '| [x] | F3-T07 | duplicate must not mask blocked GPU | - | card |' |
        Add-Content -LiteralPath (Join-Path $root 'PROGRESS.md')
    Assert-Result 'duplicate cannot mask blocked GPU' Release 1 'Duplicate task ID'

    Set-Fixture -Hardware x
    Assert-Result 'complete prerequisites allow gate audit' Release 0 'READY'
    Remove-Item -LiteralPath (Join-Path $root 'docs/perf/fase-3.md')
    Assert-Result 'missing report blocks gate audit' Release 1 'Required gate artifact is missing'

    Set-Fixture -Software '~'
    Assert-Result 'incomplete software blocks development' Development 1 'F3-T07-SW is not complete'

    Set-Fixture
    '**Depende de:** F3-T07' | Set-Content -LiteralPath (
        Join-Path $root 'docs/tasks/fase-3/F3-T08.md'
    )
    Assert-Result 'legacy dependency is rejected' Development 1 'must depend on'

    Set-Fixture
    '#[test] fn it_3_04_hardware_and_software_luma_match() {}' | Set-Content -LiteralPath (
        Join-Path $root 'desktop/src-tauri/tests/decode.rs'
    )
    Assert-Result 'incidental GPU execution is rejected' Development 1 'must remain explicit opt-in'
    Write-Output "$passed readiness checks passed; no GPU or application test was run."
} finally {
    if (Test-Path -LiteralPath $root) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
