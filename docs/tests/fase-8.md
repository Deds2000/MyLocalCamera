# Fase 8 — matriz de testes (áudio pelo VB-CABLE)

Plano vigente: `docs/tasks/fase-8/F8-CARDS.md` (decisões do usuário de 2026-12-16: VB-CABLE, testes mínimos de áudio). Áudio fora deste escopo é investigado se o usuário relatar problema.

| ID | Classe | Evidência / motivo | Resultado |
|---|---|---|---|
| UT-8.01 | U | `cargo test -p lc-audio` (4/4) | PASS |
| UT-8.02 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.03 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.04 | U | idem | PASS |
| UT-8.05 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.06 | U | idem | PASS |
| UT-8.07 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.08 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.09 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.10 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.11 | RETIRADO | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) | RETIRADO |
| UT-8.20 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| UT-8.21 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| UT-8.22 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| UT-8.23 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| UT-8.24 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| IT-8.01 | R | [audio-e2e.json](evidence/fase-8/F8-T08/audio-e2e.json): 30/30 bipes 1 kHz no CABLE Output | PASS |
| IT-8.02 | RETIRADO | idem (mock/`avsync-probe`, rede lenta, queda do socket, jitter, dispositivo virtual) | RETIRADO |
| IT-8.03 | RETIRADO | idem (mock/`avsync-probe`, rede lenta, queda do socket, jitter, dispositivo virtual) | RETIRADO |
| IT-8.04 | RETIRADO | idem (mock/`avsync-probe`, rede lenta, queda do socket, jitter, dispositivo virtual) | RETIRADO |
| IT-8.05 | RETIRADO | idem (mock/`avsync-probe`, rede lenta, queda do socket, jitter, dispositivo virtual) | RETIRADO |
| IT-8.06 | RETIRADO | idem (mock/`avsync-probe`, rede lenta, queda do socket, jitter, dispositivo virtual) | RETIRADO |
| AT-8.01 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.02 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.03 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.04 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.05 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.06 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.07 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.08 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.09 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| AT-8.10 | RETIRADO | já retirados antes (30 min / fuzz / 2 h / 1 h) | RETIRADO |
| AT-8.11 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| AT-8.12 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.13 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.14 | RETIRADO | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) | RETIRADO |
| AT-8.15 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| FT-8.01 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.02 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.03 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.04 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.05 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.06 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| FT-8.07 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.08 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.09 | RETIRADO | idem (falhas e caos) | RETIRADO |
| FT-8.10 | RETIRADO | idem (falhas e caos) | RETIRADO |
| PT-8.01 | RETIRADO | idem (a revisão do diff confere que PCM não é logado) | RETIRADO |
| PT-8.02 | RETIRADO | idem (a revisão do diff confere que PCM não é logado) | RETIRADO |
| PT-8.03 | RETIRADO | idem (a revisão do diff confere que PCM não é logado) | RETIRADO |
| PT-8.04 | RETIRADO | já retirados antes (30 min / fuzz / 2 h / 1 h) | RETIRADO |
| PT-8.05 | RETIRADO | já retirados antes (30 min / fuzz / 2 h / 1 h) | RETIRADO |
| ST-8.01 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| ST-8.02 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| ST-8.03 | RETIRADO | já retirados antes (30 min / fuzz / 2 h / 1 h) | RETIRADO |
| ST-8.04 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| ST-8.05 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |
| ST-8.06 | RETIRADO | idem (a revisão do diff confere que PCM não é logado) | RETIRADO |
| ST-8.07 | RETIRADO | idem (a revisão do diff confere que PCM não é logado) | RETIRADO |
| LT-8.01 | RETIRADO | já retirados antes (30 min / fuzz / 2 h / 1 h) | RETIRADO |
| LT-8.02 | RETIRADO | já retirados antes (30 min / fuzz / 2 h / 1 h) | RETIRADO |
| LT-8.03 | RETIRADO | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) | RETIRADO |

## Regressão do gate (2026-12-16, áudio ligado)

| Item | Evidência | Resultado |
|---|---|---|
| Troca de câmera pelo PC, 20 rodadas | [regression-switch.json](evidence/fase-8/F8-GATE/regression-switch.json): 20/20 face+quadros, p95 1013 ms (F7: 1006 ms) | PASS |
| Prévia do celular PV-1..6 + fps no PC | [regression-preview-audio.json](evidence/fase-8/F8-GATE/regression-preview-audio.json): 6/6, mediana 28,9 fps (mín. 25,9), 1920×1080@30 antes e depois | PASS |
| `pnpm run ci` | **CI: OK** em todas as etapas, após corrigir 3 problemas de teste/lint achados no gate (abaixo) | PASS |
| `virtualcam` e ações elevadas | nenhuma mudança em `virtualcam/` desde a F7; nenhum `HKLM`/`bcdedit`/`testsigning` acrescentado na fase | PASS |

Regressões achadas e corrigidas no gate: prévia do PC sumia quando o socket de áudio abria (`8565112`); helper de teste descartava quadros que chegavam juntos (`1aff59a`); corrida entre dois testes de `health.rs` pela porta 48650 (existia desde a F3-T12; serializados); lint `MissingPermission` no `AudioRecord` (tratado no chamador; supressão documentada). Observação sem causa provada: num run, a 1ª troca de câmera demorou 8 s; não se repetiu.

**Resultado:** **APROVADA** (F8-GATE, 2026-12-16). 4 ativos PASS (U 3 + R 1); 58 RETIRADOS por decisão do usuário; regressão verde.
