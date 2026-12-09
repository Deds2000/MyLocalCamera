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


# --- OBS VirtualCam (FT-4.10): coexistência com a câmera virtual de terceiro.
# Usa as DLLs do próprio OBS com os mesmos comandos do virtualcam-install.bat /
# virtualcam-uninstall.bat (regsvr32 /i|/u /s), porém com bitness correta por vista
# (o bat chama regsvr32.exe sem bitness e termina em `pause`). O CLSID é fixo e
# diferente do da LocalCamera; nada mais do OBS é tocado. Estados verificados no
# registro antes/depois; o código de saída do regsvr32 é apenas secundário.

function Get-LcObsClsidState {
    $path = "SOFTWARE\Classes\CLSID\$($LcConst.ObsVcamClsid)"
    $state = @{ present64 = $false; present32 = $false; inproc64 = $null }
    $b64 = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')
    try {
        $k = $b64.OpenSubKey($path)
        if ($null -ne $k) {
            $state.present64 = $true
            $ip = $k.OpenSubKey('InprocServer32')
            try { if ($null -ne $ip) { try { $state.inproc64 = [string]$ip.GetValue('') } finally { $ip.Dispose() } } }
            finally { $k.Dispose() }
        }
    } finally { $b64.Dispose() }
    $b32 = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry32')
    try {
        $k32 = $b32.OpenSubKey($path)
        if ($null -ne $k32) { $state.present32 = $true; $k32.Dispose() }
    } finally { $b32.Dispose() }
    return $state
}

# regsvr32 com prazo próprio (60 s); o watchdog de 10 min do executor segue valendo.
# Captura via [Diagnostics.Process]: o ExitCode do Start-Process chegou vazio no executor
# SYSTEM da tarefa (2026-12-09, FT-4.10) embora o regsvr32 tenha tido efeito no registro.
# O código é apenas diagnóstico; o veredicto das ações usa o registro (autoritativo).
function Invoke-LcObsRegsvr32([string]$Regsvr, [string]$Dll, [bool]$Uninstall) {
    if (-not (Test-LcPathSafe $Regsvr)) { return 'REGSVR_UNSAFE' }
    if (-not [IO.File]::Exists($Regsvr)) { return 'REGSVR_MISSING' }
    if (-not (Test-LcPathSafe $Dll)) { return 'DLL_UNSAFE' }
    if (-not [IO.File]::Exists($Dll)) { return 'DLL_MISSING' }
    $argLine = $(if ($Uninstall) { '/u /s' } else { '/i /s' }) + ' "' + $Dll + '"'
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Regsvr
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    if (-not $p.WaitForExit(60000)) {
        try { $p.Kill() } catch { }
        try { $p.WaitForExit(5000) } catch { }
        return 'REGSVR_TIMEOUT'
    }
    $p.WaitForExit()
    $code = $p.ExitCode
    if ($null -eq $code) { return 'REGSVR_EXIT_UNKNOWN' }
    return $(if ($code -eq 0) { 'OK' } else { 'REGSVR_EXIT_' + $code })
}

function Invoke-LcInstallObsVirtualCam {
    $c = $LcConst
    if (-not (Test-LcPathSafe $c.ObsVcamDir)) { return New-LcResult $false 'OBS_PATH_UNSAFE' $null }
    $dll64 = Join-Path $c.ObsVcamDir $c.ObsVcamDll64
    $dll32 = Join-Path $c.ObsVcamDir $c.ObsVcamDll32
    if (-not [IO.File]::Exists($dll64)) { return New-LcResult $false 'OBS_NOT_FOUND' $null }
    $before = Get-LcObsClsidState
    if ($before.present64) {
        return New-LcResult $true 'ALREADY_PRESENT' @{ clsid64 = $true; clsid32 = $before.present32 }
    }
    $steps = [ordered]@{ }
    $steps['regsvr32-64'] = Invoke-LcObsRegsvr32 (Join-Path ([Environment]::SystemDirectory) 'regsvr32.exe') $dll64 $false
    $wowRegsvr = Join-Path (Split-Path ([Environment]::SystemDirectory)) 'SysWOW64\regsvr32.exe'
    # Espelha o skip do instalador do OBS: 32-bit só quando falta e está disponível.
    if (-not [IO.File]::Exists($dll32)) {
        $steps['regsvr32-32'] = 'DLL32_ABSENT'
    } elseif ($before.present32) {
        $steps['regsvr32-32'] = 'ALREADY_PRESENT'
    } elseif (-not [IO.File]::Exists($wowRegsvr) -or -not (Test-LcPathSafe $wowRegsvr)) {
        $steps['regsvr32-32'] = 'WOW64_UNAVAILABLE'
    } else {
        $steps['regsvr32-32'] = Invoke-LcObsRegsvr32 $wowRegsvr $dll32 $false
    }
    $after = Get-LcObsClsidState
    if (-not $after.present64) {
        return New-LcResult $false 'INSTALL_FAILED' @{ steps = $steps; before = $before; after = $after }
    }
    # Veredicto pelo registro (autoritativo): 64-bit registrado; 32-bit só reprova quando
    # a DLL 32 existe, não estava registrada antes e também não ficou registrada depois.
    $need32 = [IO.File]::Exists($dll32)
    $ok32 = if (-not $need32) { $true } elseif ($before.present32) { $true } else { $after.present32 }
    $code = if ($ok32) { 'OK' } else { 'PARTIAL' }
    return New-LcResult $ok32 $code @{ steps = $steps; clsid64 = $after.present64; clsid32 = $after.present32; inproc64 = $after.inproc64 }
}

function Invoke-LcRemoveObsVirtualCam {
    $c = $LcConst
    if (-not (Test-LcPathSafe $c.ObsVcamDir)) { return New-LcResult $false 'OBS_PATH_UNSAFE' $null }
    $dll64 = Join-Path $c.ObsVcamDir $c.ObsVcamDll64
    $dll32 = Join-Path $c.ObsVcamDir $c.ObsVcamDll32
    $before = Get-LcObsClsidState
    if (-not $before.present64 -and -not $before.present32) {
        return New-LcResult $true 'ALREADY_ABSENT' $null
    }
    $steps = [ordered]@{ }
    if ($before.present64) {
        $steps['regsvr32-64'] = Invoke-LcObsRegsvr32 (Join-Path ([Environment]::SystemDirectory) 'regsvr32.exe') $dll64 $true
    } else {
        $steps['regsvr32-64'] = 'NOT_PRESENT'
    }
    $wowRegsvr = Join-Path (Split-Path ([Environment]::SystemDirectory)) 'SysWOW64\regsvr32.exe'
    if ($before.present32) {
        if ([IO.File]::Exists($dll32) -and (Test-LcPathSafe $dll32) -and [IO.File]::Exists($wowRegsvr)) {
            $steps['regsvr32-32'] = Invoke-LcObsRegsvr32 $wowRegsvr $dll32 $true
        } else {
            $steps['regsvr32-32'] = 'DLL32_OR_WOW64_UNAVAILABLE'
        }
    } else {
        $steps['regsvr32-32'] = 'NOT_PRESENT'
    }
    $after = Get-LcObsClsidState
    if ($after.present64) {
        return New-LcResult $false 'REMOVE_FAILED' @{ steps = $steps; before = $before; after = $after }
    }
    if ($after.present32) {
        return New-LcResult $false 'PARTIAL' @{ steps = $steps; before = $before; after = $after }
    }
    return New-LcResult $true 'OK' @{ steps = $steps; clsid64 = $false; clsid32 = $false }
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
        'install-obs-virtualcam' { return Invoke-LcInstallObsVirtualCam }
        'remove-obs-virtualcam' { return Invoke-LcRemoveObsVirtualCam }
    }
    return New-LcResult $false 'ACTION_UNKNOWN' $null
}
