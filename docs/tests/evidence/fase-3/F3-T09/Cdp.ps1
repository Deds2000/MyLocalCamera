$script:CdpPort = 9230
function Invoke-PreviewCdp {
    param([string]$Method, [hashtable]$Params = @{})
    $page = @(
        Invoke-RestMethod "http://127.0.0.1:$script:CdpPort/json" -TimeoutSec 3 |
            Where-Object {
                $_.type -eq 'page' -and $_.url -match '^http://localhost:1420/'
            }
    )
    if ($page.Count -ne 1) { throw 'Expected exactly one LocalCamera dev page' }
    $uri = [uri]$page[0].webSocketDebuggerUrl
    if ($uri.Host -notin @('127.0.0.1', 'localhost')) {
        throw 'CDP websocket is not loopback'
    }
    $ws = [Net.WebSockets.ClientWebSocket]::new()
    $cts = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(8))
    try {
        [void]$ws.ConnectAsync($uri, $cts.Token).GetAwaiter().GetResult()
        $requestId = [Random]::Shared.Next(1, [int]::MaxValue)
        $json = @{
            id = $requestId
            method = $Method
            params = $Params
        } | ConvertTo-Json -Depth 12 -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        [void]$ws.SendAsync(
            [ArraySegment[byte]]::new($bytes),
            [Net.WebSockets.WebSocketMessageType]::Text,
            $true,
            $cts.Token
        ).GetAwaiter().GetResult()
        $buffer = [byte[]]::new(65536)
        while (!$cts.IsCancellationRequested) {
            $body = [IO.MemoryStream]::new()
            try {
                do {
                    $part = $ws.ReceiveAsync(
                        [ArraySegment[byte]]::new($buffer), $cts.Token
                    ).GetAwaiter().GetResult()
                    if ($part.MessageType -eq [Net.WebSockets.WebSocketMessageType]::Close) {
                        throw 'CDP websocket closed before a response'
                    }
                    $body.Write($buffer, 0, $part.Count)
                    if ($body.Length -gt 16MB) { throw 'CDP response exceeded harness limit' }
                } while (!$part.EndOfMessage)
                $answer = [Text.Encoding]::UTF8.GetString($body.ToArray()) | ConvertFrom-Json
                if ($answer.id -eq $requestId) {
                    if ($answer.error) { throw "CDP method failed: $Method" }
                    return $answer
                }
            } finally { $body.Dispose() }
        }
        throw "CDP timeout: $Method"
    } finally {
        $ws.Dispose()
        $cts.Dispose()
    }
}
function Invoke-PreviewJS {
    param([string]$Expression)
    $answer = Invoke-PreviewCdp 'Runtime.evaluate' @{
        expression = $Expression
        awaitPromise = $true
        returnByValue = $true
    }
    if ($answer.result.exceptionDetails) { throw 'Harness JavaScript evaluation failed' }
    return $answer.result.result.value
}
function Wait-PreviewJS {
    param([string]$Expression, [int]$Seconds = 10)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $value = Invoke-PreviewJS $Expression
        if ($value) { return $value }
        Start-Sleep -Milliseconds 200
    } while ($clock.Elapsed.TotalSeconds -lt $Seconds)
    throw 'Preview page condition exceeded its deadline'
}
