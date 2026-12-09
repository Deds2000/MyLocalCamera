# LocalCamera — plano de execução da Fase 4 (câmera virtual, marco M1)

**Fonte de verdade:** `docs/phases/fase-4-camera-virtual.md` (especificação), `docs/tasks/fase-4/*.md` (cartões), ADR 0002 e 0003. Este plano organiza e detalha; não altera escopo, critérios nem metas e não aprova desvios. Onde a fonte não define um detalhe, o texto diz **a confirmar** ou o item vai para a seção 9.

Convenções de ambiente (**tudo roda no PC principal**; decisão do usuário de 2026-12-09, seção 3): **H0** = host sem registrar câmera nem tocar no Frame Server (CTest, `cargo test`, typecheck, lint); **H** = host com câmera de **sessão** e travas de linha de base (seção 3.1); **H+E** = host com ação elevada (HKLM, `Program Files`, firewall, reinício do Frame Server, ETW) e, portanto, dependente da decisão 9.a; **S** = Samsung físico operado por ADB (combina, p. ex., **H+S**); **X** = indisponível no host (PENDENTE/desvio; decisão 9.b). Todo teste: teto de 10 min, prazo total finito, limite de inatividade e watchdog sobre a árvore de processos própria (AGENTS.md).

## 1. Estado e premissas (2026-12-09)

- **Fase 3: APROVADA COM DESVIOS** (`docs/tests/fase-3.md`, "Resultado do gate"). O usuário foi avisado. `PROGRESS.md` ainda exige registrar o aviso e **confirmar este plano** antes de implementar a Fase 4 (decisão 1 da seção 9).
- **Obrigações herdadas da F3 no F4-GATE:** **RS-S.b** (celular real → desktop → `vcam-probe`, 1 min; entregável de F4-T12) e **RS-S.d** (Zoom/Meet vendo a câmera). Ambos PENDENTE (Fase 4); sem eles o gate não pode ser APROVADA.
- **Decode:** o caminho aprovado é o **software**; a GPU não foi validada (IT-3.04/PT-3.01 desvio aceito). A Fase 4 não pode depender de GPU para decodificar nem alegar equivalência com ela.
- **Desvios de desempenho da F3** (PT-3.02 p95 50,9 ms contra 15; AT-3.04 28,66 FPS no binário atual) afetam a entrada do pipeline: PT-4.03/IT-4.07 (≤30 ms, recepção→câmera) e PT-4.01 (jitter) medem o trecho da Fase 4 e não herdam nem absolvem esses desvios. Se a entrada limitar o resultado, registrar a causa, não a meta.
- **Observação aberta (fora do escopo, `PROGRESS.md`):** na captura 1280×800 (web/mock) os textos da HealthBar se sobrepõem e a barra cobre a última linha do painel lateral. Verificar no Tauri antes de F4-T05, que altera o rodapé/indicador; corrigir só se afetar o indicador, sem ampliar escopo.
- **F3-T08 concluída** (`docs/composition.md` existe): F4-T04/F4-T12 usam a composição existente; IT-4.02 está desbloqueado quanto ao contrato.
- **F4-T01 `[!]`:** DLL/harness x64 Debug e Release e CTest 2/2 passam. Duas execuções no Sandbox: `Start=E_NOINTERFACE` e, após `IMFActivate`/allocator control, `Start=E_ACCESSDENIED`; sem carga pelo Frame Server, sem quadros, `Remove=E_ACCESSDENIED`, cleanup não aprovado. **ST-4.05** tem evidência limitada à execução isolada registrada (14 fontes sem APIs/caminhos de perfil; ETW sem ocorrência em `WDAGUtilityAccount`); não aprova T01. Ativação in-process e ETW não provam carga pelo serviço.
- **Decisão do usuário (2026-12-09): a Fase 4 não usa VM.** Todo teste ocorre no PC principal mais o Samsung conectado, com as travas da regra "Câmera virtual na máquina principal" de `AGENTS.md`. Isso **substitui** a decisão anterior do mesmo dia (opção A, VM Hyper-V), mantida só como nota histórica na seção 3.6. A inclusão da conta no grupo *Administradores do Hyper-V* já foi concedida, mas **não é mais necessária**.
- **Restrições permanentes:** nenhum driver de kernel experimental (a DLL MF em modo usuário é permitida no host, com travas); nenhum teste manual pelo usuário; LT-4.01 (60 min) **RETIRADO** e contado, nunca PASS; sem `regsvr32` e sem DirectShow; texto de UI só por chaves i18n pt-BR/en; arquivos de código novos ≤ ~300 linhas.

## 2. Objetivo M1 e definição de pronto

- Dispositivo **"LocalCamera"** aparece como webcam no Windows 11, inclusive como entrada do NVIDIA Broadcast, mostrando o vídeo do celular; sem celular, mostra "Aguardando celular…".
- Saída principal NV12 1920×1080 a 30 fps, quadros novos ou último repetido até 1 s e depois placeholder; timestamps monotônicos; o tick nunca espera o pipe.
- Canal app→DLL por named pipe com DACL restrita ao usuário instalador e LocalService; clientes remotos rejeitados; DLL em `C:\Program Files\...` com ACL que impede escrita por usuário comum; CLSID em HKLM, sem `regsvr32`.
- Matriz de apps (AT-4.01–15) e `vcam-probe` validando formato, taxa, jitter, ordem, orientação e placeholder.
- Entrega: todos os testes obrigatórios das Fases 0–4 aprovados (ou desvio aceito formalmente), README com matriz de apps/versões, `docs/tests/fase-4.md` aprovado e tag `v0.1.0`.

## 3. Ambiente de teste no host

**Decisão do usuário (2026-12-09):** sem VM. Todo teste roda no PC principal (Windows 11 Pro, build 26300, NVIDIA RTX 3090 segundo `PROGRESS.md`) mais o Samsung conectado, sob as travas da regra "Câmera virtual na máquina principal" de `AGENTS.md`, que prevalece sobre este texto. Resumo: DLL MF em modo usuário pode ser testada no host; linha de base antes e retorno exato depois, senão parar; preferir câmera de sessão; a IA não aprova UAC; a IA nunca reinicia, suspende, encerra sessão, troca de usuário, cria conta permanente nem muda política.

### 3.1 Protocolo de travas (todo teste H, H+E ou com registro de câmera)

**Antes:**
1. Confirmar que o Samsung alvo foi identificado sem ambiguidade (quando o teste usar S) e que não há app de videoconferência do usuário aberto com a webcam em uso (método de detecção: **a confirmar**; na dúvida, não iniciar).
2. Linha de base de câmeras: enumeração PnP (classes Camera/Image) e enumeração MF, com contagem e nomes sanitizados, **incluindo a webcam física** (se houver). Método exato da enumeração MF: **a confirmar** (sugestão: modo `--enumerate` do harness).
3. Estado do Frame Server: `FrameServer` e `FrameServerMonitor` (status, tipo de início, PID) e eventos de erro recentes (consulta: **a confirmar**).
4. Inventário de resíduos de referência: CLSID/registro COM, DLL e diretório de instalação, regra de firewall, câmera órfã, processos e pipes próprios.
5. Gravar a linha de base em JSON sanitizado antes de qualquer registro e iniciar o watchdog (árvore própria, prazo absoluto, cleanup com prazo).

**Depois (inclusive após falha ou timeout):**
6. Encerrar o processo de teste; câmera de sessão deve sumir sozinha (prazo de espera: **a confirmar**). Remoções persistentes: script idempotente do cartão.
7. Repetir os passos 2–4 e comparar com a base: contagem e nomes de câmeras iguais, `FrameServer`/`FrameServerMonitor` no mesmo estado, inventário de resíduos igual. PID do Frame Server diferente sem reinício planejado conta como divergência a investigar.
8. Divergência: uma remoção idempotente e uma nova comparação. Se persistir: **parar**, registrar bloqueio em `PROGRESS.md`, não iniciar outro teste e obter análise Luna.
9. **Degradação do Frame Server** (travamento, webcam física indisponível, erro persistente): interromper, remover o registro, confirmar a recuperação e registrar o bloqueio. Reiniciar o serviço só pelo caminho elevado autorizado (3.3) e só em FT-4.02.

**Campos de evidência (além dos de F4-T01..):** `baseline.json`, `after.json` e `diff`; tipo de registro (sessão/persistente/todos os usuários); elevação usada (sim/não e qual caminho); resultado do inventário de resíduos; estado do Frame Server antes/depois; webcam física presente antes/depois; classificação final (verde, interrompido, degradação). Sem serial, IP, usuário nem saída bruta.

### 3.2 Registro da câmera: sessão x persistente por cartão

| Cartão | Registro | Elevação | Observação |
|---|---|---|---|
| T01, T02 (reconexão), T04 (pipe real), T11, T12 | Câmera de **sessão** (`Lifetime_Session`, `Access_CurrentUser`; **a confirmar** contra o harness, hoje com `Lifetime_System`) | Ver abaixo | Preferência da regra do host |
| T05 | Sessão para AT-4.13; FT-4.03 (remover DLL com câmera em uso) exige DLL instalada | FT-4.03: H+E | |
| T06 | **Persistente/todos os usuários** (exigido pelo cartão) | H+E (HKLM, `Program Files`, firewall) | Remoção idempotente + verificação de resíduos obrigatórias |
| T09 | Persistente quando o cenário depender do instalador de T06; sessão nos demais (**a confirmar** por ID) | H+E onde persistente | FT-4.02 reinicia o Frame Server: H+E |
| T10 | Câmera de sessão ou instalada (como T12/T06) | Instalação de apps de terceiros: ver 9.c | |

**Achado de leitura (a confirmar com Luna):** o harness atual (`virtualcam/harness/run-in-sandbox.ps1`) grava o CLSID da media source em `HKLM\SOFTWARE\Classes\CLSID`. Câmera de sessão só dispensa persistência do **objeto câmera**; se o Frame Server (LocalService) não resolver CLSID em HKCU, até a viabilidade de T01 exige escrita em HKLM e, portanto, elevação. Isso coloca a decisão 9.a no caminho crítico, antes de T01.

### 3.3 Caminho de elevação (decisão 9.a)

A IA **não aprova UAC** nem altera permissões. Ações que exigem elevação: CLSID em HKLM, cópia para `C:\Program Files\LocalCamera\` com ACL, regra de firewall, reinício do Frame Server, ETW Kernel-File de ST-4.05 (**a confirmar**) e instaladores de terceiros. Opções, todas **a confirmar** e dependentes do usuário:
- **E1.** Tarefa agendada de escopo estreito, criada uma única vez pelo usuário em sessão elevada por ele, com ação fixa (script do repositório com hash/caminho fixos), parâmetros validados, log e remoção documentada; a IA só a dispara, sem UAC. Riscos: superfície de escalada e configuração persistente, por isso decisão do usuário.
- **E2.** Qualquer outro mecanismo que o usuário autorize e que dispense a IA de tocar em UAC.
- **E3.** Sem caminho: todo critério H+E fica **bloqueado/PENDENTE** (lista em 3.4, incluindo FT-4.02, que reinicia o Frame Server, e AT-4.12), e só H0 e H sem HKLM avançam.

Qualquer caminho precisa: lista fechada de ações, idempotência, log, nada de comando arbitrário e remoção total.

### 3.4 O que fica impossível ou condicionado no host

Conferido contra `F4-CARDS.md` e os cartões T04, T07, T09 e T10. Os cartões T04, T06, T07 e T09 receberam uma nota de ambiente (2026-12-09) que remete a este plano e ao `AGENTS.md`; seus critérios e metas não mudaram.

| ID | Motivo | Classificação |
|---|---|---|
| FT-4.05 (suspender/retomar) | A IA nunca suspende o host | **X: PENDENTE/desvio** |
| FT-4.06 (troca/encerramento de sessão) | Logoff/troca de usuário proibidos | **X: PENDENTE/desvio** |
| FT-4.09 (RDP) | Sessão RDP segunda ou reconexão altera/bloqueia a sessão do console; sem segunda sessão não há equivalente | **X: PENDENTE/desvio** (ou PC secundário, 9.b) |
| AT-4.12 (assistente, conta sem privilégio) | O registro exige elevação (caminho 9.a); depois o app roda sem elevação na sessão atual, cujo token já é não elevado. A equivalência entre um token não elevado de conta administradora e uma conta comum é **a confirmar** | **H+E** (depende de 9.a); se a equivalência não for aceita, PENDENTE/desvio |
| ST-4.01 (segundo usuário local) | Exige segunda conta; criação de conta permanente proibida; senha não manuseável | **X: PENDENTE/desvio** (token restrito do mesmo usuário não prova o mesmo; equivalência **a confirmar**) |
| ST-4.02 (cliente remoto) | Exige segunda máquina; loopback SMB como equivalente: **a confirmar** | **X** sem PC secundário (9.b) |
| FT-4.02 (reiniciar Frame Server) | Elevação e risco à webcam do usuário | **H+E**; sem 9.a: PENDENTE |
| FT-4.03, FT-4.04, ST-4.03, ST-4.06 | HKLM, `Program Files`, ACL, firewall | **H+E**; sem 9.a: PENDENTE. ST-4.03 com token não elevado do usuário administrador como "conta comum": equivalência **a confirmar** |
| FT-4.10 (OBS VirtualCam) | Instalar filtro DirectShow de terceiros no host (elevação, resíduo) | **H+E** e decisão 9.c; senão PENDENTE |
| ST-4.05 | ETW Kernel-File pode exigir elevação (**a confirmar**) | **H+E** |
| T01 (viabilidade) e demais com CLSID em HKLM | Ver achado em 3.2 | **H+E** (**a confirmar**) |
| AT-4.14, PT-4.04, RS-S.b, RS-S.d | Samsung na mesma rede do host; regra de firewall da porta (verificar se a existente da F3 basta, **a confirmar**) | **H+S** |
| AT-4.01, AT-4.15 | Broadcast no host com RTX 3090: viável em tese (**a confirmar**) | **H**, após instalar o app (9.c) |

**Candidatos a PENDENTE/desvio por impossibilidade no host:** FT-4.05, FT-4.06, FT-4.09, ST-4.01, ST-4.02 (5 IDs), mais os **condicionados** a 9.a (ver 3.3). Nenhum cartão exige reinício do Windows; confirmar durante F4-T06 que instalar e remover não pedem reinício.

### 3.5 Primeiro passo (M1.a): viabilidade da câmera de sessão no host

1. Luna, somente leitura: levantar do harness e dos cartões quais ações exigem elevação (CLSID em HKLM, local da DLL, ACL) e se `Lifetime_Session` com `Access_CurrentUser` basta.
2. Linha de base (3.1, passos 1–5).
3. Com caminho elevado autorizado (9.a), registrar o CLSID, `Start` da câmera de sessão, comprovar que `FrameServer` carrega a DLL e ler amostras NV12; encerrar e provar o retorno à base (passos 6–8). Sem caminho elevado e se o CLSID exigir HKLM: parar aqui, PENDENTE, seguir só com H0.
4. **Risco de recorrência:** o `E_ACCESSDENIED` do Sandbox pode repetir no host (**a confirmar**). Hipóteses a verificar só por leitura: DLL em diretório não legível por LocalService (o build está em `D:\Repositorios\...`), identidade/sessão, consentimento de privacidade da câmera (sem alterar políticas nem o ConsentStore do host). Duas falhas no mesmo ponto: parar, registrar, análise Luna, replanejar (R-02).

### 3.6 Histórico (superado em 2026-12-09)

Tentativas anteriores (Windows Sandbox e VM Hyper-V) e a decisão da opção A de VM, tomada no mesmo dia e depois substituída. A pré-checagem do host (build 26300, 64 GB de RAM, `vmms` em execução) e a inclusão no grupo Hyper-V ficam apenas como registro; nenhuma ação de VM ou ISO é necessária.

#### Tentativas

| Tentativa | Resultado | Leitura |
|---|---|---|
| Windows Sandbox (`virtualcam/harness/run-windows-sandbox.ps1`, `.wsb` sem rede, vGPU, clipboard, impressora, áudio e vídeo) | `MFCreateVirtualCamera` OK; `Start` falhou `E_NOINTERFACE` (corrigido) e depois `E_ACCESSDENIED` (`0x80070005`); `Remove=E_ACCESSDENIED`; exit code nulo no runner | Sem carga pelo Frame Server nem cleanup. Causa do `E_ACCESSDENIED` não demonstrada. Não repetir a mesma configuração |
| VM Hyper-V (autorizada pelo usuário, sem passthrough) | `Get-VM` negou acesso à conta atual; nenhuma VM criada; nenhum hypervisor/ISO alternativo encontrado em `C:\` | Falta permissão da sessão e imagem do guest |
| Revisão estática Luna (2026-11-23) | Sem runner/VM alternativo aprovado nem correção estática para o `E_ACCESSDENIED` | Mantido bloqueado |

`<VideoInput>Disable</VideoInput>` no `.wsb` pode impedir apps que usam vídeo; habilitar compartilharia a webcam do host e não foi tentado. Não ligar.

#### Opções avaliadas e decisão de VM (obsoletas)

Em 2026-12-09, antes da decisão final, foram comparadas VM Hyper-V (A), PC secundário (B), diagnóstico do Sandbox (C) e runner em nuvem (D), e escolhida A, com pré-checagem do host (build 26300, `vmms` ativo, 64 GB de RAM) e pedido de inclusão no grupo *Administradores do Hyper-V* e de uma ISO do Windows 11. **Tudo isso está superado** pela decisão de não usar VM. Permanece útil só a opção B (PC secundário) como alternativa para os IDs impossíveis no host (decisão 9.b). Nenhuma VM, ISO ou snapshot é necessário.

### 3.7 Critérios de "ambiente pronto no host" (M1.a)

1. Windows 11 x64, build ≥ 22000 (mínimo documentado de `MFCreateVirtualCamera`); build registrado (sanitizado).
2. Frame Server (`FrameServer`/`FrameServerMonitor`) presente e consultável; linha de base de câmeras e de serviço registrada pelo protocolo 3.1.
3. Decisão 9.a tomada (caminho elevado) ou registrada a ausência, com os IDs H+E marcados PENDENTE.
4. Script de remoção/inventário de resíduos idempotente e revisado por Luna antes do primeiro registro (substitui snapshot/rollback; não há rollback automático no host).
5. Sem dados pessoais nem credenciais reais; contas de apps de videochamada apenas dedicadas de teste (decisão 9.c).
6. Rede: Samsung na mesma LAN do host e porta TCP configurada (padrão 48650) acessível, sem exposição externa; regra de firewall atual da F3 verificada (**a confirmar**).
7. **Prova de cleanup** por teste (passos 6–8 de 3.1); falha bloqueia novos testes até resolver.
8. Prova de viabilidade (seção 3.5): `Start` da câmera retorna sucesso e o Frame Server carrega a DLL; classificar com Luna. Se `E_ACCESSDENIED` persistir, replanejar (R-02), sem repetir cegamente.

**Decisões do usuário para destravar:** 9.a (caminho elevado) é a que destrava T01; 9.b define o destino dos IDs impossíveis no host. Detalhes na seção 9.

## 4. Caminho crítico e DAG

```text
F4-CARDS(ok) -> T01 -> T02 -> T03 ----------------------+
                  |      |                              |
                  |      +--> T04 <- F3-T08(ok)         v
                  |            |  \                     T12 <- T11 <- T04
                  |            |   +--> T11 ------------^      |
                  +--> T06 <---+                                 v
                        |  \                        T09 <- T03,T06,T12
                        v   v                                    |
                        T05 --> T07 ---------------> T10 <- T09,T12
T08 (N/A, so registro)                                  |
F4-GATE <- T10, T11, T12
```

Arestas exatas: T01←CARDS; T02←T01; T03←T01,T02; T04←T02,F3-T08; T06←T01,T04; T05←T04,T06; T07←T05; T11←T04; T12←T03,T04,T11; T09←T03,T06,T12; T10←T07,T09,T12; GATE←T10,T11,T12.

**Caminho crítico:** T01 → T02 → T04 → T11 → T12 → T09 → T10 → GATE. T01 é a porta de tudo e depende da viabilidade no host (3.5) e, provavelmente, da decisão 9.a. T06→T05→T07 corre em paralelo com T11→T12 (junta-se em T10).

**Paralelismo (somente sem compartilhar build, câmera/Frame Server, porta, Samsung ou fixture mutável; um editor por cartão/arquivo). No host só roda um teste com câmera por vez, pois todos dividem o mesmo Frame Server e a mesma enumeração de linha de base:**

| Pode correr junto | Condição |
|---|---|
| M1.a (viabilidade no host) × planejamento/revisão dos cartões e análises Luna | Nenhum dependente é implementado antes da dependência `[x]` |
| T05/T07 (frontend, `pnpm`) × T11/T12 (Rust/C++ e harness) | Só depois de T06/T04; testes H0 em paralelo, mas nunca dois testes com câmera/Frame Server/Samsung/porta ao mesmo tempo |
| T09 (cenários curtos) × análise do texto de T10 | Sem usar a mesma câmera/Samsung/porta |
| Escrever `scripts/tests/fase-4-*.ps1` e revisá-los por AST/estático | Execução serializada, sob o protocolo 3.1 |

**Trabalho sem registro de câmera nem Frame Server (H0):** CTest de T02/T03 (UT-4.01–04, ST-4.04 sobre o cliente do pipe e o scheduler com relógio virtual, "sem `Sleep` real"); `cargo test -p desktop --lib vcam` e clippy de T04 (UT-4.05–08, contagem, descarte com consumidor lento, construção da DACL); testes de componente/typecheck/lint de T05/T07; `cargo test -p desktop --lib vcam::metrics` de T11; `cargo test -p vcam-probe` e `--help` de T12. Com o host como ambiente único, o harness `fase-4-metrics.ps1` de T11 (IT-4.07, PT-4.02, PT-4.05) roda no host; se precisa de consumidor de pipe sintético ou do consumidor real (`vcam-probe`) é **a confirmar** nos cartões, e a CPU só vale se o runner for "comparável" ao especificado (cartão T11). Todo critério que depende de Frame Server, instalação, app de terceiros ou Samsung roda em H, H+E ou H+S, sob as travas 3.1; critério que depende de outra conta, cliente remoto, suspensão, sessão ou RDP é **X** (seção 3.4). Execuções H0 ficam classificadas como unitárias e não aprovam critérios reais.

## 5. Plano por cartão

Evidência: `docs/tests/evidence/fase-4/<cartão>/<ID>.json` (convenção proposta, a confirmar contra a de `evidence/fase-3`). Campos sanitizados: ID/critério, commit e build (config, versão do Windows), tipo de ambiente (H0/H/H+E/H+S; Samsung identificado sem serial) e `baseline.json`/`after.json` conforme 3.1, início/fim, prazo, código de saída real, métricas (contagens, p50/p95, fps), resultado classificado, estado de cleanup. Nunca serial, IP, usuário, token, saída ADB bruta, screenshot com conteúdo de terceiros.

### F4-T01 — Base da DLL Media Foundation
- **Objetivo:** `virtualcam/` com media source COM mínima que o Frame Server carrega, com padrão sintético.
- **Dependências:** F4-CARDS. Estado `[!]`; replanejado para o host (M1.a, seção 3.5).
- **Arquivos:** `virtualcam/` (CMake, `src/`, `include/`, `tests/`, `harness/virtual_camera_harness.cpp`, `harness/run-windows-sandbox.ps1`; o runner de host é um script novo ou adaptação, **a confirmar**, sem alterar o escopo do cartão).
- **Passos:** (1) M1.a: linha de base e viabilidade no host; (2) revisar o runner (timeout/árvore, exit code, inventário de resíduos, remoção idempotente) e obter revisão Luna independente antes de executar; (3) harness cria a câmera com `SoftwareCameraSource` e `Access_CurrentUser`, preferindo `Lifetime_Session` (hoje `Lifetime_System`; mudança de tempo de vida: **a confirmar** quanto à justificativa exigida pelo cartão/ADR), enumera, lê amostras pela source do symbolic link, remove e reenumera; (4) provar ativação por `FrameServer`/`FrameServerMonitor`; (5) repetir ST-4.05 no host se a versão mudou; (6) Debug+Release+CTest; (7) Luna e commit.
- **Testes:** ST-4.05 (**H+E**, rastreamento de I/O; elevação para ETW **a confirmar**; ≤10 min). Prova de carga e cleanup sem ID próprio (**H+E** se o CLSID exigir HKLM, 3.2).
- **Evidência:** `F4-T01/frameserver-load.json`, `st-4.05.json` (processo que carregou a DLL, contagem de amostras NV12 lidas, I/O em perfil = 0, `baseline.json`/`after.json` de câmeras e Frame Server, resíduos = 0).
- **Critério (cartão):** DLL x64 enumerada/carregada por harness MF automatizado e entrega o padrão sintético; CTest passa; ST-4.05 sem I/O no perfil; variante/parâmetros justificados por S1/ADR; cleanup comprovado; nenhum driver experimental no host.
- **Riscos:** `E_ACCESSDENIED` persiste ou recorre no host (R-02); elevação indisponível (R-14); Frame Server/webcam degradados (R-13); DLL não carrega sem assinatura (R-04); build do Windows < 22000.
- **Commit:** `feat(camera-virtual): criar base Media Foundation (F4-T01)`.

### F4-T02 — Cliente do canal na DLL
- **Objetivo:** cliente do named pipe (ADR 0003) lendo `{w,h,format,seq,ptsUs}` + quadro NV12 sem bloquear o tick.
- **Dependências:** T01.
- **Arquivos:** módulo do cliente em `virtualcam/src` e testes em `virtualcam/tests`; formato de serialização compartilhado com o emissor Rust (T04). Nome do pipe do produto: **a confirmar** (ADR cita `\\.\pipe\LocalCameraSpike` do spike).
- **Passos:** (1) definir/testar serialização do cabeçalho; (2) leitura limitada, validação de dimensões/formato antes de alocar; (3) reconexão; (4) leitura lenta/pipe ausente não bloqueiam `RequestSample`; (5) testes truncado/gigante/formato desconhecido com timeout; (6) no host (**H**, câmera de sessão), desconexão/reconexão com pipe real. Alinhar o diretório de build: T01 usa `build/virtualcam-vs2022`, T02/T03 `build/virtualcam` (**a confirmar**, só ajustar caminho do comando).
- **Testes:** UT-4.01 e ST-4.04 (H0, CTest, segundos); reconexão (H, ≤10 min).
- **Evidência:** `F4-T02/ctest.json`, `reconnect.json` (casos, códigos de saída, memória máxima observada).
- **Critério (cartão):** todos os casos UT-4.01/ST-4.04 passam; memória limitada por tamanho máximo validado; pipe ausente/truncado/lento não bloqueia a source e permite reconexão; protocolo coincide com o emissor Rust, sem segredo nem endereço remoto.
- **Riscos:** divergência de protocolo com Rust (R-08); regras de aceite/ignora/fecha mal especificadas (a confirmar nos testes do cartão).
- **Commit:** `feat(camera-virtual): ler quadros pelo pipe na DLL (F4-T02)`.

### F4-T03 — Placeholder e temporização
- **Objetivo:** 30 fps monotônicos; novo quadro, repetir até 1 s, depois placeholder pré-renderizado.
- **Dependências:** T01, T02.
- **Arquivos:** scheduler/placeholder em `virtualcam/src`; testes; chaves i18n pt-BR/en do texto "Aguardando celular…" (se o fluxo de localização não existir para NV12 embutido, **parar e pedir decisão**, conforme o cartão).
- **Passos:** (1) gerar/embutir placeholder NV12 com logotipo; (2) scheduler independente do pipe, limite de 1 s; (3) relógio monotônico, timestamps não decrescentes; (4) testes com relógio virtual (atraso, desconexão, relógio civil voltando).
- **Testes:** UT-4.02, UT-4.03, UT-4.04 (H0, CTest, sem `Sleep` real).
- **Evidência:** `F4-T03/ctest.json`.
- **Critério (cartão):** UT-4.02–04 verdes; tick não espera o pipe; placeholder após 1 s sem quadro.
- **Riscos:** texto de UI no binário fora do contrato i18n (R-09); jitter real só medido em T12 (R-03).
- **Commit:** `feat(camera-virtual): adicionar placeholder e scheduler de 30 fps (F4-T03)`.

### F4-T04 — Servidor Rust do canal
- **Objetivo:** módulo `vcam/` no desktop: pipe local com DACL (usuário instalador + S-1-5-19), contagem de clientes, envio NV12 a 30 fps só com consumidor, contrapressão.
- **Dependências:** T02, F3-T08 (ok).
- **Arquivos:** `apps/desktop` (crate `desktop`, módulo `vcam`), usando a composição NV12 existente (`docs/composition.md`); sem segunda regra de rotação/espelho/letterbox.
- **Passos:** (1) usar a composição única; (2) pipe com DACL e rejeição de remotos; (3) detecção/estado/contagem; (4) escrita não bloqueante, descarte contado, memória limitada; (5) testes unitários em H0; (6) pipe cheio com pipe real no host (**H**); DACL/acesso com usuário distinto e cliente remoto só se houver harness fiel e seguro; sem criar conta nem segunda máquina, ficam **X**.
- **Testes:** UT-4.05–08 (H0); FT-4.07 (H); ST-4.01 (**X**: segundo usuário local); ST-4.02 (**X** sem 2ª máquina, decisão 9.b). Cada ≤10 min.
- **Evidência:** `F4-T04/ut-4.05-08.json`, `st-4.01.json` (código de erro recebido, ex.: acesso negado), `st-4.02.json`, `ft-4.07.json` (drops contados, memória, UI responsiva).
- **Critério (cartão):** UT-4.05–08, FT-4.07 e ST-4.01/02 passam ou têm limitação exata registrada sem promoção indevida; estado/contadores refletem conexão real; pipe cheio não bloqueia UI nem cresce memória; composição vem de F3-T08.
- **Riscos:** DACL (R-05) com ST-4.01/02 sem equivalente no host; regressão do desvio PT-3.02 (R-03).
- **Commit:** `feat(camera-virtual): criar servidor Rust do named pipe (F4-T04)`.

### F4-T06 — Instalação de desenvolvimento
- **Objetivo:** `scripts/dev-setup.ps1` (+ `-Uninstall`) idempotente, com ACL restritiva.
- **Dependências:** T01, T04.
- **Arquivos:** `scripts/dev-setup.ps1`, `scripts/tests/fase-4-install.ps1`.
- **Passos:** (1) preflight (Windows, arquitetura, artefatos, permissões); (2) copiar a DLL para `C:\Program Files\LocalCamera\` com ACL sem escrita para usuários comuns, mantendo leitura/execução ao Frame Server; (3) CLSID em HKLM com `Threading=Both`, câmera por `MFCreateVirtualCamera`, sem `regsvr32`; (4) regra de firewall de entrada apenas para a porta TCP configurada (padrão 48650; se não derivável da configuração, parar e pedir decisão); (5) `-Uninstall` idempotente, sem tocar em itens alheios; (6) testes no host (**H+E**): sucesso, repetição, DLL ausente, câmera em uso, tentativa sem privilégio (token não elevado do usuário; equivalência a "conta comum" **a confirmar**), cleanup. Registro **persistente/todos os usuários** exigido pelo cartão, com protocolo 3.1 e verificação de resíduos (CLSID, DLL, regra, câmera órfã).
- **Testes:** FT-4.04, ST-4.03, ST-4.06 (**H+E**; sem a decisão 9.a ficam PENDENTES; ≤10 min cada).
- **Evidência:** `F4-T06/ft-4.04.json`, `st-4.03.json` (tentativa de escrita negada), `st-4.06.json` (inventário antes/depois: DLL, CLSID, regra, câmera).
- **Critério (cartão):** instalar/remover idempotente com sistema limpo; ACL impede escrita por usuário comum; FT-4.04 e ST-4.03/06 por harness fiel ou PENDENTES; `regsvr32` e DirectShow ausentes do fluxo.
- **Riscos:** elevação sem automação segura (R-14), resíduos no PC principal (R-15), DACL/ACL (R-05); desvio de script de desenvolvimento para instalador de produção (fora de escopo, F9).
- **Commit:** `feat(installer): adicionar setup de desenvolvimento da vcam (F4-T06)`.

### F4-T05 — Indicador de câmera virtual
- **Objetivo:** rodapé com os quatro estados reais (não registrada/registrada/em uso/erro com causa).
- **Dependências:** T04, T06.
- **Arquivos:** `apps/desktop` `features/vcam` e i18n pt-BR/en em `@localcamera/shared` (caminhos exatos a confirmar no código).
- **Passos:** (1) consumir estado/contagem de `vcam/`; "em uso" nunca inferido pela existência da câmera; (2) renderizar estados e causa; (3) i18n, teclado e leitor de tela; (4) testes de componente; (5) integração com pipe real (**H**) e erro de remoção (**H+E**), ou registrar bloqueio. Antes: verificar a sobreposição da HealthBar no Tauri (seção 1).
- **Testes:** AT-4.13 (H, harness automatizado; ≤10 min); FT-4.03 (**H+E**, DLL instalada removida com câmera em uso; ≤10 min); typecheck, lint e componentes em H0.
- **Evidência:** `F4-T05/at-4.13.json`, `ft-4.03.json` (estados observados via automação desktop, sem screenshot com conteúdo alheio).
- **Critério (cartão):** quatro estados e causa a partir de dados reais; AT-4.13/FT-4.03 em harness automatizado, senão PENDENTES; testes, typecheck, lint e paridade pt-BR/en passam.
- **Riscos:** automação da UI Tauri no host (a confirmar); erro de remoção em `danger` sem crash.
- **Commit:** `feat(desktop): indicar estado da câmera virtual (F4-T05)`.

### F4-T07 — Assistente de primeiro uso
- **Objetivo:** detectar "não registrada" e oferecer **Corrigir** (UAC uma vez) reutilizando o instalador de T06.
- **Dependências:** T05.
- **Arquivos:** `features/vcam` (assistente), chaves i18n; sem duplicar lógica de registro.
- **Passos:** (1) assistente só no estado não registrado; (2) "Corrigir" chama o helper de T06; (3) erro/cancelamento recuperáveis, sem loop de UAC; (4) automatizar primeiro uso e cancelamento por testes de componente (H0); o UAC real de "Corrigir" e a conta sem privilégio não são automatizáveis no host.
- **Testes:** AT-4.12 (**H+E**: registro pelo caminho elevado 9.a e depois o app executado sem elevação na sessão atual; equivalência com conta comum **a confirmar**; ≤10 min se um dia executado).
- **Evidência:** `F4-T07/at-4.12.json`.
- **Critério (cartão):** assistente só para não registrado e some após registrado real; falha/cancelamento recuperáveis; AT-4.12 em ambiente isolado (no host: H+E, ver §3.4); testes, typecheck, lint, pt-BR/en.
- **Riscos:** a IA não aprova UAC (R-14); sem forma segura, AT-4.12 PENDENTE/desvio.
- **Commit:** `feat(desktop): adicionar assistente de primeiro uso da vcam (F4-T07)`.

### F4-T08 — Plano B DirectShow (N/A)
- **Objetivo:** só registrar N/A (ADR 0002). Não criar filtro, registro, pacote ou fallback.
- **Dependências:** F4-CARDS. **Passos:** registrar N/A e link ao ADR em `PROGRESS.md`; `rg` de verificação do cartão. **Testes:** nenhum. **Evidência:** saída do `rg`. **Critério:** status N/A e nenhum artefato DirectShow. **Commit:** `docs: encerrar F4-T08 como N/A por ADR 0002`.

### F4-T11 — Métricas do canal
- **Objetivo:** fps entregue, descartes e latência recepção→entrega, sem bloquear o frame path nem registrar payload.
- **Dependências:** T04.
- **Arquivos:** `vcam::metrics` no desktop; `scripts/tests/fase-4-metrics.ps1`.
- **Passos:** (1) identificar timestamps de recepção/entrega e documentar unidade, relógio e população do p95; (2) métricas agregadas locais; (3) sem alocação/cópia extra nem bloqueio; (4) harness 1080p30 que calcula p95, fps, drops e CPU, separando carga inicial de regime; (5) comparar CPU em runner/configuração comparáveis; senão, resultado inconclusivo.
- **Testes:** IT-4.07, PT-4.02, PT-4.05 (no host, **H**; consumidor sintético ou real: **a confirmar**; cada ≤10 min; `cargo test ...vcam::metrics` em H0).
- **Evidência:** `F4-T11/it-4.07.json`, `pt-4.02.json`, `pt-4.05.json` (p50/p95 em ms, fps, drops, CPU % de um núcleo, duração do regime, ambiente).
- **Critério (cartão):** dados brutos sanitizados, método e ambiente registrados; p95 ≤30 ms, CPU ≤5% de um núcleo, zero drops em regime; desvio explícito, nunca conformidade; sem bloqueio nem payload/segredos.
- **Riscos:** PT-4.02 sem runner comparável (inconclusivo); herança do p95 elevado da F3 (R-03).
- **Commit:** `feat(camera-virtual): instrumentar métricas do pipe (F4-T11)`.

### F4-T12 — `vcam-probe` e integração
- **Objetivo:** `tools/vcam-probe`, consumidor MF independente, e integração mock → desktop → câmera virtual.
- **Dependências:** T03, T04, T11.
- **Arquivos:** `tools/vcam-probe` (crate `vcam-probe`), `scripts/tests/fase-4-vcam-integration.ps1`; fixtures `pattern1080.h264` e `mock-sender` existentes.
- **Passos:** (1) probe que abre a câmera como app qualquer e coleta N quadros sem alterar estado externo; (2) valida resolução, formato, fps, jitter, sequência `lc-pattern`, quadrantes/orientação, placeholder; JSON e exit ≠ 0 em falha; (3) harness liga `mock-sender` à composição de F3-T08 e ao servidor de T04, sem duplicar orientação; (4) transições, perda, dois probes; (5) reutilizar evidência aprovada da mesma versão; o jitter de 5 min só roda se não houver evidência equivalente; (6) **RS-S.b:** celular real (Samsung por ADB) → desktop → `vcam-probe` por 1 min.
- **Testes:** IT-4.01 (60 s), IT-4.02, IT-4.03, IT-4.04, IT-4.05, IT-4.06, PT-4.01 (5 min), PT-4.03, RS-S.b (1 min). Todos em **H** (RS-S.b em **H+S**), câmera de sessão onde possível; ≤10 min.
- **Evidência:** `F4-T12/it-4.0x.json`, `pt-4.01.json` (σ do intervalo, maior intervalo), `pt-4.03.json`, `rs-s-b.json` (JSON do probe, contagem de perdidos/repetidos/fora de ordem).
- **Critério (cartão):** IT-4.01–06 e PT-4.01/03 passam com JSON reproduzível e cleanup; probe falha em formato, taxa, jitter, ordem, orientação ou placeholder incorretos; sem dependência de GPU nem alegar equivalência com apps reais.
- **Riscos:** jitter da DLL no host (R-03); IT-4.05 pode resultar em comportamento documentado; RS-S.b exige o Samsung alcançar a porta do host (firewall, a confirmar).
- **Commit:** `feat(camera-virtual): criar vcam-probe e integração (F4-T12)`.

### F4-T09 — Ciclo de vida e testes por ciclos
- **Objetivo:** automatizar ciclo de vida, reconexão, estabilidade e abrir/fechar, com métricas e cleanup.
- **Dependências:** T03, T06, T12.
- **Arquivos:** `scripts/tests/fase-4-lifecycle.ps1` (`-Scenario short|...`), coleta seletiva de handles/memória/fps.
- **Passos:** (1) harness que controla probe, mock-sender e desktop; (2) cada falha com cleanup idempotente sem tocar em processos/serviços alheios; (3) reinício do Frame Server só pelo caminho elevado autorizado (9.a), sem mock de evento; suspensão e troca/encerramento de sessão **não** rodam no host (a IA não as executa): **X**; (4) reutilizar evidência aprovada; (5) cenários de ciclos com limite de 10 min cada, sob o protocolo 3.1 a cada cenário.
- **Testes:** AT-4.07/08/09/11, FT-4.01/08, LT-4.02 (100 conexões), LT-4.03 (200 aberturas) em **H** (**H+E** onde dependerem do instalador de T06); FT-4.02 em **H+E**; **FT-4.05 e FT-4.06 em X** (PENDENTE/desvio, 9.b); cada ≤10 min. **LT-4.01 RETIRADO** (lista própria, sem PASS).
- **Evidência:** `F4-T09/<ID>.json`/CSV (ciclos, handles antes/depois, fps, tempo de retorno em FT-4.05 ≤5 s, câmeras fantasma = 0, cleanup).
- **Critério (cartão):** AT/FT/LT por automação fiel com handles, memória, fps, estado e cleanup verificáveis; LT-4.02/03 ≤10 min, excedente = incompleto; nenhum processo/serviço alheio afetado.
- **Riscos:** R-06 (Frame Server), R-13 (webcam do usuário degradada), R-07 (suspensão/sessão impossíveis no host); sem equivalente seguro, IDs ficam PENDENTES.
- **Commit:** `test(camera-virtual): automatizar ciclo de vida e soaks (F4-T09)`.

### F4-T10 — README e matriz de compatibilidade
- **Objetivo:** documentar requisitos, instalação, limitações e a matriz de apps/versões efetivamente testados.
- **Dependências:** T07, T09, T12.
- **Arquivos:** `README.md`, `docs/tests/fase-4.md`.
- **Passos:** (1) instalação/remoção conforme ADR 0002 e T06; (2) matriz com app, versão, build do Windows, cenário, resultado, data e link da evidência; (3) executar cada app por harness sob controle da IA (ADB no celular); (4) `vcam-probe` não substitui Broadcast/Meet/Zoom/Teams/Discord; (5) sem automação equivalente, ID PENDENTE com a limitação exata; (6) PT-4.04 com a mesma origem/destino/unidade do critério.
- **Testes:** AT-4.01–06, AT-4.10, AT-4.14, AT-4.15, FT-4.09 (RDP), FT-4.10 (coexistência com OBS VirtualCam), PT-4.04 (celular real → Meet ≤250 ms Wi-Fi; USB só na Fase 5) e **RS-S.d** (Zoom/Meet vendo a câmera). Ambiente: **H** com apps reais instalados no host (decisão 9.c); **H+S** para AT-4.14/PT-4.04/RS-S.d; **H+E** para FT-4.10 (instalar OBS VirtualCam); **X** para FT-4.09 (RDP; PENDENTE/desvio, 9.b); AT-4.01/15 (Broadcast) no host com a RTX 3090, **a confirmar**; cada ≤10 min. Apps de terceiros devem ser configurados para selecionar a câmera "LocalCamera", sem tocar na webcam física.
- **Evidência:** `F4-T10/<ID>.json` + matriz no relatório (nome/versão do app, resultado, método).
- **Critério (cartão):** README/relatório refletem configuração, versões e resultados reais, sem alegar compatibilidade não testada; IDs com evidência fiel ou PENDENTES; PT-4.04 só aprovado com medição celular real → Meet.
- **Riscos:** automatizar UI de apps de terceiros e contas (R-04, R-10); instalação de apps de terceiros no PC principal (R-15); método de latência (decisão 9.d).
- **Commit:** `docs(camera-virtual): documentar instalação e matriz de apps (F4-T10)`.

### F4-GATE — Aprovação da Fase 4 / M1
Ver seção 10. Dependências: T10, T11, T12. Commit: `docs(camera-virtual): consolidar gate da Fase 4 (F4-GATE)`.

## 6. Matriz de rastreabilidade (54 IDs)

Estado: **PENDENTE** salvo indicação. "Auto." = método de automação previsto (a confirmar quando indicado). Ambiente: H0, H, H+E, H+S ou **X** = indisponível no host → decisão 9.b (convenções no início do documento). Toda linha H+E fica PENDENTE sem a decisão 9.a.

| ID | Cartão | Amb. | Automação | Estado |
|---|---|---|---|---|
| UT-4.01 | T02 | H0 | CTest (cliente do pipe) | PENDENTE |
| UT-4.02 | T03 | H0 | CTest | PENDENTE |
| UT-4.03 | T03 | H0 | CTest, relógio virtual | PENDENTE |
| UT-4.04 | T03 | H0 | CTest, relógio virtual | PENDENTE |
| UT-4.05 | T04 | H0 | `cargo test` | PENDENTE |
| UT-4.06 | T04 | H0 | `cargo test` | PENDENTE |
| UT-4.07 | T04 | H0 | `cargo test` | PENDENTE |
| UT-4.08 | T04 | H0 | `cargo test` (construção da DACL) | PENDENTE |
| IT-4.01 | T12 | H | probe + mock-sender | PENDENTE |
| IT-4.02 | T12 | H | probe, `--rotation-hint 90`, entrada 4:3 | PENDENTE |
| IT-4.03 | T12 | H | probe sem celular | PENDENTE |
| IT-4.04 | T12 | H | probe + mock conecta/desconecta | PENDENTE |
| IT-4.05 | T12 | H | dois probes | PENDENTE |
| IT-4.06 | T12 | H | mock `--loss 5` com seed | PENDENTE |
| IT-4.07 | T11 | H | `fase-4-metrics.ps1` | PENDENTE |
| AT-4.01 | T10 | H (RTX 3090; Broadcast no host a confirmar) | harness do app Broadcast (a confirmar) | PENDENTE |
| AT-4.02 | T10 | H | harness Câmera do Windows (a confirmar) | PENDENTE |
| AT-4.03 | T10 | H | harness Chrome/Meet (a confirmar) | PENDENTE |
| AT-4.04 | T10 | H | harness OBS (a confirmar) | PENDENTE |
| AT-4.05 | T10 | H | harness Zoom e Teams (a confirmar) | PENDENTE |
| AT-4.06 | T10 | H | harness Discord (a confirmar) | PENDENTE |
| AT-4.07 | T09 | H | probe aberto antes do mock | PENDENTE |
| AT-4.08 | T09 | H | desconexão do mock com probe aberto | PENDENTE |
| AT-4.09 | T09 | H | encerrar desktop com probe aberto | PENDENTE |
| AT-4.10 | T10 | H | dois consumidores, comportamento documentado | PENDENTE |
| AT-4.11 | T09 | H | 50 aberturas/fechamentos | PENDENTE |
| AT-4.12 | T07 | **H+E** | registro elevado (9.a) e app sem elevação na sessão atual; equivalência com conta comum a confirmar | PENDENTE |
| AT-4.13 | T05 | H | automação desktop + pipe real | PENDENTE |
| AT-4.14 | T10 | H+S | QR→aprovação→Meet, ADB | PENDENTE |
| AT-4.15 | T10 | H (Broadcast + Zoom, a confirmar) | harness (a confirmar) | PENDENTE |
| FT-4.01 | T09 | H | encerrar desktop à força | PENDENTE |
| FT-4.02 | T09 | H+E | reiniciar Frame Server | PENDENTE |
| FT-4.03 | T05 | H+E | remover DLL com câmera em uso | PENDENTE |
| FT-4.04 | T06 | H+E | `dev-setup.ps1` duas vezes/DLL ausente | PENDENTE |
| FT-4.05 | T09 | **X** | suspender/retomar | PENDENTE/desvio candidato |
| FT-4.06 | T09 | **X** | troca/encerramento de sessão | PENDENTE/desvio candidato |
| FT-4.07 | T04 | H (+H0 unit) | consumidor bloqueado | PENDENTE |
| FT-4.08 | T09 | H | mock `--reconnect 30` | PENDENTE |
| FT-4.09 | T10 | **X** | harness RDP | PENDENTE/desvio candidato |
| FT-4.10 | T10 | H+E | OBS VirtualCam instalado (decisão 9.c) | PENDENTE |
| PT-4.01 | T12 | H | probe, 5 min | PENDENTE |
| PT-4.02 | T11 | H | `fase-4-metrics.ps1` | PENDENTE |
| PT-4.03 | T12 | H | probe | PENDENTE |
| PT-4.04 | T10 | H+S | método a decidir (decisão 9.d) | PENDENTE |
| PT-4.05 | T11 | H | `fase-4-metrics.ps1` | PENDENTE |
| ST-4.01 | T04 | **X** | segundo usuário local | PENDENTE/desvio candidato |
| ST-4.02 | T04 | **X** (2ª máquina, 9.b) | cliente remoto | PENDENTE/desvio candidato |
| ST-4.03 | T06 | H+E | token não elevado tenta substituir a DLL (equivalência a confirmar) | PENDENTE |
| ST-4.04 | T02 | H0 | CTest, mensagens malformadas | PENDENTE |
| ST-4.05 | T01 | H+E (ETW, a confirmar) | inspeção estática + ETW Kernel-File | **PASS limitado** à execução isolada registrada (14 fontes; 0 I/O em perfil); T01 não aprovada; refazer se a versão mudar |
| ST-4.06 | T06 | H+E | `-Uninstall` com inventário | PENDENTE |
| LT-4.01 | T09 | — | soak 60 min | **RETIRADO** (usuário; não é PASS) |
| LT-4.02 | T09 | H | 100 ciclos, ≤10 min | PENDENTE |
| LT-4.03 | T09 | H | 200 ciclos, ≤10 min | PENDENTE |
| RS-S.b | T12 | H+S | celular real → desktop → probe, 1 min | PENDENTE (Fase 4), obrigatório no gate |
| RS-S.d | T10 | H+S | Zoom/Meet vendo a câmera | PENDENTE (Fase 4), obrigatório no gate |

Contagem: UT 8, IT 7, AT 15, FT 10, PT 5, ST 6, LT 3 = 54. RS-S.b/d vêm da F3. **X (5 IDs):** FT-4.05, FT-4.06, FT-4.09, ST-4.01, ST-4.02. **H+E (7 IDs):** FT-4.02, FT-4.03, FT-4.04, FT-4.10, ST-4.03, ST-4.05, ST-4.06 e, a confirmar, qualquer ID de câmera cujo CLSID exija HKLM (3.2). Esses IDs são candidatos a PENDENTE/desvio; **não** há aceitação de desvio por este plano.

## 7. Registro de riscos

| ID | Risco | Impacto | Prob. | Mitigação | Gatilho de replanejamento |
|---|---|---|---|---|---|
| R-01 | ~~Sem ambiente isolado utilizável~~ **Obsoleto** (VM descartada em 2026-12-09; substituído por R-13 a R-15) | — | — | — | — |
| R-02 | Frame Server não carrega a DLL/`Start` com `E_ACCESSDENIED`, que pode recorrer no host | T01 e toda a fase | Média | Prova de viabilidade no host (3.5); análise Luna da causa (identidade, ACL do local da DLL, sessão, atributos); ver ADR 0002 sobre assinatura | Falha repetida 2× no mesmo ponto: parar tentativa, registrar, replanejar (sem trocar de ambiente sem decisão do usuário) |
| R-03 | Jitter/latência fora de meta (PT-4.01/03, IT-4.07), agravado pelo p95 da entrada na F3 | Metas de PT | Média | Tick independente do pipe; métricas de T11 antes de T12; separar trecho F4 do trecho F3 | PT acima da meta em regime: desvio explícito ou análise do gargalo; nunca relaxar a meta |
| R-04 | Compatibilidade de apps (Broadcast, Zoom, Teams, Discord, UWP) e DLL sem assinatura | AT-4.xx | Média | Matriz com versões; certificado de teste só se o Frame Server rejeitar, registrado em ADR (spec §9) | App lista mas sem imagem: investigar com Luna; Broadcast recusar: rever ADR 0002 (decisão do usuário) |
| R-05 | ACL/DACL incorreta (usuário comum escreve a DLL; pipe aberto a terceiros) | Segurança (ST-4.01/02/03) | Média | Teste negativo com token não elevado no host; segundo usuário e cliente remoto são X; construção de DACL por UT-4.08 | Qualquer acesso indevido: bloqueia o cartão |
| R-06 | Reinício do Frame Server/ordem de carga quebram a reconexão | FT-4.02, AT-4.07 | Média | Reconexão idempotente na DLL (T02) e no app (T04); FT-4.02 no host só com 9.a e protocolo 3.1 | Câmera não volta ≤ critério: reabrir T02/T04 |
| R-07 | Suspensão/troca de sessão/RDP não podem ser executados pela IA no host (reformulado; era "equivalência em VM") | FT-4.05/06/09 | Certa | Marcar X; PC secundário só se o usuário decidir (9.b) | Sem decisão: PENDENTE/desvio, gate APROVADA COM DESVIOS só por decisão formal |
| R-08 | Divergência de protocolo C++ ↔ Rust | T02/T04/T12 | Baixa | Serialização testada dos dois lados; fixture comum | Falha em IT-4.01 por formato |
| R-09 | Texto de UI fora do i18n (placeholder, indicador) | Regras do projeto | Baixa | Chaves pt-BR/en; paridade checada | Parar e pedir decisão (cartão T03) |
| R-10 | Contas/serviços de terceiros indisponíveis; Broadcast no host a confirmar (RTX 3090) | AT-4.01/05/06/14/15, RS-S.d | Alta | Decisão 9.c; contas de teste dedicadas | Sem conta/Broadcast: IDs PENDENTES e gate APROVADA COM DESVIOS só por decisão formal |
| R-11 | Teste excede 10 min ou deixa processo residual | Evidência inválida | Média | Watchdog por árvore, prazo absoluto, cleanup com prazo | Timeout: incompleto; causa antes de reexecutar |
| R-12 | Regressão da F3 (UI, composição) durante a Fase 4 | RS-F/RS-S | Baixa | Testes dirigidos por mudança; RS-S no gate | Falha de regressão: corrigir antes de avançar |
| R-13 | **Frame Server/webcam do usuário degradados durante teste** | Webcam física e apps de videochamada do usuário; testes seguintes | Média | Protocolo 3.1 (base antes, retorno exato depois); câmera de sessão; um teste com câmera por vez; reinício do serviço só em FT-4.02 e pelo caminho elevado | Qualquer divergência ou serviço travado: parar, remover registro, confirmar recuperação, registrar bloqueio e não iniciar outro teste |
| R-14 | **Elevação indisponível** (sem caminho autorizado, 9.a) | T01 (se CLSID em HKLM), T06 e IDs H+E | Alta (sem decisão) | Decisão 9.a; marcar PENDENTE; seguir por H0 | Sem decisão: T01 bloqueado; só H0 e análises avançam |
| R-15 | **Resíduos no PC principal** (CLSID, DLL, ACL, regra de firewall, câmera órfã, apps de terceiros) | Segurança e estabilidade do host | Média | Remoção idempotente + inventário a cada teste; revisão Luna do script antes de executar; sem rollback automático | Resíduo após uma remoção: parar e bloquear novos testes |

## 8. Marcos e ordem de execução

| Marco | Conteúdo | Verificação de saída |
|---|---|---|
| M1.a | Linha de base do host + viabilidade da câmera de sessão (3.1, 3.5; decisão 9.a se o CLSID exigir HKLM) | Critérios 1–8 de 3.7; `Start` OK com Frame Server carregando a DLL; retorno exato à base; script de remoção testado; revisão Luna |
| M1.b | F4-T01 | DLL carregada pelo Frame Server, NV12 lido por consumidor externo, remoção reenumerada, ST-4.05, CTest Debug/Release |
| M1.c | F4-T02 e F4-T03 | UT-4.01–04, ST-4.04; reconexão no host; tick independente do pipe |
| M1.d | F4-T04 | UT-4.05–08, FT-4.07, ST-4.01/02 (ou limitação exata); clippy |
| M1.e | F4-T06 | FT-4.04, ST-4.03/06 (H+E); host sem resíduos após `-Uninstall` |
| M1.f | F4-T05 | AT-4.13, FT-4.03; typecheck, lint, i18n |
| M1.g | F4-T07 | Componentes do assistente em H0; AT-4.12 H+E (depende de 9.a) |
| M1.h | F4-T08 | N/A registrado (pode ocorrer a qualquer momento) |
| M1.i | F4-T11 | IT-4.07, PT-4.02, PT-4.05 com método registrado |
| M1.j | F4-T12 | IT-4.01–06, PT-4.01/03, **RS-S.b** |
| M1.k | F4-T09 | AT-4.07/08/09/11, FT-4.01/02/08, LT-4.02/03; FT-4.05/06 **X**; LT-4.01 em lista própria |
| M1.l | F4-T10 | AT-4.01–06/10/14/15, FT-4.10, PT-4.04 (FT-4.09 **X**), **RS-S.d**, README e relatório |
| M1.m | F4-GATE (verificação) | `fase-4-gate.ps1` e `git diff --check`; 54 IDs + RS-S.b/d reconciliados |
| M1.n | Veredito e tag | APROVADA ou APROVADA COM DESVIOS com decisão; só então `v0.1.0` |

Ordem: M1.a → M1.b → M1.c → M1.d → (M1.e → M1.f → M1.g) em paralelo a (M1.i → M1.j) → M1.k → M1.l → M1.m → M1.n. Cada marco: revisão Luna independente do autor, commit seletivo, atualização de `PROGRESS.md`. Duas falhas no mesmo ponto: parar a tentativa, registrar em *Bloqueios*, análise Luna, replanejar; seguir só por trabalho elegível.

## 9. Decisões necessárias do usuário

A escolha de ambiente **não é mais uma decisão**: é o host (decisão do usuário, 2026-12-09). Restam:

1. **Confirmar este plano**, como exige `PROGRESS.md` antes de iniciar a implementação da Fase 4.
2. **(9.a) Caminho elevado.** Sem UAC pela IA, como executar o que exige elevação (CLSID em HKLM, `Program Files`/ACL, firewall, reinício do Frame Server, possivelmente ETW)? Opções E1 (tarefa agendada de escopo estreito criada uma vez pelo usuário), E2 (outro mecanismo autorizado) ou E3 (nenhum: IDs H+E PENDENTES e T01 provavelmente bloqueado). Destrava T01.
3. **(9.b) IDs impossíveis no host:** aceitar PENDENTE/desvio (decisão formal, só no gate) para **FT-4.05, FT-4.06, FT-4.09, ST-4.01, ST-4.02**, ou usar um **PC secundário** apenas para eles (acesso remoto automatizável; para ST-4.02 um cliente remoto; para FT-4.05/06/09 suspensão, sessão e RDP), ou autorizar caso a caso um equivalente que a IA proponha (p. ex. conta temporária para ST-4.01/AT-4.12), sabendo que contas permanentes são vetadas.
4. **(9.c) Contas e instalação no host:** contas dedicadas para Zoom, Teams, Meet (Chrome) e Discord; permissão para instalar OBS (inclui OBS VirtualCam de FT-4.10, com elevação) e NVIDIA Broadcast **no PC principal** (RTX 3090 segundo `PROGRESS.md`; viabilidade do Broadcast no host **a confirmar**, o que muda a antiga questão de GPU para AT-4.01/15). Sem dados pessoais.
5. **(9.d) Método de latência vidro a vidro** (PT-4.04; sem método automatizado na F3, onde virou desvio). A IA propõe com Luna; o usuário aceita o método ou o desvio. Método: **a confirmar**.
6. **(9.e) Segunda máquina para ST-4.02** (e RDP, FT-4.09): coberta por 9.b.
7. **(9.f) Assinatura de teste da DLL:** só se o Frame Server rejeitar a DLL sem assinatura (spec §9); decidir então, com ADR. Observação: assinatura de teste, `testsigning` e Secure Boot/HVCI são vetados por `AGENTS.md` para driver de kernel; para a DLL em modo usuário, o alcance da regra é **a confirmar** com o usuário antes de qualquer uso.

A rede entre o Samsung e o host deixa de ser decisão (mesma LAN; regra de firewall da porta ver 3.7, item 6).

## 10. Gate e entrega

- **F4-GATE** (T10, T11, T12): classificar T01–T12 (T08 N/A, ADR 0002); reconciliar os **54 IDs** contra `docs/tests/fase-4.md`, cada um com resultado, evidência e versão ou limitação exata (PENDENTE/PARCIAL/bloqueado/N/A); LT-4.01 em lista própria de retirados, sem PASS; confirmar que nenhuma simulação virou resultado de app real, celular, outra conta, rede remota, suspensão, RDP ou latência física; checar relatório, README, comandos, versões e cleanup; conferir **RS-S** (inclui **RS-S.b** e **RS-S.d**, obrigatórios) e smokes **AT-1/2/3**, além dos gates das Fases 0–4; não repetir soak ou teste longo se houver evidência aprovada da mesma versão e critério. **RS-F** antes da tag, com o teto de 10 min por teste.
- **Verificações:** `pwsh -NoProfile -File scripts/tests/fase-4-gate.ps1` e `git diff --check`, ambas auxiliares e sem aprovar a fase. Scripts dos cartões: `fase-4-install.ps1` (T06), `fase-4-metrics.ps1` (T11), `fase-4-vcam-integration.ps1` (T12), `fase-4-lifecycle.ps1 -Scenario short` (T09).
- **Veredito:** APROVADA, APROVADA COM DESVIOS (só com decisão explícita do usuário) ou NÃO APROVADA. Critério sem automação fiel mantém a fase não aprovada, registrando a decisão técnica necessária; nunca pedir operação manual.
- **Tag `v0.1.0`:** só quando todos os critérios obrigatórios de release forem satisfeitos (testes das Fases 0–4, PT nas metas ou desvio por ADR/decisão, README, `docs/tests/fase-4.md` aprovado) ou os desvios forem formalmente aceitos.
