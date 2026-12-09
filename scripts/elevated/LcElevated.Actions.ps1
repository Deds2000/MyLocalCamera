# LcElevated.Actions.ps1 - lista fechada de ações do executor E1 (fase-4-execucao.md §3.3).
# Requer LcElevated.Common.ps1 e LcElevated.Camera.ps1 carregados. Toda ação é idempotente e usa apenas
# valores fixos ($LcConst); nenhuma recebe caminho, comando ou GUID vindos do pedido.
# Carregar este arquivo só define funções.

function New-LcResult([bool]$Ok, [string]$Code, $Data) { @{ ok = $Ok; code = $Code; data = $Data } }
function Get-LcSha256([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
# Códigos próprios (throw 'CODIGO') passam como estão; demais exceções viram ERROR_<Tipo>
# (mensagens de exceção não vão ao log, pois podem conter caminhos do perfil).
function Get-LcErrorCode($ErrorRecord) {
    $m = [string]$ErrorRecord.Exception.Message
    if ($m -cmatch '^[A-Z][A-Z_]{2,40}$') { return $m }
    return 'ERROR_' + $ErrorRecord.Exception.GetType().Name
}

function Get-LcServiceState([string]$Name) {
    $s = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Name'"
    if ($null -eq $s) { return @{ present = $false } }
    return @{ present = $true; state = [string]$s.State; startMode = [string]$s.StartMode; processId = [int]$s.ProcessId }
}

function Get-LcClsidKeyPath { "SOFTWARE\Classes\CLSID\$($LcConst.Clsid)" }

function Invoke-LcStatus {
    $c = $LcConst
    $clsid = @{ present = $false; inprocMatches = $false; threadingBoth = $false; allowedUserSidPresent = $false }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $prod = $base.OpenSubKey($c.ProductRegKey)
        if ($null -ne $prod) {
            try { $clsid.allowedUserSidPresent = $null -ne $prod.GetValue($c.AllowedSidValue) } finally { $prod.Dispose() }
        }
        $root = $base.OpenSubKey((Get-LcClsidKeyPath))
        if ($null -ne $root) {
            $clsid.present = $true; $root.Dispose()
            $k = $base.OpenSubKey("$(Get-LcClsidKeyPath)\InprocServer32")
            if ($null -ne $k) {
                try {
                    $clsid.inprocMatches = [string]::Equals([string]$k.GetValue(''), $c.DllDest, 'OrdinalIgnoreCase')
                    $clsid.threadingBoth = ([string]$k.GetValue('ThreadingModel') -ceq 'Both')
                } finally { $k.Dispose() }
            }
        }
    } finally { $base.Dispose() }
    $dll = @{ installed = [IO.File]::Exists($c.DllDest); sha256 = $null; sourcePresent = [IO.File]::Exists($c.DllSource) }
    if ($dll.installed) { $dll.sha256 = Get-LcSha256 $c.DllDest }
    $fw = @(Get-NetFirewallRule -Name $c.FwName -ErrorAction SilentlyContinue)
    $staged = [IO.File]::Exists("$($c.StagingDir)\$($c.DllName)")
    return New-LcResult $true 'OK' @{
        clsid = $clsid; dll = $dll; installDirPresent = [IO.Directory]::Exists($c.InstallDir)
        stagingFilePresent = $staged; firewallRulePresent = ($fw.Count -gt 0); dllPinned = [IO.File]::Exists($c.PinFile)
        frameServer = (Get-LcServiceState 'FrameServer'); frameServerMonitor = (Get-LcServiceState 'FrameServerMonitor')
        cameraCount = @(Get-LcCameraEntries).Count; virtualCameraInterfaces = @(Get-LcVirtualCameraDiag)
    }
}

# Instalação sem TOCTOU: origem verificada pelo handle, cópia para staging protegido,
# hash da cópia e instalação a partir dela; destino sem junction e com ACL protegida.
function Invoke-LcInstallFiles {
    $c = $LcConst
    $staged = "$($c.StagingDir)\$($c.DllName)"
    if (-not (Test-LcPathSafe $c.DllSource)) { return New-LcResult $false 'SOURCE_UNSAFE_PATH' $null }
    if (-not [IO.File]::Exists($c.DllSource)) { return New-LcResult $false 'SOURCE_MISSING' $null }
    foreach ($p in @($staged, $c.InstallDir, $c.DllDest)) {
        if (-not (Test-LcPathSafe $p)) { return New-LcResult $false 'DEST_UNSAFE_PATH' $null }
    }
    if ([IO.File]::Exists($staged)) { [IO.File]::Delete($staged) }
    # Leitura com compartilhamento só de leitura: ninguém grava na origem durante a cópia.
    $h = [LcNative]::Open($c.DllSource, 2)
    try {
        if (-not (Test-LcHandlePath $h $c.DllSource)) { return New-LcResult $false 'SOURCE_PATH_MISMATCH' $null }
        $links = [uint32]0; $size = [int64]0
        $attr = [LcNative]::Info($h, [ref]$links, [ref]$size)
        if (($attr -band 0x410) -ne 0) { return New-LcResult $false 'SOURCE_NOT_REGULAR' $null }
        if ($links -ne 1) { return New-LcResult $false 'SOURCE_HARDLINK' $null }
        if ($size -le 0 -or $size -gt $c.DllMaxBytes) { return New-LcResult $false 'SOURCE_SIZE' $null }
        [LcNative]::CopyTo($h, $staged)
        $h = $null
    } finally { if ($null -ne $h) { $h.Dispose() } }
    $hash = Get-LcSha256 $staged
    # Fixação opcional por build: se pinned-dll.sha256 existir, só instala a DLL com esse hash.
    $pinned = [IO.File]::Exists($c.PinFile)
    if ($pinned) {
        $pin = ([IO.File]::ReadAllText($c.PinFile)).Trim().ToLowerInvariant()
        if (-not (Test-LcSha256Hex $pin) -or $pin -cne $hash) {
            [IO.File]::Delete($staged)
            return New-LcResult $false 'PIN_MISMATCH' @{ stagedSha256 = $hash }
        }
    }
    # Idempotente: DLL instalada idêntica não é recopiada (evita falha com a DLL em uso pelo Frame Server).
    if ([IO.File]::Exists($c.DllDest) -and (Get-LcSha256 $c.DllDest) -ceq $hash) {
        [IO.File]::Delete($staged)
        return New-LcResult $true 'ALREADY_CURRENT' @{ sha256 = $hash; sizeBytes = $size; pinned = $pinned }
    }
    if (-not [IO.Directory]::Exists($c.InstallDir)) { New-Item -ItemType Directory -Path $c.InstallDir | Out-Null }
    if (-not (Test-LcPathSafe $c.DllDest)) { return New-LcResult $false 'DEST_UNSAFE_PATH' $null }
    Set-LcProtectedAcl $c.InstallDir $LcDllReaders
    try { [IO.File]::Copy($staged, $c.DllDest, $true) }
    catch { return New-LcResult $false 'DEST_COPY_FAILED' @{ stagedSha256 = $hash; error = (Get-LcErrorCode $_) } }
    Set-LcProtectedAcl $c.DllDest $LcDllReaders
    $destHash = Get-LcSha256 $c.DllDest
    [IO.File]::Delete($staged)
    if ($destHash -cne $hash) { return New-LcResult $false 'HASH_MISMATCH' @{ stagedSha256 = $hash } }
    return New-LcResult $true 'OK' @{ sha256 = $hash; sizeBytes = $size; pinned = $pinned }
}

function Invoke-LcRemoveFiles {
    $c = $LcConst
    foreach ($p in @($c.InstallDir, $c.DllDest)) {
        if (-not (Test-LcPathSafe $p)) { return New-LcResult $false 'DEST_UNSAFE_PATH' $null }
    }
    $removed = $false
    if ([IO.File]::Exists($c.DllDest)) {
        try { [IO.File]::Delete($c.DllDest); $removed = $true }
        catch { return New-LcResult $false 'DEST_IN_USE' @{ error = (Get-LcErrorCode $_) } }
    }
    $dirLeft = $false
    if ([IO.Directory]::Exists($c.InstallDir)) {
        # Sem recursão: só remove a pasta se estiver vazia.
        try { [IO.Directory]::Delete($c.InstallDir, $false); $removed = $true } catch { $dirLeft = $true }
    }
    $code = if ($removed) { 'OK' } else { 'ALREADY_ABSENT' }
    return New-LcResult $true $code @{ installDirLeftNotEmpty = $dirLeft }
}

# CLSID em HKLM + HKLM\SOFTWARE\LocalCamera\AllowedUserSid (REG_SZ) com o SID do arquivo protegido do E1
# ou o passado por dev-setup.ps1: com esse valor presente, a DLL recusa servidor de pipe de outro usuário.
function Invoke-LcRegisterClsid([string]$AllowedSid) {
    if ([string]::IsNullOrEmpty($AllowedSid)) { $sid = Get-LcAllowedUserSid } else { $sid = $AllowedSid }
    if (-not (Test-LcUserSid $sid)) { return New-LcResult $false 'ALLOWED_SID_INVALID' $null }
    $str = [Microsoft.Win32.RegistryValueKind]::String
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $p = $base.CreateSubKey($LcConst.ProductRegKey)
        try { $p.SetValue($LcConst.AllowedSidValue, $sid, $str) } finally { $p.Dispose() }
        $k = $base.CreateSubKey("$(Get-LcClsidKeyPath)\InprocServer32")
        try {
            $k.SetValue('', $LcConst.DllDest, $str)
            $k.SetValue('ThreadingModel', 'Both', $str)
        } finally { $k.Dispose() }
    } finally { $base.Dispose() }
    return New-LcResult $true 'OK' @{ dllInstalled = [IO.File]::Exists($LcConst.DllDest); allowedUserSidSet = $true }
}

function Invoke-LcUnregisterClsid {
    $removed = $false
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $k = $base.OpenSubKey((Get-LcClsidKeyPath))
        if ($null -ne $k) { $k.Dispose(); $base.DeleteSubKeyTree((Get-LcClsidKeyPath), $false); $removed = $true }
        # Só o valor fixo; a chave do produto sai apenas se ficar vazia.
        $p = $base.OpenSubKey($LcConst.ProductRegKey, $true)
        if ($null -ne $p) {
            try {
                if ($null -ne $p.GetValue($LcConst.AllowedSidValue)) { $p.DeleteValue($LcConst.AllowedSidValue); $removed = $true }
                $empty = ($p.ValueCount -eq 0 -and $p.SubKeyCount -eq 0)
            } finally { $p.Dispose() }
            if ($empty) { $base.DeleteSubKey($LcConst.ProductRegKey, $false) }
        }
    } finally { $base.Dispose() }
    $code = if ($removed) { 'OK' } else { 'ALREADY_ABSENT' }
    return New-LcResult $true $code $null
}

function Invoke-LcFirewallRemove {
    $rules = @(Get-NetFirewallRule -Name $LcConst.FwName -ErrorAction SilentlyContinue)
    if ($rules.Count -eq 0) { return New-LcResult $true 'ALREADY_ABSENT' $null }
    Remove-NetFirewallRule -Name $LcConst.FwName
    return New-LcResult $true 'OK' $null
}

# Recria a regra para garantir exatamente a configuração fixa.
function Invoke-LcFirewallAdd {
    $c = $LcConst
    $null = Invoke-LcFirewallRemove
    New-NetFirewallRule -Name $c.FwName -DisplayName $c.FwDisplayName -Description 'LocalCamera dev E1' `
        -Direction Inbound -Protocol TCP -LocalPort ([string]$c.Port) -Profile Private -Action Allow `
        -Program $c.DesktopExe -Enabled True | Out-Null
    return New-LcResult $true 'OK' @{ port = $c.Port; protocol = 'TCP'; profile = 'Private' }
}

function Get-LcServiceProcessStart([int]$ProcessId) {
    if ($ProcessId -le 0) { return $null }
    try { return (Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime() }
    catch { return $null }
}

function Get-LcServiceCommandError($ErrorRecord) {
    $ex = $ErrorRecord.Exception
    $inner = $ex.InnerException
    $native = $null
    if ($inner -and ($inner.PSObject.Properties.Name -contains 'ErrorCode')) {
        $native = [int]$inner.PSObject.Properties['ErrorCode'].Value
    }
    return @{ type = $ex.GetType().Name; hresult = '0x{0:x8}' -f $ex.HResult
        innerType = $(if ($inner) { $inner.GetType().Name } else { $null }); nativeErrorCode = $native }
}

# FrameServer é demand-start e tem gatilho RPC: um cliente pode reiniciá-lo durante o
# Restart-Service. A prova de FT-4.02 é PID novo e processo mais recente, não o exit do cmdlet.
function Test-LcServiceRestarted($Before, $After, $OldStartUtc, $NewStartUtc) {
    if (-not $Before.present -or -not $After.present) { return $false }
    if ($Before.state -cne 'Running' -or $After.state -cne 'Running') { return $false }
    if ($Before.processId -le 0 -or $After.processId -le 0 -or
        $Before.processId -eq $After.processId) { return $false }
    if ($null -ne $OldStartUtc -and $null -ne $NewStartUtc) { return ($NewStartUtc -gt $OldStartUtc) }
    return $true
}

function Invoke-LcRestartFrameServer {
    $before = Get-LcServiceState 'FrameServer'
    $monitorBefore = Get-LcServiceState 'FrameServerMonitor'
    if (-not $before.present) { return New-LcResult $false 'SERVICE_MISSING' $null }
    if ($before.state -cne 'Running' -or $before.processId -le 0) {
        return New-LcResult $false 'SERVICE_NOT_RUNNING' @{ before = $before; monitorBefore = $monitorBefore }
    }
    $oldStart = Get-LcServiceProcessStart $before.processId
    $commandError = $null; $startError = $null; $startAttempted = $false
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try { Restart-Service -Name 'FrameServer' -Force -ErrorAction Stop }
    catch { $commandError = Get-LcServiceCommandError $_ }
    $commandMs = [int]$sw.ElapsedMilliseconds
    $deadlineSeconds = $(if ($commandError) { 15 } else { 60 })
    $after = $before
    do {
        $after = Get-LcServiceState 'FrameServer'
        if ($after.state -ceq 'Running' -and $after.processId -ne $before.processId) { break }
        if (-not $startAttempted -and $after.state -ceq 'Stopped') {
            try { Start-Service -Name 'FrameServer' -ErrorAction Stop }
            catch { $startError = Get-LcServiceCommandError $_ }
            $startAttempted = $true
        }
        if ($sw.Elapsed.TotalSeconds -ge $deadlineSeconds) { break }
        Start-Sleep -Milliseconds 250
    } while ($true)
    $newStart = Get-LcServiceProcessStart $after.processId
    $restarted = Test-LcServiceRestarted $before $after $oldStart $newStart
    $code = if ($restarted) { 'OK' }
            elseif ($commandError) { 'RESTART_COMMAND_FAILED' }
            elseif ($after.state -cne 'Running') { 'RESTART_TIMEOUT' }
            else { 'RESTART_NOT_OBSERVED' }
    return New-LcResult $restarted $code @{
        before = $before; after = $after; monitorBefore = $monitorBefore
        monitorAfter = (Get-LcServiceState 'FrameServerMonitor')
        pidChanged = ($after.processId -ne $before.processId); processStartChecked = ($null -ne $oldStart -and $null -ne $newStart)
        commandError = $commandError; startAttempted = $startAttempted; startError = $startError
        commandMs = $commandMs; elapsedMs = [int]$sw.ElapsedMilliseconds
    }
}


# Remove só os artefatos fixos desta lista; inventário registrado antes de mudar.
function Invoke-LcCleanupAll([scriptblock]$Logger) {
    $inventory = (Invoke-LcStatus).data
    if ($null -ne $Logger) { & $Logger @{ event = 'inventory'; inventory = $inventory } }
    $steps = [ordered]@{}
    foreach ($n in @('remove-camera', 'firewall-remove', 'unregister-clsid', 'remove-files')) {
        try { $steps[$n] = (Invoke-LcAction $n).code } catch { $steps[$n] = Get-LcErrorCode $_ }
    }
    $staged = "$($LcConst.StagingDir)\$($LcConst.DllName)"
    try {
        if ([IO.File]::Exists($staged)) { [IO.File]::Delete($staged); $steps['staging'] = 'OK' }
        else { $steps['staging'] = 'ALREADY_ABSENT' }
    } catch { $steps['staging'] = Get-LcErrorCode $_ }
    $ok = -not @($steps.Values | Where-Object { $_ -notin @('OK', 'ALREADY_ABSENT') }).Count
    $code = if ($ok) { 'OK' } else { 'PARTIAL' }
    return New-LcResult $ok $code @{ inventory = $inventory; steps = $steps }
}

function Invoke-LcAction([string]$Name, [scriptblock]$Logger) {
    switch -CaseSensitive ($Name) {
        'status' { return Invoke-LcStatus }
        'install-files' { return Invoke-LcInstallFiles }
        'remove-files' { return Invoke-LcRemoveFiles }
        'register-clsid' { return Invoke-LcRegisterClsid }
        'unregister-clsid' { return Invoke-LcUnregisterClsid }
        'firewall-add' { return Invoke-LcFirewallAdd }
        'firewall-remove' { return Invoke-LcFirewallRemove }
        'restart-frameserver' { return Invoke-LcRestartFrameServer }
        'etw-start' { return Invoke-LcEtwStart }
        'etw-stop' { return Invoke-LcEtwStop }
        'cleanup-all' { return Invoke-LcCleanupAll $Logger }
        'create-camera' { return Invoke-LcCreateCamera }
        'remove-camera' { return Invoke-LcRemoveCamera }
    }
    return New-LcResult $false 'ACTION_UNKNOWN' $null
}
