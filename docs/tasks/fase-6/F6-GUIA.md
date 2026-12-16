# F6-GUIA — Como executar os cartões da Fase 6

Leia este guia **uma vez por sessão**, antes do primeiro cartão. Depois, para cada tarefa, abra só o cartão dela. Tudo aqui foi conferido no código em 2026-12-16.

## 1. O ciclo de uma tarefa

1. Abra `PROGRESS.md` e o cartão `docs/tasks/fase-6/<ID>.md`.
2. Rode (agente principal) `git status --short`. Se já houver arquivos modificados do cartão, **alguém começou antes de você**: leia o diff e continue de onde parou. Nunca refaça nem descarte trabalho não commitado.
3. Leia só o que a seção **Leia só isto** manda. Localize trechos por **texto** (grep), não por número de linha: as linhas mudam a cada cartão.
4. Faça os **Passos** na ordem, um por vez. Cada passo diz o arquivo, o texto-âncora e o que escrever.
5. Pare na seção **Verificação**. Ela é do agente principal (o Qwen4 não roda comandos).
6. Se a verificação falhar, leia **Se der errado** no cartão antes de tentar outra coisa. Duas falhas no mesmo ponto: pare e registre em `PROGRESS.md` > Bloqueios.
7. Verde: commit seletivo (só os arquivos do cartão), `[x]` em `PROGRESS.md`, atualizar **Próxima tarefa**.

## 2. O que o Qwen4 entrega ao terminar um cartão

Responda exatamente neste formato, sem texto extra:

```
CARTÃO: F6-Txx
ARQUIVOS CRIADOS: <lista>
ARQUIVOS EDITADOS: <lista>
PASSOS FEITOS: <números>
PASSOS NÃO FEITOS: <números e motivo>
DIFERENÇAS DO CARTÃO: <o que teve de ser diferente e por quê; "nenhuma" se nada>
NÃO VERIFIQUEI: <o que escreveu sem conseguir conferir no código>
```

Nunca escreva "testes passaram" ou "funciona": você não rodou nada.

## 3. Sobre o código nos cartões

Os blocos de código são **de referência**: seguem as assinaturas reais do repositório, mas não foram compilados. Se o compilador reclamar de um import, de um nome ou de um tipo, corrija o mínimo e anote em DIFERENÇAS. Se o problema for de **desenho** (a função não existe, o fluxo é outro), pare e reporte.

## 4. Fatos do projeto que derrubam quem não sabe

| # | Fato | Consequência |
|---|---|---|
| 1 | O app Android é **Capacitor 8**: UI em React dentro de um WebView. Não é React Native. | Testes de UI usam vitest + jsdom. Componentes HTML normais. |
| 2 | **`uiautomator` não enxerga o WebView neste Samsung** (dump vazio). | Ler e tocar a UI do celular é por **CDP** (receita 5.3). Nunca escreva harness com `uiautomator dump`. |
| 3 | Receiver declarado em manifest **não recebe broadcast implícito** (Android 8+). | `am broadcast` sempre com `-n com.localcamera.app/<classe>` (receita 5.4). |
| 4 | O PC aplica espelho/rotação **duas vezes em série**: o decoder põe no quadro o valor do `STATE`, e `PreviewState::publish_timed` faz XOR/soma com o valor local de `set_preview_presentation`. | Mandar o valor efetivo para `set_preview_presentation` sem mudar o Rust **anula o espelho**. Ver F6-T04. |
| 5 | A câmera virtual recebe os quadros **de dentro do preview** (`preview/frame.rs`, `vcam.push_composed`). | O que você muda na composição muda nos dois. Não existe segundo caminho. |
| 6 | A `SendQueue` do celular tem faixa `CTRL` com prioridade sobre `VIDEO`. | Um `STREAM_CONFIG` enfileirado **ultrapassa** quadros antigos já na fila. Ver F6-T02. |
| 7 | `State.rejected` é omitido do JSON quando vazio. | No TypeScript, o evento `session://state` pode chegar **sem** o campo. Use `event.rejected ?? []`. |
| 8 | Os comandos Tauri moram em `desktop/src-tauri/src/commands.rs`; os submódulos entram com `#[path = "commands/x.rs"] mod x;`. | **Não existe** `commands/mod.rs`. Registro dos comandos: `tauri::generate_handler![...]` em `lib.rs`. |
| 9 | O evento `session://connection` com `state: "streaming"` vira `connection.state === "connected"` na store. | Na UI compare com `"connected"`, não `"streaming"`. |
| 10 | O plugin Android já emite `stateChanged` com o **JSON inteiro** do `STATE`. | Não crie evento novo para câmera/resolução/bitrate. |
| 11 | O chip do preview já mostra o fps (`1080p · 30`). | Não crie chip de fps. |
| 12 | `VideoEncoder.stop()` é terminal (fecha o `output`). | Trocar resolução usa `VideoEncoder.reconfigure(cfg)`, criado no F6-T02. |

## 5. Receitas de teste no aparelho (agente principal)

Todos os harnesses novos ficam em `scripts/tests/fase-6/`. **Avise o usuário antes de cada execução**: ele usa o celular, e outro app em primeiro plano derruba a sessão. Nunca rode `adb kill-server`.

### 5.1. Ponto de partida de qualquer harness

Copie `scripts/tests/fase-5/Test-LcUsbVcam.ps1` inteiro e troque só o miolo (o trecho entre `Add-Stage 'probe-live'` e o `} catch {`). Ele já faz, nesta ordem: preflight, seleção do Samsung por USB, perfil isolado, desktop release com CDP na 9239, `adb_connect`, espera do primeiro quadro, e no `finally` remove o reverse, para o app, mata o desktop e grava o JSON de evidência.

O primeiro harness da fase (F6-T02) deve extrair essas partes para `scripts/tests/fase-6/LcF6.Common.ps1` com as funções abaixo; os seguintes fazem dot-source dele.

| Função | O que faz | De onde copiar |
|---|---|---|
| `Start-LcF6Session` | tudo até o primeiro quadro no preview | `Test-LcUsbVcam.ps1`, do `preflight` ao fim de `connect-usb` |
| `Stop-LcF6Session` | o `finally` inteiro | `Test-LcUsbVcam.ps1` |
| `Invoke-Pc <js>` | JS no desktop | `Invoke-PreviewJS` (dot-source de `Cdp.ps1`) |
| `Start-PhoneCdp`, `Invoke-Phone <js>` | JS no WebView do celular | `Test-LcForgetPc.ps1`, funções `Start-PhoneCdp` e `Invoke-PhoneJs` |
| `Wait-Until <bloco> <segundos> <código>` | espera com prazo | `Wait-LcUntil` de `LcSamsungSession.ps1` |

### 5.2. Ler e mudar o estado pelo PC (CDP)

```powershell
# mandar um SET (comando criado no F6-T03)
Invoke-Pc "window.__TAURI_INTERNALS__.invoke('send_camera_set', { items: [{ key: 'camera.active', value: 'front' }] })"

# guardar o último STATE recebido numa variável da página (instalar uma vez, logo após conectar)
Invoke-Pc @'
(() => {
  window.__lcStates = [];
  const id = window.__TAURI_INTERNALS__.transformCallback(e => window.__lcStates.push({ t: Date.now(), s: e.payload }));
  window.__TAURI_INTERNALS__.invoke('plugin:event|listen', { event: 'session://state', target: { kind: 'Any' }, handler: id });
  return true;
})()
'@

# ler o último
Invoke-Pc "JSON.stringify((window.__lcStates.at(-1) || {}).s || null)"

# contador de quadros desenhados no preview
Invoke-Pc "Number(document.querySelector('[data-testid=preview-image]')?.dataset.previewFrames||0)"
```

O listener só vê eventos **depois** de instalado. Se precisar de um `STATE` inicial, provoque um (qualquer `SET` válido).

### 5.3. Ler e tocar a UI do celular (CDP do WebView)

```powershell
Start-PhoneCdp   # adb forward tcp:9333 localabstract:webview_devtools_remote_<pid>

# tocar em "Frontal" (o app está em pt-BR ou en: aceite os dois textos)
Invoke-Phone @'
(() => {
  const b = [...document.querySelectorAll('button, [role=radio], [role=tab]')]
    .find(e => ['Frontal', 'Front'].includes((e.textContent || '').trim()));
  if (!b) return 'NOT_FOUND';
  if (b.disabled) return 'DISABLED';
  b.click();
  return 'CLICKED';
})()
'@

# ler se Espelho está ligado -> "true" | "false" | null
Invoke-Phone @'
[...document.querySelectorAll('button')]
  .find(e => ['Espelho', 'Mirror'].includes((e.textContent || '').trim()))?.getAttribute('aria-pressed') ?? null
'@
```

`Invoke-Phone` não espera Promises: a expressão precisa devolver o valor na hora.

### 5.4. Acionar um gancho de debug

```powershell
Invoke-PhoneAdb @('shell','am','broadcast',
  '-n','com.localcamera.app/com.localcamera.app.debug.ReconfigFaultHook',
  '-a','com.localcamera.app.debug.FAIL_NEXT_RECONFIG')
```

Saída esperada: `Broadcast completed: result=0`. Confirme que o receiver rodou pelo logcat filtrado (5.5); `result=0` sozinho não prova entrega.

### 5.5. Ler o log do app

```powershell
# sempre com filtro de tags: logcat cru tem dados de outros apps
Invoke-PhoneAdb @('logcat','-d','-t','400','-s','StreamSession:V','StateReducer:V','VideoEncoder:V','CameraXBackend:V','ReconfigFaultHook:V')
```

Linha útil para medir troca de câmera e de resolução: o app loga `STREAM_CONFIG 1280x720@30 rot=90 face=front` a cada `STREAM_CONFIG` enviado.

### 5.6. Formato da evidência

`docs/tests/evidence/fase-6/<cartão>/<nome>.json`, com: `task`, `status` (`PASS`|`FAIL`|`INCOMPLETE`), `failure`, `startedUtc`, `finishedUtc`, `buildCommit`, `checks` (números medidos, não só booleanos), `cleanup`. Serial no máximo 4 caracteres; nenhum IP, token ou nome de aparelho.

## 6. Comandos de verificação

| O que | Comando | Timeout (ms) |
|---|---|---|
| Unitários Kotlin | `cd mobile/android; .\gradlew.bat :app:testDebugUnitTest --tests "*Nome*"` | 600000 |
| APK de debug | `cd mobile/android; .\gradlew.bat :app:assembleDebug` | 600000 |
| UI do celular | `pnpm --filter mobile test` · `typecheck` · `lint` | 300000 |
| UI do PC | `pnpm --filter desktop test` · `typecheck` · `lint` | 300000 |
| Rust do PC | `cargo test -p desktop --lib <filtro>` | 600000 |
| Servidor | `cargo test -p lc-server` | 600000 |
| Clippy | `cargo clippy --workspace --all-targets -- -D warnings` | 600000 |
| i18n / shared | `pnpm --filter @localcamera/shared test` | 300000 |
| Vetores | `pnpm vectors:check` | 120000 |

Depois de mudar a UI do celular, o APK só recebe o JS novo após `pnpm --filter mobile build` e `pnpm --filter mobile exec cap sync android`; só então `assembleDebug` e `adb install -r`.

O CI completo é `pnpm run ci` (com `run`).
