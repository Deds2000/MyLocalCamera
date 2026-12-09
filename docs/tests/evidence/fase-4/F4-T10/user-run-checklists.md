# Checklists de execução pelo usuário — F4-T10 (apps com login)

Base: decisão do usuário 2026-12-09 (`PROGRESS.md`, decisão 4): o usuário executa e reporta os
apps com login ("Me avise quando precisar fazer testes em outros aplicativos, que aí eu faço e
reporte o resultado."); a IA prepara checklist/roteiro e registra resultado com versão do app,
data e executor explícito ("usuário por decisão"). Cobrem os 5 IDs PENDENTE da matriz
(AT-4.01, AT-4.03, AT-4.06, AT-4.14, PT-4.04) mais RS-S.d (atendida na mesma sessão do Meet).
Este arquivo é a cópia persistente do roteiro entregue no chat em 2026-12-09 (handoff entre
agentes: o chat não sobrevive à troca de contexto).

## Estado do host no handoff (2026-12-09)

- Câmera `LocalCamera` instalada pela E1 (`install-files`, `register-clsid`, `create-camera`);
  aparece em `target\release\vcam-probe.exe --list`.
- Samsung conectado e selecionado via ADB USB (seleção inequívoca; serial não se persiste).
- Desktop app NÃO iniciado; app Câmera do Windows fechado; OBS 33.0.3 em execução (instância do
  usuário) com a fonte "Dispositivo de captura de vídeo" apontada para `LocalCamera` + padrão do
  dispositivo — desvio registrado em `at-4.04-notes.md` (o item original "OBS Virtual Camera" é
  dispositivo fantasma: CLSID `{A3FCE0F5-…}` ausente do registro, não selecionável).
- OBS VirtualCam NÃO registrado (estado final documentado de FT-4.10).
- Commits da fase até aqui: `065b07e` (AT-4.02), `ef87e09` (AT-4.04/AT-4.10). Matriz
  `docs/tests/fase-4.md`: 36 PASS / 5 PENDENTE.

## Fase 0 — IA leva a câmera ao ar (somente após o usuário dizer "estou pronto")

1. Subir o desktop app com perfil isolado (padrão do chamador de
   `scripts/tests/fase-4/Test-LcSamsungCamera.ps1`).
2. Dot-source de `scripts/tests/fase-4/LcSamsungSession.ps1` e uso da função de sessão: broker de
   pareamento (`F3T10PairingBroker`, QR via `get_connection_info` do Tauri) + instrumentação
   Android via ADB + aprovação "Só desta vez" + preview desenhando. Mecanismo já aprovado nas
   evidências F4-T02/T05/T09/T12; não reinventar.
3. **Keep-alive:** os harnesses existentes encerram a sessão no fim; para o teste manual manter o
   processo vivo até o usuário terminar (sinal de parada explícito), com watchdog finito
   (deadline absoluto e por etapa, ≤10 min de execução real por bloco, conforme AGENTS.md).
4. Verificar a cadeia com probe curto (≤30 quadros, vídeo vivo e não placeholder) e **liberar a
   câmera**: um consumidor por vez; enquanto o usuário testa, a IA não segura a câmera.
5. Avisar "câmera no ar" e entregar o checklist abaixo.

## Checklist (execução do usuário)

| ID | App / versão instalada | Passo | Reportar |
|---|---|---|---|
| AT-4.01 | NVIDIA Broadcast 2.3.0 | Abrir; na lista de câmeras escolher `LocalCamera (Câmera Virtual do Windows)` | aparece na lista? imagem viva ou placeholder? efeitos (desfoque/fundo) aplicam sobre a imagem? |
| AT-4.03 | Chrome 158.0.8127.109 → meet.google.com | Reunião nova → configurações → câmera `LocalCamera` | lista a câmera? vídeo fluido na prévia/reunião? |
| AT-4.06 | Discord 1.0.9272 | Configurações → Voz e vídeo → câmera `LocalCamera` | prévia da câmera aparece? fluido? |
| AT-4.14 + RS-S.d | Meet (mesma sessão do AT-4.03) | Com o celular transmitindo (IA confirma antes), olhar a prévia de si na reunião | a imagem exibida é a do celular? |
| PT-4.04 | Meet aberto com `LocalCamera` | Medição coordenada: manter a janela aberta durante a medição; nada a fazer mais | nenhum — a IA cronometra |

Modelo de registro por app (preencher ao receber o relato; gravar em nota neste diretório e na
matriz `docs/tests/fase-4.md`):

```text
ID: AT-4.xx
App: <nome> <versão confirmada pelo usuário>
Data/hora: <relato do usuário>
Executor: usuário por decisão (2026-12-09)
Listou: sim/não (nome exato na lista)
Imagem: vídeo vivo / placeholder / nenhuma
Fluidez: fluida / travando / congelando
Efeitos (Broadcast): aplicados / não aplicados / n/a
Observações: <livre>
```

## PT-4.04 — medição coordenada

- O usuário apenas mantém o Meet aberto com `LocalCamera` selecionada e não fecha a janela durante
  a medição.
- A IA mede pelo método aceito pelo usuário (decisão 2): tela-a-tela sincronizada (cronômetro de
  milissegundos na tela do celular via ADB + captura simultânea da tela do desktop no Meet), com
  incerteza de refresh/screenshots documentada; **aprovar só com ≤250 ms**.
- Nota física: o app do celular transmite somente a câmera (não há MediaProjection/captura de
  tela na fonte Kotlin). A configuração óptica concreta (alvo temporal visível ao sensor e à
  captura do desktop) é desenhada em tempo de execução e registrada na evidência; não declarar
  latência física com timestamp de mock.

## Após as cinco

1. Registrar resultados na matriz (`docs/tests/fase-4.md`: linha + contagens) e em notas/evidência
   neste diretório, com versão/data/executor "usuário por decisão".
2. Atualizar `README.md` se a seção "Câmera virtual (Fase 4)" precisar refletir o estado final.
3. Restaurar a baseline: E1 `remove-camera` → `unregister-clsid` → `remove-files` (Windows
   PowerShell 5.1; `DEST_IN_USE` é transitório — até 6 tentativas com 30 s de espera); confirmar
   ausência de resíduos (câmera, CLSID, arquivos, regra de firewall).
4. Verificação do cartão: `pnpm exec prettier --check README.md docs/tests/fase-4.md` e
   `rg -n "AT-4\.(0[1-9]|1[0-5])|FT-4\.(09|10)|PT-4\.04" docs/tests/fase-4.md`.
5. Commit sugerido pelo cartão: `docs(camera-virtual): documentar instalação e matriz de apps (F4-T10)`;
   marcar F4-T10 `[x]` e atualizar "Próxima tarefa".
6. Seguir para o F4-GATE.

## Armadilhas registradas nesta sessão

- Consumidor único: probe ou qualquer consumidor segura a câmera e recusa os apps do usuário
  (`0xC00D3704`); verificar a cadeia antes de entregar e não tocar na câmera durante o teste.
- E1 só via Windows PowerShell 5.1; hashes do manifesto calculados com 5.1.
- Não reinstalar o OBS (33.0.3 funcional; decisão do usuário de 2026-12-09).
- Combos Qt do OBS: `SelectionItem.Select` não comita — clicar por coordenadas; diálogos/menus
  vivem dentro da subárvore UIA do `OBSBasic`, não como janelas top-level.
- OpenCode maximizado cobre o monitor principal: posicionar janelas de teste no monitor secundário.
- Não delegar passos manuais além destes 5 IDs; todo o resto é IA + ADB/UIA.
- Não repetir teste já verde; reutilizar evidência aprovada da mesma árvore.
- Todo teste no shell com timeout/watchdog real (AGENTS.md).