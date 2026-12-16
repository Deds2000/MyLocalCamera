; Hooks do instalador NSIS (F9-T03). O instalador por maquina ja roda elevado (UAC do usuario).
; Caminhos literais ($WINDIR\Sysnative: o instalador NSIS e 32 bits e $SYSDIR cairia no PowerShell 32 bits
; de SysWOW64, que o dev-setup recusa com ARCH_UNSUPPORTED); nada de PATH/%SystemRoot%. Compativel com /S (MessageBox com /SD).
; Saida JSON do dev-setup.ps1 fica em $INSTDIR\hook-install.log / hook-uninstall.log.

!define LC_PS_ARGS '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$INSTDIR\resources\dev-setup.ps1"'

; Roda dev-setup.ps1 (arg em $R0: "" ou "-Uninstall"; log em $R1). Retorna codigo em $R2 ("0" ok).
!macro LC_RUN_SETUP
  nsExec::ExecToStack /TIMEOUT=180000 '"$WINDIR\Sysnative\WindowsPowerShell\v1.0\powershell.exe" ${LC_PS_ARGS} $R0'
  Pop $R2
  Pop $R3
  FileOpen $R4 "$R1" w
  ${If} $R4 != ""
    FileWrite $R4 "exit=$R2$\r$\n$R3$\r$\n"
    FileClose $R4
  ${EndIf}
!macroend

!macro NSIS_HOOK_POSTINSTALL
  StrCpy $R0 ""
  StrCpy $R1 "$INSTDIR\hook-install.log"
  !insertmacro LC_RUN_SETUP
  ${If} $R2 != "0"
    ; Reverte registro parcial para nao deixar a maquina meio registrada (idempotente).
    StrCpy $R0 "-Uninstall"
    StrCpy $R1 "$INSTDIR\hook-install-rollback.log"
    !insertmacro LC_RUN_SETUP
    SetErrorLevel 3
    ${If} $LANGUAGE == 1046
      MessageBox MB_OK|MB_ICONEXCLAMATION "A camera virtual nao foi registrada (codigo $R2). O app foi instalado; use 'Corrigir' dentro do app. Detalhes: $INSTDIR\hook-install.log" /SD IDOK
    ${Else}
      MessageBox MB_OK|MB_ICONEXCLAMATION "The virtual camera was not registered (code $R2). The app was installed; use 'Fix' inside the app. Details: $INSTDIR\hook-install.log" /SD IDOK
    ${EndIf}
  ${EndIf}
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  StrCpy $R0 "-Uninstall"
  StrCpy $R1 "$INSTDIR\hook-uninstall.log"
  !insertmacro LC_RUN_SETUP
  ${If} $R2 != "0"
    ; Nao remove os arquivos se a camera nao foi desregistrada: evita registro orfao.
    ${If} $LANGUAGE == 1046
      MessageBox MB_OK|MB_ICONSTOP "Nao foi possivel remover a camera virtual (codigo $R2). A desinstalacao foi interrompida; tente de novo. Detalhes: $INSTDIR\hook-uninstall.log" /SD IDOK
    ${Else}
      MessageBox MB_OK|MB_ICONSTOP "Could not remove the virtual camera (code $R2). Uninstall was aborted; try again. Details: $INSTDIR\hook-uninstall.log" /SD IDOK
    ${EndIf}
    SetErrorLevel 3
    Abort
  ${EndIf}
!macroend

; POSTUNINSTALL (so na desinstalacao real; nao em atualizacao): o uninstaller do Tauri so apaga os
; arquivos que instalou e, no modo silencioso, mantem a chave HKLM\Software\localcamera\LocalCamera
; (local de instalacao). Remove os logs dos hooks, a pasta (so se vazia) e essas chaves (a do
; fabricante so se vazia), para a desinstalacao voltar a linha de base.
!macro NSIS_HOOK_POSTUNINSTALL
  ${If} $UpdateMode <> 1
    Delete "$INSTDIR\hook-install.log"
    Delete "$INSTDIR\hook-install-rollback.log"
    Delete "$INSTDIR\hook-uninstall.log"
    RMDir "$INSTDIR"
    DeleteRegKey SHCTX "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty SHCTX "${MANUKEY}"
  ${EndIf}
!macroend
