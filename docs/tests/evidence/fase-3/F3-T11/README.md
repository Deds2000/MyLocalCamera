# F3-T11 — evidências

Os resultados abaixo cobrem evidências diferentes; uma não substitui a outra:

- [`unit-verification.json`](unit-verification.json): verificações unitárias isoladas, typecheck/lint e verificações auxiliares registradas. Não aprova FT/AT de runtime.
- [`ft-3.04.json`](ft-3.04.json): FT-3.04 observado com desconexão abrupta, reconexão e transição ao erro; inclui confirmação de cleanup. É resultado de execução, não aprovação de teste Android/JUnit.
- [`at-3.07.json`](at-3.07.json): AT-3.07, transformações de espelho/rotação comparadas ao padrão sintético golden, incluindo restauração do estado.
- [`at-3.14.json`](at-3.14.json): AT-3.14, atalhos exercitados via teclado/UIA. Consulte o resultado para as teclas e verificações observadas; não inferir cobertura além do que ele registra.

## Replay de AT-3.07 e AT-3.14

Use `Run-PreviewAcceptance.ps1` com `-Criterion AT307` ou `-Criterion AT314`, um critério por execução. O runner usa watchdog hard/idle de **300/75 s**, cria perfil temporário próprio, inicia Build Release e mock controlado, fornece o token do mock por stdin e confirma cleanup. Mantém a fixture sintética e prova de ownership do perfil/processos; os relatórios registram hashes e resultados sanitizados.

Não repetir critérios já verdes apenas para gerar outra evidência. Replay só se justifica por mudança relevante no código/critério ou evidência inválida.

## Replay de FT-3.04

O runner FT exige APKs locais **e instalados** correspondentes, confirmados por SHA observado, e inicia o teste Android com `expectOneTimeApproval`. A execução observa pareamento/stream e a queda abrupta sob watchdog **300/65 s**, com cleanup controlado.

Essa reprodução não é autocontida num checkout T11 limpo: o suporte Android de `expectOneTimeApproval` está em `mobile/android/app/src/androidTest/java/com/localcamera/app/DeepLinkDispatchTest.kt`, fora do commit T11; os APKs precisam corresponder à fonte/build testados. Não presuma que esse runner possa reconstruir ou executar FT diretamente após checkout limpo. A evidência FT registra o resultado observado, sem alegar que o arquivo mobile faz parte de T11.

## Helpers compartilhados e limites

Os runners reutilizam helpers existentes, sem copiar nem coletar dados adicionais:

- `docs/tests/evidence/fase-3/F3-T10/F3T10OwnedJob.cs`
- `docs/tests/evidence/fase-3/F3-T10/F3T10PairingBroker.cs`
- `docs/tests/evidence/fase-3/F3-T10/F3T10InstrumentationCapture.cs`
- `docs/tests/evidence/fase-3/F3-T10/F3T10LT302.Device.ps1` e `F3T10LT302.Selection.ps1`
- `docs/tests/evidence/fase-3/F3-T09/Cdp.ps1`

A seleção do aparelho é exclusiva para o Samsung autorizado; não trocar seletor nem direcionar a outro dispositivo. Artefatos e relatórios devem permanecer sanitizados: não registrar credenciais, saída bruta do Android, identificadores pessoais ou caminhos locais pessoais.

A evidência móvel documenta a execução observada e suas verificações de seleção, APK, pareamento/stream e cleanup. Não equivale a uma aprovação JUnit do teste interrompido pela queda: o runner declara explicitamente que a interrupção é intencional e que aprovação JUnit não é requisito. Isso delimita o que foi medido sem invalidar o resultado FT registrado.
