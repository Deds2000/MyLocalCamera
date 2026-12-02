# Desempenho — Fase 3 (F3-T17)

Este relatório consolida os resultados disponíveis e os critérios ainda sem
medição. “Pendente” significa que não há resultado aprovado/rastreável para
registrar; não equivale a aprovação nem a reprovação.

| ID | Cenário / meta | Resultado disponível | Estado |
|---|---|---|---|
| PT-3.01 | CPU total em 1080p30 (decode GPU + compose + preview), ≤15% em PC de 6 núcleos | Sem medição PT-3.01 rastreável neste relatório. | Pendente |
| PT-3.02 | Recepção → composto, p95 ≤15 ms | Sem resultado de distribuição p95. | Pendente |
| PT-3.03 | Recepção → canvas, p95 ≤50 ms | Sem resultado de distribuição p95. | Pendente |
| PT-3.04 | Vidro a vidro, ≤250 ms em Wi-Fi | Sem medição física com o Samsung. | Pendente |
| PT-3.05 | Renderizações React durante stream, ≤4/s | **Aprovado:** 10 commits do Profiler em 5.0012 s (1.99952/s; máximo móvel registrado 3/s), com 148 draws. Evidência: [`F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json`](../tests/evidence/fase-3/F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json). Contagem do Profiler é proxy, não correlação frame a frame. | PASS (F3-T10) |
| PT-3.06 | Estimativa GPU: registrar, sem picos de 100% | Sem medição de produto rastreável aqui. | Pendente |
| PT-3.07 | Memória do processo após 10 min | Medição dedicada retirada por decisão explícita do usuário (2026-12-02). | RETIRADO |
| PT-3.08 | Partida a frio, ≤2 s até utilizável | Janela visível **0,70–0,81 s**; conteúdo renderizado **1,27–1,46 s**; três rodadas. | PASS (F3-T01) |
| AT-3.04 | Fluxo 1080p30 fluido, aproximadamente 30 fps | Sem resultado específico rastreável. | Pendente |
| AT-3.05 | Vidro a vidro, meta ≤250 ms | Sem medição física com o Samsung. | Pendente |
| AT-3.10 | 30 min: sem crescimento de memória nem queda de fps | Retirado por decisão explícita do usuário (2026-12-02). | RETIRADO |
| LT-3.01 | 60 min: memória ≤+20 MB/h, handles e fps estáveis, sem vazamento de frames | Retirado por decisão explícita do usuário (2026-12-02). | RETIRADO |
| LT-3.02 | Ciclos minimizar/restaurar | Concluído anteriormente com desvios aceitos; evidência histórica preservada, sem repetição planejada. | Concluído com desvios aceitos |

## Métodos e limites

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
  O [S5](../spikes/S5.md#veredito-b--jpeg-do-rust) é referência de protótipo;
  a medição correspondente no produto continua pendente.
- **Execuções runtime futuras:** Samsung real via ADB, sem mocks; nenhuma
  execução acima de 10 min. PT-3.01/3.06 não têm janela dedicada fixa e usam
  medições breves. PT-3.01 mantém o requisito de decodificação GPU.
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

## Decisão do preview

A decisão **B** consta como decisão histórica no cartão F3-T17: canvas
imperativo com `PreviewPlayer`, sem renderização React por quadro. F3-T10
confirmou estaticamente o caminho imperativo (`PreviewCanvas.tsx`) e o seletor
estreito de Stats (`store/stats.ts`); PT-3.05 e AT-3.08 passaram na execução
DEV citada acima. Isso não é uma nova reconfirmação da decisão B nem um
benchmark Release. Reconfirmação final continua pendente.

### Evidência reaproveitada de AT-3.08

A mesma evidência [`F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json`](../tests/evidence/fase-3/F3-T10/43823df23d0b4c11a175b5b61d96fed1/evidence.json)
registra AT-3.08 PASS: stream DEV calibrado por 5.0012 s, 148 draws
(29.593 fps), 10 commits do Profiler e 10 eventos Stats (1.99952/s cada),
gaps de Stats de 493.5–508.6 ms; timestamps ordenados, finitos, alinhados e
sem overflow. O Profiler é proxy por contagem, não correlação por quadro.
Esse resultado cobre AT-3.08/PT-3.05 na execução DEV indicada, não AT-3.04,
AT-3.05, os soaks, nem o caminho Release.
