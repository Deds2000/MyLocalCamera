function Test-F3T11Disconnect {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$CutOwnedSession,
        [Parameter(Mandatory)][ValidateCount(2,2)][string[]]$ExpectedErrorMessages,
        [Parameter(Mandatory)][hashtable]$Diagnostics
    )

    $clock = [Diagnostics.Stopwatch]::StartNew()
    # Invoke-PreviewCdp has an 8 s per-call deadline; reserve it inside the 50 s check.
    $limitMs = 42000
    $eval = {
        param([string]$Expression)
        if ($clock.ElapsedMilliseconds -ge $limitMs) { throw 'FT304_DEADLINE' }
        Invoke-PreviewJS $Expression
    }
    $installObserver = @'
(()=>{const c=document.querySelector('canvas[data-testid="preview-image"]'),p=CanvasRenderingContext2D.prototype;
 if(!c||window.__f3t11DrawObserver)return false;
 const o={canvas:c,count:0,original:p.drawImage};
 o.wrapped=function(...args){const r=o.original.apply(this,args);
  if(this.canvas===o.canvas&&this.canvas===document.querySelector('canvas[data-testid="preview-image"]'))o.count++;
  return r};
 p.drawImage=o.wrapped;window.__f3t11DrawObserver=o;return true})()
'@
    $uninstallObserver = @'
(()=>{const o=window.__f3t11DrawObserver;if(!o)return false;
 if(CanvasRenderingContext2D.prototype.drawImage===o.wrapped)CanvasRenderingContext2D.prototype.drawImage=o.original;
 delete window.__f3t11DrawObserver;return true})()
'@
    $sample = "(()=>{const c=document.querySelector('canvas[data-testid=`"preview-image`"]'),o=window.__f3t11DrawObserver,w=document.querySelector('[data-testid=preview-reconnecting]'),e=document.querySelector('[data-testid=preview-error]'),m=e?.querySelector('p')?.textContent?.trim()||'';return {ready:!!c&&c.width>0&&c.height>0,frames:o?.count??-1,width:c?.width||0,height:c?.height||0,overlay:!!w,canvas:!!c,sameCanvas:!!c&&o?.canvas===c,error:!!e,errorMessage:m,responsive:true}})()"
    $Diagnostics.readInterrupted = $false
    $Diagnostics.overlayDisappeared = $false
    $Diagnostics.newCanvasObserved = $false
    $Diagnostics.drawCountAdvanced = $false
    $Diagnostics.drawCountChanged = $false
    $Diagnostics.canvasMeasurementsChanged = $false
    $Diagnostics.firstReconnectSample = $null
    $Diagnostics.lastSample = $null
    $Diagnostics.elapsedMs = 0
    $Diagnostics.drawObserverInstalled = $false
    $Diagnostics.drawObserverRemoved = $false
    $readSample = {
        try { $value = & $eval $sample }
        catch {
            $Diagnostics.readInterrupted = $true
            $Diagnostics.elapsedMs = $clock.ElapsedMilliseconds
            $Diagnostics.lastSample = [ordered]@{
                elapsedMs = $clock.ElapsedMilliseconds; overlay = $false; canvas = $false
                sameCanvas = $false; frames = -1; width = -1; height = -1; error = $false
            }
            throw 'FT304_WEBVIEW_READ_INTERRUPTED'
        }
        $Diagnostics.lastSample = [ordered]@{
            elapsedMs = $clock.ElapsedMilliseconds
            overlay = [bool]$value.overlay; canvas = [bool]$value.canvas
            sameCanvas = [bool]$value.sameCanvas; frames = [int]$value.frames
            width = [int]$value.width; height = [int]$value.height; error = [bool]$value.error
        }
        return $value
    }

    $observerAttempted = $false
    try {
    # Observe drawImage synchronously on this WebView and only for the current preview canvas.
    $observerAttempted = $true
    if (-not (& $eval $installObserver)) { throw 'FT304_DRAW_OBSERVER_INSTALL_FAILED' }
    $Diagnostics.drawObserverInstalled = $true

    # Require a live canvas with advancing synchronous draw count before disconnect.
    $before = & $readSample
    if (!$before.ready -or !$before.responsive) { throw 'FT304_PREVIEW_NOT_ACTIVE' }
    $advanceDeadline = [Math]::Min($limitMs, $clock.ElapsedMilliseconds + 4000)
    do {
        Start-Sleep -Milliseconds 200
        $active = & $readSample
        if ($active.frames -gt $before.frames) { break }
    } while ($clock.ElapsedMilliseconds -lt $advanceDeadline)
    if ($active.frames -le $before.frames) { throw 'FT304_DRAW_NOT_ADVANCING' }

    & $CutOwnedSession
    $cutAt = $clock.ElapsedMilliseconds
    $reconnectAt = $null
    $reconnectDeadline = [Math]::Min($limitMs, $cutAt + 10000)
    do {
        $during = & $readSample
        if ($during.overlay) {
            $reconnectAt = $clock.ElapsedMilliseconds
            $Diagnostics.firstReconnectSample = @{} + $Diagnostics.lastSample
            break
        }
        Start-Sleep -Milliseconds 200
    } while ($clock.ElapsedMilliseconds -lt $reconnectDeadline)
    $Diagnostics.overlayDisappeared = !$during.overlay
    $Diagnostics.newCanvasObserved = !$during.sameCanvas
    # Draws are still expected while the cut callback revalidates the live route and PID.
    $Diagnostics.drawCountChanged = $during.frames -lt $active.frames
    $Diagnostics.canvasMeasurementsChanged = $during.width -ne $active.width -or $during.height -ne $active.height
    $Diagnostics.elapsedMs = $clock.ElapsedMilliseconds
    if (!$during.overlay -or !$during.canvas -or !$during.sameCanvas -or
        $during.width -ne $active.width -or $during.height -ne $active.height -or
        $during.frames -lt $active.frames) { throw 'FT304_RECONNECT_CANVAS_NOT_PRESERVED' }

    # Successful CDP evaluation proves WebView responsiveness while this canvas draw count stays frozen.
    $frozenFrames = $during.frames
    $errorDeadline = [Math]::Min($limitMs, $reconnectAt + 36000)
    $errorAt = $null
    do {
        Start-Sleep -Milliseconds 500
        $after = & $readSample
        if ($after.error) { $errorAt = $clock.ElapsedMilliseconds; break }
        $Diagnostics.overlayDisappeared = !$after.overlay
        $Diagnostics.newCanvasObserved = !$after.sameCanvas
        $Diagnostics.drawCountAdvanced = $after.frames -gt $frozenFrames
        $Diagnostics.drawCountChanged = $after.frames -ne $frozenFrames
        $Diagnostics.canvasMeasurementsChanged = $after.width -ne $active.width -or $after.height -ne $active.height
        $Diagnostics.elapsedMs = $clock.ElapsedMilliseconds
        if (!$after.responsive -or !$after.canvas -or !$after.sameCanvas -or !$after.overlay -or
            $after.frames -ne $frozenFrames -or
            $after.width -ne $active.width -or $after.height -ne $active.height) {
            throw 'FT304_RECONNECT_STATE_CHANGED'
        }
    } while ($clock.ElapsedMilliseconds -lt $errorDeadline)
    if (!$after.error) { throw 'FT304_ERROR_NOT_SHOWN' }
    $errorAfterOverlay = $errorAt - $reconnectAt
    if ($errorAfterOverlay -lt 25000 -or $errorAfterOverlay -gt 36000) {
        throw 'FT304_ERROR_OUTSIDE_WINDOW'
    }
    $messageJson = @($ExpectedErrorMessages | ForEach-Object { ConvertTo-Json -Compress -InputObject $_ }) -join ','
    $messageExpression = "(()=>{const e=document.querySelector('[data-testid=preview-error] p')?.textContent?.trim()||'';return [$messageJson].includes(e)})()"
    try { $messageMatch = & $eval $messageExpression }
    catch {
        $Diagnostics.readInterrupted = $true
        $Diagnostics.elapsedMs = $clock.ElapsedMilliseconds
        throw 'FT304_WEBVIEW_READ_INTERRUPTED'
    }
    if (!$messageMatch) { throw 'FT304_ERROR_MESSAGE_MISMATCH' }

    $result = [pscustomobject]@{
        status = 'PASS'
        elapsedMs = $clock.ElapsedMilliseconds
        reconnectAfterCutMs = $reconnectAt - $cutAt
        errorAfterCutMs = $errorAt - $cutAt
        errorAfterOverlayMs = $errorAfterOverlay
        drawCountBefore = [int]$before.frames
         drawCountBeforeCut = [int]$active.frames
        drawCountFrozen = [int]$frozenFrames
        reconnectObserved = [bool]$during.overlay
        canvasRetainedDuringReconnect = [bool]$during.canvas
        dimensionsUnchanged = [bool]($during.width -eq $active.width -and $during.height -eq $active.height)
        webViewResponsive = [bool]$after.responsive
        previewErrorObserved = [bool]$after.error
        localizedConnectionLostMessage = [bool]$messageMatch
    }
    $Diagnostics.elapsedMs = $clock.ElapsedMilliseconds
    $Diagnostics.result = $result
    return $result
    } finally {
        if ($observerAttempted) {
            try {
                $Diagnostics.drawObserverRemoved = [bool](& $eval $uninstallObserver)
            } catch { $Diagnostics.drawObserverRemoved = $false }
            # If CDP has already failed, the owned runtime's private WebView profile dies with its desktop.
        }
    }
}

function Get-PackageProcessId([string]$Package) {
    $r = Invoke-Lt302AdbPrivate -Arguments @('-s',$phone.Serial,'shell','pidof',$Package) `
        -AllowedExitCodes @(0,1) -IncludeExitCode -TimeoutSeconds 8
    if ($r.ExitCode -eq 1) {
        if (![string]::IsNullOrWhiteSpace($r.Output)) { throw 'FT304_PACKAGE_PID_INVALID' }
        return $null
    }
    $text = ([string]$r.Output).Trim()
    $pidValue = 0
    if ($text -notmatch '^[1-9][0-9]{0,9}$' -or
        ![int]::TryParse($text,[ref]$pidValue) -or $pidValue -le 0) {
        throw 'FT304_PACKAGE_PID_AMBIGUOUS'
    }
    return $pidValue
}
function Get-InstalledPackageSha256([string]$Package) {
    $pathResult = Invoke-Lt302AdbPrivate -Arguments @(
        '-s',$phone.Serial,'shell','pm','path',$Package
    ) -IncludeExitCode -TimeoutSeconds 8
    if ($pathResult.ExitCode -ne 0) { throw 'FT304_INSTALLED_APK_PATH_UNAVAILABLE' }
    $lines = @(([string]$pathResult.Output -split "`r?`n") | Where-Object { $_ -ne '' })
    if ($lines.Count -ne 1 -or
        $lines[0] -cnotmatch '^package:(/data/app/[A-Za-z0-9._~=/+-]+/base\.apk)$') {
        throw 'FT304_INSTALLED_APK_PATH_AMBIGUOUS'
    }
    $apkPath = $Matches[1]
    $pathParts = $apkPath.Substring(1).Split('/')
    if ($pathParts.Count -lt 4 -or $pathParts[0] -cne 'data' -or $pathParts[1] -cne 'app' -or
        @($pathParts | Where-Object { $_ -in @('', '.', '..') }).Count -gt 0 -or
        $pathParts[-1] -cne 'base.apk') {
        throw 'FT304_INSTALLED_APK_PATH_INVALID'
    }
    $hashResult = Invoke-Lt302AdbPrivate -Arguments @(
        '-s',$phone.Serial,'shell','toybox','sha256sum',$apkPath
    ) -IncludeExitCode -TimeoutSeconds 8
    if ($hashResult.ExitCode -ne 0) { throw 'FT304_INSTALLED_APK_HASH_UNAVAILABLE' }
    $hashLines = @(([string]$hashResult.Output -split "`r?`n") | Where-Object { $_ -ne '' })
    $expectedLine = '^([A-Fa-f0-9]{64})[ \t]+' + [regex]::Escape($apkPath) + '$'
    if ($hashLines.Count -ne 1 -or $hashLines[0] -cnotmatch $expectedLine) {
        throw 'FT304_INSTALLED_APK_HASH_INVALID'
    }
    return $Matches[1].ToUpperInvariant()
}
function Test-PreviewSocketOwned($Desktop,[object]$Pair,[object]$Route) {
    $matches = @(Get-NetTCPConnection -State Established -LocalPort ([int]$Pair.effectivePort) -ErrorAction Stop |
        Where-Object { $_.LocalAddress -ceq $Route.HostIp -and $_.RemoteAddress -ceq $Route.PeerIp })
    return ($matches.Count -eq 1 -and $matches[0].OwningProcess -eq $Desktop.Id)
}
function Wait-Local([scriptblock]$Condition,[int]$Seconds,[string]$Failure) {
    $until = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($until.Elapsed.TotalSeconds -ge 55 -or $clock.Elapsed.TotalSeconds -ge 285) {
            throw $Failure
        }
        if (& $Condition) { return }
        Start-Sleep -Milliseconds 200
    } while ($until.Elapsed.TotalSeconds -lt $Seconds)
    throw $Failure
}
function Start-AndroidInstrumentation([string[]]$Arguments) {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $adbPath; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($arg in $Arguments) { [void]$psi.ArgumentList.Add($arg) }
    $p = [Diagnostics.Process]::new(); $p.StartInfo = $psi
    if (!$p.Start()) { throw 'FT304_INSTRUMENTATION_START_FAILED' }
    # Preflight proved this package idle; own its process from the instant our launch command starts.
    $script:androidTest = $p
    $script:stderrTask = $p.StandardError.ReadToEndAsync()
    $script:capture = [F3T10InstrumentationCapture]::new()
    [void]$capture.ReadAsync($p.StandardOutput.BaseStream)
}
