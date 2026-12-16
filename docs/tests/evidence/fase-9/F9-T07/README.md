# F9-T07 — instalação real, fumaça e desinstalação (2026-12-16)

PC principal (sem VM), instalador `LocalCamera_1.0.0_x64-setup.exe` (SHA em `../F9-T03/installer.json`), Samsung SM-G781B por USB. Cada passo elevado foi aprovado pelo usuário no UAC; a IA não aprovou nada.

Pré-condição: o registro de desenvolvimento da Fase 4 (câmera, CLSID, DLL, regra "Dev E1") e 4 regras de firewall criadas pelo aviso do Windows para o `desktop.exe` de desenvolvimento (qualquer porta, inclusive rede pública) foram removidos com o UAC do usuário (`dev-setup.ps1 -Uninstall` a partir de cópia conferida por SHA-256 em pasta só de administradores, depois apagada).

| Etapa | Resultado | Evidência |
|---|---|---|
| Linha de base | PASS | `baseline.json` |
| Instalar | PASS (3ª tentativa, ver abaixo) | `postinstall.json` |
| Fumaça do app **instalado** | **PASS** em 79 s: celular conectado por USB, prévia do PC subindo, câmera virtual "LocalCamera" ≥ 90 quadros a ≥ 28 fps, bipes reais do celular no "CABLE Output", app fechou em 0,4 s; dados do app restaurados idênticos | `smoke.json` |
| Desinstalar + comparar | **PASS**: resíduos limpos e linha de base igual (0 diferenças) | `compare.json` |
| Reinstalar para o uso do usuário | PASS (decisão do usuário) | — |

Defeitos achados pelo teste real e corrigidos:
1. Hooks do NSIS chamavam `$SYSDIR\...\powershell.exe`; o instalador é 32 bits, então caía no PowerShell de SysWOW64 e o `dev-setup` recusava (`ARCH_UNSUPPORTED`; nada registrado, rollback idem). Corrigido para `$WINDIR\Sysnative\...`.
2. A câmera virtual é um dispositivo `SWD\VCAMDEVAPI` ("Windows Virtual Camera Device"); o nome "LocalCamera" só existe na interface de câmera. O verificador de resíduos e o PostInstall procuravam o nome na lista PnP e **não veriam uma câmera órfã**. Passaram a ler as interfaces (mesma função do módulo E1, sem elevação).
3. A desinstalação deixava a pasta (só com os logs dos hooks) e a chave `HKLM\Software\localcamera\LocalCamera` (o Tauri a mantém no modo silencioso). Novo hook `NSIS_HOOK_POSTUNINSTALL` (só em desinstalação real) apaga logs, pasta vazia e essas chaves; o ciclo instalar → desinstalar foi repetido e voltou à base.

Também: o backup dos dados do app no teste passou a ignorar o cache do WebView2 (`EBWebView`, ~218 MB, não é dado do usuário).
