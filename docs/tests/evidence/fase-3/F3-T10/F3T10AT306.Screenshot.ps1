Stage 'capture-synthetic-preview-canvas'
$geometry = Invoke-PreviewJS "(()=>{const e=document.querySelector('[data-testid=preview-image]'),r=e.getBoundingClientRect();return {rect:{x:r.x,y:r.y,width:r.width,height:r.height},devicePixelRatio:window.devicePixelRatio,visualViewportScale:window.visualViewport?.scale??null}})()"
$rect = $geometry.rect
$cdpViewport = Invoke-PreviewCdp 'Page.getLayoutMetrics' @{}
$cssVisualViewport = $cdpViewport.result.cssVisualViewport
$cssToDipZoom = [double]$cssVisualViewport.zoom
$viewportWidthCss = [double]$cssVisualViewport.clientWidth
$viewportHeightCss = [double]$cssVisualViewport.clientHeight
$rectX = [double]$rect.x; $rectY = [double]$rect.y
$rectWidth = [double]$rect.width; $rectHeight = [double]$rect.height
if (-not [double]::IsFinite($cssToDipZoom) -or $cssToDipZoom -le 0 -or
    -not [double]::IsFinite($viewportWidthCss) -or $viewportWidthCss -le 0 -or
    -not [double]::IsFinite($viewportHeightCss) -or $viewportHeightCss -le 0 -or
    -not [double]::IsFinite($rectX) -or -not [double]::IsFinite($rectY) -or
    -not [double]::IsFinite($rectWidth) -or -not [double]::IsFinite($rectHeight) -or
    $rectX -lt 0 -or $rectY -lt 0 -or $rectWidth -le 0 -or $rectHeight -le 0 -or
    ($rectX + $rectWidth) -gt $viewportWidthCss -or
    ($rectY + $rectHeight) -gt $viewportHeightCss) {
    $failureCode = 'SCREENSHOT_SCALE_UNVERIFIED'
    throw 'preview canvas clip scale or viewport bounds could not be verified'
}
$clip = @{
    x=($rectX * $cssToDipZoom); y=($rectY * $cssToDipZoom)
    width=($rectWidth * $cssToDipZoom); height=($rectHeight * $cssToDipZoom)
    scale=1
}
$metrics.screenshotGeometry = @{
    rect = $rect
    devicePixelRatio = $geometry.devicePixelRatio
    visualViewportScale = $geometry.visualViewportScale
    cssToDipZoom = $cssToDipZoom
    clipDip = $clip
    cdpCssLayoutViewport = $cdpViewport.result.cssLayoutViewport
    cdpCssVisualViewport = $cdpViewport.result.cssVisualViewport
    cdpCssContentSize = $cdpViewport.result.cssContentSize
}
$shot = Invoke-PreviewCdp 'Page.captureScreenshot' @{
    format='png';fromSurface=$true;captureBeyondViewport=$false;clip=$clip
}
[IO.File]::WriteAllBytes($shotPath,[Convert]::FromBase64String($shot.result.data))
try {
    Add-Type -AssemblyName System.Drawing.Common -ErrorAction Stop
    $imageStream = [IO.File]::OpenRead($shotPath)
    $image = $null
    try {
        $image = [Drawing.Image]::FromStream($imageStream, $false, $true)
        if ($image.Width -le 0 -or $image.Height -le 0) {
            $failureCode = 'SCREENSHOT_INVALID'; throw 'screenshot dimensions invalid'
        }
        $metrics.screenshotDimensions = @{ width=$image.Width; height=$image.Height }
    } finally {
        if ($image) { $image.Dispose() }
        $imageStream.Dispose()
    }
} catch {
    if ($failureCode -ne 'SCREENSHOT_INVALID') { $failureCode = 'SCREENSHOT_DECODE_UNAVAILABLE' }
    throw 'screenshot structural decode unavailable or invalid'
}
$metrics.screenshotCaptured = $true
