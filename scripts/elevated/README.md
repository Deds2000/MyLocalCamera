# Caminho elevado E1 (tarefa agendada) — Fase 4

Implementação do desenho em `docs/planning/fase-4-execucao.md` §3.3, revisado após a revisão de segurança. A IA **não** aprova UAC e **não** cria a tarefa: o usuário a instala numa sessão elevada, depois de ler os scripts. A IA só dispara a tarefa com `Request-LcElevated.ps1`.

## Arquivos

| Arquivo | Papel |
|---|---|
| `Install-LcElevatedTask.ps1` | (elevado) Autocontido. Exige `-ExpectedManifestSha256`, recalcula o manifesto completo da cópia de instalação e recusa se divergir. Cria de forma atômica, já com a DACL final, `C:\Program Files\LocalCameraDev\elevated\` com `log\`, `staging\`, `results\` (Usuários: leitura) e `tmp\` (só Administradores/SYSTEM). Recusa raiz pré-existente que não seja instalação E1 anterior (dono e DACL exatos). Imprime o próprio SHA-256. Pode rodar de qualquer pasta (não exige o repositório). Copia os 6 arquivos instalados, confere o manifesto das cópias e grava o SID de quem instala em `allowed-user.sid`. Registra `\LocalCamera-DevElevated` como **SYSTEM**: sem gatilho, `IgnoreNew`, `PT10M`, ação `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File <executor>`. A DACL da tarefa permite só esse SID (`GRGX`) + Administradores/SYSTEM. |
| `Get-LcElevatedManifest.ps1` | Com o mesmo preâmbulo dos pontos de entrada, imprime o manifesto completo (todos os arquivos de `scripts\elevated\` + `scripts\dev-setup.ps1`, nomes relativos a `scripts\`; `<sha256>  <nome>` por arquivo, ordem ordinal, UTF-8 sem BOM, LF) e o SHA-256 dele, valor de `-ExpectedManifestSha256`. |
| `Invoke-LcElevated.ps1` | Executor: só como SYSTEM, só da pasta protegida, árvore conferida. Lê os módulos uma vez, confere dono/DACL no handle e os executa da memória. Pega a pasta do pedido em `HKLM\...\ProfileList\<SID>\ProfileImagePath` → `<perfil>\AppData\Local\LocalCamera\elevated\request.json`. O pedido é entrada hostil: sem reparse point, no máximo 4 KB, esquema fechado, apagado ao ler. Grava o resultado em `...\elevated\results\` (poda após 24 h). Tem watchdog de 10 min. |
| `LcElevated.Common.ps1` / `LcElevated.Actions.ps1` / `LcElevated.Camera.ps1` | Constantes fixas, validação, E/S sem seguir links, log; ações `create-camera`/`remove-camera` (`MFCreateVirtualCamera` em `mfsensorgroup.dll`: nome `LocalCamera`, sourceId = CLSID, SoftwareCameraSource, Lifetime_System, Access_AllUsers; remoção idempotente pelos metadados da interface de dispositivo, como `spikes/s1/uninstall.ps1`), `status`, `install-files`, `remove-files`, `register-clsid` (CLSID + `HKLM\SOFTWARE\LocalCamera\AllowedUserSid`), `unregister-clsid`, `firewall-add`/`-remove`, `restart-frameserver`, `etw-start`/`-stop` (`NOT_IMPLEMENTED_ETW_SESSION_UNDEFINED`), `cleanup-all` (inclui `remove-camera`), `install-obs-virtualcam`/`remove-obs-virtualcam` (FT-4.10: registram/desregistram as DLLs do OBS VirtualCam com `regsvr32 /i|/u /s` e bitness correta por vista, equivalentes ao `virtualcam-install.bat`/`-uninstall.bat` do OBS; CLSID `{A3FCE0F5-3493-419F-958A-ABA1250EC20B}`, verificação de registro antes/depois, nada mais do OBS é tocado). `install-files` não recopia DLL idêntica (`ALREADY_CURRENT`). |
| `Uninstall-LcElevatedTask.ps1` | Roda só a **cópia instalada** (a do repositório só imprime instruções). Remove a tarefa **primeiro** e depois faz `cleanup-all`; se o cleanup sair parcial, mantém só a pasta para nova tentativa. Apaga sem recursão os arquivos conhecidos ou enumerados e depois as pastas vazias, cada um aberto sem seguir link e conferido no handle. Remove a origem do Event Log. |
| `Set-LcPinnedDll.ps1` | Roda só a cópia instalada, elevado, fora da tarefa. `-Sha256 <hash>` grava `pinned-dll.sha256`; `-Clear` remove. Com a fixação, `install-files` recusa outra DLL (`PIN_MISMATCH`). |
| `Request-LcElevated.ps1` | Cliente **não elevado**: grava o pedido, roda `schtasks /run /tn LocalCamera-DevElevated` e lê `results\result-<id>.json` (padrão 600 s). `124` = sem resultado (interrompido). Dentro de um app MSIX (ex.: agente no Claude Desktop), a escrita em `%LOCALAPPDATA%` é redirecionada para `Packages\<pacote>\LocalCache` e o executor não veria o pedido; o cliente detecta isso e se relança fora do pacote via WMI (`Win32_Process.Create`, mesmo usuário, sem elevação). |
| `Test-LcElevatedRequest.ps1` | Autoteste unitário não elevado (partes puras e pasta temporária própria), incluindo preâmbulo dos pontos de entrada e resolução de todos os cmdlets num `powershell.exe` sem autoload. |
| `..\dev-setup.ps1` | Instalador de desenvolvimento (F4-T06), elevado, `-Uninstall` reverte. Imprime o próprio SHA-256 (stderr; o JSON vai para stdout). Preflight: elevação, build ≥ 22000, x64, pasta confiável, DLL presente. Usa as mesmas funções (lidas e verificadas no handle) com TEMP/staging próprio criado atomicamente em `C:\Windows\Temp\LocalCameraDevSetup-<guid>` (só Administradores/SYSTEM). Etapas: `install-files` → `register-clsid` (+`AllowedUserSid`) → `create-camera` → `firewall-add`. `AllowedUserSid` = SID do usuário do token elevado. No modo de aprovação de administrador do UAC, esse token e o vinculado são da mesma conta. Se diferir do usuário interativo do console (elevação com outra conta), recusa com `ALLOWED_USER_AMBIGUOUS`. |
| `..\tests\fase-4-install.ps1` | Harness FT-4.04/ST-4.03/ST-4.06, não elevado, via E1. Faz duas instalações sem duplicar câmera, testa DLL ausente (`SOURCE_MISSING`) e escrita negada em `Program Files\LocalCamera`. Inventaria antes e depois de desinstalar (tudo zero) e compara a linha de base com `Get-LcHostBaseline.ps1`. Gera JSON. |

Valores fixos: DLL de origem `build\virtualcam-vs2022\Release\LocalCameraMediaSource.dll` (rejeita hardlink); destino `C:\Program Files\LocalCamera\LocalCameraMediaSource.dll`; CLSID `{B9F21301-DF91-4F89-AA49-94484F37218E}`; regra `LocalCamera-DevE1-TCP-48650` (entrada, TCP 48650, Privado, `target\release\desktop.exe`).

## Instalar, usar, remover

Pontos de entrada elevados (instalador, desinstalador, `Set-LcPinnedDll`, executor, `dev-setup`) e `Get-LcElevatedManifest`. A primeira instrução redefine `PSModulePath` para `System32\WindowsPowerShell\v1.0\Modules`, com caminho obtido por `[Environment]::SystemDirectory` e não pela variável `SystemRoot`, que o usuário pode sobrepor. Em seguida desligam o autoload (`$PSModuleAutoLoadingPreference = 'None'`) e importam cada módulo por caminho completo. Exigem o Windows PowerShell 5.1.

Instalação (administrador), **sem nenhum comando interativo de PowerShell**:

1. Abra um **cmd.exe elevado** digitando no Win+R exatamente `C:\Windows\System32\cmd.exe /d` e pressionando Ctrl+Shift+Enter. O caminho completo ignora `App Paths` do HKCU; `/d` ignora o `AutoRun` de `HKCU\Software\Microsoft\Command Processor`, ambos graváveis pelo usuário. No UAC, confira "Processador de Comandos do Windows" com editor verificado Microsoft Windows. Não use uma janela de PowerShell, que carrega o perfil e faz autoload de módulos de `Documents\WindowsPowerShell\Modules`.
2. **Confira o ambiente antes de qualquer `powershell.exe`.** O cmd elevado herda `HKCU\Environment`, que qualquer processo seu pode alterar. `COR_ENABLE_PROFILING`/`COR_PROFILER*`/`COMPlus_*`/`APPDOMAIN_MANAGER_*` carregariam uma DLL no PowerShell elevado. O comando `set` abaixo **não pode imprimir nada**. Se imprimir, pare e remova as variáveis de `HKCU\Environment`.
3. Copie com o `robocopy` do sistema, por caminho literal, para `C:\Program Files\LocalCameraDevSrc\`. A pasta herda escrita só de administradores. Não fica em `C:\Program Files\LocalCameraDev\`, porque o instalador recusa raiz pré-existente.
4. **Antes de executar qualquer script da cópia**, confira com `certutil` (caminho literal) os SHA-256 de `Get-LcElevatedManifest.ps1` e de `Install-LcElevatedTask.ps1` com os valores que **o manager informa no chat**. Eles vêm do repositório, e só depois dessa conferência podem rodar elevados.
5. Rode `Get-LcElevatedManifest.ps1` da cópia e compare o SHA-256 do manifesto com o valor informado no chat. `PROGRESS.md`, commits e o próprio repositório são graváveis pelo usuário e **não** servem de referência.
6. Se tudo conferir, rode o instalador (e o `dev-setup.ps1`) da mesma cópia e do mesmo modo. O instalador confere de novo o manifesto completo, instala só o subconjunto do executor e imprime o próprio SHA-256.

```bat
set | C:\Windows\System32\findstr.exe /i /b "COR_ COMPLUS_ DOTNET_ APPDOMAIN_MANAGER_"
C:\Windows\System32\Robocopy.exe "D:\Repositorios\MyLocalCamera\scripts\elevated" "C:\Program Files\LocalCameraDevSrc\elevated" /MIR /XJ /R:0 /W:0
C:\Windows\System32\Robocopy.exe "D:\Repositorios\MyLocalCamera\scripts" "C:\Program Files\LocalCameraDevSrc" dev-setup.ps1 /XJ /R:0 /W:0
C:\Windows\System32\certutil.exe -hashfile "C:\Program Files\LocalCameraDevSrc\elevated\Get-LcElevatedManifest.ps1" SHA256
C:\Windows\System32\certutil.exe -hashfile "C:\Program Files\LocalCameraDevSrc\elevated\Install-LcElevatedTask.ps1" SHA256
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDevSrc\elevated\Get-LcElevatedManifest.ps1"
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDevSrc\elevated\Install-LcElevatedTask.ps1" -ExpectedManifestSha256 <hash informado no chat>
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDevSrc\dev-setup.ps1"
rem Remocao (cmd.exe elevado, depois do mesmo "set | findstr"), fim da Fase 4 ou a qualquer momento:
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDevSrc\dev-setup.ps1" -Uninstall
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\LocalCameraDev\elevated\Uninstall-LcElevatedTask.ps1"
```

O `powershell.exe`, o `robocopy` e o `certutil` são chamados por caminho literal (o `PATH` vem do ambiente do usuário), e não por `%SystemRoot%`, porque esse valor vem do ambiente do processo. A IA, sem elevação, usa `pwsh -NoProfile -File scripts\elevated\Request-LcElevated.ps1 -Action status` e `pwsh -NoProfile -File scripts\tests\fase-4-install.ps1`.
A fonte autoritativa é `...\elevated\log\elevated-AAAAMMDD.jsonl` mais o log Application (origem `LocalCamera-DevElevated`, eventos 1000/1001/1002/1009). Com a DLL em uso pelo Frame Server, a desinstalação sai parcial e mantém tarefa e pasta para nova tentativa.

## Riscos

- **Usuário→Administrador pelo ambiente: mitigado.** Como SYSTEM, a tarefa usa o ambiente da máquina, não o `HKCU\Environment` (`COR_PROFILER*`, `COMPlus_*`). Defesa em profundidade: `PSModulePath`/`TMP` restritos e recusa `ENV_INJECTION_SUSPECTED`.
- **Raiz e código instalado:** a raiz fica em Program Files, onde não administradores não criam pastas, e só se reutiliza com dono e DACL exatos. Os arquivos instalados são conferidos por manifesto e os módulos verificados no handle. Instalador e desinstalador não executam código do repositório elevado, exceto o próprio instalador, que o usuário lê antes.
- **Risco residual aceito em 2026-12-09 como usuário→LocalService — na prática equivale a usuário→SYSTEM.** Sem Authenticode nem fixação, o executor confia na DLL da saída de build no momento da cópia. Um processo do usuário pode plantar ali uma DLL que o Frame Server carregará. O Frame Server tem todos os privilégios de LocalService, inclusive `SeImpersonatePrivilege` (`sc qprivs FrameServer` vazio), o que permite chegar a SYSTEM enquanto a tarefa existir. **O usuário precisa reconfirmar essa aceitação ou optar pela fixação por build** (`Set-LcPinnedDll.ps1`, uma atualização elevada por build). Mitigações: pasta protegida, staging com SHA-256, lista fechada de ações, tarefa restrita ao SID, remoção no F4-GATE.

## A confirmar no M1.a

- Se o usuário dispara uma tarefa **SYSTEM** com `GRGX` via `schtasks /run` sem elevação.
- Se `New-ScheduledTaskPrincipal` aceita a conta SYSTEM pelo nome traduzido do SID.
- Estabilidade da comparação de DACL exata numa reinstalação.
- Comportamento de `IgnoreNew` e se `ExecutionTimeLimit` encerra a árvore de processos.
- Leitores da DLL (Usuários, LocalService, ALL APPLICATION PACKAGES).
- Programa da regra de firewall.
- Sessão ETW de ST-4.05.
- Dono Administradores (e ACE herdável de CREATOR OWNER, aceita pelo bootstrap) na cópia criada pelo `robocopy` elevado. O `dev-setup` recusa a pasta com `UNTRUSTED_FOLDER` caso contrário.
- Câmera: se `Start` + `Shutdown` com `Lifetime_System` persiste a câmera, e se os metadados ficam em `...\Control\DeviceInterfaces\{e5323777-...}\<subchave>` como lê o spike. O spike usava `mfreadwrite.dll` (sem essa exportação) e `MF_VERSION` 0x00020713; aqui são `mfsensorgroup.dll` e 0x00020070, conferidos no SDK.
- ST-4.06 com a DLL ainda carregada pelo Frame Server: sem reinício (só FT-4.02), fica PARCIAL.
