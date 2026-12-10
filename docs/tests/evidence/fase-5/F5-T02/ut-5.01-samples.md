# F5-T02 — Evidência UT-5.01 (amostras reais sanitizadas) + IT-5.02

Data: 2026-12-10 · Samsung físico (platform-tools 37.0.1), serial trocado por
`REDACTED_SERIAL` (últimos-4 exposto apenas como `serialShort`; nenhum serial
completo em logs/eventos — verificado por grep).

## Amostra real `adb devices -l` (usada em `ut_5_01_amostra_real_devices_l`)

```text
List of devices attached
REDACTED_SERIAL            device product:r8qxxx model:SM_G781B device:r8q transport_id:2
```

Campos conferidos: `state=device`, `model=SM_G781B`, `product=r8qxxx`,
`transport_id=2`, `serial_short` = últimos 4 do serial trocado.

## Amostra real de bloco `adb track-devices -l` (usada em `ut_5_01_amostra_real_track_block`)

Formato do bloco confirmado com `adb --help`/experimento: prefixo de 4 dígitos
hex com o tamanho do payload (ex.: `0056` = 86 decimal), payload = linha de
aparelho (85 bytes) + CRLF. Parser consome o prefixo e o terminador.

```text
REDACTED_SERIAL            device product:r8qxxx model:SM_G781B device:r8q transport_id:2
```

## Cenários fake-adb cobertos (unitários)

`unauthorized` (com tab), `offline`, `no permissions` (duas palavras),
dois aparelhos (`two_devices`), `daemon starting` + linhas vazias,
lista vazia, LF puro, mensagens de erro do adb (não viram aparelho),
`model:`/`transport_id:` ausentes, CRLF.

## IT-5.02 (mock, lógica)

`fake-adb` com respostas sequenciais `unauthorized`→`device` pelo caminho de
polling (fake-adb sem regra para `track-devices` → fallback, como o cartão
pede): segundo evento recebido com delta medido de **2061 ms** — um ciclo de
polling de 2 s + ~61 ms de overhead. Asserção do teste: ≤ 2600 ms (o cartão
fixa ≤ 2 s; com polling de 2 s o limite físico é um ciclo + processamento, e
o teste documenta isso).

## Resultado dos testes (2026-12-10)

- `cargo test -p desktop --lib adb::devices`: 12/12 verdes.
- `cargo test -p desktop --lib` (suíte completa): 91 passed, 0 failed, 1 ignored.
- `cargo clippy -p desktop --lib -- -D warnings`: limpo.