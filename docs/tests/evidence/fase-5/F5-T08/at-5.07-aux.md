# F5-T08 — AT-5.07 (PENDENTE) + dados auxiliares · F5-T08 · 2026-12-10

> Sanitizado: sem serial/IP/segredo. `pcId` não é segredo (vai no TXT público), mas
> aqui só os 8 primeiros caracteres. Executor: agente (IA), revisão do próprio agente.

## Critério

**AT-5.07 — PENDENTE.** Exige **segundo PC real** na rede para o teste NSD completo
(o cartão marca `P`/simulação não aceita e diz explicitamente "o ID fica PENDENTE
(segundo PC real) ou é retirado no gate"). Não é PASS. Abaixo, o **dado auxiliar**
que o cartão pede: *segundo anunciante no mesmo host (outro `pcId`, mesmo nome)* —
`find` devolve o `pcId` pedido, não o do outro anunciante.

## Dado auxiliar 1 — segundo anunciante no mesmo host (FT-5.07, lado desktop, mDNS real)

Teste de integração `desktop/src-tauri/tests/discovery_announce.rs::
ft_5_07_two_announcers_same_name_different_pcid_are_distinct` (dois `Announcer`
`mdns-sd` **reais**, mesmo host, mesmo nome `PC Conflito`, `pcId` `550e8400` distintos,
portas 48650/48651, daemon mDNS dedicado):

```
running 1 test
test ft_5_07_two_announcers_same_name_different_pcid_are_distinct ... ok
test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 2 filtered out; finished in 2.07s
```

Executado em 2026-12-10 (cargo test, ~2m32s de build + 2,07s de teste). Demonstra:
- colisão de nome de instância → **instâncias distintas** (`mdns-sd` aplica sufixo
  `NameChange`), portanto o NSD do celular vê os dois como serviços separados;
- o browser classifica/resolve **por `id` do TXT** → o `pcId` pedido devolve o serviço
  certo, não o do outro anunciante (é o análogo desktop de "`find` devolve o `pcId` pedido").

## Dado auxiliar 2 — o `find` do celular filtra por `pcId` (UT-5.10, JVM, verde hoje)

`DiscoveryTest` (7/7, `tests=7 failures=0 errors=0 skipped=0`, 2026-12-10): `find` só
enfileira candidato cujo `id` do TXT **casa** com o `pcId` pedido (ou desconhecido) e
resolve em fila até o `id` casar → um segundo anunciante com `id` diferente **não** pode
ser devolvido no lugar do pedido. Cobre dedup, fila 1-por-vez, IP não-privado rejeitado,
resultado atrasado pós-timeout ignorado e parada da descoberta em sucesso/timeout/
cancelamento/erro.

## Dado auxiliar 3 — `find` no NSD real devolve o `pcId` pedido (IT-5.06, verde hoje)

`nsd-real.json` (mesma pasta): **PASS**, 5/5 repetições, tempos `[96, 11, 6, 6, 15] ms`,
pior caso **96 ms** ≤ 3 s, Samsung real (mesma sub-rede do desktop anunciando).

## Nível de API e APIs NSD usadas (evidência do cartão)

- **Nível de API do Android:** `ro.build.version.sdk` = **33** (Samsung alvo; confirmado
  neste sessão via ADB). `NsdManager` existe desde a API 16 → atendido.
- **APIs NSD usadas** (`NsdManagerPort.kt`, documentadas no KDoc de `NsdPort.kt`):
  `NsdManager.discoverServices` / `stopServiceDiscovery` (descoberta),
  `NsdManager.resolveService` + `ResolveListener` (resolução), e
  `WifiManager.MulticastLock` (reception multicast). As APIs novas de resolução
  concorrente (`registerServiceInfoCallback`/`stopServiceInfoCallback`) são **API 34+**,
  indisponíveis no SDK 33 → `Discovery` mantém **fila de resolução 1 por vez** e trata
  `FAILURE_ALREADY_ACTIVE` (3) tentando o próximo candidato.
- **Permissão nova no manifesto:** só `CHANGE_WIFI_MULTICAST_STATE` (*normal*,
  install-time, sem prompt), necessária para `MulticastLock` antes das T-extensions 7
  (Android ≤ 12 e 13 sem o update de 2023); doc oficial NsdManager confirmada.

## Conclusão

Os dados auxiliares são coerentes entre as camadas: a desambiguação por `pcId` funciona
no mDNS (FT-5.07: instâncias distintas, resolvidas por `id`) e no `Discovery` do celular
(UT-5.10 + IT-5.06: só o `id` pedido é devolvido). O teste **completo** de dois PCs
reais via NSD permanece **PENDENTE** até haver segundo PC; não conta como PASS.
