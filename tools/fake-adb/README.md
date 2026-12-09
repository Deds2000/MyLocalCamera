# fake-adb

Executável falso do `adb` para testes de lógica (F5-T12). Aponte `FAKE_ADB_SCRIPT` para um roteiro JSON
(exemplos em `scenarios/`) e, opcionalmente, `FAKE_ADB_LOG` para registrar os argumentos de cada chamada.
Formato e regras de casamento: veja o comentário de `src/lib.rs`. Não substitui testes no aparelho real.
