# F10-GATE — Fechar a Fase 10

**Fase:** 10 · **Executor:** agente principal · **Depende de:** F10-T12, F10-T13

## Objetivo
Conferir a matriz `docs/tests/fase-10.md`, rodar a regressão em escopo e decidir a versão/tag **com o sim explícito do usuário**.

## Leia só isto
`docs/tests/fase-10.md`, `docs/tests/evidence/fase-10/`, `docs/tasks/fase-9/F9-GATE.md` (modelo curto)

## Passos
1. Matriz: cada ID com PASS/RETIRADO/DESVIO e link de evidência; D10 (lente indisponível), se ocorreu, aparece como **desvio aguardando decisão do usuário**, nunca PASS.
2. Regressão em escopo, um comando por vez: `pnpm run ci`; `cargo clippy --workspace --all-targets -- -D warnings`; `cd mobile/android; .\gradlew.bat :app:testDebugUnitTest`.
3. Higiene: `git status` sem chave/APK/captura; gancho do spike só em `debug` (`rg -n "CameraSpikeHook" mobile/android/app/src/main` vazio); `git diff --stat main -- virtualcam` vazio; sem texto fixo de UI (paridade i18n verde).
4. Resultado APROVADA/COM DESVIOS. Propor `v1.1.0` ("controles de câmera: zoom com troca de lente, exposição e foco") e instalador/APK novos (F9: instalar exige o UAC do usuário) — **só criar tag/instalar com o sim do usuário**.
5. `PROGRESS.md`: F10-GATE `[x]` e **Próxima tarefa**.

## Verificação
```powershell
pnpm run ci                                                      # timeout 600000 ms
cargo clippy --workspace --all-targets -- -D warnings            # timeout 600000 ms
cd mobile/android; .\gradlew.bat :app:testDebugUnitTest          # timeout 600000 ms
git status --short
```

## Critério de pronto
- [ ] Matriz completa; regressão verde; decisão de versão registrada.

## Commit
`docs(fase-10): fechar a Fase 10 (F10-GATE)`
