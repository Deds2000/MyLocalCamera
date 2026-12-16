# F8-CARDS — Fase 8: áudio do celular via VB-CABLE

**Fase:** 8 · Fonte: `docs/phases/fase-8-audio.md` (plano original, **superado onde este arquivo disser**) · replanejado em 2026-12-16 após as decisões abaixo.
**Executor:** cada cartão traz o sugerido (Sonnet = complexo, Haiku = simples). O agente principal (Opus) revisa ("revisão do próprio agente"), roda builds, ADB, o teste no Samsung e faz os commits.

## Decisões do usuário (2026-12-16)

> 1. Rota = **VB-CABLE** (VB-Audio Virtual Cable, driver de terceiros assinado, donationware): "Ok, você pode seguir por esse caminho do VB Cable". "Você pode instalar o VB Cabo e aí eu autorizo aqui e se precisar reinicio o computador."
> 2. Testes mínimos: "A gente não precisa testar tantas coisas assim não. O áudio, caso esteja com problema, eu te falo e aí você investiga depois. Vamos fazer sem ficar testando muito aí." Teste ponta a ponta único: **"Bipe real do celular"**. Atraso A/V: **"Só ajuste manual"**.
> 3. Áudio **ligado** ao conectar (vai ao cabo virtual, sem risco de eco). A tag do marco é decidida no gate.

Consequências:
- **Nenhum driver nosso** (próprio, fork ou S4). O app toca o áudio do celular no endpoint de renderização do VB-CABLE (a "CABLE Input"; WASAPI compartilhado, `cpal`); os apps usam **"CABLE Output"** como microfone. Funciona igual em Wi-Fi e USB.
- **Instalação já feita em 2026-12-16** pelo agente, com o UAC aprovado pelo usuário e **sem reiniciar**: pacote oficial `VBCABLE_Driver_Pack46.zip`, SHA-256 `BC44E8974191A5A2427D6C979E2DAB08DBB09925F3F435DFA2F0BA3E45B6EB90`, todos os binários com Authenticode válido (catálogo win10 x64 assinado pela Microsoft Windows Hardware Compatibility Publisher). Endpoints reais (Get-PnpDevice, Windows pt-BR): renderização "Alto-falantes (VB-Audio Virtual Cable)" (= "CABLE Input"), renderização "CABLE In 16 Ch (VB-Audio Virtual Cable)" (16 canais, **não usada**) e captura "CABLE Output (VB-Audio Virtual Cable)". O VB-CABLE **não é incluído** no repositório nem redistribuído.
- Sem VB-CABLE instalado: a aba Áudio mostra aviso de como instalar e a saída fica desligada. **Sem dispositivo de saída alternativo** (escolher outro dispositivo fica fora do escopo).
- **Testes mínimos:** 3 unitários de lógica pura e **1** teste real no Samsung. Sem ganchos de simulação, caos, runs longos nem medida de sincronia A/V. Todo o resto do §8 está **RETIRADO** (tabela abaixo).

## Estado do código (conferido por busca em 2026-12-16)

| # | Área | Fato | Onde |
|---|---|---|---|
| 1 | Manifest | `RECORD_AUDIO`, `FOREGROUND_SERVICE_MICROPHONE`, `foregroundServiceType="camera\|microphone"` já declarados; minSdk 24, **targetSdk 36** | `mobile/android/app/src/main/AndroidManifest.xml:10,22,74`, `mobile/android/variables.gradle:2-4` |
| 2 | Serviço | `startForeground(NOTIF_ID, notif)` **sem tipo**: com `microphone` no manifest e `RECORD_AUDIO` negada, Android 14+ lança `SecurityException` (risco hoje mascarado) | `service/StreamingService.kt:108` |
| 3 | Captura | **Não existe** `AudioRecord`/`AudioCapture`/`AudioConnection` | busca em `mobile/android/app/src/main/java` (0 achados) |
| 4 | Protocolo (celular) | Frames e codec prontos: `AUDIO_HELLO 0x03`, `AUDIO_TICKET_REQUEST 0x05`, `AUDIO_TICKET 0x06`, `AUDIO 0x11`, `AudioHello`, `encodeAudioHello`; `audioTicket` decodificado mas **não guardado** | `protocol/Frame.kt:25-30`, `Messages.kt:37,42,209`, `MessagesEncode.kt:67`, `net/ConnectionEvent.kt:10` |
| 5 | Capability | `caps.audio` constante `true` | `camera/CapabilitiesProbe.kt:100` |
| 6 | Reducer | `AudioState(enabled=true, gain=1.0)`; `audio.enabled`/`audio.gain` → `rejected unsupported` ("Fase 8") | `state/StateReducer.kt:40`, `state/StateValidator.kt:97` |
| 7 | Relógio | `ptsUs` do vídeo = `System.nanoTime()/1000` | `encoder/VideoEncoder.kt:38,364` |
| 8 | UI celular | Botão Microfone só alterna estado visual (ação `MIC`), sem efeito nativo; folha de ajustes em `App.tsx` | `mobile/src/state/connection.ts:147,257`, `screens/StreamingScreen.tsx:200-208`, `App.tsx:39-89` |
| 9 | Servidor | Socket de áudio completo (ticket 10 s, PING/PONG, bloco ≤ 16 KiB), mas o `AUDIO` só **conta** e **descarta o PCM** | `crates/lc-server/src/audio/conn.rs:192-203`, `config.rs:27` |
| 10 | Desktop Rust | Sem módulo de áudio, sem `cpal`, sem feature `Win32_Media_Audio`; `AudioOpened/Closed` ignorados | `desktop/src-tauri/Cargo.toml`, `src/events_pump.rs:278` |
| 11 | Desktop Rust | `send_camera_set` já aceita qualquer chave `SET` | `desktop/src-tauri/src/commands/camera_set.rs:21-47` |
| 12 | Desktop UI | Aba Áudio inteira desabilitada ("Disponível na fase 8"); seção "Microfone virtual" e Select de saída com `disabled`; sem atalho `Shift+M` | `desktop/src/features/audio/AudioTab.tsx:24,35,68-80`, `hooks/useShortcuts.ts:43`, `packages/shared/src/i18n/pt-BR.json:200-210,244` |
| 13 | Preferências PC | `localStorage` por aparelho | `desktop/src/store/device-prefs.ts:52` |
| 14 | Ferramentas | `mock-sender` tem `--audio`; **não existem** `tools/audio-probe` nem `avsync-probe` | `tools/mock-sender/src/cli.rs:103-106` |
| 15 | Ganchos | Padrão `debug` do celular (receiver com `android.permission.DUMP`) | `mobile/android/app/src/debug/AndroidManifest.xml` |
| 16 | Crates (verificado com `cargo info` em 2026-12-16) | `cpal 0.18.2` (Apache-2.0, rust ≥ 1.85, `windows 0.62` = igual ao do projeto; WASAPI `AUDCLNT_SHAREMODE_SHARED`; **entrada em dispositivo de captura** serve para a sonda; erros `DeviceNotAvailable`/`StreamInvalidated`). Toolchain 1.99.1 | `~/.cargo/registry/src/*/cpal-0.18.2/src/host/wasapi/device.rs:196,867,968` |

## Decisões de planejamento (agente, 2026-12-16)

| # | Decisão |
|---|---|
| D1 | **Protocolo sem mudar de versão** (1.1). `audio.enabled` (dono: celular) e `audio.gain` (dono: PC) passam a ser **aceitos** pelo reducer: `enabled` boolean (tipo errado `out_of_range`; sem permissão `failed`), `gain` em [0,2] (fora `out_of_range`); o ganho só é guardado e devolvido no `STATE`. |
| D2 | **Formato:** PCM s16le 48 kHz mono, blocos de 10 ms (960 bytes), `ptsUs` = `System.nanoTime()/1000` na primeira amostra (confirmar `AudioRecord.getTimestamp` na documentação antes; fallback `agora − duração`). Fonte `MIC`. |
| D3 | **Ligar/desligar:** desligar para a captura (some o indicador) e fecha o socket de áudio com `BYE`; ligar reabre com novo ticket (`AUDIO_TICKET_REQUEST`). Padrão **ligado**. Fila do celular: acima de ~200 ms descarta os mais antigos (protocolo §11). |
| D4 | **PC:** jitter buffer simples (alvo 60 ms; mín. 40, máx. 120) sem reamostrador: *underrun* → silêncio, *overrun* → descarta o excedente; ganho 0–200% com limitador suave; atraso manual 0–500 ms (passo 5) só no áudio, salvo por aparelho em `localStorage`. Lógica pura em `crates/lc-audio`. |
| D5 | **Saída:** `cpal 0.18.2`, WASAPI compartilhado, no dispositivo de renderização cujo nome contém "VB-Audio Virtual Cable" e **não** contém "16 Ch" (neste Windows pt-BR: "Alto-falantes (VB-Audio Virtual Cable)"; o literal "CABLE Input" não aparece). Preferir uma propriedade estável se o `cpal`/WASAPI expuser (confirmar na fonte); senão, substring do nome. Ausente ou perdido → saída desligada + aviso por código (`cable_missing`, `output_lost`), nunca derruba sessão nem vídeo. |
| D6 | **Detecção:** `scripts/vbcable-setup.ps1 -Status` (só detecta e imprime JSON) e o aviso dentro do app, com texto de como instalar (pacote oficial em vb-audio.com, instalador como administrador). **Sem passo de instalação no repositório** (já instalado). |
| D7 | **FGS (corrige o risco do fato 2):** `ServiceCompat.startForeground` com tipo `camera` sempre e `microphone` só se `RECORD_AUDIO` concedida; `caps.audio` = permissão concedida; sem permissão o vídeo segue. Captura só (re)inicia com o app visível. |
| D8 | **Sem aviso de silêncio nem rodapé "Microfone virtual":** o rodapé vira **"Áudio"** (desligado / VB-CABLE ausente / tocando). Fonte do microfone, medidor de pico e atalho `Shift+M` não são obrigatórios; o medidor entra só se vier de graça do `lc-audio`. |
| D9 | **Evidência:** `docs/tests/evidence/fase-8/F8-T07/*.json`, só números; nenhum PCM/WAV salvo no repositório. Relatório: `docs/tests/fase-8.md`. |

## Cartões

| Cartão | Título | Executor sug. | Depende de |
|---|---|---|---|
| [F8-T01](F8-T01.md) | Documentação das decisões (protocolo, UI, testing, CHEATSHEET, plano) | Haiku | F7-GATE |
| [F8-T02](F8-T02.md) | Detecção do VB-CABLE (script `-Status`) e texto do aviso | Haiku | F8-T01 |
| [F8-T03](F8-T03.md) | Celular: captura, `AudioConnection`, reducer `audio.*`, sessão e FGS | Sonnet | F8-T01 |
| [F8-T04](F8-T04.md) | `lc-server`: entregar os blocos de áudio ao desktop | Sonnet | F8-T01 |
| [F8-T05](F8-T05.md) | `crates/lc-audio`: jitter buffer, ganho, atraso (+ 3 testes) | Sonnet | F8-T01 |
| [F8-T06](F8-T06.md) | Desktop: tocar no VB-CABLE (`cpal`), comandos e eventos | Sonnet | F8-T04, F8-T05 |
| [F8-T07](F8-T07.md) | UI: aba Áudio do PC, botão Microfone do celular | Sonnet | F8-T03, F8-T06 |
| [F8-T08](F8-T08.md) | Teste ponta a ponta: bipe real do celular até "CABLE Output" | Sonnet (harness e sonda) + Opus (roda) | F8-T02, F8-T03, F8-T07 |
| [F8-GATE](F8-GATE.md) | Fechar a Fase 8 e decidir o marco | Opus | F8-T08 |

```
F8-T01 -> F8-T02, F8-T03, F8-T04, F8-T05
F8-T04, F8-T05 -> F8-T06
F8-T03, F8-T06 -> F8-T07
F8-T02, F8-T03, F8-T07 -> F8-T08 -> F8-GATE
```
Trilhas sem arquivos em comum: **celular** (T03) e **PC** (T04, T05, T06); T02 é script isolado.

## Mapeamento do plano original

| Item original | Destino |
|---|---|
| S4 (pesquisa, `S4.md`, ADR) | **RETIRADO** (decisão 2026-12-16: VB-CABLE) |
| T01 `AudioCapture` + T02 `AudioConnection` + T07 permissões/serviço | F8-T03 |
| T03 desktop `audio/` | F8-T04 (entrega) + F8-T05 (DSP simples; sem reamostrador) |
| T04 saída interina | F8-T06 (**vira a solução final**, no endpoint de renderização do VB-CABLE) |
| T05 UI | F8-T07 |
| T06 sincronia A/V | **só o atraso manual** (F8-T05/T06/T07); estimador de offset e medida **RETIRADOS** |
| T08 integrar driver, T09 IOCTL, T11 assinatura/reversão | **RETIRADOS** (driver de terceiros pronto e já instalado; detecção em F8-T02) |
| T10 rodapé "Microfone virtual" | **ADAPTADO**: rodapé "Áudio" (F8-T07) |
| T12 `audio-probe`, T13 `avsync-probe`, T14 soak, T15 testes | `audio-probe` → pequena sonda em F8-T08 (captura "CABLE Output"); `avsync-probe` e soak **RETIRADOS**; relatório no GATE |
| §9 entrega M4 | **ADAPTADA**: "Áudio do celular via VB-CABLE"; tag no gate |

## Cobertura dos 62 IDs do §8 (conferida por busca: 62 distintos)

Classes: **U** unitário de lógica pura · **R** real (Samsung + PC) · **RETIRADO** com o motivo.

| IDs | Classe | Cartão / motivo |
|---|---|---|
| UT-8.01 (jitter buffer), UT-8.04 (ganho/limitador), UT-8.06 (atraso exato) | U (3) | F8-T05 |
| IT-8.01 (adaptado: bipe real do celular → "CABLE Output", 30 s, frequência e continuidade) | R (1) | F8-T08 |
| UT-8.20, 8.21, 8.22, 8.23, 8.24; ST-8.01, 8.02, 8.04, 8.05; AT-8.09, AT-8.11, AT-8.15; FT-8.06; LT-8.03 | RETIRADO (14) | driver próprio/S4: **não haverá driver nosso** (decisão do usuário 2026-12-16, VB-CABLE) |
| UT-8.02, 8.03, 8.05, 8.07, 8.08, 8.09, 8.10, 8.11 | RETIRADO (8) | decisão do usuário 2026-12-16: testes mínimos de áudio (sem reamostrador, offset, RTL, fila/ticket, silêncio) |
| IT-8.02, 8.03, 8.04, 8.05, 8.06 | RETIRADO (5) | idem (mock/`avsync-probe`, rede lenta, queda do socket, jitter, dispositivo virtual) |
| AT-8.01, 8.02, 8.03, 8.04, 8.05, 8.06, 8.07, 8.08, 8.12, 8.13, 8.14 | RETIRADO (11) | idem (aceitação manual, sincronia, Discord/OBS/Zoom, Audacity 5 min, modo exclusivo, chave de privacidade, Meet) |
| FT-8.01, 8.02, 8.03, 8.04, 8.05, 8.07, 8.08, 8.09, 8.10 | RETIRADO (9) | idem (falhas e caos) |
| ST-8.06, ST-8.07, PT-8.01, PT-8.02, PT-8.03 | RETIRADO (5) | idem (a revisão do diff confere que PCM não é logado) |
| AT-8.10, ST-8.03, PT-8.04, PT-8.05, LT-8.01, LT-8.02 | RETIRADO (6) | já retirados antes (30 min / fuzz / 2 h / 1 h) |

**Totais (62):** ativos **4** (U 3 + R 1) · RETIRADO **58** (14 driver + 38 testes mínimos + 6 anteriores). Conferência: 3 + 1 + 14 + 8 + 5 + 11 + 9 + 5 + 6 = 62. Nenhum RETIRADO é PASS.

## Perguntas ao usuário

Nenhuma em aberto. A tag do marco é decidida no F8-GATE.

## Convenções

Como nas Fases 6/7 (`docs/tasks/fase-6/F6-GUIA.md` §4–§5): avisar o usuário antes de usar o Samsung e **antes de sair som**; nunca `adb kill-server`; `logcat` filtrado; watchdog real e teto de 10 min; Samsung por modelo `SM_G781B` (o Moto G5 não é alvo); sem áudio/imagem salvos no repositório. Textos de UI só por chave i18n (pt-BR e en); Rust/Kotlin enviam **códigos**. Arquivo novo ≤ ~300 linhas. O VB-CABLE já está instalado; não reinstalar nem mexer nele.
