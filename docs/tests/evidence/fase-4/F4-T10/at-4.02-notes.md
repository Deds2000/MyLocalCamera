# AT-4.02 — Câmera do Windows: lista e mostra imagem (F4-T10)

Data: 2026-12-09. App: Câmera do Windows 2026.2610.4.0 (UWP `Microsoft.WindowsCamera`).
Executor: IA (PowerShell + UIA + PrintWindow). Host: PC principal, monitor secundário usado para a janela do app.

## Procedimento

1. Câmera instalada via E1 (`install-files` → `register-clsid` → `create-camera`; status `cameraCount=1`, CLSID presente).
2. App aberto; a UI carregou os controles de câmera (temporizador, zoom, balanço de branco, velocidade do obturador, brilho) — sinal de fonte de captura ativa.
3. Diagnóstico de automação: o app OpenCode está maximizado cobrindo o monitor principal e a janela da Câmera ficava atrás dele (cliques por coordenada caíam no terminal). A janela da Câmera foi movida para o monitor secundário (`MoveWindow -1900,10,1216,941`), onde é a mais externa; o alvo dos cliques foi verificado com `WindowFromPoint` (classe `Windows.UI.Core.CoreWindow`) e um clique de controle ("Abrir menu de configurações") navegou de fato.
4. Estado inicial: o app auto-selecionou **outra** câmera virtual do host — Iriun Webcam (placeholder "Please start Iriun Webcam", pois o app da Iriun não roda). Esse contraste prova que o preview é renderizado por câmera selecionada.
5. Clique real (coordenadas, foreground verificado) no botão "Alterar câmera" do app: o app trocou a fonte e exibiu na própria UI a string **"LocalCamera (Câmera Virtual do Windows)"** (toast/dica) — `at-4.02-app-toast-localcamera.png` (captura 900 ms).
6. A prévia passou a exibir, estável (captura 2100 ms), o placeholder da LocalCamera: corpo de câmera claro + visor + anel branco + lente azul sobre fundo escuro — exatamente `MakePlaceholderNv12` (`virtualcam/src/placeholder.cpp`: "sem texto: só formas simples") — `at-4.02-preview-localcamera.png`.
7. Enumeração de sistema: `vcam-probe --list` lista `LocalCamera (Câmera Virtual do Windows)` (e a Iriun) — `at-4.02-device-list.txt`.
8. Árvore UIA final do app com os controles de câmera: `at-4.02-uia-dump.txt`.

## Evidência de "lista" e limitação registrada

- O app enumerou e **trocou entre as duas câmeras do host** pelo próprio controle "Alterar câmera" (Iriun → LocalCamera): a troca só é possível se ambas estão enumeradas no app.
- O app nomeou o dispositivo na própria UI ("LocalCamera (Câmera Virtual do Windows)"), capturada em pixels.
- **Limitação**: na versão 2026.2610.4.0 o flyout do seletor não é exposto nem pela árvore UIA nem pelo PrintWindow do CoreWindow (8 dumps a cada 300 ms e capturas em 900/2100 ms não mostraram nenhum elemento de lista). A evidência de "lista" apoia-se no toast do app, na troca entre câmeras e na enumeração de sistema.
- `Invoke` UIA em "Alterar câmera" não abre o flyout; o clique por coordenadas funciona (verificado por `WindowFromPoint` e pela navegação de controle).

## Resultado

**PASS**: o app lista (pelos meios acima) e mostra imagem — placeholder 1080p30 entregue pela media source; vídeo vivo com o remetente (Samsung) é coberto pelos cenários de cadeia AT-4.14/PT-4.04.

Observação: a janela do app Câmera foi deixada no monitor secundário durante a automação.