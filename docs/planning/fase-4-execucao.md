# LocalCamera — plano de execução da Fase 4 (câmera virtual, marco M1)

**Fonte de verdade:** `docs/phases/fase-4-camera-virtual.md` (especificação), `docs/tasks/fase-4/*.md` (cartões), ADR 0002 e 0003. Este plano organiza e detalha; não altera critérios nem metas. Onde a fonte não define um detalhe, o texto diz **a confirmar** ou o item vai para a seção 9.

Ambientes (**tudo roda no PC principal + Samsung**): **H0** = host sem registrar câmera nem tocar no Frame Server (CTest, `cargo test`, typecheck, lint); **H** = host com câmera de **sessão** e travas de linha de base (3.1); **H+E** = host com ação elevada (HKLM, `Program Files`, firewall, reinício do Frame Server, ETW), dependente da decisão 9.2; **H+S** = host + Samsung por ADB. Todo teste: teto de 10 min, prazo total finito, limite de inatividade e watchdog sobre a árvore de processos própria (AGENTS.md).

> **Nota (2026-12-09): workers Luna descontinuados.** O usuário cancelou a API OpenAI do `worker-luna`; o `AGENTS.md` agora determina execução direta pelo agente principal. As menções a "Luna"/"revisão Luna"/"análise Luna" neste plano passam a ser executadas pelo próprio agente, registradas honestamente como revisão do próprio autor (não é revisão independente). Critérios, metas e travas de segurança não mudam.

## 1. Estado e decisões

- **Fase 3: APROVADA COM DESVIOS** (`docs/tests/fase-3.md`). `PROGRESS.md` exige registrar o aviso e **confirmar este plano** antes de implementar a Fase 4 (decisão 9.1).
- **Decisão do usuário (2026-12-09): sem VM.** A Fase 4 é testada só no PC principal e no Samsung conectado, sem segunda máquina, com as travas da regra "Câmera virtual na máquina principal" do `AGENTS.md`. (Nota histórica: substitui a opção A, VM Hyper-V, escolhida no mesmo dia; ver 3.5.)
- **Decisão do usuário (2026-12-09): "não precisa de todos os testes".** O que não pode ser testado no host ou no Samsung é **retirado do escopo** (status **RETIRADO**), não mantido como PENDENTE/desvio. IDs retirados (listados só aqui e na matriz):

| ID | Motivo da retirada |
|---|---|
| FT-4.05 (suspender/retomar) | Exigiria suspender o host |
| FT-4.06 (logoff/troca de usuário) | Exigiria encerrar/trocar a sessão do host |
| FT-4.09 (RDP) | Exigiria segunda sessão/máquina |
| ST-4.01 (outro usuário Windows abre o pipe) | Exigiria segunda conta |
| ST-4.02 (máquina remota abre o pipe) | Exigiria segunda máquina |
| LT-4.01 (soak 60 min) | Já retirado antes (teto de 10 min por teste) |

  Retirados não são PASS, não são desvio e não bloqueiam o gate. Os cartões T04, T06, T07 e T09 trazem nota de ambiente com isso.
- **Obrigações herdadas da F3 no F4-GATE:** **RS-S.b** (celular real → desktop → `vcam-probe`, 1 min; entregável de F4-T12) e **RS-S.d** (Zoom/Meet vendo a câmera), obrigatórios.
- **Decode:** caminho aprovado é o software; GPU não validada (IT-3.04/PT-3.01, desvio aceito). A Fase 4 não depende de GPU nem alega equivalência.
- **Desvios de desempenho da F3** (PT-3.02 p95 50,9 ms contra 15; AT-3.04 28,66 FPS) afetam a entrada: PT-4.03/IT-4.07 (≤30 ms) e PT-4.01 medem o trecho da Fase 4 e não herdam nem absolvem esses desvios. Se a entrada limitar, registrar a causa, não a meta.
- **Observação aberta (`PROGRESS.md`):** na captura 1280×800 os textos da HealthBar se sobrepõem. Verificar no Tauri antes de F4-T05; corrigir só se afetar o indicador.
- **F3-T08 concluída** (`docs/composition.md`): T04/T12 usam a composição existente.
- **F4-T01 `[!]`:** DLL/harness x64 Debug/Release e CTest 2/2 passam. Duas execuções no Sandbox: `Start=E_NOINTERFACE` e depois `E_ACCESSDENIED`; sem carga pelo Frame Server, sem quadros, `Remove=E_ACCESSDENIED`, cleanup não aprovado. **ST-4.05** tem evidência limitada à execução isolada (14 fontes sem APIs/caminhos de perfil; ETW sem ocorrência em `WDAGUtilityAccount`); não aprova T01.
- **Restrições permanentes:** nenhum driver de kernel experimental (a DLL MF em modo usuário é permitida no host, com travas); nenhum teste manual pelo usuário; sem `regsvr32` e sem DirectShow; texto de UI só por i18n pt-BR/en; arquivos novos ≤ ~300 linhas.

## 2. Objetivo M1 e definição de pronto

"LocalCamera" aparece como webcam no Windows 11 (inclusive no NVIDIA Broadcast) com o vídeo do celular, ou "Aguardando celular…"; NV12 1920×1080 a 30 fps, repetição até 1 s e depois placeholder, timestamps monotônicos, tick sem esperar o pipe; pipe com DACL (usuário instalador + LocalService); DLL em `Program Files` sem escrita por comum, CLSID em HKLM, sem `regsvr32`; matriz AT-4.01–15 e `vcam-probe`; entrega com testes das Fases 0–4, README, `docs/tests/fase-4.md` e tag `v0.1.0`.

## 3. Ambiente no host

Windows 11 Pro (build 26300), RTX 3090 (segundo `PROGRESS.md`) e Samsung conectado, sob as travas do `AGENTS.md`, que prevalece sobre este texto. A IA nunca reinicia, suspende, encerra sessão, troca de usuário, cria conta nem muda política do host.

### 3.1 Protocolo de travas (todo teste H, H+E ou com registro de câmera)

**Antes:**
1. Samsung alvo identificado sem ambiguidade (testes com S); nenhum app de videoconferência do usuário com a webcam em uso (método de detecção **a confirmar**; na dúvida, não iniciar).
2. Linha de base de câmeras: enumeração PnP (Camera/Image) e MF, contagem e nomes sanitizados, **incluindo a webcam física**. Método MF **a confirmar** (sugestão: `--enumerate` do harness).
3. Estado de `FrameServer` e `FrameServerMonitor` (status, tipo de início, PID) e erros recentes (consulta **a confirmar**).
4. Inventário de resíduos de referência: CLSID/registro COM, DLL e diretório, regra de firewall, câmera órfã, processos e pipes próprios.
5. Gravar `baseline.json` sanitizado antes de registrar e iniciar o watchdog (árvore própria, prazo absoluto, cleanup com prazo).

**Depois (inclusive após falha/timeout):**
6. Encerrar o processo de teste; câmera de sessão some sozinha (prazo **a confirmar**). Remoções persistentes: script idempotente do cartão.
7. Repetir 2–4 e comparar: mesmas câmeras, mesmo estado dos serviços, mesmo inventário. PID do Frame Server diferente sem reinício planejado é divergência.
8. Divergência: uma remoção idempotente e nova comparação. Persistindo: **parar**, registrar bloqueio em `PROGRESS.md`, não iniciar outro teste, análise Luna.
9. **Degradação do Frame Server** (travamento, webcam física indisponível, erro persistente): interromper, remover o registro, confirmar recuperação e registrar. Reiniciar o serviço só pelo caminho elevado autorizado e só em FT-4.02.

**Campos de evidência:** `baseline.json`, `after.json` e `diff`; tipo de registro (sessão/persistente); elevação usada (sim/não, caminho); resíduos; estado do Frame Server antes/depois; webcam física presente antes/depois; classificação (verde, interrompido, degradação). Sem serial, IP, usuário nem saída bruta.

### 3.2 Registro da câmera: sessão x persistente

| Cartão | Registro | Elevação |
|---|---|---|
| T01, T02 (reconexão), T04 (pipe real), T11, T12 | Sessão (`Lifetime_Session`, `Access_CurrentUser`; **a confirmar** contra o harness, hoje `Lifetime_System`) | Ver achado abaixo |
| T05 | Sessão para AT-4.13; FT-4.03 exige DLL instalada | FT-4.03: H+E |
| T06 | **Persistente/todos os usuários** (exigido pelo cartão) | H+E (HKLM, `Program Files`, firewall) |
| T09 | Persistente se depender do instalador de T06; sessão nos demais (**a confirmar** por ID) | FT-4.02 reinicia o Frame Server: H+E |
| T10 | Sessão ou instalada (como T12/T06) | Instalação de apps de terceiros: 9.3 |

**Achado (a confirmar com Luna):** o harness (`virtualcam/harness/run-in-sandbox.ps1`) grava o CLSID em `HKLM\SOFTWARE\Classes\CLSID`. Câmera de sessão só dispensa persistência do objeto câmera; se o Frame Server (LocalService) não resolver CLSID em HKCU, até T01 exige HKLM e, portanto, elevação. A decisão 9.2 fica no caminho crítico, antes de T01.

### 3.3 Caminho de elevação: E1, tarefa agendada (decisão do usuário, 2026-12-09)

A IA **não aprova UAC** e não cria a tarefa. O usuário a cria **uma única vez**, numa sessão elevada, com um script de instalação que o repositório fornece e que ele pode ler antes. Depois disso, a IA apenas a dispara. Exigem elevação: CLSID em HKLM, cópia para `C:\Program Files\LocalCamera\` com ACL, regra de firewall, reinício do Frame Server, ETW de ST-4.05 (**a confirmar**) e instaladores de terceiros. As alternativas E2 (script por lote) e E3 (nenhum caminho) foram descartadas.

**Desenho (a implementar no preparo do M1.a; nada disso existe ainda). Revisado quanto à segurança em 2026-12-09.**

1. **Executor fora do repositório.** `C:\ProgramData\LocalCamera\elevated\Invoke-LcElevated.ps1`. A pasta, incluindo `log\` e `staging\`, tem herança redefinida e escrita só para Administradores/SYSTEM; o usuário tem apenas leitura. **Motivo:** o repositório (`D:\…`) é gravável pelo usuário comum, e executar um script de lá elevado permitiria escalada. O instalador copia o script e registra seu SHA-256.
2. **Tarefa sob demanda.**
   - **Identidade:** nome fixo `LocalCamera-DevElevated`; principal **SYSTEM** (S-1-5-18). **Motivo (achado da implementação, 2026-12-09):** com o principal sendo o usuário, variáveis de ambiente do perfil dele (`COR_PROFILER`, `COMPlus_*`) injetariam código no PowerShell elevado, uma escalada usuário→Administrador que **não** foi aceita. O executor obtém a pasta do pedido pelo SID do instalador gravado em `allowed-user.sid` (pasta protegida) e por `ProfileList` em HKLM, nunca pelo ambiente.
   - **Permissão de disparo:** ACL da tarefa restrita a esse SID.
   - **Comportamento:** sem gatilho; uma instância por vez (`MultipleInstances=IgnoreNew`, comportamento **a confirmar**); `ExecutionTimeLimit` de 10 min (se encerra a árvore de filhos é **a confirmar**; o executor tem watchdog próprio).
   - **Ação fixa:** `powershell.exe -NoProfile -File <executor>`, **sem argumentos**.
   - **Disparo:** a IA usa `schtasks /run /tn LocalCamera-DevElevated`. Se a conta não elevada pode disparar uma tarefa elevada é **a confirmar** no M1.a.
3. **Pedido tratado como entrada hostil.** O pedido fica em `%LOCALAPPDATA%\LocalCamera\elevated\request.json`, gravável por qualquer processo da sessão. Por isso:
   - tamanho máximo de 4 KB e JSON estrito com esquema fechado (`id`, `action`, `params`); chaves desconhecidas são rejeitadas;
   - `action` é um enum; `id` precisa casar com `^[A-Za-z0-9-]{1,36}$` antes de ser usado em qualquer nome de arquivo;
   - o pedido é **apagado ao ser lido** e executado uma única vez, o que impede replay e corrida.

   Toda ação é idempotente e não aceita caminho, comando ou GUID vindos do pedido.

   | Ação | O que faz | Valores fixos no executor |
   |---|---|---|
   | `status` | leitura do estado (CLSID, arquivos, regra, Frame Server) | — |
   | `install-files` / `remove-files` | instala ou remove a DLL em `C:\Program Files\LocalCamera\` | origem, destino e nome fixos; ver item 4 |
   | `register-clsid` / `unregister-clsid` | CLSID do produto em HKLM | GUID e caminho `InprocServer32` **fixos no script** |
   | `firewall-add` / `firewall-remove` | regra de entrada | nome fixo; porta inteira **48650** (outra porta só alterando o script); TCP; `Direction=In`; perfil Privado; vinculada ao executável do desktop |
   | `restart-frameserver` | reinicia `FrameServer` (FT-4.02) | sem parâmetros |
   | `etw-start` / `etw-stop` | sessão ETW nomeada de ST-4.05 | nome fixo; **a confirmar** |
   | `cleanup-all` | remove só os artefatos da lista acima, sem exclusão recursiva de caminho vindo de entrada | inventário gravado antes de mudar |
4. **Instalação da DLL sem TOCTOU.** A origem é o caminho fixo da saída de build no repositório (**a confirmar** entre `build\virtualcam` e `build\virtualcam-vs2022`). Procedimento:
   1. resolver o caminho final (`GetFinalPathNameByHandle`), rejeitando reparse points, junctions e `..`, e conferir o prefixo depois da canonicalização;
   2. abrir com compartilhamento só de leitura e copiar para `C:\ProgramData\LocalCamera\elevated\staging\`;
   3. calcular o SHA-256 da cópia em staging e instalar **a partir dela**;
   4. pré-checar que o destino não é junction e aplicar a ACL Administradores/SYSTEM com herança redefinida; `remove-files` faz a mesma checagem.
5. **Resultado e auditoria.**
   - **Resultado:** gravado em `%LOCALAPPDATA%\LocalCamera\elevated\result-<id>.json`. Como é gravável pela sessão, serve só de conveniência.
   - **Fonte autoritativa:** o log JSONL sanitizado em `C:\ProgramData\LocalCamera\elevated\log\`, protegido, mais um evento no Event Log a cada execução. Valores vindos do pedido são escapados antes de ir ao log.
   - **Watchdog:** sem resultado em 10 min, o teste é classificado como interrompido.
6. **Risco residual explícito.** Sem assinatura Authenticode, o executor confia no binário presente na saída de build no momento da cópia. Um processo malicioso já rodando como o usuário poderia plantar ali uma DLL e fazê-la carregar no Frame Server, que roda como LocalService. Isso é um **vetor de escalada usuário→LocalService** enquanto a tarefa existir.
   - **Mitigações:** pasta protegida, staging com hash registrado, lista fechada de ações, tarefa restrita ao SID e remoção ao fim da fase.
   - **Alternativa mais forte, que exige aprovação por build:** fixar o SHA-256 num manifesto protegido; cada build nova precisaria de uma atualização elevada. **Decisão do usuário (2026-12-09): risco residual aceito**, e **reconfirmado** depois que a revisão de segurança mostrou que, com o Frame Server tendo `SeImpersonate`, ele equivale na prática a usuário→SYSTEM. Não há hash fixo por build. A aceitação vale enquanto a tarefa existir e é reavaliada no F4-GATE, quando a tarefa deve ser removida.
7. **Remoção ao fim da Fase 4 (ou a qualquer momento).** A IA dispara `cleanup-all`. O usuário remove a tarefa (`Unregister-ScheduledTask -TaskName LocalCamera-DevElevated`) e a pasta `C:\ProgramData\LocalCamera\elevated\` numa sessão elevada.

### 3.4 Condicionados e fora do escopo

**H+E (via tarefa E1, §3.3):** FT-4.02, FT-4.03, FT-4.04, FT-4.10 (instalar OBS VirtualCam; também 9.3), ST-4.03, ST-4.05 (ETW, **a confirmar**), ST-4.06, AT-4.12 (registro elevado e depois app sem elevação; equivalência do token não elevado com "conta comum" **a confirmar**), T01 e qualquer ID cujo CLSID exija HKLM. ST-4.03 também usa token não elevado como "conta comum" (**a confirmar**).

**H+S:** AT-4.14, PT-4.04, RS-S.b, RS-S.d (Samsung na mesma LAN; verificar se a regra de firewall da F3 cobre a porta, **a confirmar**). **AT-4.01/15** (Broadcast no host, RTX 3090) são H, **a confirmar**, após instalar o app (9.3).

**Fora do escopo (retirados, seção 1):** suspensão/retomada, troca ou encerramento de sessão, RDP, segundo usuário local, cliente remoto, soak de 60 min. Nenhum cartão exige reinício do Windows; confirmar em F4-T06 que instalar/remover não o pedem.

### 3.5 M1.a: viabilidade da câmera de sessão no host

1. Luna, só leitura: levantar do harness e dos cartões as ações que exigem elevação (CLSID em HKLM, local da DLL, ACL) e se `Lifetime_Session` com `Access_CurrentUser` basta.
2. Linha de base (3.1, passos 1–5).
3. Com caminho elevado (9.2): registrar o CLSID, `Start` da câmera de sessão, comprovar que `FrameServer` carrega a DLL e ler amostras NV12; encerrar e provar o retorno à base (6–8). Sem caminho e se o CLSID exigir HKLM: parar, PENDENTE, seguir só com H0.
4. **Recorrência do `E_ACCESSDENIED` (a confirmar):** hipóteses só por leitura: DLL em diretório ilegível a LocalService (build em `D:\Repositorios\...`), identidade/sessão, consentimento de privacidade da câmera (sem alterar políticas nem ConsentStore). Duas falhas no mesmo ponto: parar, registrar, análise Luna, replanejar (R-02).

Nota histórica: tentativas anteriores no Windows Sandbox (`Start` com `E_NOINTERFACE` e depois `E_ACCESSDENIED`) e a VM Hyper-V (opção A) estão superadas; nenhuma VM, ISO ou snapshot é necessário.

### 3.6 Critérios de "ambiente pronto" (M1.a)

Build ≥ 22000 registrado; `FrameServer`/`FrameServerMonitor` consultáveis e base gravada (3.1); tarefa E1 instalada e disparo verificado (IDs H+E dependem dela; sem ela, PENDENTES); script de remoção/inventário revisado por Luna; sem dados pessoais; Samsung na mesma LAN com a porta (padrão 48650) acessível, firewall da F3 verificado (**a confirmar**); prova de cleanup por teste; viabilidade 3.5 demonstrada ou replanejada (R-02).

## 4. Caminho crítico e DAG

Arestas: T01←CARDS; T02←T01; T03←T01,T02; T04←T02,F3-T08; T06←T01,T04; T05←T04,T06; T07←T05; T11←T04; T12←T03,T04,T11; T09←T03,T06,T12; T10←T07,T09,T12; GATE←T10,T11,T12.

**Caminho crítico:** T01 → T02 → T04 → T11 → T12 → T09 → T10 → GATE. T01 depende da viabilidade (3.5) e provavelmente de 9.2. T06→T05→T07 corre em paralelo a T11→T12 (junta em T10).

**Paralelismo:** só sem compartilhar build, câmera/Frame Server, porta, Samsung ou fixture; um editor por cartão; no host só um teste com câmera por vez. Podem correr juntos: M1.a e revisões Luna; T05/T07 (`pnpm`) com T11/T12 (Rust/C++) após T06/T04; escrita/revisão de `scripts/tests/fase-4-*.ps1`; execuções sempre serializadas sob 3.1.

**H0 (sem Frame Server):** CTest de T02/T03 (UT-4.01–04, ST-4.04, relógio virtual); `cargo test -p desktop --lib vcam` e clippy (UT-4.05–08); componentes/typecheck/lint de T05/T07; `vcam::metrics`; `cargo test -p vcam-probe` e `--help`. O harness `fase-4-metrics.ps1` roda no host; consumidor sintético ou real é **a confirmar**, e a CPU só vale em runner comparável. H0 é classificado como unitário e não aprova critério real.

## 5. Plano por cartão

Evidência: `docs/tests/evidence/fase-4/<cartão>/<ID>.json` (a confirmar contra `evidence/fase-3`): ID, commit/build, ambiente (H0/H/H+E/H+S; Samsung sem serial), `baseline.json`/`after.json` (3.1), início/fim, prazo, código de saída real, métricas, resultado e cleanup. Nunca serial, IP, usuário, token, saída ADB bruta nem screenshot de terceiros.

### F4-T01 — Base da DLL Media Foundation
- **Objetivo:** `virtualcam/` com media source COM mínima que o Frame Server carrega, com padrão sintético.
- **Dependências:** F4-CARDS. Estado `[!]`; replanejado para o host (3.5).
- **Arquivos:** `virtualcam/` (CMake, `src/`, `include/`, `tests/`, `harness/`); runner de host novo ou adaptado (**a confirmar**).
- **Passos:** (1) linha de base e viabilidade; (2) revisar o runner (timeout/árvore, exit code, inventário, remoção idempotente) com Luna antes de executar; (3) harness cria a câmera com `SoftwareCameraSource` e `Access_CurrentUser`, preferindo `Lifetime_Session` (justificativa **a confirmar** no cartão/ADR), enumera, lê amostras, remove e reenumera; (4) provar ativação por `FrameServer`; (5) repetir ST-4.05 se a versão mudou; (6) Debug+Release+CTest; (7) Luna e commit.
- **Testes:** ST-4.05 (H+E; ≤10 min). Prova de carga e cleanup sem ID próprio.
- **Evidência:** `frameserver-load.json`, `st-4.05.json` (processo que carregou a DLL, amostras NV12, I/O em perfil = 0, base/after, resíduos = 0).
- **Critério:** DLL enumerada/carregada por harness MF e entrega o padrão; CTest passa; ST-4.05 sem I/O no perfil; cleanup comprovado; nenhum driver experimental.
- **Riscos:** R-02, R-13, R-14, R-04; build < 22000.
- **Commit:** `feat(camera-virtual): criar base Media Foundation (F4-T01)`.

### F4-T02 — Cliente do canal na DLL
- **Objetivo:** cliente do named pipe (ADR 0003) lendo `{w,h,format,seq,ptsUs}` + quadro NV12 sem bloquear o tick.
- **Dependências:** T01. **Arquivos:** cliente em `virtualcam/src`, testes em `virtualcam/tests`; nome do pipe do produto **a confirmar**.
- **Passos:** (1) serialização do cabeçalho; (2) leitura limitada e validação antes de alocar; (3) reconexão; (4) pipe ausente/lento não bloqueia `RequestSample`; (5) testes truncado/gigante/formato desconhecido com timeout; (6) reconexão com pipe real (H). Alinhar diretório de build (`build/virtualcam-vs2022` x `build/virtualcam`, **a confirmar**).
- **Testes:** UT-4.01, ST-4.04 (H0, CTest); reconexão (H, ≤10 min).
- **Evidência:** `ctest.json`, `reconnect.json`.
- **Critério:** casos passam; memória limitada; pipe ausente/truncado/lento não bloqueia e permite reconexão; protocolo igual ao do emissor Rust.
- **Riscos:** R-08. **Commit:** `feat(camera-virtual): ler quadros pelo pipe na DLL (F4-T02)`.

### F4-T03 — Placeholder e temporização
- **Objetivo:** 30 fps monotônicos; novo quadro, repetir até 1 s, depois placeholder pré-renderizado.
- **Dependências:** T01, T02. **Arquivos:** scheduler/placeholder em `virtualcam/src`; i18n do "Aguardando celular…" (sem fluxo de localização para NV12 embutido: parar e pedir decisão).
- **Passos:** (1) placeholder NV12 com logotipo; (2) scheduler independente do pipe, limite 1 s; (3) relógio monotônico; (4) testes com relógio virtual (atraso, desconexão, relógio civil voltando).
- **Testes:** UT-4.02, UT-4.03, UT-4.04 (H0, sem `Sleep` real). **Evidência:** `ctest.json`.
- **Critério:** UT-4.02–04 verdes; tick não espera o pipe; placeholder após 1 s.
- **Riscos:** R-09, R-03. **Commit:** `feat(camera-virtual): adicionar placeholder e scheduler de 30 fps (F4-T03)`.

### F4-T04 — Servidor Rust do canal
- **Objetivo:** módulo `vcam/` no desktop: pipe local com DACL (usuário instalador + S-1-5-19), contagem de clientes, envio NV12 a 30 fps só com consumidor, contrapressão.
- **Dependências:** T02, F3-T08 (ok). **Arquivos:** `apps/desktop` (módulo `vcam`), composição NV12 de `docs/composition.md`; sem segunda regra de rotação/espelho/letterbox.
- **Passos:** (1) composição única; (2) pipe com DACL; (3) estado e contagem; (4) escrita não bloqueante, descarte contado, memória limitada; (5) testes unitários H0; (6) pipe cheio com pipe real (H).
- **Testes:** UT-4.05–08 (H0); FT-4.07 (H); ≤10 min.
- **Evidência:** `ut-4.05-08.json`, `ft-4.07.json` (drops, memória, UI responsiva).
- **Critério:** UT-4.05–08 e FT-4.07 passam; contadores refletem conexão real; pipe cheio não bloqueia UI nem cresce memória.
- **Riscos:** R-05, R-03. **Commit:** `feat(camera-virtual): criar servidor Rust do named pipe (F4-T04)`.

### F4-T06 — Instalação de desenvolvimento
- **Objetivo:** `scripts/dev-setup.ps1` (+ `-Uninstall`) idempotente, com ACL restritiva.
- **Dependências:** T01, T04. **Arquivos:** `scripts/dev-setup.ps1`, `scripts/tests/fase-4-install.ps1`.
- **Passos:** (1) preflight; (2) copiar a DLL para `C:\Program Files\LocalCamera\` com ACL sem escrita para comuns, leitura/execução ao Frame Server; (3) CLSID em HKLM com `Threading=Both`, câmera por `MFCreateVirtualCamera`, sem `regsvr32`; (4) firewall de entrada só para a porta TCP configurada (padrão 48650; se não derivável, parar e pedir decisão); (5) `-Uninstall` idempotente sem tocar em itens alheios; (6) testes no host (H+E): sucesso, repetição, DLL ausente, câmera em uso, tentativa com token não elevado, cleanup; registro persistente com 3.1 e inventário de resíduos.
- **Testes:** FT-4.04, ST-4.03, ST-4.06 (H+E via tarefa E1; ≤10 min cada).
- **Evidência:** `ft-4.04.json`, `st-4.03.json` (escrita negada), `st-4.06.json` (inventário antes/depois).
- **Critério:** instalar/remover idempotente em sistema limpo; ACL impede escrita por comum; `regsvr32`/DirectShow ausentes.
- **Riscos:** R-14, R-15, R-05. **Commit:** `feat(installer): adicionar setup de desenvolvimento da vcam (F4-T06)`.

### F4-T05 — Indicador de câmera virtual
- **Objetivo:** rodapé com quatro estados reais (não registrada/registrada/em uso/erro com causa).
- **Dependências:** T04, T06. **Arquivos:** `apps/desktop` `features/vcam` e i18n pt-BR/en (caminhos a confirmar).
- **Passos:** (1) consumir estado/contagem de `vcam/`; "em uso" nunca inferido pela existência da câmera; (2) estados e causa; (3) i18n, teclado, leitor de tela; (4) testes de componente; (5) integração com pipe real (H) e erro de remoção (H+E). Antes: verificar a HealthBar no Tauri (seção 1).
- **Testes:** AT-4.13 (H); FT-4.03 (H+E, DLL instalada removida com câmera em uso); typecheck/lint/componentes H0; ≤10 min.
- **Evidência:** `at-4.13.json`, `ft-4.03.json` (estados via automação desktop, sem screenshot alheio).
- **Critério:** quatro estados e causa de dados reais; AT-4.13/FT-4.03 automatizados ou PENDENTES; typecheck, lint e paridade pt-BR/en.
- **Riscos:** automação da UI Tauri (a confirmar). **Commit:** `feat(desktop): indicar estado da câmera virtual (F4-T05)`.

### F4-T07 — Assistente de primeiro uso
- **Objetivo:** detectar "não registrada" e oferecer **Corrigir** reutilizando o instalador de T06.
- **Dependências:** T05. **Arquivos:** `features/vcam` (assistente) e i18n; sem duplicar registro.
- **Passos:** (1) assistente só no estado não registrado; (2) "Corrigir" chama o helper de T06; (3) erro/cancelamento recuperáveis, sem loop de UAC; (4) primeiro uso e cancelamento por testes de componente (H0).
- **Testes:** AT-4.12 (H+E, ≤10 min).
- **Evidência:** `at-4.12.json`.
- **Critério:** assistente só para não registrado e some após registrado real; falha/cancelamento recuperáveis; AT-4.12 conforme 3.4; typecheck, lint, pt-BR/en.
- **Riscos:** R-14. **Commit:** `feat(desktop): adicionar assistente de primeiro uso da vcam (F4-T07)`.

### F4-T08 — Plano B DirectShow (N/A)
Só registrar N/A (ADR 0002); nenhum filtro, registro, pacote ou fallback. Passos: registrar em `PROGRESS.md` e rodar o `rg` do cartão. Sem testes. Commit: `docs: encerrar F4-T08 como N/A por ADR 0002`.

### F4-T11 — Métricas do canal
- **Objetivo:** fps entregue, descartes e latência recepção→entrega, sem bloquear o frame path nem registrar payload.
- **Dependências:** T04. **Arquivos:** `vcam::metrics`; `scripts/tests/fase-4-metrics.ps1`.
- **Passos:** (1) timestamps, unidade, relógio e população do p95; (2) métricas agregadas locais; (3) sem cópia/bloqueio extra; (4) harness 1080p30 com p95, fps, drops e CPU, separando carga inicial de regime; (5) CPU só em runner comparável, senão inconclusivo.
- **Testes:** IT-4.07, PT-4.02, PT-4.05 (H; ≤10 min cada; `cargo test ...vcam::metrics` em H0).
- **Evidência:** `it-4.07.json`, `pt-4.02.json`, `pt-4.05.json` (p50/p95, fps, drops, CPU, duração, ambiente).
- **Critério:** dados brutos sanitizados; p95 ≤30 ms, CPU ≤5% de um núcleo, zero drops em regime; desvio explícito, nunca conformidade.
- **Riscos:** R-03. **Commit:** `feat(camera-virtual): instrumentar métricas do pipe (F4-T11)`.

### F4-T12 — `vcam-probe` e integração
- **Objetivo:** `tools/vcam-probe`, consumidor MF independente, e integração mock → desktop → câmera virtual.
- **Dependências:** T03, T04, T11. **Arquivos:** `tools/vcam-probe`, `scripts/tests/fase-4-vcam-integration.ps1`; fixtures `pattern1080.h264` e `mock-sender`.
- **Passos:** (1) probe abre a câmera como app qualquer e coleta N quadros; (2) valida resolução, formato, fps, jitter, sequência, orientação e placeholder; JSON e exit ≠ 0 em falha; (3) harness liga `mock-sender` à composição de F3-T08 e ao servidor de T04; (4) transições, perda, dois probes; (5) reutilizar evidência aprovada; jitter de 5 min só sem evidência equivalente; (6) **RS-S.b** com o Samsung por ADB, 1 min.
- **Testes:** IT-4.01 (60 s), IT-4.02, IT-4.03, IT-4.04, IT-4.05, IT-4.06, PT-4.01 (5 min), PT-4.03 em H; RS-S.b em H+S; ≤10 min.
- **Evidência:** `it-4.0x.json`, `pt-4.01.json`, `pt-4.03.json`, `rs-s-b.json`.
- **Critério:** IT-4.01–06 e PT-4.01/03 passam com JSON reproduzível e cleanup; probe falha em formato/taxa/jitter/ordem/orientação/placeholder errados; sem GPU nem equivalência com apps reais.
- **Riscos:** R-03; firewall do Samsung ao host (a confirmar). **Commit:** `feat(camera-virtual): criar vcam-probe e integração (F4-T12)`.

### F4-T09 — Ciclo de vida e testes por ciclos
- **Objetivo:** automatizar ciclo de vida, reconexão, estabilidade e abrir/fechar, com métricas e cleanup.
- **Dependências:** T03, T06, T12. **Arquivos:** `scripts/tests/fase-4-lifecycle.ps1` (`-Scenario short|...`).
- **Passos:** (1) harness controla probe, mock-sender e desktop; (2) cleanup idempotente sem tocar em processos/serviços alheios; (3) reinício do Frame Server só pelo caminho elevado (9.2), sem mock de evento; (4) reutilizar evidência aprovada; (5) cenários ≤10 min sob 3.1.
- **Testes:** AT-4.07/08/09/11, FT-4.01/08, LT-4.02 (100 conexões), LT-4.03 (200 aberturas) em H (H+E se dependerem de T06); FT-4.02 em H+E; cada ≤10 min.
- **Evidência:** `<ID>.json`/CSV (ciclos, handles antes/depois, fps, câmeras fantasma = 0, cleanup).
- **Critério:** automação fiel com handles, memória, fps, estado e cleanup verificáveis; excedente de 10 min = incompleto; nada alheio afetado.
- **Riscos:** R-06, R-13. **Commit:** `test(camera-virtual): automatizar ciclo de vida e soaks (F4-T09)`.

### F4-T10 — README e matriz de compatibilidade
- **Objetivo:** documentar requisitos, instalação, limitações e a matriz de apps/versões efetivamente testados.
- **Dependências:** T07, T09, T12. **Arquivos:** `README.md`, `docs/tests/fase-4.md`.
- **Passos:** (1) instalação/remoção conforme ADR 0002 e T06; (2) matriz com app, versão, build, cenário, resultado, data e evidência; (3) cada app por harness sob controle da IA (ADB no celular); (4) `vcam-probe` não substitui apps reais; (5) sem automação fiel, ID PENDENTE com a limitação exata; (6) PT-4.04 com a mesma origem/destino/unidade do critério. Apps selecionam "LocalCamera", sem tocar na webcam física.
- **Testes:** AT-4.01–06, AT-4.10, AT-4.14, AT-4.15, FT-4.10 (OBS VirtualCam), PT-4.04 (celular real → Meet ≤250 ms Wi-Fi; USB só na Fase 5) e **RS-S.d**. Ambiente: H com apps instalados no host (9.3); H+S para AT-4.14/PT-4.04/RS-S.d; H+E para FT-4.10; AT-4.01/15 com a RTX 3090 (a confirmar); ≤10 min.
- **Evidência:** `<ID>.json` + matriz no relatório.
- **Critério:** README/relatório refletem versões e resultados reais, sem compatibilidade não testada; PT-4.04 só aprovado com medição celular real → Meet.
- **Riscos:** R-04, R-10, R-15; método de latência (9.4). **Commit:** `docs(camera-virtual): documentar instalação e matriz de apps (F4-T10)`.

### F4-GATE — Aprovação da Fase 4 / M1 (seção 10; deps T10, T11, T12). Commit: `docs(camera-virtual): consolidar gate da Fase 4 (F4-GATE)`.

## 6. Matriz de rastreabilidade (54 IDs)

Estado: **PENDENTE** salvo indicação. Toda linha H+E roda pela tarefa E1 (§3.3).

| ID | Cartão | Amb. | Automação | Estado |
|---|---|---|---|---|
| UT-4.01 | T02 | H0 | CTest (cliente do pipe) | PENDENTE |
| UT-4.02 | T03 | H0 | CTest | PENDENTE |
| UT-4.03 | T03 | H0 | CTest, relógio virtual | PENDENTE |
| UT-4.04 | T03 | H0 | CTest, relógio virtual | PENDENTE |
| UT-4.05 | T04 | H0 | `cargo test` | PENDENTE |
| UT-4.06 | T04 | H0 | `cargo test` | PENDENTE |
| UT-4.07 | T04 | H0 | `cargo test` | PENDENTE |
| UT-4.08 | T04 | H0 | `cargo test` (DACL) | PENDENTE |
| IT-4.01 | T12 | H | probe + mock-sender | PENDENTE |
| IT-4.02 | T12 | H | probe, `--rotation-hint 90`, entrada 4:3 | PENDENTE |
| IT-4.03 | T12 | H | probe sem celular | PENDENTE |
| IT-4.04 | T12 | H | probe + mock conecta/desconecta | PENDENTE |
| IT-4.05 | T12 | H | dois probes | PENDENTE |
| IT-4.06 | T12 | H | mock `--loss 5` com seed | PENDENTE |
| IT-4.07 | T11 | H | `fase-4-metrics.ps1` | PENDENTE |
| AT-4.01 | T10 | H | Broadcast (a confirmar) | PENDENTE |
| AT-4.02 | T10 | H | Câmera do Windows (a confirmar) | PENDENTE |
| AT-4.03 | T10 | H | Chrome/Meet (a confirmar) | PENDENTE |
| AT-4.04 | T10 | H | OBS (a confirmar) | PENDENTE |
| AT-4.05 | T10 | H | Zoom e Teams (a confirmar) | PENDENTE |
| AT-4.06 | T10 | H | Discord (a confirmar) | PENDENTE |
| AT-4.07 | T09 | H | probe aberto antes do mock | PENDENTE |
| AT-4.08 | T09 | H | desconexão do mock com probe aberto | PENDENTE |
| AT-4.09 | T09 | H | encerrar desktop com probe aberto | PENDENTE |
| AT-4.10 | T10 | H | dois consumidores | PENDENTE |
| AT-4.11 | T09 | H | 50 aberturas/fechamentos | PENDENTE |
| AT-4.12 | T07 | H+E | registro elevado; app sem elevação | PENDENTE |
| AT-4.13 | T05 | H | automação desktop + pipe real | PENDENTE |
| AT-4.14 | T10 | H+S | QR→aprovação→Meet, ADB | PENDENTE |
| AT-4.15 | T10 | H | Broadcast + Zoom (a confirmar) | PENDENTE |
| FT-4.01 | T09 | H | encerrar desktop à força | PENDENTE |
| FT-4.02 | T09 | H+E | reiniciar Frame Server | PENDENTE |
| FT-4.03 | T05 | H+E | remover DLL com câmera em uso | PENDENTE |
| FT-4.04 | T06 | H+E | `dev-setup.ps1` duas vezes/DLL ausente | PENDENTE |
| FT-4.05 | T09 | — | suspender/retomar | RETIRADO (decisão do usuário 2026-12-09) |
| FT-4.06 | T09 | — | troca/encerramento de sessão | RETIRADO (decisão do usuário 2026-12-09) |
| FT-4.07 | T04 | H | consumidor bloqueado | PENDENTE |
| FT-4.08 | T09 | H | mock `--reconnect 30` | PENDENTE |
| FT-4.09 | T10 | — | RDP | RETIRADO (decisão do usuário 2026-12-09) |
| FT-4.10 | T10 | H+E | OBS VirtualCam (9.3) | PENDENTE |
| PT-4.01 | T12 | H | probe, 5 min | PENDENTE |
| PT-4.02 | T11 | H | `fase-4-metrics.ps1` | PENDENTE |
| PT-4.03 | T12 | H | probe | PENDENTE |
| PT-4.04 | T10 | H+S | método a decidir (9.4) | PENDENTE |
| PT-4.05 | T11 | H | `fase-4-metrics.ps1` | PENDENTE |
| ST-4.01 | T04 | — | outro usuário abre o pipe | RETIRADO (decisão do usuário 2026-12-09) |
| ST-4.02 | T04 | — | máquina remota abre o pipe | RETIRADO (decisão do usuário 2026-12-09) |
| ST-4.03 | T06 | H+E | token não elevado tenta substituir a DLL | PENDENTE |
| ST-4.04 | T02 | H0 | CTest, mensagens malformadas | PENDENTE |
| ST-4.05 | T01 | H+E | inspeção estática + ETW | **PASS limitado** à execução isolada (14 fontes; 0 I/O em perfil); T01 não aprovada; refazer se a versão mudar |
| ST-4.06 | T06 | H+E | `-Uninstall` com inventário | PENDENTE |
| LT-4.01 | T09 | — | soak 60 min | RETIRADO (usuário; não é PASS) |
| LT-4.02 | T09 | H | 100 ciclos, ≤10 min | PENDENTE |
| LT-4.03 | T09 | H | 200 ciclos, ≤10 min | PENDENTE |
| RS-S.b | T12 | H+S | celular real → desktop → probe, 1 min | PENDENTE (obrigatório no gate) |
| RS-S.d | T10 | H+S | Zoom/Meet vendo a câmera | PENDENTE (obrigatório no gate) |

Contagem: UT 8, IT 7, AT 15, FT 10, PT 5, ST 6, LT 3 = 54 (RS-S.b/d vêm da F3 e são extras). **Retirados: 6** (FT-4.05, FT-4.06, FT-4.09, ST-4.01, ST-4.02, LT-4.01). **Exigidos: 54 − 6 = 48.** Ambientes entre os 48: H0 12, H 24 (inclui FT-4.07), H+S 2 (AT-4.14, PT-4.04), H+E 8 (AT-4.12, FT-4.02, FT-4.03, FT-4.04, FT-4.10, ST-4.03, ST-4.05, ST-4.06) e, **a confirmar**, qualquer ID cujo CLSID exija HKLM (3.2); H+E é PENDENTE sem 9.2.

## 7. Registro de riscos

Riscos sobre VM, segunda máquina e IDs retirados foram removidos; R-08, R-09 e R-12 (protocolo C++/Rust, i18n, regressão F3) seguem as regras gerais dos cartões.

| ID | Risco | Impacto | Prob. | Mitigação | Gatilho de replanejamento |
|---|---|---|---|---|---|
| R-02 | Frame Server não carrega a DLL/`Start` com `E_ACCESSDENIED`, que pode recorrer no host | T01 e toda a fase | Média | Viabilidade (3.5); análise Luna da causa; ADR 0002 sobre assinatura | 2 falhas no mesmo ponto: parar, registrar, replanejar |
| R-03 | Jitter/latência fora de meta (PT-4.01/03, IT-4.07), agravado pelo p95 da F3 | Metas de PT | Média | Tick independente do pipe; métricas de T11 antes de T12; separar trecho F4 do F3 | Acima da meta em regime: desvio explícito ou análise; nunca relaxar a meta |
| R-04 | Compatibilidade de apps e DLL sem assinatura | AT-4.xx | Média | Matriz com versões; certificado de teste só se o Frame Server rejeitar, em ADR | App lista sem imagem: Luna; Broadcast recusar: rever ADR 0002 (usuário) |
| R-05 | ACL/DACL incorreta (comum escreve a DLL; pipe aberto) | Segurança (ST-4.03) | Média | Teste negativo com token não elevado; DACL por UT-4.08 | Acesso indevido: bloqueia o cartão |
| R-06 | Reinício do Frame Server/ordem de carga quebram a reconexão | FT-4.02, AT-4.07 | Média | Reconexão idempotente (T02/T04); FT-4.02 só com 9.2 e 3.1 | Não volta ≤ critério: reabrir T02/T04 |
| R-10 | Contas/serviços de terceiros indisponíveis; Broadcast no host a confirmar | AT-4.01/05/06/14/15, RS-S.d | Alta | Decisão 9.3; contas dedicadas | Sem conta/Broadcast: IDs PENDENTES e gate só com decisão formal |
| R-11 | Teste excede 10 min ou deixa processo residual | Evidência inválida | Média | Watchdog por árvore, prazo, cleanup | Timeout: incompleto; causa antes de reexecutar |
| R-13 | Frame Server/webcam do usuário degradados durante teste | Webcam e apps do usuário | Média | Protocolo 3.1; câmera de sessão; um teste por vez; reinício só em FT-4.02 | Divergência: parar, remover, confirmar recuperação, bloquear |
| R-14 | Tarefa E1 indisponível ou não disparável sem elevação | T01, T06 e IDs H+E | Média | Validar o disparo no M1.a; se falhar, os IDs H+E ficam PENDENTE e o trabalho segue por H0 | Disparo recusado ou sem resultado em 10 min |
| R-15 | Resíduos no PC principal (CLSID, DLL, ACL, firewall, câmera órfã, apps) | Segurança e estabilidade do host | Média | Remoção idempotente + inventário; revisão Luna do script | Resíduo após uma remoção: bloquear novos testes |

## 8. Marcos e ordem de execução

Marcos (cada um com revisão Luna independente, commit seletivo e `PROGRESS.md`): **M1.a** base + viabilidade (3.1, 3.5, 3.6); **M1.b** T01 (carga pelo Frame Server, ST-4.05, CTest); **M1.c** T02/T03 (UT-4.01–04, ST-4.04); **M1.d** T04 (UT-4.05–08, FT-4.07); **M1.e** T06 (FT-4.04, ST-4.03/06, sem resíduos); **M1.f** T05 (AT-4.13, FT-4.03); **M1.g** T07 (AT-4.12); **M1.h** T08 N/A; **M1.i** T11 (IT-4.07, PT-4.02/05); **M1.j** T12 (IT-4.01–06, PT-4.01/03, RS-S.b); **M1.k** T09 (AT-4.07/08/09/11, FT-4.01/02/08, LT-4.02/03); **M1.l** T10 (AT-4.01–06/10/14/15, FT-4.10, PT-4.04, RS-S.d, README); **M1.m** verificação do gate (48 IDs + RS-S.b/d); **M1.n** veredito e tag `v0.1.0`.

Ordem: M1.a → M1.b → M1.c → M1.d → (M1.e → M1.f → M1.g) em paralelo a (M1.i → M1.j) → M1.k → M1.l → M1.m → M1.n. Duas falhas no mesmo ponto: parar a tentativa, registrar, análise Luna, replanejar.

## 9. Decisões necessárias do usuário

O ambiente já está decidido (host + Samsung, sem VM, testes inviáveis retirados). Restam:

1. **Confirmar este plano**, como exige `PROGRESS.md` antes de implementar a Fase 4.
2. **Caminho elevado: decidido, E1, com risco residual aceito (2026-12-09).** Quando a implementação começar, o usuário revisa e executa uma vez o instalador da tarefa (§3.3). Nada mais é necessário dele para os testes que exigem elevação.
3. **Contas e apps de T10:** contas dedicadas de teste para Zoom, Teams, Meet (Chrome) e Discord; permissão para instalar OBS (com OBS VirtualCam, elevado) e NVIDIA Broadcast no PC principal (RTX 3090; viabilidade a confirmar). Sem dados pessoais.
4. **Método de latência vidro a vidro** (PT-4.04; sem método automatizado na F3). A IA propõe com Luna; o usuário aceita o método ou o desvio.
5. **Assinatura de teste da DLL:** só se o Frame Server rejeitar a DLL sem assinatura (spec §9); decidir então, com ADR. O alcance da vedação de `testsigning` do `AGENTS.md` para DLL em modo usuário é **a confirmar** antes de qualquer uso.

## 10. Gate e entrega

- **F4-GATE** (T10, T11, T12): classificar T01–T12 (T08 N/A, ADR 0002); reconciliar os **48 IDs exigidos** e **RS-S.b/RS-S.d** (obrigatórios, herdados da F3) contra `docs/tests/fase-4.md`, cada um com resultado, evidência e versão ou limitação exata (PENDENTE/PARCIAL/bloqueado/N/A). Os 6 IDs retirados constam em lista própria de **RETIRADOS por decisão do usuário (2026-12-09)**, nunca como PASS. Confirmar que nenhuma simulação virou resultado de app real, celular ou latência física; checar relatório, README, comandos, versões e cleanup; conferir **RS-S** e smokes **AT-1/2/3**, além dos gates das Fases 0–4; não repetir testes longos com evidência aprovada da mesma versão. **RS-F** antes da tag, teto de 10 min por teste.
- **Verificações:** `pwsh -NoProfile -File scripts/tests/fase-4-gate.ps1` e `git diff --check`, auxiliares e sem aprovar a fase. Scripts: `fase-4-install.ps1` (T06), `fase-4-metrics.ps1` (T11), `fase-4-vcam-integration.ps1` (T12), `fase-4-lifecycle.ps1 -Scenario short` (T09).
- **Veredito:** APROVADA, APROVADA COM DESVIOS (só com decisão explícita do usuário) ou NÃO APROVADA. Critério sem automação fiel mantém a fase não aprovada, registrando a decisão técnica necessária; nunca pedir operação manual.
- **Tag `v0.1.0`:** só com todos os critérios de release satisfeitos (testes das Fases 0–4, PT nas metas ou desvio por ADR/decisão, README, `docs/tests/fase-4.md` aprovado) ou desvios formalmente aceitos.
