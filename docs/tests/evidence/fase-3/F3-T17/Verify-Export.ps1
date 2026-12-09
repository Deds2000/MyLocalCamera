[CmdletBinding()]
param([string]$Repo)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Repo)) {
    $Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\..')).Path
}
$Repo = [IO.Path]::GetFullPath($Repo)
. (Join-Path $PSScriptRoot '..\F3-T11\F3T11SyntheticRuntime.ps1')
. (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')

$clock = [Diagnostics.Stopwatch]::StartNew()
$tempRoot = Join-Path $env:LOCALAPPDATA ('Temp\opencode\F3T17-export-' + [guid]::NewGuid().ToString('N'))
$tempLease = "$tempRoot.owner"
$docsDir = Join-Path $tempRoot 'docs'
$target = Join-Path $docsDir 'perf\fase-3.md'
$sentinel = '# Preserved manual content - F3-T17 verification'
$cleanupConfirmed = $false
$tempOwned = $false
$leaseOwned = $false
$previousDocsDir = $env:LOCALCAMERA_DOCS_DIR
function Stage([string]$Name) {
    if ($Name -notmatch '^[a-z0-9-]{1,48}$' -or $clock.Elapsed.TotalSeconds -ge 270) {
        throw 'F3T17_VERIFY_STAGE_OR_DEADLINE'
    }
    Write-Host "STAGE $Name"
}
function Click-Tab([string[]]$Names) {
    $namesJson = ConvertTo-Json -Compress -InputObject @($Names)
    $rect = Invoke-PreviewJS @"
(()=>{const names=$namesJson;const e=[...document.querySelectorAll('[role=tab]')].find(x=>names.includes(x.textContent.trim())||names.includes(x.getAttribute('aria-label')));if(!e)return null;const r=e.getBoundingClientRect(),h=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);if(!h||!(h===e||e.contains(h)))return null;return {x:r.x+r.width/2,y:r.y+r.height/2}})()
"@
    if (!$rect -or $rect.x -le 0 -or $rect.y -le 0) { throw 'F3T17_SETTINGS_TAB_HIT_TEST_FAILED' }
    [void](Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{type='mousePressed';x=[double]$rect.x;y=[double]$rect.y;button='left';clickCount=1})
    [void](Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{type='mouseReleased';x=[double]$rect.x;y=[double]$rect.y;button='left';clickCount=1})
    [void](Wait-PreviewJS "(()=>{const e=[...document.querySelectorAll('[role=tab]')].find(x=>['Ajustes','Settings'].includes(x.textContent.trim())||['Ajustes','Settings'].includes(x.getAttribute('aria-label')));return !!e&&e.getAttribute('aria-selected')==='true'&&!!document.querySelector('[data-testid=settings-tab]')})()" 8)
}
function Click-Export {
    $rect = Invoke-PreviewJS @'
(()=>{const root=document.querySelector('[data-testid=settings-tab]');const e=root&&[...root.querySelectorAll('button')].find(x=>['Exportar diagnóstico','Export diagnostics'].includes(x.getAttribute('aria-label')));if(!e||e.disabled)return null;const r=e.getBoundingClientRect(),h=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);if(!h||!(h===e||e.contains(h)))return null;return {x:r.x+r.width/2,y:r.y+r.height/2}})()
'@
    if (!$rect -or $rect.x -le 0 -or $rect.y -le 0) { throw 'F3T17_EXPORT_BUTTON_HIT_TEST_FAILED' }
    [void](Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{type='mousePressed';x=[double]$rect.x;y=[double]$rect.y;button='left';clickCount=1})
    [void](Invoke-PreviewCdp 'Input.dispatchMouseEvent' @{type='mouseReleased';x=[double]$rect.x;y=[double]$rect.y;button='left';clickCount=1})
}
function Arm-StatusObserver {
    Invoke-PreviewJS @'
(()=>{const root=document.querySelector('[data-testid=settings-tab]');if(!root)return false;window.__f3t17StatusVersion=0;if(window.__f3t17StatusObserver)window.__f3t17StatusObserver.disconnect();window.__f3t17StatusObserver=new MutationObserver(records=>{if(records.some(r=>{const has=n=>n.nodeType===1&&(n.matches?.('[role=status]')||n.querySelector?.('[role=status]'));return r.target.closest?.('[role=status]')||[...r.addedNodes,...r.removedNodes].some(has)}))window.__f3t17StatusVersion++});window.__f3t17StatusObserver.observe(root,{subtree:true,childList:true,characterData:true});return true})()
'@
}
function Wait-Export([string]$Before,[string]$Needle) {
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    do {
        $status = Invoke-PreviewJS @'
(()=>{const r=document.querySelector('[data-testid=settings-tab] [role=status]');return {version:window.__f3t17StatusVersion||0,text:r?.textContent||''}})()
'@
        if ([int]$status.version -gt 0 -and $status.text.Contains('fase-3.md')) {
            if (!(Test-Path -LiteralPath $target -PathType Leaf)) { throw 'F3T17_EXPORT_TARGET_MISSING' }
            $content = [IO.File]::ReadAllText($target)
            if ($content -cne $Before -and $content.Contains($Needle)) { return $content }
        }
        Start-Sleep -Milliseconds 150
    } while ($deadline.Elapsed.TotalSeconds -lt 10)
    throw 'F3T17_EXPORT_SUCCESS_OR_CONTENT_CHANGE_NOT_OBSERVED'
}
try {
    Stage 'prepare-private-docs'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $tempRoot))
    $leaseStream = [IO.File]::Open($tempLease,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    $leaseStream.Dispose()
    $leaseOwned = $true
    if (Test-Path -LiteralPath $tempRoot) { throw 'F3T17_TEMP_ROOT_COLLISION' }
    $rootInfo = [IO.Directory]::CreateDirectory($tempRoot)
    if ($rootInfo.FullName -cne [IO.Path]::GetFullPath($tempRoot) -or
        @(Get-ChildItem -LiteralPath $tempRoot -Force).Count -ne 0) { throw 'F3T17_TEMP_ROOT_COLLISION' }
    $owner = Join-Path $tempRoot '.f3t17-owner'
    $ownerStream = [IO.File]::Open($owner,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    $ownerStream.Dispose()
    $tempOwned = $true
    [void][IO.Directory]::CreateDirectory($docsDir)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    [IO.File]::WriteAllText($target, "$sentinel`r`n", [Text.UTF8Encoding]::new($false))
    $env:LOCALCAMERA_DOCS_DIR = $docsDir
    $verify = {
        param($desktop,$hwnd)
        Stage 'owned-desktop-ready'
        if (!$desktop -or $desktop.HasExited -or [IntPtr]$hwnd -eq [IntPtr]::Zero) {
            throw 'F3T17_DESKTOP_OWNERSHIP_INVALID'
        }
        $proof = $desktop.F3T11ProfileProof
        if (!$proof.tauriProfileVerified -or !$proof.webViewProfileVerified -or !$proof.loopbackCdpOwned) {
            throw 'F3T17_PRIVATE_RUNTIME_PROOF_MISSING'
        }
        Stage 'select-settings'
        Click-Tab @('Ajustes','Settings')
        Stage 'export-first'
        $beforeFirst = [IO.File]::ReadAllText($target)
        [void](Arm-StatusObserver)
        Click-Export
        $first = Wait-Export $beforeFirst '## F3-T17 — snapshot de métricas locais'
        if (!$first.Contains($sentinel) -or
            ([regex]::Matches($first,[regex]::Escape('<!-- BEGIN F3-T17 runtime snapshot -->')).Count -ne 1) -or
            ([regex]::Matches($first,[regex]::Escape('<!-- END F3-T17 runtime snapshot -->')).Count -ne 1)) {
            throw 'F3T17_FIRST_EXPORT_CONTENT_INVALID'
        }
        $manualBefore = $first.Substring(0,$first.IndexOf('<!-- BEGIN F3-T17 runtime snapshot -->'))
        $artificial = '<!-- F3T17_REPLACEMENT_PROBE_7c91e4 -->'
        $first = $first.Replace('<!-- BEGIN F3-T17 runtime snapshot -->', "<!-- BEGIN F3-T17 runtime snapshot -->`r`n$artificial")
        [IO.File]::WriteAllText($target,$first,[Text.UTF8Encoding]::new($false))
        Stage 'export-replacement'
        [void](Arm-StatusObserver)
        Click-Export
        $second = Wait-Export $first '## F3-T17 — snapshot de métricas locais'
        if (!$second.Contains($sentinel) -or
            $second.Contains($artificial) -or
            !$second.StartsWith($manualBefore,[StringComparison]::Ordinal) -or
            ([regex]::Matches($second,[regex]::Escape('<!-- BEGIN F3-T17 runtime snapshot -->')).Count -ne 1) -or
            ([regex]::Matches($second,[regex]::Escape('<!-- END F3-T17 runtime snapshot -->')).Count -ne 1)) {
            throw 'F3T17_REPLACEMENT_CONTENT_INVALID'
        }
        $files = @(Get-ChildItem -LiteralPath $docsDir -File -Recurse -Force)
        if ($files.Count -ne 1 -or $files[0].FullName -cne $target) { throw 'F3T17_OUTPUT_OUTSIDE_EXPECTED_FILE' }
        Write-Output ("F3T17 desktop-build-sha256={0}" -f $desktop.F3T11Sha256)
        Stage 'export-content-confirmed'
    }
    Stage 'owned-runtime'
    Invoke-F3T11Runtime -Repo $Repo -Verify $verify
    Stage 'runtime-cleanup-confirmed'
} finally {
    if ($null -eq $previousDocsDir) {
        Remove-Item Env:\LOCALCAMERA_DOCS_DIR -ErrorAction SilentlyContinue
    } else {
        $env:LOCALCAMERA_DOCS_DIR = $previousDocsDir
    }
    if ($tempOwned -and (Test-Path -LiteralPath $tempRoot) -and
        (Test-Path -LiteralPath (Join-Path $tempRoot '.f3t17-owner') -PathType Leaf)) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction Stop
    }
    $cleanupConfirmed = (!$tempOwned -or !(Test-Path -LiteralPath $tempRoot)) -and
        (($null -eq $previousDocsDir -and [string]::IsNullOrEmpty($env:LOCALCAMERA_DOCS_DIR)) -or
        ($env:LOCALCAMERA_DOCS_DIR -ceq $previousDocsDir))
    if ($leaseOwned -and (Test-Path -LiteralPath $tempLease)) {
        Remove-Item -LiteralPath $tempLease -Force -ErrorAction Stop
    }
    if (!$cleanupConfirmed) { throw 'F3T17_TEMP_CLEANUP_UNCONFIRMED' }
    Write-Host 'STAGE temp-cleanup-confirmed'
}
