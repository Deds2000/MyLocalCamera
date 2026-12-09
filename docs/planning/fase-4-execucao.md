# LocalCamera — plano de execução da Fase 4

**Estado:** planejamento; implementação da Fase 4 condicionada ao F3-GATE e ao aviso ao usuário. Os cartões definem o escopo e os critérios. Este plano não os altera nem aprova desvios.

**Entrega M1:** câmera virtual do Windows 11 consumível por apps, com saída NV12 1920×1080 a 30 fps, placeholder sem transmissão e transições/recuperação verificadas. Composição reutilizada da Fase 3. Media Foundation conforme S1/ADR 0002; não implementar DirectShow.

## 1. Fechar a Fase 3

| Caminho | Ação e condição de retomada |
|---|---|
| F3-T10 / LT-3.02 | Concluído com desvios aceitos. Preservar a evidência histórica, sem repetir o ensaio. |
| F3-T07 / IT-3.04 | Não repetir GPU sem causa/correção demonstrada. Quando desbloqueado, exigir 300 AUs em hardware, comparação com software por PTS e diferença média de luma ≤2/255. T07-SW não atende IT-3.04 nem substitui a medição GPU de PT-3.01. |
| F3-T17 | Após T11, T14a2 e T14c concluídas, terminar o relatório e as medições breves no Samsung. Reutilizar evidência aprovada do mesmo cenário/versão; aplicar o teto de 10 minutos por teste. |
| F3-GATE | Após T07, T14c e T17, executar guard Release, revisar matriz completa, composição, catálogo, desempenho, RS-S e smokes AT-1/2. O guard não aprova a fase. Registrar veredito e avisar o usuário antes de iniciar F4. |

**Conflito conhecido no gate:** `docs/testing.md` §9 exige `vcam-probe` e vídeo real em Zoom/Meet no RS-S; `vcam-probe` pertence a F4-T12, posterior ao F3-GATE. O gradiente sintético de S1 não substitui o fluxo real. Sem evidência equivalente, a decisão é formal: manter o gate bloqueado ou aprovar explicitamente uma exceção sequenciada para os itens em conflito, com IDs, motivo e ponto obrigatório de revalidação. Não antecipar F4-T12, transferir critério ou presumir dispensa.

## 2. Preparar o ambiente após o F3-GATE

- **Primeiro passo:** retomar F4-T01 em Windows 11 x64 descartável, com automação, identidade de teste dedicada e sem passagem de câmera física, credenciais ou arquivos pessoais. Não registrar a câmera experimental nem reiniciar o Frame Server na máquina principal.
- **Bloqueio a resolver:** o Sandbox retornou `E_ACCESSDENIED` em `Start` e `Remove` e a sessão atual não tinha acesso ao Hyper-V. Não alterar permissões, habilitar passthrough nem repetir a configuração que falhou. Assim que F4 estiver liberada, verificar read-only se existe um ambiente isolado acessível e automatizável. Se ainda faltar acesso, registrar a capacidade necessária; não pedir operação manual ao usuário.
- **Reutilizar, não confundir:** Debug/Release, CTest e ST-4.05 já têm evidência limitada ao snapshot/cenário registrado. Ativação COM in-process e rastreamento de I/O não provam carga pelo Frame Server. Para T01, exigir enumeração, ativação pelo serviço, leitura externa de amostras sintéticas e remoção comprovada por resultado da operação e nova enumeração.
- **Antes de cada coleta:** confirmar versão, fixture sintética, disponibilidade dos recursos e cobertura já existente; definir duração esperada, prazos total/inatividade e cleanup; reter apenas contagens, métricas e metadados sanitizados. Falha em cleanup impede repetir no mesmo recurso.

## 3. Implementação, na ordem dos cartões

F4-CARDS está concluído; o histórico de T01 permanece registrado, sem liberar a fase nem autorizar nova execução. Usar um Luna editor por cartão/bloco, outro Luna para revisão independente e o manager para integração, evidência e commit seletivo. Antecipar apenas análises independentes; não executar workloads concorrentes no mesmo guest, aparelho, porta, build ou fixture mutável.

| Ordem | Cartão e dependências | Entrega e prova |
|---|---|---|
| 1 | [T01](../tasks/fase-4/F4-T01.md) ← CARDS | DLL COM/Media Foundation x64, source sintética e harness. Debug/Release, Frame Server real, NV12 por consumidor externo, ST-4.05 e remoção verificada. |
| 2 | [T02](../tasks/fase-4/F4-T02.md) ← T01 | Cliente do named pipe na DLL: enquadramento, leitura parcial, validação e reconexão; testar faltas e mensagens inválidas sem confiar no peer. |
| 3 | [T03](../tasks/fase-4/F4-T03.md) ← T01, T02 | Placeholder e temporização: cadência/timestamps, repetição do último quadro por até 1 s e placeholder depois; testar transições com relógio virtual. |
| 4 | [T04](../tasks/fase-4/F4-T04.md) ← T02, F3-T08 | Servidor Rust do canal, composição NV12 existente, backpressure e recuperação; testar desacoplamento e IPC local com DACL restrita ao usuário instalador e LocalService e rejeição remota (FT-4.07, ST-4.01/02; ADR 0003). |
| 5 | [T06](../tasks/fase-4/F4-T06.md) ← T01, T04 | Instalação e remoção idempotentes no guest, ACL restritiva, firewall limitado à porta configurada e ausência de resíduos (FT-4.04, ST-4.03/06). Não transformar script de desenvolvimento em instalador de produção. |
| 6 | [T05](../tasks/fase-4/F4-T05.md) ← T04, T06 | Indicador acessível com os quatro estados reais, textos pt-BR/en; validar uso e erro de remoção pela automação desktop (AT-4.13, FT-4.03). |
| 7 | [T07](../tasks/fase-4/F4-T07.md) ← T05 | Assistente de primeiro uso; validar abertura, percurso e persistência, incluindo AT-4.12 com conta comum em VM automatizada. |
| — | [T08](../tasks/fase-4/F4-T08.md) ← CARDS | **N/A** pelo ADR 0002; manter justificativa, não criar fallback DirectShow. |
| 8 | [T11](../tasks/fase-4/F4-T11.md) ← T04 | Instrumentar métricas locais do canal sem bloquear frames; validar latência p95 ≤30 ms, CPU de envio ≤5% de um núcleo e zero drops em regime, com método e ambiente comparáveis. |
| 9 | [T12](../tasks/fase-4/F4-T12.md) ← T03, T04, T11 | `vcam-probe` como consumidor MF independente. Validar mock → desktop → câmera virtual, NV12, fps, sequência, cores/orientação, placeholder, dois consumidores e perda. Jitter de 5 min (σ ≤3 ms, nenhum intervalo >66 ms), recepção→câmera p95 ≤30 ms; JSON e cleanup. Não equiparar probe a Zoom/Meet. |
| 10 | [T09](../tasks/fase-4/F4-T09.md) ← T03, T06, T12 | Ciclo de vida e falhas: cenários curtos; reinício/suspensão/troca de sessão em guest com automação fiel. Cenários de 100 ciclos de conexão do mock e 200 aberturas/fechamentos do probe têm limite total de 10 min cada, com JSON/CSV sanitizados. LT-4.01 (60 min) retirado por decisão do usuário, não PASS. |
| 11 | [T10](../tasks/fase-4/F4-T10.md) ← T07, T09, T12 | README e matriz de apps (Broadcast, Câmera do Windows, Chrome/Meet, OBS, Zoom/Teams e Discord), cenários RDP/coexistência e celular→Meet ≤250 ms por Wi‑Fi. Usar ambientes/contas de teste autorizados; sem automação equivalente, manter parcial/pendente. Mock não comprova latência física. |
| 12 | [F4-GATE](../tasks/fase-4/F4-GATE.md) ← T10, T11, T12 | Classificar todos os cartões (T08 N/A), reconciliar os 54 IDs (UT/IT/AT/FT/PT/ST/LT), RS-S, smokes AT-1/2/3 e gates das Fases 0–4; checar relatórios, versões, comandos, evidência e cleanup. Registrar veredito antes de qualquer tag. |

## 4. Decisão de entrega

O manager executa as verificações prescritas com watchdog de árvore própria, retém os códigos reais e revisa os artefatos com Luna. Resultado parcial, simulado, interrompido, de outra versão ou apenas in-process não vira PASS para cenário real. Após duas falhas no mesmo ponto, parar a tentativa, registrar o bloqueio, obter análise Luna e seguir apenas por trabalho elegível. Testes de aparelho são operados pela IA/ADB; testes desktop por harness automatizado.

No gate, executar `scripts/tests/fase-4-gate.ps1` e `git diff --check`; ambos são verificações auxiliares. Emitir **APROVADA**, **APROVADA COM DESVIOS** (somente com aceite explícito) ou **NÃO APROVADA**. A tag `v0.1.0` só é criada quando os critérios obrigatórios de release forem satisfeitos ou os desvios formalmente aceitos.
