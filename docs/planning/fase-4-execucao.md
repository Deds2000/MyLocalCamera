# LocalCamera — plano de execução da Fase 4 (câmera virtual, marco M1)

**Fonte de verdade:** `docs/phases/fase-4-camera-virtual.md` (especificação), `docs/tasks/fase-4/*.md` (cartões), ADR 0002 e 0003. Este plano organiza e detalha; não altera escopo, critérios nem metas e não aprova desvios. Onde a fonte não define um detalhe, o texto diz **a confirmar** ou o item vai para a seção 9.

Convenções de ambiente: **H** = host de desenvolvimento (sem registrar câmera nem tocar no Frame Server); **G** = ambiente Windows 11 isolado (seção 3); **S** = Samsung físico operado por ADB. Todo teste: teto de 10 min, prazo total finito, limite de inatividade e watchdog sobre a árvore de processos própria (AGENTS.md).

## 1. Estado e premissas (2026-12-09)

- **Fase 3: APROVADA COM DESVIOS** (`docs/tests/fase-3.md`, "Resultado do gate"). O usuário foi avisado. `PROGRESS.md` ainda exige registrar o aviso e **confirmar este plano** antes de implementar a Fase 4 (decisão 2 da seção 9).
- **Obrigações herdadas da F3 no F4-GATE:** **RS-S.b** (celular real → desktop → `vcam-probe`, 1 min; entregável de F4-T12) e **RS-S.d** (Zoom/Meet vendo a câmera). Ambos PENDENTE (Fase 4); sem eles o gate não pode ser APROVADA.
- **Decode:** o caminho aprovado é o **software**; a GPU não foi validada (IT-3.04/PT-3.01 desvio aceito). A Fase 4 não pode depender de GPU para decodificar nem alegar equivalência com ela.
- **Desvios de desempenho da F3** (PT-3.02 p95 50,9 ms contra 15; AT-3.04 28,66 FPS no binário atual) afetam a entrada do pipeline: PT-4.03/IT-4.07 (≤30 ms, recepção→câmera) e PT-4.01 (jitter) medem o trecho da Fase 4 e não herdam nem absolvem esses desvios. Se a entrada limitar o resultado, registrar a causa, não a meta.
- **Observação aberta (fora do escopo, `PROGRESS.md`):** na captura 1280×800 (web/mock) os textos da HealthBar se sobrepõem e a barra cobre a última linha do painel lateral. Verificar no Tauri antes de F4-T05, que altera o rodapé/indicador; corrigir só se afetar o indicador, sem ampliar escopo.
- **F3-T08 concluída** (`docs/composition.md` existe): F4-T04/F4-T12 usam a composição existente; IT-4.02 está desbloqueado quanto ao contrato.
- **F4-T01 `[!]`:** DLL/harness x64 Debug e Release e CTest 2/2 passam. Duas execuções no Sandbox: `Start=E_NOINTERFACE` e, após `IMFActivate`/allocator control, `Start=E_ACCESSDENIED`; sem carga pelo Frame Server, sem quadros, `Remove=E_ACCESSDENIED`, cleanup não aprovado. **ST-4.05** tem evidência limitada à execução isolada registrada (14 fontes sem APIs/caminhos de perfil; ETW sem ocorrência em `WDAGUtilityAccount`); não aprova T01. Ativação in-process e ETW não provam carga pelo serviço.
- **Restrições permanentes:** nenhuma câmera/driver experimental na máquina principal; nenhum teste manual pelo usuário; LT-4.01 (60 min) **RETIRADO** e contado, nunca PASS; sem `regsvr32` e sem DirectShow; texto de UI só por chaves i18n pt-BR/en; arquivos de código novos ≤ ~300 linhas.

## 2. Objetivo M1 e definição de pronto

- Dispositivo **"LocalCamera"** aparece como webcam no Windows 11, inclusive como entrada do NVIDIA Broadcast, mostrando o vídeo do celular; sem celular, mostra "Aguardando celular…".
- Saída principal NV12 1920×1080 a 30 fps, quadros novos ou último repetido até 1 s e depois placeholder; timestamps monotônicos; o tick nunca espera o pipe.
- Canal app→DLL por named pipe com DACL restrita ao usuário instalador e LocalService; clientes remotos rejeitados; DLL em `C:\Program Files\...` com ACL que impede escrita por usuário comum; CLSID em HKLM, sem `regsvr32`.
- Matriz de apps (AT-4.01–15) e `vcam-probe` validando formato, taxa, jitter, ordem, orientação e placeholder.
- Entrega: todos os testes obrigatórios das Fases 0–4 aprovados (ou desvio aceito formalmente), README com matriz de apps/versões, `docs/tests/fase-4.md` aprovado e tag `v0.1.0`.

## 3. Ambiente de teste isolado (bloqueio principal)

### 3.1 O que foi tentado

| Tentativa | Resultado | Leitura |
|---|---|---|
| Windows Sandbox (`virtualcam/harness/run-windows-sandbox.ps1`, `.wsb` sem rede, vGPU, clipboard, impressora, áudio e vídeo) | `MFCreateVirtualCamera` OK; `Start` falhou `E_NOINTERFACE` (corrigido) e depois `E_ACCESSDENIED` (`0x80070005`); `Remove=E_ACCESSDENIED`; exit code nulo no runner | Sem carga pelo Frame Server nem cleanup. Causa do `E_ACCESSDENIED` não demonstrada. Não repetir a mesma configuração |
| VM Hyper-V (autorizada pelo usuário, sem passthrough) | `Get-VM` negou acesso à conta atual; nenhuma VM criada; nenhum hypervisor/ISO alternativo encontrado em `C:\` | Falta permissão da sessão e imagem do guest |
| Revisão estática Luna (2026-11-23) | Sem runner/VM alternativo aprovado nem correção estática para o `E_ACCESSDENIED` | Mantido bloqueado |

`<VideoInput>Disable</VideoInput>` no `.wsb` pode impedir apps que usam vídeo; habilitar compartilharia a webcam do host e não foi tentado. Não ligar.

### 3.2 Opções

| Opção | Prós | Contras / riscos | Requisitos |
|---|---|---|---|
| **A. VM Hyper-V neste PC**, após o usuário conceder acesso | Snapshot/rollback nativo; descartável; sem hardware extra; canal de automação a confirmar (PowerShell Direct ou WinRM) | Sem vGPU, NVIDIA Broadcast (AT-4.01/15) não roda no guest (**a confirmar**); suspensão/retomada do guest talvez não equivalha a suspensão do Windows (FT-4.05, **a confirmar**); Frame Server real precisa ser comprovado no guest | Conta do runner no grupo *Hyper-V Administrators* ou sessão elevada (decisão do usuário); imagem Windows 11 x64 build ≥ 22000 e licença (**a confirmar**); rede virtual isolada; NIC/rota até o Samsung para RS-S/AT-4.14 (**a confirmar**) |
| **B. PC secundário dedicado** | Aproxima o hardware real (GPU NVIDIA para Broadcast, suspensão real, RDP real); Samsung na mesma LAN | Sem snapshot nativo (reimagem ou ferramenta de restauração, **a confirmar**); exige automação remota autorizada; custo de provisionar | Windows 11 x64 build ≥ 22000, conta de teste dedicada, canal remoto automatizável (WinRM/SSH, **a confirmar**), mecanismo de restauração, sem dados pessoais |
| **C. Diagnosticar o Sandbox** (somente leitura, com Luna) | Sem nova infraestrutura | Causa do `E_ACCESSDENIED` pode ser inerente ao Sandbox (**a confirmar**); Sandbox descarta o estado ao fechar e não sobrevive a reinício (comportamento geral do Windows Sandbox; **a confirmar** para esta build), inadequado a FT-4.02/05/06 | Estudo de documentação/código; nenhuma nova execução sem causa demonstrada; só complementar |
| **D. Runner hospedado em nuvem/CI** | Descartável | Nada nas fontes sustenta Frame Server, câmera virtual, múltiplas contas ou apps de videochamada nesse tipo de runner; apenas CI de lint/testes comprovado (RS-S.a) | **Não adotar** sem fonte que o comprove; hipótese a confirmar |

Recomendação do plano (a decisão é do usuário): **A** como ambiente principal (menor custo, snapshot), com **B** apenas para IDs que A não cobrir fielmente (Broadcast, suspensão real, RDP, RPC remoto). C não substitui A nem B.

### 3.3 Critérios de "ambiente pronto" (M1.a)

1. Windows 11 x64, build ≥ 22000 (mínimo documentado de `MFCreateVirtualCamera`); build registrado (sanitizado).
2. Frame Server (`FrameServer`/`FrameServerMonitor`) presente e consultável pelo guest; nenhuma câmera física, microfone, clipboard ou pasta pessoal do host compartilhados (sem passthrough).
3. Canal de automação não interativo (PowerShell Direct/WinRM/SSH — **a confirmar**) capaz de: copiar artefatos, executar comandos elevados e como conta comum, criar conta local temporária, ler logs/ETW, coletar JSON e reiniciar o guest, tudo com timeout.
4. **Snapshot/rollback** (ou reimagem) verificado antes do primeiro teste e reaplicável por script; o estado base é "limpo" (sem CLSID, DLL, regra de firewall ou câmera do produto).
5. Sem dados pessoais, credenciais reais ou arquivos do usuário; contas de apps de videochamada apenas dedicadas de teste (decisão 3).
6. Rede: o guest alcança o Samsung para RS-S/AT-4.14 e a porta TCP configurada (padrão 48650); sem exposição externa; segunda máquina/VM para ST-4.02 (**a confirmar**).
7. **Prova de cleanup:** após cada teste, nova enumeração de câmeras sem o produto, CLSID/DLL/regra de firewall ausentes e processos próprios encerrados; falha de cleanup bloqueia novos testes no mesmo recurso até rollback.
8. Prova de viabilidade (primeira ação em G, antes de T01): `Start` da câmera retorna sucesso e o Frame Server carrega a DLL; classificar o resultado com Luna. Se `E_ACCESSDENIED` persistir em G, replanejar (R-02), sem repetir cegamente.

**Decisão tomada (2026-12-09): opção A, VM Hyper-V neste PC.** Pré-checagem somente leitura no mesmo dia:

- **Pronto:**
  - host Windows 11 Pro build 26300;
  - serviço `vmms` em execução;
  - hypervisor presente e módulo PowerShell Hyper-V disponível;
  - 64 GB de RAM;
  - 98 GB livres em C:.
- **Falta para destravar (ações do usuário, que a IA não executa por serem configurações de segurança/conta):**
  1. Incluir a conta do runner no grupo local *Administradores do Hyper-V* (SID `S-1-5-32-578`, nome localizado), por exemplo num PowerShell elevado: `Add-LocalGroupMember -SID S-1-5-32-578 -Member "$env:USERDOMAIN\$env:USERNAME"`; depois sair e entrar de novo na sessão. Isso explica o `Get-VM` negado: a conta não estava no grupo e a sessão não era elevada.
  2. Fornecer uma imagem ISO do Windows 11 x64 para o guest, com licença ou edição de avaliação **a confirmar**, e guardá-la em C:. D: tem só ~5 GB livres e não comporta o VHDX.
- **Primeira ação depois disso (M1.a):**
  1. verificar `Get-VM` sem elevação;
  2. criar a VM Geração 2 com TPM virtual e Secure Boot, exigidos pelo Windows 11, em C:, sem passthrough;
  3. tirar o snapshot base;
  4. validar PowerShell Direct (**a confirmar**);
  5. executar a prova de viabilidade do item 8 acima.

**Decisão única do usuário para destravar:** *qual ambiente isolado usar e conceder o acesso necessário a ele* (opção A: acesso Hyper-V + imagem Windows 11; ou opção B: PC secundário com acesso remoto). Detalhes complementares na seção 9.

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

**Caminho crítico:** T01 → T02 → T04 → T11 → T12 → T09 → T10 → GATE. T01 é a porta de tudo e depende de G. T06→T05→T07 corre em paralelo com T11→T12 (junta-se em T10).

**Paralelismo (somente sem compartilhar build, guest, porta, Samsung ou fixture mutável; um editor por cartão/arquivo):**

| Pode correr junto | Condição |
|---|---|
| Provisionar G (M1.a) × planejamento/revisão dos cartões e análises Luna | Nenhum dependente é implementado antes da dependência `[x]` |
| T05/T07 (frontend, `pnpm`) × T11/T12 (Rust/C++ e harness) | Só depois de T06/T04; workloads de G nunca concorrentes no mesmo guest |
| T09 (cenários curtos) em G × análise do texto de T10 | Sem usar o mesmo guest/Samsung/porta |
| Escrever `scripts/tests/fase-4-*.ps1` e revisá-los por AST/estático | Execução só em G |

**Trabalho que, pelos cartões, não exige o ambiente isolado (H):** CTest de T02/T03 (UT-4.01–04, ST-4.04 sobre o cliente do pipe e o scheduler com relógio virtual, "sem `Sleep` real"); `cargo test -p desktop --lib vcam` e clippy de T04 (UT-4.05–08, contagem, descarte com consumidor lento, construção da DACL); testes de componente/typecheck/lint de T05/T07; `cargo test -p desktop --lib vcam::metrics` de T11; `cargo test -p vcam-probe` e `--help` de T12. **Não está nos cartões** usar consumidor sintético no host para os critérios de T11 (IT-4.07, PT-4.02, PT-4.05): se o harness `fase-4-metrics.ps1` puder rodar com consumidor de pipe no host é **a confirmar**; a CPU só vale se o runner for "comparável" ao especificado (cartão T11). Todo critério que depende de Frame Server, outra conta, cliente remoto, instalação, app de terceiros ou Samsung é em G/S. Essas execuções em H ficam classificadas como unitárias e não aprovam critérios reais.

## 5. Plano por cartão

Evidência: `docs/tests/evidence/fase-4/<cartão>/<ID>.json` (convenção proposta, a confirmar contra a de `evidence/fase-3`). Campos sanitizados: ID/critério, commit e build (config, versão do Windows), tipo de ambiente (host/guest/Samsung identificado sem serial), início/fim, prazo, código de saída real, métricas (contagens, p50/p95, fps), resultado classificado, estado de cleanup. Nunca serial, IP, usuário, token, saída ADB bruta, screenshot com conteúdo de terceiros.

### F4-T01 — Base da DLL Media Foundation
- **Objetivo:** `virtualcam/` com media source COM mínima que o Frame Server carrega, com padrão sintético.
- **Dependências:** F4-CARDS. Estado `[!]`; bloqueio em G.
- **Arquivos:** `virtualcam/` (CMake, `src/`, `include/`, `tests/`, `harness/virtual_camera_harness.cpp`, `harness/run-windows-sandbox.ps1`).
- **Passos:** (1) M1.a; (2) rollback ao estado base; revisar o runner (propriedade de timeout/árvore, exit code, cleanup) e obter revisão Luna independente antes de executar; (3) harness cria a câmera com `SoftwareCameraSource`/`Lifetime_System`/`Access_CurrentUser`, enumera, lê amostras pela source do symbolic link, remove e reenumera; (4) provar ativação por `FrameServer`/`FrameServerMonitor`; (5) repetir ST-4.05 em G se a versão mudou; (6) Debug+Release+CTest; (7) Luna e commit.
- **Testes:** ST-4.05 (G, rastreamento de I/O; ≤10 min). Prova de carga e cleanup sem ID próprio.
- **Evidência:** `F4-T01/frameserver-load.json`, `st-4.05.json` (processo que carregou a DLL, contagem de amostras NV12 lidas, I/O em perfil = 0, enumeração antes/depois).
- **Critério (cartão):** DLL x64 enumerada/carregada por harness MF automatizado e entrega o padrão sintético; CTest passa; ST-4.05 sem I/O no perfil; variante/parâmetros justificados por S1/ADR; cleanup comprovado; nenhum driver experimental no host.
- **Riscos:** `E_ACCESSDENIED` persiste em G (R-02); DLL não carrega sem assinatura (R-04); build do Windows < 22000.
- **Commit:** `feat(camera-virtual): criar base Media Foundation (F4-T01)`.

### F4-T02 — Cliente do canal na DLL
- **Objetivo:** cliente do named pipe (ADR 0003) lendo `{w,h,format,seq,ptsUs}` + quadro NV12 sem bloquear o tick.
- **Dependências:** T01.
- **Arquivos:** módulo do cliente em `virtualcam/src` e testes em `virtualcam/tests`; formato de serialização compartilhado com o emissor Rust (T04). Nome do pipe do produto: **a confirmar** (ADR cita `\\.\pipe\LocalCameraSpike` do spike).
- **Passos:** (1) definir/testar serialização do cabeçalho; (2) leitura limitada, validação de dimensões/formato antes de alocar; (3) reconexão; (4) leitura lenta/pipe ausente não bloqueiam `RequestSample`; (5) testes truncado/gigante/formato desconhecido com timeout; (6) em G, desconexão/reconexão com pipe real. Alinhar o diretório de build: T01 usa `build/virtualcam-vs2022`, T02/T03 `build/virtualcam` (**a confirmar**, só ajustar caminho do comando).
- **Testes:** UT-4.01 e ST-4.04 (H, CTest, segundos); reconexão (G, ≤10 min).
- **Evidência:** `F4-T02/ctest.json`, `reconnect.json` (casos, códigos de saída, memória máxima observada).
- **Critério (cartão):** todos os casos UT-4.01/ST-4.04 passam; memória limitada por tamanho máximo validado; pipe ausente/truncado/lento não bloqueia a source e permite reconexão; protocolo coincide com o emissor Rust, sem segredo nem endereço remoto.
- **Riscos:** divergência de protocolo com Rust (R-08); regras de aceite/ignora/fecha mal especificadas (a confirmar nos testes do cartão).
- **Commit:** `feat(camera-virtual): ler quadros pelo pipe na DLL (F4-T02)`.

### F4-T03 — Placeholder e temporização
- **Objetivo:** 30 fps monotônicos; novo quadro, repetir até 1 s, depois placeholder pré-renderizado.
- **Dependências:** T01, T02.
- **Arquivos:** scheduler/placeholder em `virtualcam/src`; testes; chaves i18n pt-BR/en do texto "Aguardando celular…" (se o fluxo de localização não existir para NV12 embutido, **parar e pedir decisão**, conforme o cartão).
- **Passos:** (1) gerar/embutir placeholder NV12 com logotipo; (2) scheduler independente do pipe, limite de 1 s; (3) relógio monotônico, timestamps não decrescentes; (4) testes com relógio virtual (atraso, desconexão, relógio civil voltando).
- **Testes:** UT-4.02, UT-4.03, UT-4.04 (H, CTest, sem `Sleep` real).
- **Evidência:** `F4-T03/ctest.json`.
- **Critério (cartão):** UT-4.02–04 verdes; tick não espera o pipe; placeholder após 1 s sem quadro.
- **Riscos:** texto de UI no binário fora do contrato i18n (R-09); jitter real só medido em T12 (R-03).
- **Commit:** `feat(camera-virtual): adicionar placeholder e scheduler de 30 fps (F4-T03)`.

### F4-T04 — Servidor Rust do canal
- **Objetivo:** módulo `vcam/` no desktop: pipe local com DACL (usuário instalador + S-1-5-19), contagem de clientes, envio NV12 a 30 fps só com consumidor, contrapressão.
- **Dependências:** T02, F3-T08 (ok).
- **Arquivos:** `apps/desktop` (crate `desktop`, módulo `vcam`), usando a composição NV12 existente (`docs/composition.md`); sem segunda regra de rotação/espelho/letterbox.
- **Passos:** (1) usar a composição única; (2) pipe com DACL e rejeição de remotos; (3) detecção/estado/contagem; (4) escrita não bloqueante, descarte contado, memória limitada; (5) testes unitários em H; (6) DACL/acesso e pipe cheio com pipe real em G (usuário distinto; cliente remoto onde houver harness controlado).
- **Testes:** UT-4.05–08 (H); FT-4.07, ST-4.01 (G); ST-4.02 (G + segunda máquina, **a confirmar**). Cada ≤10 min.
- **Evidência:** `F4-T04/ut-4.05-08.json`, `st-4.01.json` (código de erro recebido, ex.: acesso negado), `st-4.02.json`, `ft-4.07.json` (drops contados, memória, UI responsiva).
- **Critério (cartão):** UT-4.05–08, FT-4.07 e ST-4.01/02 passam ou têm limitação exata registrada sem promoção indevida; estado/contadores refletem conexão real; pipe cheio não bloqueia UI nem cresce memória; composição vem de F3-T08.
- **Riscos:** DACL (R-05); ST-4.02 sem máquina remota; regressão do desvio PT-3.02 (R-03).
- **Commit:** `feat(camera-virtual): criar servidor Rust do named pipe (F4-T04)`.

### F4-T06 — Instalação de desenvolvimento
- **Objetivo:** `scripts/dev-setup.ps1` (+ `-Uninstall`) idempotente, com ACL restritiva.
- **Dependências:** T01, T04.
- **Arquivos:** `scripts/dev-setup.ps1`, `scripts/tests/fase-4-install.ps1`.
- **Passos:** (1) preflight (Windows, arquitetura, artefatos, permissões); (2) copiar a DLL para `C:\Program Files\LocalCamera\` com ACL sem escrita para usuários comuns, mantendo leitura/execução ao Frame Server; (3) CLSID em HKLM com `Threading=Both`, câmera por `MFCreateVirtualCamera`, sem `regsvr32`; (4) regra de firewall de entrada apenas para a porta TCP configurada (padrão 48650; se não derivável da configuração, parar e pedir decisão); (5) `-Uninstall` idempotente, sem tocar em itens alheios; (6) testes em G: sucesso, repetição, DLL ausente, câmera em uso, conta não administradora, cleanup.
- **Testes:** FT-4.04, ST-4.03, ST-4.06 (G; conta comum criada pelo harness no guest; ≤10 min cada).
- **Evidência:** `F4-T06/ft-4.04.json`, `st-4.03.json` (tentativa de escrita negada), `st-4.06.json` (inventário antes/depois: DLL, CLSID, regra, câmera).
- **Critério (cartão):** instalar/remover idempotente com sistema limpo; ACL impede escrita por usuário comum; FT-4.04 e ST-4.03/06 por harness fiel ou PENDENTES; `regsvr32` e DirectShow ausentes do fluxo.
- **Riscos:** elevação sem automação segura (R-02, R-05); desvio de script de desenvolvimento para instalador de produção (fora de escopo, F9).
- **Commit:** `feat(installer): adicionar setup de desenvolvimento da vcam (F4-T06)`.

### F4-T05 — Indicador de câmera virtual
- **Objetivo:** rodapé com os quatro estados reais (não registrada/registrada/em uso/erro com causa).
- **Dependências:** T04, T06.
- **Arquivos:** `apps/desktop` `features/vcam` e i18n pt-BR/en em `@localcamera/shared` (caminhos exatos a confirmar no código).
- **Passos:** (1) consumir estado/contagem de `vcam/`; "em uso" nunca inferido pela existência da câmera; (2) renderizar estados e causa; (3) i18n, teclado e leitor de tela; (4) testes de componente; (5) integração com pipe real e erro de remoção em G, ou registrar bloqueio. Antes: verificar a sobreposição da HealthBar no Tauri (seção 1).
- **Testes:** AT-4.13, FT-4.03 (G, harness automatizado; ≤10 min); typecheck, lint e componentes em H.
- **Evidência:** `F4-T05/at-4.13.json`, `ft-4.03.json` (estados observados via automação desktop, sem screenshot com conteúdo alheio).
- **Critério (cartão):** quatro estados e causa a partir de dados reais; AT-4.13/FT-4.03 em harness automatizado, senão PENDENTES; testes, typecheck, lint e paridade pt-BR/en passam.
- **Riscos:** automação da UI Tauri em G (a confirmar); erro de remoção em `danger` sem crash.
- **Commit:** `feat(desktop): indicar estado da câmera virtual (F4-T05)`.

### F4-T07 — Assistente de primeiro uso
- **Objetivo:** detectar "não registrada" e oferecer **Corrigir** (UAC uma vez) reutilizando o instalador de T06.
- **Dependências:** T05.
- **Arquivos:** `features/vcam` (assistente), chaves i18n; sem duplicar lógica de registro.
- **Passos:** (1) assistente só no estado não registrado; (2) "Corrigir" chama o helper de T06; (3) erro/cancelamento recuperáveis, sem loop de UAC; (4) automatizar primeiro uso, cancelamento e execução sob conta comum em G.
- **Testes:** AT-4.12 (G, conta sem privilégio; ≤10 min).
- **Evidência:** `F4-T07/at-4.12.json`.
- **Critério (cartão):** assistente só para não registrado e some após registrado real; falha/cancelamento recuperáveis; AT-4.12 em ambiente isolado; testes, typecheck, lint, pt-BR/en.
- **Riscos:** automatizar o prompt de elevação sem aprovar permissão por outrem (R-02); sem forma segura, AT-4.12 PENDENTE.
- **Commit:** `feat(desktop): adicionar assistente de primeiro uso da vcam (F4-T07)`.

### F4-T08 — Plano B DirectShow (N/A)
- **Objetivo:** só registrar N/A (ADR 0002). Não criar filtro, registro, pacote ou fallback.
- **Dependências:** F4-CARDS. **Passos:** registrar N/A e link ao ADR em `PROGRESS.md`; `rg` de verificação do cartão. **Testes:** nenhum. **Evidência:** saída do `rg`. **Critério:** status N/A e nenhum artefato DirectShow. **Commit:** `docs: encerrar F4-T08 como N/A por ADR 0002`.

### F4-T11 — Métricas do canal
- **Objetivo:** fps entregue, descartes e latência recepção→entrega, sem bloquear o frame path nem registrar payload.
- **Dependências:** T04.
- **Arquivos:** `vcam::metrics` no desktop; `scripts/tests/fase-4-metrics.ps1`.
- **Passos:** (1) identificar timestamps de recepção/entrega e documentar unidade, relógio e população do p95; (2) métricas agregadas locais; (3) sem alocação/cópia extra nem bloqueio; (4) harness 1080p30 que calcula p95, fps, drops e CPU, separando carga inicial de regime; (5) comparar CPU em runner/configuração comparáveis; senão, resultado inconclusivo.
- **Testes:** IT-4.07, PT-4.02, PT-4.05 (onde medir, H ou G: **a confirmar**; cada ≤10 min; `cargo test ...vcam::metrics` em H).
- **Evidência:** `F4-T11/it-4.07.json`, `pt-4.02.json`, `pt-4.05.json` (p50/p95 em ms, fps, drops, CPU % de um núcleo, duração do regime, ambiente).
- **Critério (cartão):** dados brutos sanitizados, método e ambiente registrados; p95 ≤30 ms, CPU ≤5% de um núcleo, zero drops em regime; desvio explícito, nunca conformidade; sem bloqueio nem payload/segredos.
- **Riscos:** PT-4.02 sem runner comparável (inconclusivo); herança do p95 elevado da F3 (R-03).
- **Commit:** `feat(camera-virtual): instrumentar métricas do pipe (F4-T11)`.

### F4-T12 — `vcam-probe` e integração
- **Objetivo:** `tools/vcam-probe`, consumidor MF independente, e integração mock → desktop → câmera virtual.
- **Dependências:** T03, T04, T11.
- **Arquivos:** `tools/vcam-probe` (crate `vcam-probe`), `scripts/tests/fase-4-vcam-integration.ps1`; fixtures `pattern1080.h264` e `mock-sender` existentes.
- **Passos:** (1) probe que abre a câmera como app qualquer e coleta N quadros sem alterar estado externo; (2) valida resolução, formato, fps, jitter, sequência `lc-pattern`, quadrantes/orientação, placeholder; JSON e exit ≠ 0 em falha; (3) harness liga `mock-sender` à composição de F3-T08 e ao servidor de T04, sem duplicar orientação; (4) transições, perda, dois probes; (5) reutilizar evidência aprovada da mesma versão; o jitter de 5 min só roda se não houver evidência equivalente; (6) **RS-S.b:** celular real (Samsung por ADB) → desktop → `vcam-probe` por 1 min.
- **Testes:** IT-4.01 (60 s), IT-4.02, IT-4.03, IT-4.04, IT-4.05, IT-4.06, PT-4.01 (5 min), PT-4.03, RS-S.b (1 min). Todos em G (RS-S.b com S); ≤10 min.
- **Evidência:** `F4-T12/it-4.0x.json`, `pt-4.01.json` (σ do intervalo, maior intervalo), `pt-4.03.json`, `rs-s-b.json` (JSON do probe, contagem de perdidos/repetidos/fora de ordem).
- **Critério (cartão):** IT-4.01–06 e PT-4.01/03 passam com JSON reproduzível e cleanup; probe falha em formato, taxa, jitter, ordem, orientação ou placeholder incorretos; sem dependência de GPU nem alegar equivalência com apps reais.
- **Riscos:** jitter da DLL em G (R-03); IT-4.05 pode resultar em comportamento documentado; RS-S.b exige rede guest↔Samsung.
- **Commit:** `feat(camera-virtual): criar vcam-probe e integração (F4-T12)`.

### F4-T09 — Ciclo de vida e testes por ciclos
- **Objetivo:** automatizar ciclo de vida, reconexão, estabilidade e abrir/fechar, com métricas e cleanup.
- **Dependências:** T03, T06, T12.
- **Arquivos:** `scripts/tests/fase-4-lifecycle.ps1` (`-Scenario short|...`), coleta seletiva de handles/memória/fps.
- **Passos:** (1) harness que controla probe, mock-sender e desktop; (2) cada falha com cleanup idempotente sem tocar em processos/serviços alheios; (3) reinício do Frame Server, suspensão e troca de sessão só em G com controle equivalente (sem mock de evento; equivalência da suspensão em VM **a confirmar**, R-07); (4) reutilizar evidência aprovada; (5) cenários de ciclos com limite de 10 min cada.
- **Testes:** AT-4.07/08/09/11, FT-4.01/02/05/06/08, LT-4.02 (100 conexões), LT-4.03 (200 aberturas), todos em G; cada ≤10 min. **LT-4.01 RETIRADO** (lista própria, sem PASS).
- **Evidência:** `F4-T09/<ID>.json`/CSV (ciclos, handles antes/depois, fps, tempo de retorno em FT-4.05 ≤5 s, câmeras fantasma = 0, cleanup).
- **Critério (cartão):** AT/FT/LT por automação fiel com handles, memória, fps, estado e cleanup verificáveis; LT-4.02/03 ≤10 min, excedente = incompleto; nenhum processo/serviço alheio afetado.
- **Riscos:** R-06 (Frame Server), R-07 (suspensão/sessão em VM); sem equivalente seguro, IDs ficam PENDENTES.
- **Commit:** `test(camera-virtual): automatizar ciclo de vida e soaks (F4-T09)`.

### F4-T10 — README e matriz de compatibilidade
- **Objetivo:** documentar requisitos, instalação, limitações e a matriz de apps/versões efetivamente testados.
- **Dependências:** T07, T09, T12.
- **Arquivos:** `README.md`, `docs/tests/fase-4.md`.
- **Passos:** (1) instalação/remoção conforme ADR 0002 e T06; (2) matriz com app, versão, build do Windows, cenário, resultado, data e link da evidência; (3) executar cada app por harness sob controle da IA (ADB no celular); (4) `vcam-probe` não substitui Broadcast/Meet/Zoom/Teams/Discord; (5) sem automação equivalente, ID PENDENTE com a limitação exata; (6) PT-4.04 com a mesma origem/destino/unidade do critério.
- **Testes:** AT-4.01–06, AT-4.10, AT-4.14, AT-4.15, FT-4.09 (RDP), FT-4.10 (coexistência com OBS VirtualCam), PT-4.04 (celular real → Meet ≤250 ms Wi-Fi; USB só na Fase 5) e **RS-S.d** (Zoom/Meet vendo a câmera). Ambiente: G ou B com apps reais, S para AT-4.14/PT-4.04; cada ≤10 min.
- **Evidência:** `F4-T10/<ID>.json` + matriz no relatório (nome/versão do app, resultado, método).
- **Critério (cartão):** README/relatório refletem configuração, versões e resultados reais, sem alegar compatibilidade não testada; IDs com evidência fiel ou PENDENTES; PT-4.04 só aprovado com medição celular real → Meet.
- **Riscos:** automatizar UI de apps de terceiros e contas (R-04, R-10); Broadcast sem GPU em VM (R-10); método de latência (decisão 4).
- **Commit:** `docs(camera-virtual): documentar instalação e matriz de apps (F4-T10)`.

### F4-GATE — Aprovação da Fase 4 / M1
Ver seção 10. Dependências: T10, T11, T12. Commit: `docs(camera-virtual): consolidar gate da Fase 4 (F4-GATE)`.

## 6. Matriz de rastreabilidade (54 IDs)

Estado: **PENDENTE** salvo indicação. "Auto." = método de automação previsto (a confirmar quando indicado).

| ID | Cartão | Amb. | Automação | Estado |
|---|---|---|---|---|
| UT-4.01 | T02 | H | CTest (cliente do pipe) | PENDENTE |
| UT-4.02 | T03 | H | CTest | PENDENTE |
| UT-4.03 | T03 | H | CTest, relógio virtual | PENDENTE |
| UT-4.04 | T03 | H | CTest, relógio virtual | PENDENTE |
| UT-4.05 | T04 | H | `cargo test` | PENDENTE |
| UT-4.06 | T04 | H | `cargo test` | PENDENTE |
| UT-4.07 | T04 | H | `cargo test` | PENDENTE |
| UT-4.08 | T04 | H | `cargo test` (construção da DACL) | PENDENTE |
| IT-4.01 | T12 | G | probe + mock-sender | PENDENTE |
| IT-4.02 | T12 | G | probe, `--rotation-hint 90`, entrada 4:3 | PENDENTE |
| IT-4.03 | T12 | G | probe sem celular | PENDENTE |
| IT-4.04 | T12 | G | probe + mock conecta/desconecta | PENDENTE |
| IT-4.05 | T12 | G | dois probes | PENDENTE |
| IT-4.06 | T12 | G | mock `--loss 5` com seed | PENDENTE |
| IT-4.07 | T11 | H/G (a confirmar) | `fase-4-metrics.ps1` | PENDENTE |
| AT-4.01 | T10 | G/B com GPU NVIDIA (a confirmar) | harness do app Broadcast (a confirmar) | PENDENTE |
| AT-4.02 | T10 | G | harness Câmera do Windows (a confirmar) | PENDENTE |
| AT-4.03 | T10 | G | harness Chrome/Meet (a confirmar) | PENDENTE |
| AT-4.04 | T10 | G | harness OBS (a confirmar) | PENDENTE |
| AT-4.05 | T10 | G | harness Zoom e Teams (a confirmar) | PENDENTE |
| AT-4.06 | T10 | G | harness Discord (a confirmar) | PENDENTE |
| AT-4.07 | T09 | G | probe aberto antes do mock | PENDENTE |
| AT-4.08 | T09 | G | desconexão do mock com probe aberto | PENDENTE |
| AT-4.09 | T09 | G | encerrar desktop com probe aberto | PENDENTE |
| AT-4.10 | T10 | G | dois consumidores, comportamento documentado | PENDENTE |
| AT-4.11 | T09 | G | 50 aberturas/fechamentos | PENDENTE |
| AT-4.12 | T07 | G | conta comum criada no guest | PENDENTE |
| AT-4.13 | T05 | G | automação desktop + pipe real | PENDENTE |
| AT-4.14 | T10 | G + S | QR→aprovação→Meet, ADB | PENDENTE |
| AT-4.15 | T10 | G/B com Broadcast + Zoom | harness (a confirmar) | PENDENTE |
| FT-4.01 | T09 | G | encerrar desktop à força | PENDENTE |
| FT-4.02 | T09 | G | reiniciar Frame Server | PENDENTE |
| FT-4.03 | T05 | G | remover DLL com câmera em uso | PENDENTE |
| FT-4.04 | T06 | G | `dev-setup.ps1` duas vezes/DLL ausente | PENDENTE |
| FT-4.05 | T09 | G (equivalência a confirmar) | suspender/retomar | PENDENTE |
| FT-4.06 | T09 | G | troca/encerramento de sessão | PENDENTE |
| FT-4.07 | T04 | G (+H unit) | consumidor bloqueado | PENDENTE |
| FT-4.08 | T09 | G | mock `--reconnect 30` | PENDENTE |
| FT-4.09 | T10 | G (RDP, a confirmar) | harness RDP | PENDENTE |
| FT-4.10 | T10 | G | OBS VirtualCam instalado | PENDENTE |
| PT-4.01 | T12 | G | probe, 5 min | PENDENTE |
| PT-4.02 | T11 | H/G (a confirmar) | `fase-4-metrics.ps1` | PENDENTE |
| PT-4.03 | T12 | G | probe | PENDENTE |
| PT-4.04 | T10 | G + S | método a decidir (decisão 4) | PENDENTE |
| PT-4.05 | T11 | H/G (a confirmar) | `fase-4-metrics.ps1` | PENDENTE |
| ST-4.01 | T04 | G | segundo usuário local | PENDENTE |
| ST-4.02 | T04 | G + 2ª máquina (a confirmar) | cliente remoto | PENDENTE |
| ST-4.03 | T06 | G | conta comum tenta substituir a DLL | PENDENTE |
| ST-4.04 | T02 | H (+G) | CTest, mensagens malformadas | PENDENTE |
| ST-4.05 | T01 | G | inspeção estática + ETW Kernel-File | **PASS limitado** à execução isolada registrada (14 fontes; 0 I/O em perfil); T01 não aprovada; refazer se a versão mudar |
| ST-4.06 | T06 | G | `-Uninstall` com inventário | PENDENTE |
| LT-4.01 | T09 | — | soak 60 min | **RETIRADO** (usuário; não é PASS) |
| LT-4.02 | T09 | G | 100 ciclos, ≤10 min | PENDENTE |
| LT-4.03 | T09 | G | 200 ciclos, ≤10 min | PENDENTE |
| RS-S.b | T12 | G + S | celular real → desktop → probe, 1 min | PENDENTE (Fase 4), obrigatório no gate |
| RS-S.d | T10 | G/B + S | Zoom/Meet vendo a câmera | PENDENTE (Fase 4), obrigatório no gate |

Contagem: UT 8, IT 7, AT 15, FT 10, PT 5, ST 6, LT 3 = 54. RS-S.b/d vêm da F3.

## 7. Registro de riscos

| ID | Risco | Impacto | Prob. | Mitigação | Gatilho de replanejamento |
|---|---|---|---|---|---|
| R-01 | Sem ambiente isolado utilizável | Bloqueia T01 e quase todos os testes reais | Alta (estado atual) | Decisão 1; M1.a; critérios da seção 3.3 | Sem acesso após decisão: T01 e dependentes ficam bloqueados; só H e análises avançam |
| R-02 | Frame Server não carrega a DLL/`Start` com `E_ACCESSDENIED` também em G | T01 e toda a fase | Média | Prova de viabilidade em G; análise Luna da causa (identidade, ACL da DLL, sessão, atributos); ver ADR 0002 sobre assinatura | Falha repetida 2× no mesmo ponto: parar tentativa, registrar, trocar de ambiente (A↔B) |
| R-03 | Jitter/latência fora de meta (PT-4.01/03, IT-4.07), agravado pelo p95 da entrada na F3 | Metas de PT | Média | Tick independente do pipe; métricas de T11 antes de T12; separar trecho F4 do trecho F3 | PT acima da meta em regime: desvio explícito ou análise do gargalo; nunca relaxar a meta |
| R-04 | Compatibilidade de apps (Broadcast, Zoom, Teams, Discord, UWP) e DLL sem assinatura | AT-4.xx | Média | Matriz com versões; certificado de teste só se o Frame Server rejeitar, registrado em ADR (spec §9) | App lista mas sem imagem: investigar com Luna; Broadcast recusar: rever ADR 0002 (decisão do usuário) |
| R-05 | ACL/DACL incorreta (usuário comum escreve a DLL; pipe aberto a terceiros) | Segurança (ST-4.01/02/03) | Média | Teste negativo real em G com conta comum e segundo usuário; construção de DACL por UT-4.08 | Qualquer acesso indevido: bloqueia o cartão |
| R-06 | Reinício do Frame Server/ordem de carga quebram a reconexão | FT-4.02, AT-4.07 | Média | Reconexão idempotente na DLL (T02) e no app (T04); FT-4.02 em G | Câmera não volta ≤ critério: reabrir T02/T04 |
| R-07 | Suspensão/sessão/RDP em VM não equivalem ao PC real | FT-4.05/06/09 | Média | Validar equivalência antes; usar B se necessário | Sem equivalência: IDs PENDENTES, decisão do usuário |
| R-08 | Divergência de protocolo C++ ↔ Rust | T02/T04/T12 | Baixa | Serialização testada dos dois lados; fixture comum | Falha em IT-4.01 por formato |
| R-09 | Texto de UI fora do i18n (placeholder, indicador) | Regras do projeto | Baixa | Chaves pt-BR/en; paridade checada | Parar e pedir decisão (cartão T03) |
| R-10 | Contas/serviços de terceiros e GPU NVIDIA indisponíveis no guest | AT-4.01/05/06/14/15, RS-S.d | Alta | Decisões 3 e 5; contas de teste dedicadas | Sem conta/GPU: IDs PENDENTES e gate APROVADA COM DESVIOS só por decisão formal |
| R-11 | Teste excede 10 min ou deixa processo/VM residual | Evidência inválida | Média | Watchdog por árvore, prazo absoluto, cleanup com prazo | Timeout: incompleto; causa antes de reexecutar |
| R-12 | Regressão da F3 (UI, composição) durante a Fase 4 | RS-F/RS-S | Baixa | Testes dirigidos por mudança; RS-S no gate | Falha de regressão: corrigir antes de avançar |

## 8. Marcos e ordem de execução

| Marco | Conteúdo | Verificação de saída |
|---|---|---|
| M1.a | Ambiente isolado pronto (decisão 1 e seção 3.3) | Critérios 1–8 satisfeitos, rollback testado, revisão Luna |
| M1.b | F4-T01 | DLL carregada pelo Frame Server, NV12 lido por consumidor externo, remoção reenumerada, ST-4.05, CTest Debug/Release |
| M1.c | F4-T02 e F4-T03 | UT-4.01–04, ST-4.04; reconexão em G; tick independente do pipe |
| M1.d | F4-T04 | UT-4.05–08, FT-4.07, ST-4.01/02 (ou limitação exata); clippy |
| M1.e | F4-T06 | FT-4.04, ST-4.03/06; sistema de teste limpo |
| M1.f | F4-T05 | AT-4.13, FT-4.03; typecheck, lint, i18n |
| M1.g | F4-T07 | AT-4.12 em conta comum |
| M1.h | F4-T08 | N/A registrado (pode ocorrer a qualquer momento) |
| M1.i | F4-T11 | IT-4.07, PT-4.02, PT-4.05 com método registrado |
| M1.j | F4-T12 | IT-4.01–06, PT-4.01/03, **RS-S.b** |
| M1.k | F4-T09 | AT-4.07/08/09/11, FT-4.01/02/05/06/08, LT-4.02/03; LT-4.01 em lista própria |
| M1.l | F4-T10 | AT-4.01–06/10/14/15, FT-4.09/10, PT-4.04, **RS-S.d**, README e relatório |
| M1.m | F4-GATE (verificação) | `fase-4-gate.ps1` e `git diff --check`; 54 IDs + RS-S.b/d reconciliados |
| M1.n | Veredito e tag | APROVADA ou APROVADA COM DESVIOS com decisão; só então `v0.1.0` |

Ordem: M1.a → M1.b → M1.c → M1.d → (M1.e → M1.f → M1.g) em paralelo a (M1.i → M1.j) → M1.k → M1.l → M1.m → M1.n. Cada marco: revisão Luna independente do autor, commit seletivo, atualização de `PROGRESS.md`. Duas falhas no mesmo ponto: parar a tentativa, registrar em *Bloqueios*, análise Luna, replanejar; seguir só por trabalho elegível.

## 9. Decisões necessárias do usuário

1. **Ambiente isolado (a única que destrava T01):** escolher A (conceder acesso Hyper-V à conta do runner e fornecer imagem Windows 11 x64) ou B (PC secundário com acesso remoto automatizável). Registrar a escolha em `PROGRESS.md`.
2. **Confirmar este plano**, como exige `PROGRESS.md` antes de iniciar a implementação da Fase 4.
3. **Contas/serviços de teste** para Zoom, Teams, Meet (Chrome) e Discord, e instalação do NVIDIA Broadcast e do OBS no ambiente (T10). Contas dedicadas, sem dados pessoais.
4. **Método de latência vidro a vidro** (PT-4.04; sem método automatizado na F3, onde virou desvio). A IA propõe com Luna; o usuário aceita o método ou o desvio. Método: **a confirmar**.
5. **Hardware para Broadcast (AT-4.01/15):** se o ambiente escolhido não tiver GPU NVIDIA, aceitar PC com GPU para esses IDs ou o desvio formal.
6. **Segunda máquina/VM para ST-4.02** (cliente remoto) e capacidade de RDP para FT-4.09: disponibilizar ou aceitar PENDENTE/desvio.
7. **Rede entre o ambiente isolado e o Samsung** para RS-S.b, AT-4.14 e PT-4.04, mantendo o isolamento do guest (a confirmar o desenho).
8. **Assinatura de teste da DLL**: só se o Frame Server rejeitar a DLL sem assinatura (spec §9); decidir então, com ADR.

## 10. Gate e entrega

- **F4-GATE** (T10, T11, T12): classificar T01–T12 (T08 N/A, ADR 0002); reconciliar os **54 IDs** contra `docs/tests/fase-4.md`, cada um com resultado, evidência e versão ou limitação exata (PENDENTE/PARCIAL/bloqueado/N/A); LT-4.01 em lista própria de retirados, sem PASS; confirmar que nenhuma simulação virou resultado de app real, celular, outra conta, rede remota, suspensão, RDP ou latência física; checar relatório, README, comandos, versões e cleanup; conferir **RS-S** (inclui **RS-S.b** e **RS-S.d**, obrigatórios) e smokes **AT-1/2/3**, além dos gates das Fases 0–4; não repetir soak ou teste longo se houver evidência aprovada da mesma versão e critério. **RS-F** antes da tag, com o teto de 10 min por teste.
- **Verificações:** `pwsh -NoProfile -File scripts/tests/fase-4-gate.ps1` e `git diff --check`, ambas auxiliares e sem aprovar a fase. Scripts dos cartões: `fase-4-install.ps1` (T06), `fase-4-metrics.ps1` (T11), `fase-4-vcam-integration.ps1` (T12), `fase-4-lifecycle.ps1 -Scenario short` (T09).
- **Veredito:** APROVADA, APROVADA COM DESVIOS (só com decisão explícita do usuário) ou NÃO APROVADA. Critério sem automação fiel mantém a fase não aprovada, registrando a decisão técnica necessária; nunca pedir operação manual.
- **Tag `v0.1.0`:** só quando todos os critérios obrigatórios de release forem satisfeitos (testes das Fases 0–4, PT nas metas ou desvio por ADR/decisão, README, `docs/tests/fase-4.md` aprovado) ou os desvios forem formalmente aceitos.
