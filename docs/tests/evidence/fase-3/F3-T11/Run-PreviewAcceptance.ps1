[CmdletBinding()]
param(
    [string]$Repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\..')).Path,
    [Parameter(Mandatory)][string]$EvidencePath,
    [Parameter(Mandatory)][ValidateSet('AT307','AT314')][string]$Criterion
)
$ErrorActionPreference = 'Stop'
$Repo = [IO.Path]::GetFullPath($Repo)
. (Join-Path $PSScriptRoot 'F3T11Keyboard.ps1')
. (Join-Path $PSScriptRoot 'F3T11SyntheticRuntime.ps1')
. (Join-Path $PSScriptRoot '..\F3-T09\Cdp.ps1')

$started = [DateTime]::UtcNow
$report = [ordered]@{
    schema='F3T11-acceptance-v1'; criterion=$Criterion; startedUtc=$started.ToString('o')
    finishedUtc=$null; stage='setup'; overall='FAIL'; failureCode='SETUP_FAILED'
    cleanupFailureCode='NONE'; cleanupConfirmed=$false
    fixtureSha256=$null; desktopSha256=$null
    F3T11ProfileProof=[ordered]@{tauriProfileVerified=$false; webViewProfileVerified=$false; loopbackCdpOwned=$false}
    AT307=[ordered]@{status='FAIL'; failureCode='NOT_RUN'; checks=0; passed=0; cases=@(); failureSamples=@(); restoredState=$false; maxColorError=0; maxBorderError=0}
    AT314=[ordered]@{status='FAIL'; failureCode='NOT_RUN'; checks=0; passed=0; keys=@(); rotationGolden=$null; focusProof=$null; focusChecks=@(); tabGuardRefused=$false; escapeFailureSample=$null; maxColorError=0; maxBorderError=0}
}
$script:report = $report
$script:currentStage = 'setup'
$script:verifySucceeded = $false
$script:activeCriterion = $report.criterion
. (Join-Path $PSScriptRoot 'F3T11AcceptanceChecks.ps1')
$fixture = Join-Path $Repo 'fixtures\pattern1080.h264'
if (Test-Path -LiteralPath $fixture) {
    $report.fixtureSha256 = (Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash
}

$script:activeCriterion = $report.criterion
try {
    $verify = {
        param($desktop,$hwnd)
        try {
        $script:activeCriterion=$report.criterion
        Set-F3T11Stage 'desktop-hash'
        $process = Get-Process -Id $desktop.Id -ErrorAction Stop
        $report.desktopSha256 = (Get-FileHash -LiteralPath $process.Path -Algorithm SHA256).Hash
        Set-F3T11Stage 'profile-proof'
        $proof = $desktop.F3T11ProfileProof
        foreach ($name in @('tauriProfileVerified','webViewProfileVerified','loopbackCdpOwned')) {
            $value = $proof.$name
            if ($value -isnot [bool]) { throw 'PROFILE_PROOF_INVALID' }
            $report.F3T11ProfileProof[$name] = $value
            if (-not $value) { throw 'PROFILE_PROOF_INVALID' }
        }
        Set-F3T11Stage 'hwnd-root'
        if ([IntPtr]$hwnd -eq [IntPtr]::Zero) { throw 'OWNED_HWND_INVALID' }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$hwnd)
        if (!$root -or $root.Current.ProcessId -ne $process.Id) { throw 'OWNED_HWND_INVALID' }
        Set-F3T11Stage 'golden-install'
        $golden = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'F3T11Golden.js'))
        [void](Invoke-PreviewJS ($golden + "`n;true"))
        $mirrorNames=@('Espelhar','Mirror'); $rotateNames=@('Girar 90°','Rotate 90°')
        if ($report.criterion -eq 'AT307') {
        $script:activeCriterion='AT307'
        $toolbarNames=@('Barra de ferramentas da prévia','Preview toolbar')
        Set-F3T11Stage 'toolbar-find'
        $toolbar=Get-F3T11Element $root $toolbarNames
        if ($toolbar.Current.ControlType -ne [System.Windows.Automation.ControlType]::Group) {
            throw 'UIA_PREVIEW_TOOLBAR_NOT_GROUP'
        }
        # Assert each new rotation before changing mirror; then observe each mirror state.
        $currentMirror=$false
        foreach ($rotation in @(0,90,180,270)) {
            Set-F3T11Stage 'at307-golden'
            Wait-F3T11Golden $rotation $currentMirror
            $alternateMirror = -not $currentMirror
            Set-F3T11Stage 'at307-mirror-button'
            try {
                Set-F3T11Stage 'at307-mirror-property'
                Invoke-F3T11Button $toolbar $mirrorNames $hwnd $process.Id -Action Toggle
            } catch {
                $code = switch ($_.Exception.Message) {
                    'UIA_BUTTON_NOT_UNIQUE' { Set-F3T11Stage 'at307-mirror-button'; 'AT307_MIRROR_BUTTON_NOT_FOUND' }
                    'UIA_BUTTON_PROPERTY_FAILED' { Set-F3T11Stage 'at307-mirror-property'; 'AT307_MIRROR_BUTTON_PROPERTY_FAILED' }
                    'UIA_ACTION_PATTERN_UNSUPPORTED' { Set-F3T11Stage 'at307-mirror-pattern'; 'AT307_MIRROR_PATTERN_UNSUPPORTED' }
                    default { Set-F3T11Stage 'at307-mirror-execute'; 'AT307_MIRROR_EXECUTION_FAILED' }
                }
                throw $code
            }
            $currentMirror=$alternateMirror
            Set-F3T11Stage 'at307-golden'
            Wait-F3T11Golden $rotation $currentMirror
            if ($rotation -lt 270) {
                Set-F3T11Stage 'at307-rotate-action'
                Invoke-F3T11Button $toolbar $rotateNames $hwnd $process.Id
            }
        }
        if ($currentMirror) {
            Set-F3T11Stage 'at307-restore-action'
            Invoke-F3T11Button $toolbar $mirrorNames $hwnd $process.Id -Action Toggle
            $currentMirror=$false
        }
        Set-F3T11Stage 'at307-restore-action'
        Invoke-F3T11Button $toolbar $rotateNames $hwnd $process.Id
        Set-F3T11Stage 'at307-restore'
        Wait-F3T11Golden 0 $false
        $report.AT307.restoredState=$true
        if ($report.AT307.checks -ne 9 -or $report.AT307.passed -ne 9 -or
            $report.AT307.cases.Count -ne 9 -or -not $report.AT307.restoredState) {
            throw 'AT307_ACCEPTANCE_GATE_FAILED'
        }
        $report.AT307.status='PASS'; $report.AT307.failureCode='NONE'
        $script:verifySucceeded=$true
        } else {
        $script:activeCriterion='AT314'
        Set-F3T11Stage 'at314-webview-focus'
        [void](Confirm-F3T11WebViewFocus $hwnd $process.Id)
        $fillsWindow = {
            Set-F3T11Stage 'at314-fullscreen'
            $ok=$false
            try { [void](Wait-PreviewJS "(()=>{const p=document.querySelector('[data-testid=preview]'),b=['[data-testid=panel]','[data-testid=footer]','[data-testid=titlebar]'].some(s=>document.querySelector(s));if(!p)return false;const r=p.getBoundingClientRect();return r.width>=innerWidth-2&&r.height>=innerHeight-2&&!b})()" 3); $ok=$true } catch { }
            $report.AT314.checks++
            if ($ok) {
                $m=Invoke-PreviewJS "(()=>{const r=document.querySelector('[data-testid=preview]').getBoundingClientRect();return {width:Math.round(r.width),height:Math.round(r.height),viewportWidth:innerWidth,viewportHeight:innerHeight}})()"
                $report.AT314.keys += [ordered]@{key='F';verified=$true;rect=$m}
                $report.AT314.passed++
                return $true
            }
            $report.AT314.keys += [ordered]@{key='F';verified=$false}
            return $false
        }
        $chromeRestored = {
            Set-F3T11Stage 'at314-escape'
            $restored = "(()=>{const p=document.querySelector('[data-testid=preview]'),s=['[data-testid=panel]','[data-testid=footer]','[data-testid=titlebar]'];if(!p||!s.every(x=>document.querySelector(x)))return false;const r=p.getBoundingClientRect();return r.width>0&&r.height>0&&r.width<innerWidth-2&&r.height<innerHeight-2})()"
            $ok=$false
            try { [void](Wait-PreviewJS $restored 3); $ok=$true } catch {
                try {
                    $sample=Invoke-PreviewJS "(()=>{const p=document.querySelector('[data-testid=preview]'),r=p&&p.getBoundingClientRect(),d=document;return {titlebar:!!d.querySelector('[data-testid=titlebar]'),panel:!!d.querySelector('[data-testid=panel]'),footer:!!d.querySelector('[data-testid=footer]'),viewportWidth:Math.round(innerWidth),viewportHeight:Math.round(innerHeight),previewWidth:r?Math.round(r.width):0,previewHeight:r?Math.round(r.height):0,tooltip:!!d.querySelector('[role=tooltip]'),documentHasFocus:d.hasFocus()}})()"
                    $report.AT314.escapeFailureSample=[ordered]@{
                        titlebar=[bool]$sample.titlebar; panel=[bool]$sample.panel; footer=[bool]$sample.footer
                        viewportWidth=[int]$sample.viewportWidth; viewportHeight=[int]$sample.viewportHeight
                        previewWidth=[int]$sample.previewWidth; previewHeight=[int]$sample.previewHeight
                        tooltip=[bool]$sample.tooltip; documentHasFocus=[bool]$sample.documentHasFocus
                    }
                } catch {
                    $report.AT314.escapeFailureSample=[ordered]@{
                        titlebar=$false; panel=$false; footer=$false; viewportWidth=0; viewportHeight=0
                        previewWidth=0; previewHeight=0; tooltip=$false; documentHasFocus=$false
                    }
                }
                $report.AT314.keys += [ordered]@{key='Esc';verified=$false}
                $report.AT314.checks++
                return $false
            }
            if ($ok) {
                $m=Invoke-PreviewJS "(()=>{const r=document.querySelector('[data-testid=preview]').getBoundingClientRect();return {width:Math.round(r.width),height:Math.round(r.height),viewportWidth:innerWidth,viewportHeight:innerHeight,chromePresent:['[data-testid=panel]','[data-testid=footer]','[data-testid=titlebar]'].every(s=>!!document.querySelector(s))}})()"
                $report.AT314.keys += [ordered]@{key='Esc';verified=$true;rect=$m}
                $report.AT314.checks++; $report.AT314.passed++
                return $true
            }; return $false
        }
        $mirrorObserver = { param($expected)
            Set-F3T11Stage 'at314-mirror'
            $selector=@'
document.querySelector('[aria-label="Espelhar"],[aria-label="Mirror"]')?.getAttribute('aria-pressed')
'@
            $selector=$selector.Trim()
            if (-not $PSBoundParameters.ContainsKey('expected')) {
                $value=Invoke-PreviewJS $selector
                if ([string]$value -notin @('true','false')) { throw 'MIRROR_ARIA_STATE_INVALID' }
                return [bool]([string]$value -eq 'true')
            }
            $expectation=[bool]$expected
            $query="$selector==='$($expectation.ToString().ToLower())'"
            $ok=$false
            try { [void](Wait-PreviewJS $query 3); $ok=$true } catch { }
            $report.AT314.checks++
            if ($ok) {
                $report.AT314.keys += [ordered]@{key='M';verified=$true;ariaPressed=$expectation}
                $report.AT314.passed++
            } else {
                $report.AT314.keys += [ordered]@{key='M';verified=$false}
            }
            return $ok
        }
        $goldenForKeyboard = {
            Set-F3T11Stage 'at314-rotate'
            $report.AT314.checks++
            try {
                Wait-F3T11Golden 90 $true
                $report.AT314.keys += [ordered]@{key='R';verified=$true;rotation=90;mirror=$true}
                $report.AT314.passed++
                return $true
            } catch {
                $report.AT314.keys += [ordered]@{key='R';verified=$false}
                return $false
            }
        }
        $beforeKey = {
            param($key)
            switch ($key) {
                'M' { Set-F3T11Stage 'at314-mirror'; break }
                'R' { Set-F3T11Stage 'at314-rotate'; break }
                'F' { Set-F3T11Stage 'at314-fullscreen'; break }
                'Esc' { Set-F3T11Stage 'at314-escape'; break }
            }
            Set-F3T11Stage 'at314-foreground'
            try { Assert-F3T11OwnedForeground $hwnd $process.Id }
            catch {
                $report.AT314.focusChecks += [ordered]@{
                    key=$key; ownForeground=$false; documentHasFocus=$false
                    activeTargetValid=$false; activeTargetEditable=$false; activeModal=$false
                }
                throw
            }
            Set-F3T11Stage 'at314-document-focus'
            $focus=Get-F3T11WebViewFocusSnapshot
            $foregroundAfter=$true
            try { Assert-F3T11OwnedForeground $hwnd $process.Id }
            catch { $foregroundAfter=$false }
            $proof=[ordered]@{
                key=$key; ownForeground=$foregroundAfter
                documentHasFocus=[bool]$focus.documentHasFocus
                activeTargetValid=[bool]$focus.activeTargetValid
                activeTargetEditable=[bool]$focus.activeTargetEditable
                activeModal=[bool]$focus.activeModal
            }
            $report.AT314.focusChecks += $proof
            if (-not $foregroundAfter) {
                Set-F3T11Stage 'at314-foreground'
                throw 'OWNED_WINDOW_NOT_FOREGROUND'
            }
            if (-not $proof.documentHasFocus -or -not $proof.activeTargetValid -or
                $proof.activeTargetEditable -or $proof.activeModal) {
                throw 'AT314_WEBVIEW_DOCUMENT_FOCUS_LOST'
            }
        }
        # Keyboard helper toggles M first, then R; expected presentation is 90° + mirrored.
        $keyboard = Test-F3T11Keyboard -Process $process -Hwnd $hwnd `
            -ObserveMirrorPressed $mirrorObserver -AssertRotationGolden $goldenForKeyboard `
            -ObservePreviewFillsWindow $fillsWindow -ObserveChromeRestored $chromeRestored `
            -BeforeInput $beforeKey
        $expectedKeys=@('M','R','F','Esc')
        $actualKeys=@($report.AT314.keys | ForEach-Object { $_.key })
        if ($actualKeys.Count -ne 4 -or @($report.AT314.keys | Where-Object { -not $_.verified }).Count -ne 0 -or
            @($expectedKeys | Where-Object { $_ -notin $actualKeys }).Count -ne 0 -or
            $null -eq $report.AT314.rotationGolden -or -not $report.AT314.rotationGolden.pass) {
            throw 'AT314_ACCEPTANCE_GATE_FAILED'
        }
        $report.AT314.status='PASS'; $report.AT314.failureCode='NONE'
        $script:verifySucceeded=$true
        Set-F3T11Stage 'verify-complete'
        }
        } catch {
            $failure = Get-F3T11FailureCode $script:currentStage
            $report.failureCode=$failure
            $requestedSection = $report.criterion
            $report[$requestedSection].status='FAIL'
            $report[$requestedSection].failureCode=$failure
            $script:verifySucceeded=$false
            Write-Output "VERIFY_FAILURE $failure"
             return
        }
    }
    Set-F3T11Stage 'runtime-launch'
     Invoke-F3T11SyntheticRuntime -Repo $Repo -Verify $verify
    $report.cleanupConfirmed=$true
    $selected = $report[$report.criterion]
    $selectedPassed = $selected.status -eq 'PASS'
    if ($report.criterion -eq 'AT307') {
        $selectedPassed = $selectedPassed -and $selected.checks -eq 9 -and
            $selected.passed -eq 9 -and $selected.restoredState
    } else {
        $selectedPassed = $selectedPassed -and $selected.checks -eq 4 -and
            $selected.passed -eq 4 -and $selected.keys.Count -eq 4 -and
            $null -ne $selected.rotationGolden -and $selected.rotationGolden.pass
    }
    if ($script:verifySucceeded -and $selectedPassed -and $report.cleanupConfirmed) {
        $report.overall='PASS'; $report.failureCode='NONE'
    } else {
        $report[$report.criterion].status='FAIL'
        if ($report[$report.criterion].failureCode -eq 'NOT_RUN' -or
            $report[$report.criterion].failureCode -eq 'NONE') {
            $report[$report.criterion].failureCode='ACCEPTANCE_GATE_FAILED'
            $report.failureCode='ACCEPTANCE_GATE_FAILED'
        }
    }
    if ($report.failureCode -eq 'SETUP_FAILED') {
        $report.failureCode='ACCEPTANCE_OPERATION_FAILED'
    }
} catch {
     if ($report.failureCode -eq 'SETUP_FAILED') {
         $report.failureCode='RUNTIME_OR_CLEANUP_FAILED'
     }
    $report.cleanupFailureCode='RUNTIME_OR_CLEANUP_FAILED'
} finally {
    $report.finishedUtc=[DateTime]::UtcNow.ToString('o')
    $parent=Split-Path -Parent $EvidencePath
    [void][IO.Directory]::CreateDirectory($parent)
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $EvidencePath -Encoding utf8
}
if ($report.overall -ne 'PASS') { throw "F3T11 acceptance failed: $($report.failureCode)" }
Get-Content -LiteralPath $EvidencePath -Raw
