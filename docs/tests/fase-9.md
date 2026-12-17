# Fase 9 — matriz de testes (instalação)

Plano vigente: `docs/tasks/fase-9/F9-CARDS.md` (decisões do usuário de 2026-12-16: só "Instalação", testes mínimos, instalador testado neste PC com o UAC do usuário). Limite conhecido: validado só neste PC, sem VM.

| ID | Classe | Evidência / motivo | Resultado |
|---|---|---|---|
| UT-9.01 | RETIRADO | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" | RETIRADO |
| UT-9.02 | RETIRADO | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" | RETIRADO |
| UT-9.03 | RETIRADO | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" | RETIRADO |
| UT-9.04 | RETIRADO | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" | RETIRADO |
| UT-9.05 | RETIRADO | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" | RETIRADO |
| UT-9.06 | RETIRADO | decisão 1: i18n/pseudo-localização, diagnóstico, versões, segundo plano, migração são "Polimento"/"Segundo plano" | RETIRADO |
| UT-9.07 | U | `scripts/tests/fase-9/Test-LcResidue.test.ps1` todos verdes | PASS |
| IT-9.01 | R | [F9-T07](evidence/fase-9/F9-T07/README.md): instalar/desinstalar neste PC com o UAC do usuário, `compare.json` resíduos limpos e base igual | PASS |
| IT-9.02 | RETIRADO | decisão 2 (mínimos): atualização/downgrade; uso pessoal, um só PC | RETIRADO |
| IT-9.03 | RETIRADO | decisão 2 (mínimos): atualização/downgrade; uso pessoal, um só PC | RETIRADO |
| AT-9.01 | RETIRADO | decisão 1: segundo plano e revogação de permissão | RETIRADO |
| AT-9.02 | RETIRADO | decisão 1: segundo plano e revogação de permissão | RETIRADO |
| AT-9.03 | RETIRADO | decisão 1: segundo plano e revogação de permissão | RETIRADO |
| AT-9.04 | RETIRADO | decisão 1: idioma, versão incompatível, teclado, diagnóstico (Polimento) | RETIRADO |
| AT-9.05 | RETIRADO | decisão 1: idioma, versão incompatível, teclado, diagnóstico (Polimento) | RETIRADO |
| AT-9.06 | RETIRADO | decisão 1: idioma, versão incompatível, teclado, diagnóstico (Polimento) | RETIRADO |
| AT-9.07 | RETIRADO | decisão 1: idioma, versão incompatível, teclado, diagnóstico (Polimento) | RETIRADO |
| AT-9.08 | R | [smoke.json](evidence/fase-9/F9-T07/smoke.json): app instalado + Samsung USB, câmera virtual ≥ 28 fps, bipes no CABLE Output | PASS |
| AT-9.09 | R | [compare.json](evidence/fase-9/F9-T07/compare.json): câmera, CLSID, regra, pasta e chaves removidas; 0 diferenças da base | PASS |
| AT-9.10 | RETIRADO | decisão 2: regressão RS-F completa, matriz de apps, revisão de UI | RETIRADO |
| AT-9.11 | RETIRADO | decisão 2: regressão RS-F completa, matriz de apps, revisão de UI | RETIRADO |
| AT-9.12 | RETIRADO | decisão 2: regressão RS-F completa, matriz de apps, revisão de UI | RETIRADO |
| FT-9.01 | RETIRADO | decisão 2: falhas/caos da instalação e do segundo plano | RETIRADO |
| FT-9.02 | RETIRADO | decisão 2: falhas/caos da instalação e do segundo plano | RETIRADO |
| FT-9.03 | RETIRADO | decisão 2: falhas/caos da instalação e do segundo plano | RETIRADO |
| FT-9.04 | RETIRADO | decisão 2: falhas/caos da instalação e do segundo plano | RETIRADO |
| FT-9.05 | RETIRADO | decisão 2: falhas/caos da instalação e do segundo plano | RETIRADO |
| PT-9.01 | RETIRADO | decisão 2: partida a frio e CPU ocioso (Polimento) | RETIRADO |
| PT-9.02 | RETIRADO | decisão 2: partida a frio e CPU ocioso (Polimento) | RETIRADO |
| PT-9.03 | RETIRADO | já retirados em 2026-12-02 (§5.7) | RETIRADO |
| PT-9.04 | R | instalador 3 637 870 bytes (`installer.json`); APK 5 497 946 bytes (`apk.json`); sem meta | PASS |
| ST-9.01 | R | [audit.json](evidence/fase-9/F9-T06/audit.json): `pnpm audit --prod` 0; `cargo audit` 0 vulnerabilidades após atualizar cookie/serde_json/url (restam avisos sem correção, sem crítica/alta) | PASS |
| ST-9.02 | R | [apk.json](evidence/fase-9/F9-T05/apk.json): `allowBackup=false`, sem `debuggable`, exportados = launcher + ProfileInstallReceiver (DUMP) | PASS |
| ST-9.03 | R | [st-9.03.json](evidence/fase-9/F9-T01/st-9.03.json): CSP só local, sem DevTools/URL externa | PASS |
| ST-9.04 | R | `docs/security.md`: "Tráfego sem criptografia na LAN" e "o que não protege"; revisado pelo próprio agente contra `docs/security/threat-model-lan.md` | PASS |
| ST-9.05 | R | `apksigner verify` OK (v2), cert SHA-256 em `apk.json` | PASS |
| LT-9.01 | RETIRADO | já retirados em 2026-12-02 (§5.7) | RETIRADO |
| LT-9.02 | RETIRADO | já retirados em 2026-12-02 (§5.7) | RETIRADO |
| LT-9.03 | RETIRADO | já retirados em 2026-12-02 (§5.7) | RETIRADO |

## Regressão do gate (2026-12-16)

| Item | Resultado |
|---|---|
| `pnpm run ci` (lint, typecheck, JS, fmt, clippy, cargo test, Android unit+lint) | **CI: OK** |
| `cargo clippy --workspace --all-targets -D warnings` | limpo |
| Higiene: árvore limpa; nenhuma chave/`.jks`/`.apk` rastreada; nenhuma mudança em `virtualcam/` na fase; nenhum `bcdedit`/`testsigning` (só um comentário dizendo que não usa); sem tarefa E1 nem regra `LocalCamera-DevE1-*` | PASS |
| PC na linha de base após desinstalar | PASS (`compare.json`); depois o app foi **reinstalado por decisão do usuário**, então o verificador agora mostra o produto instalado, como esperado |

Defeitos achados pelo teste real e corrigidos na fase: hooks no PowerShell de 32 bits; verificador cego à câmera `SWD\VCAMDEVAPI`; pasta/chave HKLM deixadas pela desinstalação; `Build-LcApk.ps1` (`Select-String -Recurse` e regex do `aapt2`). Ver `evidence/fase-9/F9-T07/README.md`.

**Resultado:** **APROVADA** (F9-GATE, 2026-12-16). 10 ativos PASS (U 1 + R 9); 29 RETIRADOS por decisão do usuário; regressão verde.
