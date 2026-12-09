# F5-CARDS — Cartões da Fase 5 (USB e descoberta)

**Fase:** 5 · Fonte: `docs/phases/fase-5-usb-e-descoberta.md` · gerado em 2026-12-09 · **detalhado em 2026-12-09** (inventário do código atual conferido por grep; nada da Fase 5 implementado além de F5-T12)

## DAG (máx. 3 dependências diretas)

```
F5-T12 -> F5-T01, F5-T02
F5-T01, F5-T02 -> F5-T03 -> F5-T04, F5-T05 -> F5-T11
F5-T06, F5-T08 -> F5-T07
F5-T06, F5-T08 -> F5-T09 -> F5-T10
F5-T04, F5-T09, F5-T10 -> F5-T13 ; F5-T11, F5-T13 -> F5-GATE
```
Ordem sugerida: T12 ✔, T01, T02, T03, T04, T05, T11, T06, T08, T07, T09, T10, T13, GATE (T07 depende do NSD real de T08 para o diagnóstico de firewall).
Trilhas independentes: **A (USB)** T01→T05/T11 e **B (descoberta)** T06/T08→T10 não compartilham arquivos; se a A bloquear, seguir pela B (e vice-versa).

## Estado do código no início da fase (conferido)

| Peça | Onde está | Situação |
|---|---|---|
| Janela USB 15 s, uso único, só loopback | `crates/lc-server/src/trust/usb_window.rs` (`USB_WINDOW_SECS`, `try_consume`); `ServerHandle::open_usb_window()` em `crates/lc-server/src/lib.rs:132`; consumo no handshake em `crates/lc-server/src/handshake/perform.rs:82-104` | Pronta e testada (`crates/lc-server/tests/usb_window.rs`), **mas sem caminho no desktop**: nenhum comando Tauri a chama e `events_pump.rs:237-238` ignora `UsbWindowOpened/Closed` |
| Porta | `desktop/src-tauri/src/server.rs:14` (`REQUESTED_PORT = 48_650`), porta efetiva pode ser alternativa (`health.rs`) | O reverse e o TXT devem usar a **porta efetiva**, não a constante |
| URI de pareamento | `desktop/src-tauri/src/commands/network.rs:77-89` (`localcamera://connect?v=1&hosts=…&port=…&token=…&pc=…&name=…`); parser Android `uri/PairingUri.kt`; parser TS `packages/shared/src/protocol/pairing-uri.ts` | Pronta; tem `&` (armadilha do `am start`) |
| Interfaces/IPs | `commands/network.rs` (`list_interfaces`, `is_virtual_interface`, `pairing_hosts`); filtro TS `desktop/src/features/connection/interface-filter.ts` | Reaproveitar no anúncio mDNS (UT-5.07) |
| Rodapé | `desktop/src/features/health/HealthBar.tsx:11` (`futureKinds = ["discovery","mic","adb"]` em "Em breve"); `desktop/src-tauri/src/health.rs` (`HealthInfo { server, stubs }`) | Ativar `adb` (T04) e `discovery` (T06) |
| Ajustes | `desktop/src/store/settings.ts` (localStorage: `lang`, `active-tab`, `network-interface`); linha "Caminho do ADB" desabilitada em `desktop/src/features/settings/SettingsTab.tsx:211` (`phase5`) | Habilitar em T01 |
| i18n | `packages/shared/src/i18n/{pt-BR,en}.json`; já há chaves `status.usb`, `adb`, `discovery`, `mobile.reconnect.*`, `knownPcs`, `desktop.settings.adbPath` | Conferir/acrescentar com paridade |
| Mobile: conexão | `net/PrimaryConnection.kt` (hosts em paralelo 2 s, laço de reconexão), `net/Backoff.kt` (1-2-4-8-8 s) | Backoff e etapa "hosts" **já existem**; falta a etapa mDNS e a exibição da etapa |
| Mobile: PCs conhecidos | `PairingStore.kt` (`KnownPc.hosts`), `KnownPcPersistence.kt`, `KnownPcPluginBridge.kt` (`getKnownPcs`, `forgetPc`), `mobile/src/screens/KnownPcsScreen.tsx` (F2-T03) | Tela **já existe**; T10 cobre só o que falta |
| mDNS/NSD | nenhum `Cargo.toml` com `mdns-sd`; nenhum `NsdManager`; manifesto sem `CHANGE_WIFI_MULTICAST_STATE` | Tudo novo (T06/T08) |
| Instrumentação Android | `mobile/android/app/src/androidTest/java/com/localcamera/app/` (inclui `DeepLinkDispatchTest.kt`) | Base para T03/T08/T09 |
| Seleção do Samsung | `Get-Lt302AndroidDevice -AdbTransport Usb` (`docs/tests/evidence/fase-3/F3-T10/F3T10LT302.Device.ps1`), usado por `scripts/tests/fase-4/LcSamsungSession.ps1` | Reusar nos harnesses da Fase 5 |
| Elevação | **Tarefa E1 removida em 2026-12-09** | Firewall UDP 5353: testar primeiro sem regra (decisão 2026-12-09); só pedir a E1 se o teste mostrar bloqueio |

## Cobertura dos 56 IDs (54 ativos + 2 retirados)

Classes: **U** = unitário/mock (lógica isolada, `fake-adb` ou relógio virtual; nunca aprova critério de aparelho) · **R** = Samsung real via ADB + desktop real via CDP/UIA · **S** = simulação proposta no lugar de ação física (só vale com aceite do usuário como desvio) · **P** = PENDENTE físico/rede sem automação segura.

| Cartão | IDs (classe) |
|---|---|
| F5-T12 ✔ | base de UT-5.03 (U) |
| F5-T01 | UT-5.02 (U); AT-5.09 redefinido: adb ausente → mensagem explicativa (R) |
| F5-T02 | UT-5.01 (U); IT-5.02 (U + S aceita); FT-5.01 (R); FT-5.04 (R); PT-5.04 parte `adb` (R) |
| F5-T03 | UT-5.03, UT-5.04, UT-5.05 (U); ST-5.03, ST-5.04, ST-5.06 (U); IT-5.01 (U); FT-5.08 (U + tentativa R); AT-5.01 (R); AT-5.04 (R); PT-5.01 (R) |
| F5-T04 | UT-5.11 parte desktop (U); AT-5.02 (S aceita); AT-5.10 parte ADB (R) |
| F5-T05 | IT-5.03 (U); AT-5.03 (S aceita); FT-5.02 (S aceita); FT-5.03 (S aceita); FT-5.09 (R); LT-5.01 (S aceita) |
| F5-T11 | AT-5.14 (S aceita) |
| F5-T06 | UT-5.06, UT-5.07 (U); IT-5.04, IT-5.05 (U, anunciante real + cliente de teste no host); FT-5.07 (U); ST-5.01 (R); PT-5.04 parte anúncio (R); AT-5.10 parte Descoberta (R); AT-5.13 (R parcial/P) |
| F5-T07 | diagnóstico de alcance do mDNS (R); AT-5.06 (P: simulação não aceita); AT-5.12 (P) |
| F5-T08 | UT-5.10 (U); IT-5.06 (R); AT-5.07 (P: simulação não aceita) |
| F5-T09 | UT-5.08, UT-5.09 (U); AT-5.05 (S aceita); FT-5.05 (S aceita); FT-5.06 (R, topologia real documentada); PT-5.02 (S aceita); PT-5.03 (R) |
| F5-T10 | UT-5.11 parte mobile (U); AT-5.08 (R) |
| F5-T13 | AT-5.11 (R parcial/P), PT-5.05 (R), ST-5.02 (R); consolidação de todos os IDs e regressão RS-S + AT-2.xx + AT-4.14 |
| retirados | LT-5.02, LT-5.03 (decisão anterior do usuário); FT-5.10, ST-5.05 (download do platform-tools saiu do escopo) e AT-5.15 (app sempre instalado no aparelho de uso pessoal) — decisão do usuário 2026-12-09; não são PASS |

Contagem após as decisões de 2026-12-09: **56 IDs = 51 ativos + 5 retirados** (UT 11, IT 6, AT 14, FT 9, PT 5, ST 5, LT 1 ativos).

## Ações físicas e simulações (decisão do usuário 2026-12-09)

Simulações **aceitas** como desvio, se passarem: `adb reconnect` no lugar do cabo; `hosts` salvo inválido no lugar da mudança de IP do PC; servidor ADB isolado com chave nova no lugar da depuração não autorizada/revogada. Na matriz, esses IDs ficam como **DESVIO ACEITO (simulação)** quando a simulação passar — nunca como PASS puro. **Não aceitas:** segundo anunciante no lugar do segundo PC (AT-5.07) e parar o anúncio no lugar de bloquear o mDNS (AT-5.06): rodar a simulação como dado auxiliar, mas o ID fica PENDENTE (ou é retirado no gate).

| ID | Ação física | Simulação (classe S) | Aceite | Por que pode ou não equivaler |
|---|---|---|---|---|
| AT-5.02, IT-5.02, FT-5.03 | Depuração não autorizada/revogada | Servidor ADB próprio do teste com chave nova (diretório de usuário isolado) para o aparelho ver uma chave não autorizada; **confirmar variáveis do `adb` antes**; nunca tocar `~/.android/adbkey` do usuário | aceita | O aparelho entra em `unauthorized` de verdade; a revogação nas opções do desenvolvedor não é exercitada |
| AT-5.03, FT-5.02, LT-5.01 | Puxar/plugar o cabo | `adb reconnect` (o host derruba o transporte; aparelho some e volta) | aceita | O caminho de saída é parecido; não há corte elétrico nem reenumeração USB do Windows |
| AT-5.14 | Plugar o cabo | `adb reconnect` com o interruptor ligado | aceita | Prova "aparelho conhecido reaparece"; não prova a enumeração física |
| AT-5.05, PT-5.02, FT-5.05 | Mudar o IP do PC | Deixar o `hosts` salvo no celular com um IP inválido (instrumentação no app de debug) para que só o mDNS ache o PC | aceita | Do ponto de vista do celular é o mesmo estado ("IP salvo não responde"); o PC não muda de rede |
| AT-5.06 | Desligar a regra de firewall | Parar o anúncio pelo desktop | **não** | O celular vê "sem mDNS" igual; não testa o firewall em si |
| AT-5.07 | Segundo PC | Segundo anunciante no mesmo host com outro `pcId` | **não** | Prova filtro por `pcId`; não prova duas máquinas |
| AT-5.11 | Cabo USB 2.0 e 3.0 | — (testar só o cabo conectado, 5 min) | — | O segundo cabo fica P |
| AT-5.12 | Roteador com isolamento | — | — | P; documentação no README |
| AT-5.13 | VPN | Usar os adaptadores virtuais que já existirem no host (WSL/Hyper-V); não instalar VPN | — | VPN fica P |

## Decisões do usuário (2026-12-09)

1. **Sem download do platform-tools.** Se o `adb` não for encontrado, a função USB fica indisponível e o app mostra uma mensagem explicando que o usuário precisa instalar o ADB por conta própria. Retirados FT-5.10 e ST-5.05; AT-5.09 passa a ser "adb ausente → mensagem explicativa e resto do app funcionando".
2. **Firewall UDP 5353:** testar primeiro sem regra nova. Só se o mDNS for bloqueado pelo firewall, pedir ao usuário a recriação da E1 com a ação nova (UAC dele).
3. **App não instalado (AT-5.15) retirado:** o app é de uso pessoal e já está instalado no aparelho. O fluxo Conectar não precisa da verificação `pm list packages` nem da mensagem "Instale o APK"; falha do `am start` cai no erro genérico.
4. **Princípio geral:** o app é principalmente para uso pessoal; não criar cenários para todos os usuários possíveis. Na dúvida sobre um cenário raro, propor retirar em vez de construir.
5. **Simulações:** ver a seção anterior (três aceitas, duas não).

## Convenções da fase

- Evidência em `docs/tests/evidence/fase-5/<ID ou cartão>/`, JSON sanitizado (sem serial, IP, token completo; no máximo 4 caracteres de segredo), com início/fim, build (commit), passos, resultado, código de saída e cleanup.
- Harnesses novos em `scripts/tests/fase-5/` (≤ 300 linhas cada), dot-source de `scripts/tests/fase-4/LcSamsungSession.ps1` quando precisar de desktop + Samsung; watchdog com prazo absoluto e árvore própria; teto de 10 min por teste.
- Código Rust novo em `desktop/src-tauri/src/adb/` (`mod.rs`, `locate.rs`, `devices.rs`, `connect.rs`, `lifecycle.rs`) e `desktop/src-tauri/src/discovery/` (`mod.rs`, `txt.rs`, `announce.rs`); Kotlin novo em `mobile/android/app/src/main/java/com/localcamera/app/net/discovery/`.
- Chamadas ao `adb` sempre por vetor de argumentos (`std::process::Command::args`), com timeout por chamada e caminho do executável injetável (para o `fake-adb` nos testes).
- **Confirmar antes de usar (não inventar):** crate `mdns-sd` e versão (`cargo search`/docs.rs), variáveis de ambiente do `adb`, API do `NsdManager` e limite de resoluções por nível de API, versão do Android do Samsung (`getprop ro.build.version.sdk`).
