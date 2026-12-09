# AT-4.04 — OBS (captura de vídeo) lista e exibe 1080p30 (F4-T10)

Data: 2026-12-09. OBS Studio 33.0.3 (instância em execução do usuário, perfil "Sem nome", cena "Sem nome").
Executor: IA (PowerShell + UIA + PrintWindow). Automação sem login (critério sem app com conta).

## Evidências

- **Lista**: combo "Dispositivo" das propriedades de "Dispositivo de captura de vídeo" enumera
  `Iriun Webcam`, `LocalCamera (Câmera Virtual do Windows)`, `Camera (NVIDIA Broadcast)` e, nesta
  sessão, também `OBS Virtual Camera` (lista de 4 itens registrada nas saídas de execução em
  2026-12-09 ~17:43; a lista atual tem 3 itens — ver "Dispositivo fantasma" abaixo).
- **Exibe**: `at-4.04-preview-localcamera.png` — preview do OBS com o placeholder da LocalCamera
  (corpo claro + lente azul, `MakePlaceholderNv12`) e barra de status `30.00 / 30.00 FPS`.
- **1080p30**: `at-4.04-obs-log.txt` — `[DShow Device: 'Dispositivo de captura de vídeo'] settings
  updated: resolution: 1920x1080, fps: 30.00 (interval: 333333)`, `format: NV12`; sem falha de
  configuração após as 17:46:29 (reconexão pós reinício do Frame Server).
- **Cadeia**: a fonte foi apontada para LocalCamera via UIA (combo por clique em coordenadas;
  `SelectionItem.Select` do Qt não comita) com Tipo `Personalizada` + 1920x1080 + 30; essa
  combinação falhou `ResolutionValid failed / Video configuration failed` no DirectShow (log
  17:43:21). Após voltar para `Padrão do dispositivo` (que é exatamente 1080p30 neste host, cf.
  probe), a configuração aplicou e o preview passou a renderizar.

## Procedimento resumido

1. Janela do OBS movida/não coberta: o OpenCode maximizado cobre o monitor principal; a janela do
   OBS já estava no monitor secundário. Cliques por coordenada verificados por `WindowFromPoint`.
2. Menu "Adicionar" (dock Fontes) abre o dialog `OBSBasicSourceSelect` dentro da subárvore UIA do
   OBS (não é janela top-level separada); o dialog foi fechado sem criar fonte duplicada.
3. Propriedades da fonte existente aberta por UIA (`Propriedades` QToolButton) e lida por rótulo/Y.
4. Dispositivo selecionado por clique em coordenada no popup do combo (Qt não comita SelectionItem).
5. Preview capturado por `PrintWindow(PW_RENDERFULLCONTENT)`; estado conferido pelo log do OBS.

## Limitações e desvios registrados

- **Resolução/FPS explícitos**: com Tipo `Personalizada`, a combinação 1920x1080+30 foi recusada
  pelo DirectShow da câmera (`ResolutionValid failed`). O tipo `Padrão do dispositivo` aplica
  exatamente 1920x1080@30 NV12 (log + probe) e é o estado usado na evidência.
- **Ocupação única da câmera**: enquanto a Câmera do Windows (app UWP) segurava a LocalCamera, a
  fonte do OBS ficou transparente (sem vídeo) — `at-4.10-obs-transparent-while-camera-app-holds.png`.
  Com o app fechado e o Frame Server reiniciado (E1 `restart-frameserver`), o OBS re-aquisiu a
  câmera sozinho (retry da fonte) e o preview passou a exibir o placeholder. O probe de desktop,
  com o OBS segurando, foi recusado `0xC00D3704` — comportamento coerente com IT-4.05 e usado na
  evidência de AT-4.10 (`at-4.10-probe-refused-while-obs-holds.json`).
- **Colaterações da automação (sem efeito persistente)**: um clique errado em "Iniciar transmissão"
  abriu o message box "Configuração incompleta" (URL/chave em branco) — fechado por
  "Cancelar"; o botão "Abrir configurações" abriu o dialog de Configurações — fechado por
  "Cancelar" (nada salvo). O olho de visibilidade da fonte não é exposto pela UIA (re-render
  forçado via reinício do Frame Server + retry da fonte).
- **Dispositivo fantasma / restauração**: o estado original da fonte do usuário era
  `Dispositivo = OBS Virtual Camera`, `Tipo = Padrão do dispositivo`. Após os testes, o item
  "OBS Virtual Camera" deixou de aparecer na enumeração (lista atual: Iriun, LocalCamera,
  Camera NVIDIA Broadcast) e o registro COM do OBS VirtualCam
  (`{A3FCE0F5-3493-419F-958A-ABA1250EC20B}`) está **ausente** em todas as vistas
  (verificado 2026-12-09; estado final documentado de FT-4.10 é justamente não registrado).
  A string original portanto não é mais selecionável no combo. **Desvio documentado**: a fonte
  ficou em `LocalCamera` + `Padrão do dispositivo` (estado funcional, usado na evidência).
  O usuário pode reverter para "OBS Virtual Camera" quando o dispositivo voltar a ser enumerado
  (ex.: depois de iniciar a câmera virtual do OBS uma vez), ou remover a fonte se não a usa.
- A LocalCamera permanece instalada no host durante os testes de apps desta Fase (decisão de
  fluxo do F4-T10); a remoção de baseline foi feita por cartão (FT-4.10), não por AT-4.04.

## Resultado

**PASS**: o OBS lista a LocalCamera no combo de dispositivo e exibe 1080p30 (preview com
placeholder + log 1920x1080@30.00 NV12 + status 30,00/30,00 FPS).
## Observação complementar do usuário (2026-12-09)

Durante o smoke de `scripts/tests/fase-4/Start-LcUserSession.ps1` (Samsung real via USB/ADB,
pareamento + aprovação "Só desta vez" + preview desenhando no desktop), o OBS 33.0.3 do usuário,
com a fonte em `LocalCamera`, exibiu o **vídeo vivo do celular**. Relato do usuário: "nesse
pequeno momento que você mostrou a câmera funcionando, eu já consegui perceber que funcionou no
OBS que tava aberto". Executor: usuário por decisão (2026-12-09). O mesmo smoke confirmou o
consumidor único: o probe da IA foi recusado (`0xC00D3704`) porque o OBS segurava a câmera.
Complementa o AT-4.04 (já PASS com placeholder) com vídeo vivo do remetente real.
