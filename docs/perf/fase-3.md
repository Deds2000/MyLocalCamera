# Desempenho — Fase 3 (F3-T17)

Este relatório consolida os resultados disponíveis e os critérios ainda sem
medição. “Pendente” significa que não há resultado aprovado/rastreável para
registrar; não equivale a aprovação nem a reprovação.

| ID | Cenário / meta | Resultado disponível | Estado |
|---|---|---|---|
| PT-3.01 | CPU total em 1080p30 (decode GPU + compose + preview), ≤15% em PC de 6 núcleos | Sem medição no cenário exigido; F3-T07/IT-3.04 continua sem validação de decode por GPU. | Desvio aceito pelo usuário (2026-12-09); meta inalterada |
| PT-3.02 | Recepção → composto, p95 ≤15 ms | Após o modo de baixa latência no MFT software (2026-12-09): p50 **15,650 ms**, p95 **50,919 ms** (544 quadros, decode por software forçado; [evidência](../tests/evidence/fase-3/F3-T17/at-3.04-lowlatency.json)). Antes da correção: p95 881,661 ms. | Meta não atingida: desvio aceito pelo usuário (2026-12-09) |
| PT-3.03 | Recepção → canvas, p95 ≤50 ms | Após o modo de baixa latência (2026-12-09): p50 **37,372 ms**, p95 **41,085 ms** (60 quadros correlacionados; incerteza 0,700 ms; decode por software forçado; [evidência](../tests/evidence/fase-3/F3-T17/at-3.04-lowlatency.json)). Antes da correção: p95 914,490 ms. | PASS (decode por software) |
| PT-3.04 | Vidro a vidro, ≤250 ms em Wi-Fi | Sem método automatizado disponível que observe captura e exibição físicas na mesma coleta. | Desvio aceito pelo usuário (2026-12-09); meta inalterada |
| PT-3.05 | Renderizações React durante stream, ≤4/s | **Aprovado:** 10 commits do Profiler em 5.0012 s (1.99952/s; máximo móvel registrado 3/s), com 148 draws. Evidência: [`F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json`](../tests/evidence/fase-3/F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json). Contagem do Profiler é proxy, não correlação frame a frame. | PASS (F3-T10) |
| PT-3.06 | Estimativa GPU: registrar, sem picos de 100% | **Pico de 5,09% por motor** em 10/10 amostras dos processos próprios (11,552 s no sampler). Stream real 1080p, decode por software. [Evidência](../tests/evidence/fase-3/F3-T17/pt-3.06-samsung.json). | PASS no cenário medido |
| PT-3.07 | Memória do processo após 10 min | Medição dedicada retirada por decisão explícita do usuário (2026-12-02). | RETIRADO |
| PT-3.08 | Partida a frio, ≤2 s até utilizável | Janela visível **0,70–0,81 s**; conteúdo renderizado **1,27–1,46 s**; três rodadas. | PASS (F3-T01) |
| AT-3.04 | Fluxo 1080p30 fluido, aproximadamente 30 fps | **29,64 FPS**, 445 desenhos em 15,014 s, chip **1080p · 30** no início e no fim, e demais indicadores corretos. JUnit passou. [Evidência no Samsung](../tests/evidence/fase-3/F3-T17/at-3.04-samsung-state.json). Com o binário de baixa latência (2026-12-09), uma única coleta ficou em **28,66 FPS** (430 desenhos em 15,006 s; mínimo do harness 29,5), embora o chip tenha mostrado 29,7 fps e 1080p · 30 no início e no fim e o JUnit tenha passado. Causa não determinada: a câmera traseira estava voltada para baixo, no escuro. | PASS no binário anterior; desvio aceito pelo usuário (2026-12-09) no binário atual |
| AT-3.05 | Vidro a vidro, meta ≤250 ms | Sem medição física com o Samsung. | Desvio aceito pelo usuário (2026-12-09); meta inalterada |
| AT-3.10 | 30 min: sem crescimento de memória nem queda de fps | Retirado por decisão explícita do usuário (2026-12-02). | RETIRADO |
| LT-3.01 | 60 min: memória ≤+20 MB/h, handles e fps estáveis, sem vazamento de frames | Retirado por decisão explícita do usuário (2026-12-02). | RETIRADO |
| LT-3.02 | Ciclos minimizar/restaurar | Concluído anteriormente com desvios aceitos; evidência histórica preservada, sem repetição planejada. | Concluído com desvios aceitos |

## Métodos e limites

- **Baixa latência / PT-3.02 / PT-3.03 (2026-12-09):** `CODECAPI_AVLowLatencyMode=1` no MFT H.264 de software, em `decode/mft/mod.rs`; o caminho GPU não foi alterado. Mesmo método do AT-3.04: Samsung por ADB USB e vídeo por Wi-Fi no desktop Release recompilado (`pnpm tauri build --no-bundle`, 166,7 s, exit 0), com `LOCALCAMERA_FORCE_SW_DECODE=1`. Wrapper com limite de 480 s e 120 s de inatividade, 144,2 s, sem timeout, JUnit PASS e cleanup confirmado. O wrapper terminou com exit 1 só porque o AT-3.04 ficou em `AT304_FPS_OUT_OF_RANGE`. Hipótese do atraso anterior: o MFT retinha cerca de 33 quadros sem esse modo.

- **AT-3.04 / PT-3.02 / PT-3.03 (2026-12-02):** mesma sessão real, Samsung
  identificado inequivocamente via ADB USB e vídeo por Wi-Fi no desktop Release
  isolado. O [relatório sanitizado](../tests/evidence/fase-3/F3-T17/at-3.04-samsung-state.json)
  registra hashes dos APKs instalados e do desktop, pareamento único e socket
  de mídia validado. Wrapper `25702cf9e2e94003b685bf1752e61cf2`, 118,926 s,
  exit 0, sem timeout; JUnit, cleanup Android, job, perfil e daemon confirmados.
  A janela de FPS usa o contador de `drawImage`; os percentis são até a
  composição Rust e até o desenho no canvas, respectivamente. O ensaio força
  `LOCALCAMERA_FORCE_SW_DECODE=1`; os dois desvios de latência estão abertos
  para o F3-GATE. A coleta não cobre PT-3.01, PT-3.06 nem latência vidro a vidro.
- **PT-3.08 (medição preservada, 2026-11-12):** três rodadas, removendo
  `%LOCALAPPDATA%\com.localcamera.desktop` antes de cada uma para incluir a
  criação do perfil WebView2. Usados o exe debug do workspace
  (`target\debug\desktop.exe`) e o Vite (`localhost:1420`) já em execução.
  `System.Windows.Automation` sondou a cada 25 ms: janela visível quando
  `LocalCamera` estava presente e `IsOffscreen=false`; conteúdo renderizado
  quando o wordmark “Local” aparecia no nó web
  (`Chrome_RenderWidgetHostHWND`). Máquina de desenvolvimento sob carga
  variável (dev server/editor); valores são baseline, não medição de Release.
  Ambiente histórico: Windows 11, RTX 3090, dois monitores 1920×1080 a 96 DPI.
- **Vidro a vidro (PT-3.04/AT-3.05):** no Samsung real por Wi-Fi, é preciso
  correlacionar um alvo temporal capturado pelo sensor com a exibição física
  no PC. Timestamps de `drawImage` medem até o canvas (PT-3.03).
- **CPU/GPU:** método previsto para CPU é `Get-Counter` do processo e árvore.
  GPU requer PDH `\GPU Engine(*)\Utilization Percentage` filtrado por
  `pid_<PID>` em processo separado, conforme a lição metodológica de S5.
  O [S5](../spikes/S5.md#veredito-b--jpeg-do-rust) é referência de protótipo.
- **PT-3.06 (2026-12-02):** stream Samsung via Wi-Fi, selecionado por ADB USB,
  APKs conferidos e desktop Release isolado. O subprocesso PDH coletou o
  desktop e os descendentes WebView identificados. O pico é a maior soma
  observada entre os processos alvo para um mesmo motor e amostra. JUnit
  natural passou; exit 0 em 117,089 s, sem timeout, cleanup do Android, job,
  perfil e daemon confirmado (`f34809733a9646408272e32b287c1478`). Não houve
  nova observação AT-3.04. A estimativa não cobre decode por GPU nem o uso
  total da máquina.
- **Execuções runtime futuras:** Samsung real via ADB, sem mocks; nenhuma
  execução acima de 10 min. PT-3.01/3.06 não têm janela dedicada fixa e usam
  medições breves. PT-3.01 mantém o requisito de decodificação GPU.
- **Tentativas anteriores de AT-3.04 (2026-12-02):** a tentativa inicial terminou antes da seleção
  USB ser confirmada (`usbSamsungSelected=false`), com `FT304_RUNNER_FAILED`; não
  se infere sua causa. Um diagnóstico read-only autorizado depois retornou
  `LT302_USB_SERVER_UNAVAILABLE` antes de PnP/ADB, sem provar a causa inicial.
  Após autorização específica, o daemon local iniciou e a seleção Samsung foi
  confirmada em 7,677 s; porém o wrapper encerrou por `no_output_deadline` aos
  38,029 s (hard 90 s/idle 30 s), exit 124 e `cleanupVerified=false`. A
  pós-checagem da árvore host encontrou runner ausente e zero descendentes
  identificáveis, mas não verifica o daemon ADB nem substitui o cleanup não
  confirmado do harness. Uma tentativa AT-3.04 completa autorizada depois
  encontrou `LT302_USB_SERVER_UNAVAILABLE` antes de PnP/ADB, sem app/stream;
  wrapper exit 1, sem timeout, cleanup host confirmado. Luna concluiu que o
  listener local estava ausente; a possibilidade de o watchdog anterior ter
  encerrado o daemon é hipótese, não causa confirmada. Na execução seguinte
  com daemon ADB próprio, o Samsung e os hashes dos APKs foram verificados e o
  desktop isolado chegou a `verify`. A execução terminou antes do pareamento
  (`FT304_RUNNER_FAILED`); não houve stream nem métricas. O wrapper terminou
  sem timeout, exit 1 em 68,470 s, com cleanup Android, desktop, perfil e
  daemon confirmado. Com UI Automation carregado, o ensaio seguinte chegou
  ao stream Wi-Fi, com Samsung selecionado por USB e APKs conferidos. O
  primeiro snapshot registrou 86 desenhos, 29,7 FPS instantâneos e chips
  LIVE/bitrate/latência válidos; o chip de resolução não passou. O observador
  saiu antes da janela de FPS e dos percentis, e o JUnit não foi aprovado.
  Wrapper exit 1 em 60,255 s, sem timeout, cleanup confirmado. O ensaio
  aprovado acima ocorreu após restabelecer o encaminhamento do `STATE`.
- **Retiradas:** AT-3.10, LT-3.01 e PT-3.07 dedicado foram retirados por decisão
  explícita do usuário (2026-12-02); não planejar/repetir. LT-3.02 já concluído
  com desvios aceitos; preservar sua evidência e critério histórico, sem futura
  repetição.

## Exportação do diagnóstico

O botão **Exportar diagnóstico** passou no aplicativo Windows Release com
perfil isolado, em 2026-12-02. A segunda exportação sobrescreveu o bloco
gerado, removendo a marca de teste e preservando o conteúdo manual.
Sem stream; a verificação cobre a exportação. Wrapper
`f113f988cf4f473a9faa2f52b8dd4938`: 88,488 s, exit 0, limpeza confirmada.
SHA-256 do desktop: `A5239B73E8F28A27E44402949E88DC42568A76A3BA5EF1E14AC7B303D360D60B`.

## Diagnóstico por etapa

A [sessão de PT-3.06](../tests/evidence/fase-3/F3-T17/pt-3.06-samsung.json)
coletou também o relatório Rust: 309 amostras, sem descarte registrado pelo
tracker. O atraso já aparece antes da saída do decoder. A coleta não distingue
espera em fila de processamento no Media Foundation e não substitui a medição
de PT-3.02/PT-3.03 da sessão de AT-3.04.

| Etapa | p50 | p95 |
|---|---:|---:|
| Recepção → decode | 842,464 ms | 1.168,722 ms |
| Decode → composição | 27,625 ms | 39,446 ms |
| Composição → despacho JPEG | 25,717 ms | 26,233 ms |
| Recepção → composição | 870,688 ms | 1.177,155 ms |
| Recepção → despacho JPEG | 896,009 ms | 1.193,059 ms |

## Decisão do preview

**Reconfirmada em 2026-12-09:** as coletas AT-3.04, PT-3.02/3.03 e PT-3.06 da F3-T17 usaram a estratégia B no desktop Release, e nenhuma delas indicou mudar a estratégia.

A decisão **B** consta como decisão histórica no cartão F3-T17: canvas
imperativo com `PreviewPlayer`, sem renderização React por quadro. F3-T10
confirmou estaticamente o caminho imperativo (`PreviewCanvas.tsx`) e o seletor
estreito de Stats (`store/stats.ts`); PT-3.05 e AT-3.08 passaram na execução
DEV citada acima. No Release, AT-3.04 confirmou fluidez no Samsung. Os desvios
de latência medidos ainda impedem reconfirmar a decisão pelos critérios
completos de desempenho; a decisão final continua pendente.

### Evidência reaproveitada de AT-3.08

A mesma evidência [`F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json`](../tests/evidence/fase-3/F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json)
registra AT-3.08 PASS: stream DEV calibrado por 5.0012 s, 148 draws
(29.593 fps), 10 commits do Profiler e 10 eventos Stats (1.99952/s cada),
gaps de Stats de 493.5–508.6 ms; timestamps ordenados, finitos, alinhados e
sem overflow. O Profiler é proxy por contagem, não correlação por quadro.
Esse resultado cobre AT-3.08/PT-3.05 na execução DEV indicada, não AT-3.04,
AT-3.05, os soaks, nem o caminho Release.
