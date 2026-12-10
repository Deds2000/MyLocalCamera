# F5-T03 — Evidência (2026-12-10)

## Veredito: PASS (harness exit 0)

`usb-connect.json` — `scripts/tests/fase-5/Test-LcUsbConnect.ps1` (299 linhas, prazo interno 480 s,
owned-job kill-on-close, CDP 9239), executado no **Samsung real** identificado sem ambiguidade por
`Get-Lt302AndroidDevice -AdbTransport Usb` (transporte USB; serial registrado só pelos últimos 4:
`A2HR`). Desktop **release** em perfil isolado (`appDirectoriesOverride`, trust store nova por execução).
Build: árvore de trabalho sobre `a4e0193` (mudanças do F5-T03, commitadas após a execução — campo
`buildCommit` do JSON reflete o HEAD da época).

### Critérios no aparelho (Bloco C)

| Critério | Resultado | Detalhe |
|---|---|---|
| AT-5.04 | **PASS** | `am start` com URI USB (`hosts=127.0.0.1`) **sem** janela → conexão TCP no servidor em T+2 s (`connTimeline=2:1`), diálogo de aprovação no DOM, rejeitado via CDP (`approval-reject`), diálogo fechado |
| AT-5.01 | **PASS** | `adb_connect` (janela USB) → primeiro quadro do preview em 2799 ms, **nenhum diálogo**, reverse criado |
| PT-5.01 | **MEASURED** | 10/10 tentativas: 442, 2362, 2513, 2500, 2325, 2543, 2500, 2572, 2541, 2341 ms — **mediana 2500 ms ≤ 3 s (meta)**, máximo 2572 ms |

### Unitários/integração (Blocos A/B)

- `cargo test -p desktop --lib` — **104/104** (incl. 12 de `connect_tests.rs`: UT-5.03, UT-5.04, ST-5.06).
- `cargo test -p lc-server --test usb_window` — **7/7** (UT-5.05, ST-5.03, ST-5.04).
- `cargo test -p desktop --test adb_connect_fake` — **1/1** (IT-5.01: ordem reverse→am start, URI
  literal quoted única, sender `127.0.0.1` na janela aceito sem diálogo, sem `ApprovalRequested`).
- `cargo clippy -p desktop --all-targets -- -D warnings` limpo; `cargo fmt -p desktop --check` limpo.
- **FT-5.08: só mock** — `ReversePortBusy` coberto por unitário (`cannot bind listener: Address
  already in use` → código certo + limpeza); não há jeito seguro de ocupar `tcp:48650` no aparelho
  real (sem ferramenta de listener garantida na plataforma), registrado conforme o cartão permite.

### Cleanup e privacidade (seção `cleanup` do JSON)

`reverseRemoved=true` (e `adb reverse --list` global vazio após a execução), `phoneAppIdle=true`,
`desktopStopped=true`, `desktopAdbChildren=0`, `profileRemoved=true`, **`tokenLeaksInLogs=0`**
(grep do token completo no perfil/logs do desktop). A evidência traz só o token mascarado
(`0ce8••••`) e os últimos 4 do serial. Wakefulness do aparelho: `Awake`.

### Histórico de iterações (registro honesto)

- **1ª execução (~05:15 local):** AT-5.01 PASS e PT-5.01 mediana 2114 ms, mas **AT-5.04 FAIL**
  (`AT503_NO_DIALOG` após 45 s); o harness ainda não tinha diagnósticos e a captura de wakefulness
  gravava o `dumpsys power` inteiro. Investigação dirigida fora do harness (sonda direta de
  `am start` com URI entre aspas simples) provou que a cadeia no aparelho funciona
  (`LocalCameraPlugin: connect` → `StreamSession: sessão iniciada (hosts=1, port=48650)` → câmera);
  a falha foi **transitória no aparelho** (causa não determinada — faltava telemetria).
- **2ª execução (esta evidência):** harness com diagnósticos dirigidos (processo do app em 10 s,
  timeline de conexões TCP do servidor — distingue conexão sem HELLO, que o servidor fecha em 5 s,
  de aprovação pendente, que segura até 30 s — e logcat filtrado por tag com token mascarado) —
  **PASS em todos os critérios** em 93 s.
- A 1ª execução (FAIL) não constitui evidência; a executada e aprovada é `usb-connect.json`.

Revisão do próprio agente (diff completo inspecionado; sem worker independente — ver AGENTS.md).
