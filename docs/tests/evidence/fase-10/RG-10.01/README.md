# RG-10.01 — Regressão da prévia (2026-12-17)

- **Harness:** `scripts/tests/fase-7/Test-LcPhonePreview.ps1 -EvidencePath docs/tests/evidence/fase-10/RG-10.01/preview.json` (prazo 540 s; perfil isolado; `tauri dev --release`; decodificação por software, como na F7).
- **Build:** commit `1a6b813` + versão 1.1.0 no diretório de trabalho; celular com o APK debug da Fase 10.
- **1ª tentativa:** INCOMPLETA `RS_CDP_TIMEOUT` (168 s): a troca de versão forçou recompilar o desktop dentro da janela de 150 s do CDP. Causa nova: `cargo build --release -p desktop` antes (88 s).
- **2ª tentativa (`preview.json`, 372 s, exit 1):** PV1 (pixels vivos, std 58,8), PV3 (troca frontal/traseira x4), PV4 (ocultar a prévia mantém 30 fps no PC), PV5 (segundo plano e reabrir, mesmo PID) e PV6 (rotação seguida em 623–719 ms) **PASS**.
- **PV2 FAIL por ambiente:** fps no PC mediana 20, mínimo 11,5 (limite 28; na F7 foi 29,8). Durante o teste a CPU do PC estava a 100% com um `ffmpeg` do usuário (codificação AV1) e este harness decodifica por software. O T13, com GPU e a mesma carga, manteve 26–29 fps; a Fase 10 só acrescenta `CONTROL_AE_LOCK` por `addCaptureRequestOptions`, sem tocar no `CONTROL_AE_TARGET_FPS_RANGE`. Não é PASS: repetir o PV2 com a CPU livre.
- **Cleanup:** prefs do celular limpas, Wi-Fi restaurado, desktop encerrado, app ocioso, `adb reverse` vazio, portas livres, nenhuma captura no repositório.
