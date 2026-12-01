function Set-F3T11Stage([string]$Name) {
    $script:currentStage=$Name
    $script:report.stage=$Name
    Write-Host "STAGE $Name"
}
function Get-F3T11FailureCode([string]$Name) {
    switch ($Name) {
        'profile-proof' { 'PROFILE_PROOF_INVALID' }
        'desktop-hash' { 'DESKTOP_HASH_UNAVAILABLE' }
        'hwnd-root' { 'OWNED_HWND_INVALID' }
        'golden-install' { 'GOLDEN_OBSERVER_INSTALL_FAILED' }
        'toolbar-find' { 'UIA_TOOLBAR_NOT_FOUND' }
        'toolbar-focus-314' { 'AT314_UIA_FOCUS_FAILED' }
        'at314-foreground' { 'AT314_FOREGROUND_NOT_OWNED' }
        'at314-toolbar-find' { 'AT314_TOOLBAR_NOT_FOUND' }
        'at314-button-find' { 'AT314_BUTTON_NOT_FOUND' }
        'at314-button-focusability' { 'AT314_BUTTON_NOT_FOCUSABLE' }
        'at314-keyboard-focus' { 'AT314_KEYBOARD_FOCUS_NOT_REACHED' }
        'at314-webview-focus' { 'AT314_WEBVIEW_FOCUS_NOT_CONFIRMED' }
        'at314-native-gui-focus' { 'AT314_NATIVE_GUI_FOCUS_NOT_PROVEN' }
        'at314-tab-guard' { 'AT314_TAB_NATIVE_GUARD_REFUSED' }
        'at314-tab-focus' { 'AT314_WEBVIEW_FOCUS_NOT_CONFIRMED' }
        'at314-document-focus' { 'AT314_WEBVIEW_DOCUMENT_FOCUS_LOST' }
        'at307-golden' { 'AT307_GOLDEN_ASSERTION_FAILED' }
        'at307-restore' { 'AT307_RESTORE_ASSERTION_FAILED' }
        'at307-mirror-action' { 'AT307_MIRROR_ACTION_FAILED' }
        'at307-mirror-button' { 'AT307_MIRROR_BUTTON_NOT_FOUND' }
        'at307-mirror-property' { 'AT307_MIRROR_BUTTON_PROPERTY_FAILED' }
        'at307-mirror-pattern' { 'AT307_MIRROR_PATTERN_UNSUPPORTED' }
        'at307-mirror-execute' { 'AT307_MIRROR_EXECUTION_FAILED' }
        'at307-rotate-action' { 'AT307_ROTATE_ACTION_FAILED' }
        'at307-restore-action' { 'AT307_RESTORE_ACTION_FAILED' }
        'at314-mirror' { 'AT314_MIRROR_ASSERTION_FAILED' }
        'at314-rotate' { 'AT314_ROTATION_ASSERTION_FAILED' }
        'at314-fullscreen' { 'AT314_FULLSCREEN_ASSERTION_FAILED' }
        'at314-escape' { 'AT314_ESCAPE_ASSERTION_FAILED' }
        default { 'ACCEPTANCE_OPERATION_FAILED' }
    }
}
function Get-F3T11Element($Root, [string[]]$Names) {
    foreach ($name in $Names) {
        $condition = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::NameProperty,$name)
        $element = $Root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$condition)
        if ($element) { return $element }
    }
    throw 'UIA_CONTROL_NOT_FOUND'
}
function Assert-F3T11OwnedWindow([IntPtr]$Hwnd, [int]$ProcessId) {
    $owner = [uint32]0
    [void][F3T11KeyboardNative]::GetWindowThreadProcessId($Hwnd,[ref]$owner)
    if ($Hwnd -eq [IntPtr]::Zero -or $owner -ne $ProcessId) { throw 'OWNED_WINDOW_INVALID' }
}
function Assert-F3T11OwnedForeground([IntPtr]$Hwnd, [int]$ProcessId) {
    Assert-F3T11OwnedWindow $Hwnd $ProcessId
    if ([F3T11KeyboardNative]::GetForegroundWindow() -ne $Hwnd) { throw 'OWNED_WINDOW_NOT_FOREGROUND' }
}
function Invoke-F3T11Button($Root, [string[]]$Names, [IntPtr]$Hwnd, [int]$ProcessId,
    [ValidateSet('Invoke','Toggle')][string]$Action='Invoke') {
    Assert-F3T11OwnedWindow $Hwnd $ProcessId
    $matches = [Collections.Generic.List[object]]::new()
    foreach ($name in $Names) {
        $condition = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::NameProperty,$name)
        foreach ($found in $Root.FindAll([System.Windows.Automation.TreeScope]::Descendants,$condition)) {
            if ($found.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button) {
                $matches.Add($found)
            }
        }
    }
    if ($matches.Count -ne 1) { throw 'UIA_BUTTON_NOT_UNIQUE' }
    $button=$matches[0]
    try {
        if (-not $button.Current.IsEnabled) { throw 'DISABLED' }
    } catch { throw 'UIA_BUTTON_PROPERTY_FAILED' }
    $pattern=$null
    $automationPattern = if ($Action -eq 'Toggle') {
        [System.Windows.Automation.TogglePattern]::Pattern
    } else { [System.Windows.Automation.InvokePattern]::Pattern }
    if (-not $button.TryGetCurrentPattern($automationPattern,[ref]$pattern)) {
        throw 'UIA_ACTION_PATTERN_UNSUPPORTED'
    }
    try {
        if ($Action -eq 'Toggle') { $pattern.Toggle() }
        else { $pattern.Invoke() }
    } catch { throw 'UIA_ACTION_EXECUTION_FAILED' }
}
function Get-F3T11WebViewFocusSnapshot {
    Invoke-PreviewJS @'
(() => {
  const active = document.activeElement;
  const editable = !!active && (active.isContentEditable ||
    /^(INPUT|TEXTAREA|SELECT)$/.test(active.tagName));
  const modal = [...document.querySelectorAll('[role="dialog"],[role="alertdialog"],[aria-modal="true"]')]
    .some((element) => !element.hidden && element.getAttribute('aria-hidden') !== 'true' &&
      element.getClientRects().length > 0 &&
      getComputedStyle(element).visibility !== 'hidden' &&
      Number(getComputedStyle(element).opacity) > 0);
  return {
    documentHasFocus: document.hasFocus(),
    activeTargetValid: active instanceof HTMLElement && active.ownerDocument === document,
    activeTargetEditable: editable,
    activeModal: modal
  };
})()
'@
}
function Confirm-F3T11WebViewFocus([IntPtr]$Hwnd, [int]$ProcessId) {
    Set-F3T11Stage 'at314-foreground'
    try { Assert-F3T11OwnedForeground $Hwnd $ProcessId }
    catch {
        $script:report.AT314.focusProof=[ordered]@{
            documentHasFocus=$false; activeTargetValid=$false; activeTargetEditable=$false
            activeModal=$false; ownForeground=$false
        }
        throw
    }
    Set-F3T11Stage 'at314-webview-focus'
    $snapshot=Get-F3T11WebViewFocusSnapshot
    Assert-F3T11OwnedForeground $Hwnd $ProcessId
    $nativeFocusOwn=[F3T11KeyboardNative]::HasOwnedGuiFocus($Hwnd,[uint32]$ProcessId)
    $tabAttempts=0
    $tabChecks=@()
    $targetSafe=$snapshot.activeTargetValid -and -not $snapshot.activeTargetEditable -and -not $snapshot.activeModal
    if (-not $snapshot.documentHasFocus -and $targetSafe -and $nativeFocusOwn) {
        for ($i=0; $i -lt 2 -and -not $snapshot.documentHasFocus; $i++) {
            Set-F3T11Stage 'at314-tab-focus'
            Assert-F3T11OwnedForeground $Hwnd $ProcessId
            if (-not [F3T11KeyboardNative]::HasOwnedGuiFocus($Hwnd,[uint32]$ProcessId)) {
                $nativeFocusOwn=$false
                break
            }
            $tabResult=[F3T11KeyboardNative]::SendOwnedTab($Hwnd,[uint32]$ProcessId)
            if ($tabResult -ne 2) {
                $nativeFocusOwn=($tabResult -ne 0)
                $script:report.AT314.tabGuardRefused=$true
                break
            }
            $tabAttempts++
            Assert-F3T11OwnedForeground $Hwnd $ProcessId
            try {
                [void](Wait-PreviewJS "(()=>{const a=document.activeElement;return document.hasFocus()&&a instanceof HTMLElement&&!a.isContentEditable&&!/^(INPUT|TEXTAREA|SELECT)$/.test(a.tagName)&&!['[role=dialog]','[role=alertdialog]','[aria-modal=true]'].some(s=>[...document.querySelectorAll(s)].some(e=>!e.hidden&&e.getAttribute('aria-hidden')!=='true'&&e.getClientRects().length&&getComputedStyle(e).visibility!=='hidden'&&Number(getComputedStyle(e).opacity)>0))})()" 2)
            } catch { }
            $snapshot=Get-F3T11WebViewFocusSnapshot
            Assert-F3T11OwnedForeground $Hwnd $ProcessId
            $targetSafe=$snapshot.activeTargetValid -and -not $snapshot.activeTargetEditable -and -not $snapshot.activeModal
            $tabChecks += [ordered]@{
                documentHasFocus=[bool]$snapshot.documentHasFocus
                activeTargetValid=[bool]$snapshot.activeTargetValid
                activeTargetEditable=[bool]$snapshot.activeTargetEditable
                activeModal=[bool]$snapshot.activeModal
                ownForeground=$true
            }
            if (-not $targetSafe) { break }
        }
    }
    $foregroundAfter=$true
    try { Assert-F3T11OwnedForeground $Hwnd $ProcessId }
    catch { $foregroundAfter=$false }
    $proof=[ordered]@{
        documentHasFocus=[bool]$snapshot.documentHasFocus
        activeTargetValid=[bool]$snapshot.activeTargetValid
        activeTargetEditable=[bool]$snapshot.activeTargetEditable
        activeModal=[bool]$snapshot.activeModal
        ownForeground=$foregroundAfter
        nativeFocusOwn=[bool]$nativeFocusOwn
        tabAttempts=$tabAttempts
        tabChecks=$tabChecks
        tabGuardRefused=[bool]$script:report.AT314.tabGuardRefused
    }
    $script:report.AT314.focusProof=$proof
    if (-not $foregroundAfter) {
        Set-F3T11Stage 'at314-foreground'
        throw 'OWNED_WINDOW_NOT_FOREGROUND'
    }
    if ($script:report.AT314.tabGuardRefused) {
        Set-F3T11Stage 'at314-tab-guard'
        throw 'AT314_TAB_NATIVE_GUARD_REFUSED'
    }
    if (-not $snapshot.documentHasFocus -and -not $nativeFocusOwn) {
        Set-F3T11Stage 'at314-native-gui-focus'
        throw 'AT314_NATIVE_GUI_FOCUS_NOT_PROVEN'
    }
    if (-not $proof.documentHasFocus -or -not $proof.activeTargetValid -or
        $proof.activeTargetEditable -or $proof.activeModal) { throw 'AT314_WEBVIEW_FOCUS_NOT_CONFIRMED' }
    return $proof
}
function Get-F3T11GoldenExpression([int]$Rotation, [bool]$Mirror) {
    "(()=>{const c=document.querySelector('[data-testid=preview-image]');if(!c)return null;return window.__lcGoldenObserve(c,$Rotation,$($Mirror.ToString().ToLower()))})()"
}
function Add-F3T11GoldenFailureSample([int]$Rotation, [bool]$Mirror, [string]$Expression) {
    $sample=[ordered]@{
        rotation=$Rotation; mirror=$Mirror; quadrantsPassed=0; quadrantsTotal=4
        classification=@(); edgeCount=0; edgesPassed=0
    }
    try {
        $value=Invoke-PreviewJS $Expression
        $sample.quadrantsPassed=[int]$value.metrics.quadrantsPassed
        $sample.edgeCount=[int]$value.metrics.borders.Count
        $sample.edgesPassed=@($value.metrics.borders | Where-Object pass).Count
        foreach ($item in $value.classification) {
            $expected=if ($item.expected -in @('red','green','blue','yellow')) {$item.expected} else {'other'}
            $observed=if ($item.observed -in @('red','green','blue','yellow')) {$item.observed} else {'other'}
            $err=0
            if ($item.expectedError -is [ValueType] -and [double]::IsFinite([double]$item.expectedError)) {
                $err=[Math]::Min(9999,[Math]::Max(0,[int]$item.expectedError))
            }
            $sample.classification += [ordered]@{
                expected=$expected; observed=$observed; pass=[bool]$item.pass; expectedError=$err
            }
        }
        $sample.edges=@()
        foreach ($edge in $value.metrics.borders) {
            $edgeName=if ($edge.edge -in @('left','right','left-inside','right-inside','left-outside','right-outside')) {$edge.edge} else {'other'}
            $edgeExpected=if ($edge.expected -in @('picture','letterbox')) {$edge.expected} else {'other'}
            $edgeError=0
            if ($edge.blackError -is [ValueType] -and [double]::IsFinite([double]$edge.blackError)) {
                $edgeError=[Math]::Min(9999,[Math]::Max(0,[int]$edge.blackError))
            }
            $sample.edges += [ordered]@{edge=$edgeName;expected=$edgeExpected;pass=[bool]$edge.pass;error=$edgeError}
        }
    } catch { }
    $script:report.AT307.failureSamples += $sample
}
function Wait-F3T11Golden([int]$Rotation, [bool]$Mirror) {
    $expression = Get-F3T11GoldenExpression $Rotation $Mirror
    $passExpression = "(()=>{const r=$expression;return !!r&&r.metrics.pass})()"
    try { [void](Wait-PreviewJS $passExpression 3) }
    catch {
        if ($script:activeCriterion -eq 'AT307') {
            Add-F3T11GoldenFailureSample $Rotation $Mirror $expression
        }
        throw 'GOLDEN_ASSERTION_FAILED'
    }
    $result = Invoke-PreviewJS $expression
    $expectedBorders = if ($Rotation % 180 -eq 0) { 2 } else { 4 }
    if (-not $result.metrics.pass -or $result.classification.Count -ne 4 -or
        $result.metrics.borders.Count -ne $expectedBorders) { throw 'GOLDEN_RESULT_INVALID' }
    if ($script:activeCriterion -eq 'AT307') {
        $script:report.AT307.checks++
        $script:report.AT307.passed++
        $script:report.AT307.cases += [ordered]@{
            rotation=$Rotation; mirror=$Mirror; quadrantsPassed=[int]$result.metrics.quadrantsPassed
            quadrantsTotal=4; distinctColors=[bool]$result.metrics.distinctColors
            bordersPassed=@($result.metrics.borders | Where-Object pass).Count
        }
        foreach ($item in $result.classification) {
            $script:report.AT307.maxColorError=[Math]::Max($script:report.AT307.maxColorError,[int]$item.expectedError)
        }
        foreach ($item in $result.metrics.borders) {
            $script:report.AT307.maxBorderError=[Math]::Max($script:report.AT307.maxBorderError,[int]$item.blackError)
        }
    } else {
        $script:report.AT314.rotationGolden=[ordered]@{
            rotation=$Rotation; mirror=$Mirror; quadrantsPassed=[int]$result.metrics.quadrantsPassed
            quadrantsTotal=4; bordersPassed=@($result.metrics.borders | Where-Object pass).Count
            pass=[bool]$result.metrics.pass
        }
    }
}
