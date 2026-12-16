# F8-T08 — evidência (2026-12-16)

Samsung SM-G781B (selecionado pelo modelo, USB, desbloqueado), desktop `tauri dev --release` isolado, VB-CABLE instalado (Pack46). Harness `scripts/tests/fase-8/Test-LcAudioE2E.ps1`, sonda `tools/cable-probe`. Nenhum áudio gravado em disco (só números).

`audio-e2e.json` — **PASS na primeira execução** (build `280627c`): bipe real de 1 kHz tocado pelo alto-falante do celular (gancho só do build de debug), gravado pelo microfone do celular, enviado ao PC e capturado no "CABLE Output (VB-Audio Virtual Cable)":
- 30/30 bipes detectados, intervalo exato de 1000 ms, frequência dominante 1000 Hz;
- 1 728 000 amostras em 35,985 s (desvio 0,043 %), 0 erros de stream, maior silêncio digital 10 ms, sem saltos.

Cleanup: os campos `portsFree=false` e `probeExited=false` do JSON são falsos negativos do harness (a checagem de portas roda antes de o SO liberar; `HasExited` é lido sem atualizar o objeto do processo). Conferido logo depois pelo agente: portas 1420/48650/9239/9241 livres, nenhum processo `cable-probe` nem `desktop` residual.
