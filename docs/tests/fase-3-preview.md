# F3-T09 — preview JPEG/canvas

**Data:** 2026-11-17. **Estado:** tarefa concluída. A incompatibilidade do requisito literal de zero alocações JS foi resolvida por decisão do usuário (2026-11-17), que autorizou a formalização registrada abaixo após as duas opções terem sido apresentadas.

## Evidência e versão

- [Runtime aprovado](evidence/fase-3/F3-T09/runtime-approved.json), [revisão e hashes](evidence/fase-3/F3-T09/review.json), [canvas sintético em 100%](evidence/fase-3/F3-T09/preview-100.png).
- Base Git `3fd5920` + hashes dos arquivos de produção no `review.json`; mudanças de F3-T09 ainda não commitadas. Os executáveis e o fixture também têm hashes registrados.
- Rust Tauri 2.12.5, API JS 2.12.4, JPEG `image` 0.25.10; decode software forçado exclusivamente no processo controlado. Não houve validação GPU, instalação de driver nem operação Android/F4.
- Screenshot inspecionada pela IA: somente quadrantes e contador do fixture, sem QR, token, outros aplicativos ou dados pessoais.

## Resultados

| Critério | Resultado e limite da evidência |
|---|---|
| UT-3.09 | Filas Rust/JS limitadas a quatro, descarte do mais antigo e fechamento de cada bitmap; testes direcionados passaram. |
| IT-3.01 | Mock → servidor → H.264 software → pump de produção → `Channel::Raw`; 30 PTS e contadores visuais consecutivos, zero descartes. Fonte a **4 fps** para correção em debug; não é medição de 30 fps. |
| FT-3.03 | Stub de transporte mantém o último JPEG na lacuna de reconfiguração e apresenta o próximo sem limpar/reiniciar o canvas. Resize só muda dimensões depois do decode; pausa invalida o decode antigo. Não é uma nova certificação do decoder SPS. |
| FT-3.06 | Consumidor de bitmap bloqueado: 500 entradas, fila máxima quatro, 496 descartes; enfileiramento e resposta da task medidos e limitados a <200 ms no teste JSdom. Pump Rust também aceita publicação/pausa com o callback de transporte bloqueado. Não é um soak de memória do WebView. |
| AT-3.04 | App dev **Release**, mock 1080p30, aprovação `ApproveOnce` operada pela IA via UIA. Em 10,145 s: **300 ArrayBuffers, 300 desenhos, 29,629 fps, zero drops**, player 29,6 fps. |
| AT-3.15 | DPR 1: canvas físico 835×469 para CSS 835×468,8125; screenshot inspecionada, padrão nítido. QR reutiliza AT-3.01 da F3-T04: `PairingQrCard.tsx` permanece na versão `2268f22`, sem mudança nesta tarefa. DPI 150/200% continuam desvio previamente aceito e não medido; escala do Windows não foi alterada. |

Pacing espera somente o intervalo restante **depois** do encode. A composição identidade 1920×1080 sem rotação/espelho usa cópia validada, equivalente ao contrato geométrico existente. O gate de publicação e a epoch de pausa impedem enfileiramento antigo após limpar a fila e invalidam itens já retirados antes de pausa/retomada.

Testes de lifecycle cobrem `start A → stop A → start B`, comandos durante start pendente, recuperação de rejeição, decode concluído depois de stop e falha de replay. O desenho não passa pelo estado/render do React.

## Transporte e JPEG

- Caminho escolhido e observado no app: `Channel<InvokeResponseBody>` + `InvokeResponseBody::Raw` → `Channel<ArrayBuffer>`.
- `Channel<Vec<u8>>` serializa números em JSON; isso é confirmado no source instalado do Tauri, não inferido pelo tipo TypeScript.
- Payloads acima de 1.024 bytes usam o caminho binário de fetch do Tauri. No app: JPEG médio **21.303,30 bytes** e **0,629983 MB/s** no Channel.
- Qualidade **75**: fixture de 30 quadros mediu média 21.236 bytes e encode Release de **11,53 ms/quadro** após fastpath. A medição real do app confirma a meta histórica de ~22 KB.
- Downscale nearest: ponto superior esquerdo de cada bloco 2×2 do composto 1920×1080. Conversão atual assume BT.709 limitada; a matriz não foi validada contra metadados de todas as fontes.
- Latência IPC unidirecional e comparação cronometrada JSON versus Raw **não** foram medidas nesta coleta. Os números do S5 continuam referência histórica, não uma nova medição.

## Recuperação dos bloqueios sem repetir testes cegamente

1. Dois timeouts Release inicialmente atribuídos ao primeiro AU eram, na verdade, espera por aprovação: autoaprovação só existe em debug. O log “waiting for AU 1” aparecia antes de qualquer evento. O harness passou a aprovar explicitamente seu próprio mock e registrar etapas reais; a segurança do servidor não mudou.
2. A primeira coleta do app desenhou 301 quadros a 29,65 fps, mas não observou IPC: tentou substituir `transformCallback`, propriedade não gravável do Tauri. O [resultado incompleto](evidence/fase-3/F3-T09/attempt-1-incomplete.json) foi preservado sem reclassificação.
3. Após confirmar a causa no source local, o observador passou a usar o mapa exposto para depuração, com probe de instalação. A coleta seguinte aprovou IPC e screenshot; nenhum código de produção foi alterado para esse reparo.

O harness e o [watchdog](evidence/fase-3/F3-T09/Invoke-LocalCameraBounded.ps1) têm limites finitos. O autoteste do watchdog encerrou espera intencional de 30 s em 2,03 s (exit 124 esperado). A coleta aprovada levou 22 s sob prazo máximo de 300 s e inatividade de 90 s. Cleanup independente confirmou nenhum processo desktop e nenhum listener em 1420/48650/9230.

As evidências aprovadas devem ser reutilizadas para estes arquivos/versões; não repetir a coleta só para mudar formato do relatório.

## Decisão de escopo registrada (2026-11-17)

O cartão exige literalmente “sem alocações por quadro no JS”, mas `createImageBitmap` **não aceita ArrayBuffer**. Para JPEG binário, o caminho implementado cria um `Blob`, uma Promise e um `ImageBitmap` por decode; o bitmap é fechado em `finally`. A imutabilidade de Blob também não promete zero cópia interna do navegador.

- APIs: [createImageBitmap](https://developer.mozilla.org/en-US/docs/Web/API/Window/createImageBitmap), [Blob](https://developer.mozilla.org/en-US/docs/Web/API/Blob/Blob).
- O código não converte frames para arrays JS/base64 nem copia bytes para outro buffer JS; reutiliza o ring e os timestamps.
- Isso não equivale a zero objetos/alocações, nem certifica memória flat do navegador. Não foi usado WebCodecs.

**Decisão do usuário (2026-11-17):** com as duas opções apresentadas (formalização × manter o texto literal e replanejar a estratégia), a instrução “continue” autorizou a formalização. O requisito passa a valer como **“sem cópias de bytes por quadro no código JS, fila limitada e recursos nativos fechados”**, permitindo os objetos obrigatórios de `createImageBitmap`. A estratégia B do cartão não foi alterada.

IT-3.04/GPU continua obrigatório para F3-GATE e a Fase 4 não está liberada.
