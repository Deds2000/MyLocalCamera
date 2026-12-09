# AT-4.14 / RS-S.d — cadeia com o celular real até um app consumidor (F4-T10)

Data: 2026-12-09. Executor: IA (harness + PowerShell PrintWindow) e observação do usuário.
Harness: `scripts/tests/fase-4/Start-LcUserSession.ps1` (Samsung real via USB/ADB, sem mock).

## Execução

1. Smoke de 30 s: seleção USB inequívoca do Samsung, broker de pareamento (QR), aprovação
   "Só desta vez" por UIA, preview desenhando. O probe da IA foi recusado (`0xC00D3704`) porque o
   OBS 33.0.3 do usuário segurava a `LocalCamera`; nesse intervalo o **usuário viu o vídeo vivo
   do celular no OBS** (nota em `at-4.04-notes.md`).
2. OBS fechado (fechamento normal da janela). Nova sessão
   ([at-4.14-wincam-session.json](at-4.14-wincam-session.json)): `status=PASS`; probe curto
   `--expect-live` com 30 quadros NV12 1920x1080 a 29,97 fps; câmera liberada; no ar 32 s;
   preview do desktop com 814 quadros no heartbeat; parada pelo arquivo de parada; Android ocioso
   depois (`androidCleanupConfirmed=true`).
3. Com a câmera no ar, a IA abriu a **Câmera do Windows** 2026.2610.4.0, que exibiu o **vídeo
   vivo do Samsung** (imagem retrato centralizada com faixas pretas laterais: mesa, teclado e
   monitor do host). Duas capturas PrintWindow com 3 s de intervalo tiveram hashes diferentes
   (imagem em movimento). As capturas foram apagadas sem arquivar, por mostrarem o ambiente do
   usuário.
4. O usuário confirmou: "eu consigo até testar que funcionou aqui no aplicativo do Windows (...)
   a câmera tá funcionando 100%".

## Classificação

O critério original pede o **Meet** como destino. A cadeia celular real → QR → aprovação →
desktop → câmera virtual → app consumidor mostrando a imagem do celular foi exercida com a Câmera
do Windows e com o OBS. **Decisão do usuário (2026-12-09)** de não testar o Meet nem os outros
apps: AT-4.14 e RS-S.d ficam **DESVIO ACEITO** (destino Meet trocado por Câmera do Windows/OBS).
Não é PASS.
