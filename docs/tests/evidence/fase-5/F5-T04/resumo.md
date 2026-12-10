# F5-T04 — UI de aparelhos USB e indicador ADB — resumo de evidência

**Data:** 2026-12-10 · **Commit base:** `086b5d0` (F5-T03) · **Veredito final: PASS (AT-5.02 PENDENTE com motivo)**

Execução: `scripts/tests/fase-5/Test-LcUsbUi.ps1` (CDP 9240, prazo interno 360 s, owned-job kill-on-close).
Run final: início 09:09:18Z, fim 09:10:48Z (90 s), exit 0. JSON bruto: `usb-ui.json` (mesma pasta).

## Critérios de pronto

| Critério | Resultado |
|---|---|
| RTL de cada estado + i18n pt-BR/en com paridade | **PASS** — UT-5.11 (`usb-device-list.test.tsx`) 10/10; `pnpm --filter desktop test` 171/171 (36 arquivos); `pnpm --filter @localcamera/shared test` 37/37 (paridade i18n); typecheck e lint exit 0; `cargo test -p desktop --lib health` 1/1 |
| AT-5.10 (ADB) PASS | **PASS** — ramos `found` e `absent` (tabela abaixo) |
| AT-5.02 DESVIO ACEITO ou PENDENTE com motivo | **PENDENTE_CHAVE_NAO_ISOLADA** — dois bloqueios empíricos (abaixo); cartão aceita PENDENTE |
| Servidor ADB do teste encerrado; servidor do usuário intacto | **PASS** — `isoServerGone=true`; PID 5037 inalterado (21004→21004); telefone `device`; `reverse` vazio; app instalado e ocioso |

## AT-5.10 — textos lidos por CDP no app real (Samsung identificado via `Get-Lt302AndroidDevice -AdbTransport Usb`; serial sanitizado como `A2HR`)

### Ramo `found` (desktop real, perfil isolado, adb no PATH)

| Chave i18n | Valor lido |
|---|---|
| `desktop.health.adb.ok` (rodapé `[data-kind=adb]`) | `ADB v37.0.1` |
| `desktop.adb.ready` (badge da linha USB) | `Pronto` |
| `desktop.usb.serial` | presente na linha (`hasSerial=true`) |
| Botão `usb-connect-A2HR` | habilitado |
| Lista no estado vazio da tela principal | presente (`preview-empty-state` contém `usb-device-row`) |

### Ramo `absent` (perfil isolado, PATH sem o diretório do adb, sem `ANDROID_HOME`/`ANDROID_SDK_ROOT`)

| Chave i18n | Valor lido |
|---|---|
| `desktop.health.adb.missing` (rodapé) | `ADB ausente` |
| `desktop.adb.missing` (cartão) | "O ADB (Android Debug Bridge) não foi encontrado. O app não instala o ADB: instale o platform-tools do Android por sua conta e indique o caminho em Ajustes → Caminho do ADB, ou adicione o adb ao PATH." (cortado em 200 chars pelo harness) |
| Botão de download no cartão | **ausente** (`noDownloadButtonB=true`; decisão do usuário 2026-12-09 — sem download/instalação de ADB pelo app) |

## AT-5.02 — PENDENTE (sem caminho seguro), com motivo verificado

Objetivo: ver o Samsung reportar `unauthorized` via servidor ADB próprio do teste (porta 15038, diretório de usuário isolado, chave nova), sem tocar `~/.android` do usuário. Dois bloqueios observados empiricamente:

1. **Sem isolação de chave:** o adb do Windows (37.0.1) não honra `USERPROFILE`/`HOME` para o diretório `.android` — sonda manual e run do harness criaram 0 arquivos no diretório isolado; o servidor usa `~/.android` real (chave já autorizada). Sem chave nova, não há como o Samsung reportar `unauthorized`. Alternativa descartada: gerar/mover a chave do usuário — proibido pelo cartão ("nunca tocar `~/.android` do usuário").
2. **Conflito de USB confirmado:** com o servidor do usuário ativo (5037), o servidor isolado (15038) listou **zero** aparelhos enquanto o do usuário mantinha o telefone em `device` — dois servidores adb disputam o USB no Windows. Encerrar o servidor do usuário para liberar o USB mudaria o estado compartilhado do usuário e fugiria do desenho "servidor do usuário intacto".

O cartão aceita explicitamente "sem caminho seguro → PENDENTE". O diálogo RSA nunca chegou a aparecer (o servidor isolado não viu o aparelho). Estado final do usuário verificado: PID do servidor 5037 inalterado, telefone `device`, `adb reverse --list` vazio, app instalado e ocioso, perfis isolados removidos.

## Notas de escopo

- **Passo 1 do cartão (indicador ADB do rodapé) já estava implementado no F5-T01** (comando `adb_status` + store + `HealthBar`; AT-5.09 PASS). Este cartão não acrescentou `adb` ao `HealthInfo` em `health.rs`: duplicaria a fonte de verdade e exigiria threading de `AdbState` pelo `events_pump`; o critério de pronto não exige. O F5-T04 consumiu o mesmo `adbStatus` do store para rodapé, lista e cartão.
- **Interpretação de "estado do app restaurado"** (evidência exigida pelo cartão): `phoneStillDevice=true` (pareamento USB íntegro), `appInstalledAfter=true` (APK presente), `appIdleAfter=true` (nenhum processo do app pós-teste).
- Switch "Conectar automaticamente" somente visual/desabilitado (F5-T11); erros de `adb_connect` por chave i18n na linha (sem toast) — cobertos por UT-5.11.

## Histórico de execuções do harness (transparência)

| Run | Resultado | Causa raiz |
|---|---|---|
| 1 (08:53Z) | FAIL | `\"` não é escape no PowerShell (expressões JS quebradas) + `Remove('Path')` case-insensitive apagava o PATH do filho |
| 2 (08:56Z) | FAIL | mesmas expressões quebradas; AT-5.02 já com veredito PENDENTE honesto |
| 3 (09:01Z) | FAIL | binding de argumentos (`'footerA'` em `Attempts`) — mesma causa `\"` |
| 4 (09:05Z) | FAIL | leituras com `Attempts=1` disparavam antes do React renderizar (rodapé começa no placeholder "ADB"; linha só com o evento do tracker) |
| **5 (09:09Z)** | **PASS (exit 0)** | seletores CSS sem aspas + `Wait-PageJs` espera o **conteúdo** esperado, não só o elemento |

Falhas 1–3 foram corrigidas após diagnóstico empírico (sonda CDP manual reproduziu o app com todos os textos corretos, isolando o bug no harness). Nenhum comando de teste ficou sem timeout/watchdog; teto de 10 min respeitado (run final: 90 s).