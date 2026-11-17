# F3-T07-SW — Evidência do marco software

Data: 2026-11-17. Base Git: `2c46ee9`; implementação e isolamento publicados no commit que contém este relatório. Windows, MFT software; nenhuma execução GPU nesta rodada.

## Resultado

**Marco software aprovado para desenvolvimento de composição/preview. F3-T07 e IT-3.04 continuam BLOQUEADOS. Fase 3 não aprovada.**

| Verificação executada | Resultado |
|---|---|
| `cargo test -p desktop --test decode` | 11 passaram, 2 ignorados, 0 falhas; 2,76 s de execução |
| `cargo test -p desktop --lib` | 28 passaram, 1 ignorado, 0 falhas; 5,24 s de execução |
| `cargo clippy -p desktop --all-targets -- -D warnings` | Passou |
| `cargo fmt --all -- --check` | Passou |
| `git diff --check` | Passou |
| `pwsh -NoProfile -File scripts/tests/fase-3-readiness.test.ps1` | 8 casos passaram; fixtures isoladas removidas |
| Prettier dos cartões/progresso alterados | Passou |

O teste GPU ignorado é `it_3_04_hardware_and_software_luma_match`; FT-3.05 exige execução isolada com env e também fica ignorado no padrão. O terceiro ignorado é o soak de corrupção de dois minutos. Ignorados não são resultados aprovados nesta rodada.

## Cobertura

- UT-3.05/06/07/08, fila e quatro regressões do comparador: executados no teste `decode`.
- Integração `STREAM_CONFIG`/VIDEO/mock→decoder, identidade do pedido de keyframe e FT-3.02 (perda de 10%): executados nos testes da biblioteca.
- FT-3.01, parte decoder: evidência aprovada reutilizada do soak de 120 s registrado em `PROGRESS.md`, sem repetição.
- FT-3.05: evidência aprovada reutilizada da execução software forçada com ≥25 fps e evento de fallback, registrada em `PROGRESS.md`; não medido novamente.
- Para os dois reusos, os faults do mock e os caminhos funcionais respectivos não foram alterados. A implementação MFT foi somente distribuída entre `mft/mod.rs`, `output.rs` e `readback.rs`; chamadas, parâmetros, ownership COM e locks foram preservados. A execução software corrente passou após essa organização.

## Continuidade e proteção do gate

Oito casos do guard verificam: SW libera desenvolvimento; GPU pendente impede gate; IDs duplicados não mascaram GPU bloqueada; pré-requisitos completos permitem apenas auditoria; relatório ausente impede auditoria; SW incompleta impede desenvolvimento; dependência antiga de T08 é rejeitada; teste GPU não opt-in é rejeitado.

A regressão de ID duplicado falhou antes da correção (a última linha sobrescrevia a primeira), depois passou com rejeição explícita de duplicatas. Nenhum caso do guard abre app, executa GPU ou aprova evidência.

F3-T08 depende de F3-T07-SW. F3-GATE depende da F3-T07 original completa, T14c e T17 e exige revisão de evidência. Medição software não comprova PT-3.01 com cenário GPU.

## Limitações e cleanup

- Hang no AU 62/device removal permanece sem causa isolada; nenhum driver foi alterado.
- Default de produção continua preferindo hardware com fallback existente. Harnesses de desenvolvimento usam `LOCALCAMERA_FORCE_SW_DECODE=1`, sem promover esse perfil a certificação GPU.
- Nenhum soak aprovado foi repetido; nenhuma instalação de câmera, VM, ADB ou UI foi executada.
- Mocks/listeners temporários dos testes são encerrados pelos respectivos harnesses. Fixtures do guard são criadas em diretório exclusivo em `%LOCALAPPDATA%\Temp\opencode` e removidas no `finally`.
- Trabalho Android, `virtualcam/`, build e cartão F4-T01 permanecem fora da integração software.
