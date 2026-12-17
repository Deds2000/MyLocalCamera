# F10-T01 — Spike de câmeras no Samsung (2026-12-17)

- **Execução:** `scripts/tests/fase-10/Invoke-LcCameraSpike.ps1 -TimeoutSeconds 540` → exit 0, 13 linhas `LcSpike`, `done=true`, 72 s (spike interno 67 s). APK debug versionName 1.0.1 + gancho `CameraSpikeHook` (só `src/debug`).
- **Aparelho:** o único dispositivo ADB em estado `device` (Samsung alvo, seleção inequívoca); tela desbloqueada verificada por `isKeyguardShowing=false`. Serial/IP não registrados.
- **Cleanup:** leitor de logcat encerrado no `finally`; `am force-stop com.localcamera.app`; câmeras fechadas pelo gancho (`unbindAll`). Nenhuma imagem capturada ou salva.
- **Dados:** `spike.json` (apenas payloads `LcSpike`, sem identificadores).

## Respostas
| # | Resultado |
|---|---|
| 1 | `getCameraIdList()` = `0,1,2,3`. Ids 4..60 (inclui 52 = tele) **não respondem** a `getCameraCharacteristics` para o app. Nenhum id lista câmeras físicas (sem `LOGICAL_MULTI_CAMERA`). |
| 2 | CameraX expõe `0,1,2,3`; seleção por `addCameraFilter` pelo id do Camera2 funciona (bind ok nas 4). |
| 3 | `0` = traseira principal 5,4 mm (AF, minFocus 10 dpt); `2` = traseira ultra-wide 1,74 mm (foco fixo). Campo da ultra ≈ 1,92× o da principal → **≈0,52×**. **Tele (7,12 mm) inacessível.** Conferência visual de enquadramento não feita (sem captura de imagem; cálculo pelo sensor/focal). |
| 4 | Todas abrem em 1920×1080 com `[30,30]`: 29,8 / 29,8 / 30,0 / 29,8 fps (ImageAnalysis, não o encoder). |
| 5 | Não aplicável: não há câmera lógica com ids físicos visível ao app → escada D10 (b) impossível. |
| 6 | `Camera2CameraControl.addCaptureRequestOptions(CONTROL_AE_LOCK)` em tempo de execução, sem rebind: `AE_STATE` 2→3 (LOCKED)→2 ao destravar, nas 4 câmeras. |
| 7 | Principal: `startFocusAndMetering(...disableAutoCancel())` → `AF_STATE` 4 (FOCUSED_LOCKED) estável por 2 s; `cancelFocusAndMetering` volta a `AF_MODE` 4 (contínuo). `AF_MODE_OFF`+`LENS_FOCUS_DISTANCE` também funciona. Ultra-wide e frontais: só `AF_MODE_OFF` (sem AF) → tap não foca. |
| 8 | Não exercitado neste spike (sem alvo/imagem); fica para o T08 com o teste do toque. |
| 9 | Frontal `1` (3,72 mm): zoom 1–8 digital, sem AF; EV ±2 e AE lock disponíveis. `3` é uma segunda configuração frontal (sensor menor); o produto continua com a frontal padrão. |
