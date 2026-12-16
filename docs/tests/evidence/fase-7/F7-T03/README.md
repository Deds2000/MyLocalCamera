# F7-T03 — evidência (2026-12-16)

Samsung SM-G781B (selecionado pelo modelo, USB). Harness `scripts/tests/fase-7/Test-LcPhonePreview.ps1`; nenhuma captura de tela guardada (só números).

`preview.json` = run final, **PASS 6/6** (PV-1 a PV-6), cleanup completo. Runs anteriores no mesmo caminho foram sobrescritos; resumo honesto:

| Run | Resultado | Causa |
|---|---|---|
| 1 | INCOMPLETE `PV_NO_STATE` | harness esperava um STATE espontâneo (só existe após mudança); linha removida |
| 2 | FAIL (PV1/PV4/PV5; PV3 por tempo) | preview não aparecia na tela; screencaps pelo mesmo USB do túnel congestionavam o vídeo (ABR 8→2 Mbps); PV5 com argumento vazio no harness. Corrigido: reenvio idempotente do retângulo, diagnóstico `getPreviewStats`, vivacidade por contador em vez de screencap |
| 3, 4 | INCOMPLETE `RS_NO_PREVIEW` | celular bloqueado com PIN (tela de bloqueio na frente; serviço recusou iniciar com app invisível). Não é defeito do app |
| 5 | INCOMPLETE `RS_CDP_TIMEOUT` | desktop release precisou recompilar (3 min 11 s > 150 s de espera do harness) |
| 6 | FAIL só no PV5 | `Get-PackageProcessId` herdado usava variável `$phone` inexistente → `-s ""`; trocado por helper próprio |
| 7 (final) | **PASS 6/6** | com o Girar aplicado ao preview (pedido do usuário) e PV-6 novo |

Números do run final: PV-2 fps mediana 29,8 (mín. 28,8), modo 1920×1080@30 antes e depois, bateria 36,3 → 37,4 °C; PV-5 201 quadros no PC com o app em segundo plano, mesmo PID; PV-6 o preview segue o Girar em ~0,6 s (90/180/270/0).
