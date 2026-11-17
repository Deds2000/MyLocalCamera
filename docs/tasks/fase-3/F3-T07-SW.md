# F3-T07-SW — Marco software do decoder e continuidade do desenvolvimento

**Fase:** 3 · **Executor:** agente · **Depende de:** F3-T13b, F3-T13

## Objetivo

Publicar e verificar a parte software já implementada da F3-T07, permitindo que composição e preview consumam NV12 sem depender da certificação GPU. Replanejamento operacional solicitado pelo usuário em 2026-11-17 para eliminar a paralisação recorrente do agente.

Este marco **não substitui F3-T07**, não aprova IT-3.04, não aceita desvio e não muda o backend de produção. A F3-T07 original permanece bloqueada até cumprir todos os seus critérios; ela é dependência obrigatória de F3-GATE.

## Leia só isto

Este cartão, `F3-T07.md` e os arquivos de decoder/integração já existentes. Para o guard de continuidade, `scripts/tests/fase-3-readiness.ps1` e seu teste.

## Entrega e evidência reutilizável

- UT-3.05/06/07/08: saída software NV12, espera por IDR, corrupção e mudança de SPS.
- Fila limitada, integração sessão→decoder e observação de `REQUEST_KEYFRAME`.
- FT-3.01 (decoder), FT-3.02 e FT-3.05: reutilizar as execuções aprovadas registradas em `PROGRESS.md` quando o caminho funcional correspondente não tiver mudado. Não repetir soak para preencher este marco.
- Comparador IT-3.04: preservar quadros sem par e verificar PTS; suas regressões CPU não aprovam GPU.
- IT-3.04 fora da suíte padrão, com motivo explícito e comando de execução no cartão original.
- Guard: desenvolvimento exige este marco; gate exige F3-T07 completa, T14c e T17.
- Resultados desta entrega: `docs/tests/fase-3-software.md`, distinguindo execução atual e evidência reutilizada.

## Arquivos

- `desktop/src-tauri/src/decode/`, testes e integração já implementados na T07.
- `desktop/src-tauri/tests/decode.rs` e `tests/decode/hardware.rs`.
- Manifestos, canal `STREAM_CONFIG` do lc-server e faults do mock já usados pela T07.
- `scripts/tests/fase-3-readiness.ps1` e `fase-3-readiness.test.ps1`.
- Cartões T07/T08/F3-GATE e `PROGRESS.md`.

## Passos

1. Revisar e preservar o trabalho local da T07, sem incluir Android ou `virtualcam/` no commit.
2. Tornar IT-3.04 explicitamente opt-in, sem remover suas assertions nem executá-la novamente.
3. Manter módulos novos curtos; separar implementação MFT de output/readback sem alterar comportamento.
4. Validar o caminho software e o guard. Em harnesses futuros de UI/integração, usar `LOCALCAMERA_FORCE_SW_DECODE=1` no processo de teste e restaurar o ambiente ao encerrar.
5. Marcar somente este marco `[x]`; T07 continua `[!]`. T08 passa a depender deste marco.
6. Reutilizar evidência não afetada e registrar separadamente o que foi executado agora.

## Verificação

```powershell
cargo test -p desktop --test decode
cargo test -p desktop --lib
cargo clippy -p desktop --all-targets -- -D warnings
pwsh -NoProfile -File scripts/tests/fase-3-readiness.test.ps1
cargo fmt --all -- --check
git diff --check
```

A suíte padrão mostra IT-3.04 como **ignorada**, não aprovada. FT-3.05 e o soak de corrupção permanecem explícitos e podem usar a evidência aprovada equivalente.

Após atualizar o marco:

```powershell
pwsh -NoProfile -File scripts/tests/fase-3-readiness.ps1 -Mode Development
```

## Não faça

- Não executar GPU, atualizar driver, introduzir FFmpeg ou aceitar desvio neste marco.
- Não marcar T07 ou a fase como concluída por testes software.
- Não alterar evidência histórica, limites ou default de produção.
- Não continuar um critério bloqueado sem nova causa; continuar apenas tarefas com dependências funcionais aprovadas.

## Critério de pronto

- [x] Critérios software acima cobertos por evidência aplicável e verificações afetadas verdes.
- [x] Suíte padrão não executa GPU; o teste e o comando explícito permanecem disponíveis.
- [x] Guard permite desenvolvimento com SW pronta e T07 bloqueada, mas recusa gate nessa situação.
- [x] T08 depende de SW; F3-GATE exige T07 completa.
- [x] Integração seletiva preserva trabalhos Android/F4 e registra a pendência GPU.

## Commit

`feat(desktop): publicar marco software e isolar certificacao GPU (F3-T07-SW)`
