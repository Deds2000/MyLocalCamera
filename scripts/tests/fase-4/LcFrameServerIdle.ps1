# Fase 4: espera limitada até o Frame Server e o FrameServerMonitor pararem por ociosidade (os dois são
# de início manual e param sozinhos). Usada antes da linha de base e antes da comparação, para as duas
# fotos serem tiradas no mesmo estado ocioso; nunca reinicia nem para serviços.
# Devolve "FrameServer=<status>;FrameServerMonitor=<status>;t=<s>".
function Wait-LcFrameServerIdle([int]$Seconds) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $names = 'FrameServer', 'FrameServerMonitor'
    while ($true) {
        $busy = @($names | Where-Object {
                $s = Get-Service -Name $_ -ErrorAction SilentlyContinue
                $s -and $s.Status -ne 'Stopped'
            })
        if ($busy.Count -eq 0 -or $sw.Elapsed.TotalSeconds -ge $Seconds) { break }
        Start-Sleep -Seconds 3
    }
    $state = @($names | ForEach-Object {
            $s = Get-Service -Name $_ -ErrorAction SilentlyContinue
            "$_=$(if ($s) { $s.Status } else { 'absent' })"
        }) -join ';'
    return "$state;t=$([int]$sw.Elapsed.TotalSeconds)"
}
