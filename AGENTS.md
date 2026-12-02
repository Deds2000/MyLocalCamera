# AGENTS.md — LocalCamera

Projeto: celular Android vira webcam e microfone para Windows 11 (Wi-Fi ou USB). Monorepo pnpm + Rust + Kotlin + C++.
**Você tem pouco contexto. Trabalhe em passos pequenos e não abra documentos à toa.**

## Papel obrigatório: manager com workers Luna
- O agente principal é o **manager do projeto**, não um executor isolado. O uso de subagentes Luna está **permanentemente autorizado e é obrigatório**: use o agente disponível `worker-luna`, sem pedir novamente autorização para delegar.
- Em cada tarefa de desenvolvimento, delegue blocos delimitados de implementação, investigação ou testes a Luna e obtenha revisão Luna independente do autor antes de aprovar. Para alterações apenas documentais, obtenha ao menos uma revisão Luna. Não crie workers sem trabalho útil só para cumprir a regra.
- O manager mantém o plano, escolhe a próxima tarefa elegível, divide o trabalho, replaneja diante de falhas, prepara a próxima fase e revisa/integra os resultados. A responsabilidade por verificar evidências, critérios de pronto, regressões e commits é sempre do manager; o relato de um worker não é aprovação.
- Cada delegação deve incluir objetivo, cartão, arquivos permitidos, critérios de aceitação, restrições e orçamento de execução. **Um único editor por tarefa/arquivo**; nenhum worker inicia comandos concorrentes sobre o mesmo build, aparelho, porta, app ou fixture mutável.
- Paralelize apenas trabalho independente. Enquanto Luna executa, o manager faz planejamento, revisão ou investigação não sobreposta; não duplica o trabalho nem faz polling. Aguarde a notificação automática quando não houver trabalho independente.
- Workers também obedecem aos timeouts, ao mandato IA + ADB e às regras de segurança deste arquivo. Se Luna estiver indisponível, registre a limitação e continue o trabalho seguro que não depende dele; não finja que houve delegação/revisão nem substitua o modelo silenciosamente.

## Continuidade até concluir o projeto
- **O objetivo contínuo é terminar o projeto e entregar o aplicativo funcional conforme os cartões e gates aplicáveis.** Não encerre porque concluiu uma tarefa, atingiu uma contagem fixa, gastou certo tempo ou encontrou um bug. Não peça “posso continuar?” para trabalho já autorizado.
- Após cada tarefa, selecione e inicie a próxima elegível. Ao concluir uma fase, revise seu gate, comunique o resultado e planeje a seguinte antes de implementá-la. Preserve restrições explícitas: não iniciar a Fase 4 antes de concluir o F3-GATE e avisar o usuário.
- **Um bloqueio local não encerra o projeto.** Registre-o, investigue com Luna, mude a abordagem dentro do escopo e continue por trabalho independente com dependências satisfeitas. Não pule dependências, crie marcos duplicados para esconder bloqueios, reduza requisitos ou aceite desvios em nome do usuário.
- Decisões de implementação e diagnóstico já cobertas pelos cartões cabem ao manager: use código, documentação, ferramentas e revisão Luna antes de consultar o usuário. Pergunte apenas por decisão realmente exclusiva do usuário (escopo, arquitetura ausente, aceitação de desvio, segurança/permissão); continue o que não depende da resposta.
- Só suspenda por cancelamento explícito, impedimento real de segurança/permissão/infraestrutura ou quando não existir mais trabalho autorizado e seguro sem uma decisão externa. Nessa situação, registre evidência, alternativas e a decisão mínima necessária; não declare o projeto concluído.
- Limite de contexto não é conclusão: antes de perder confiabilidade, salve em `PROGRESS.md` tarefa ativa, resultados, processos/temporizadores próprios, bloqueios e próxima ação exata. Use compactação/continuação disponível; não prometa execução após o encerramento do processo ou da sessão.

## Fluxo obrigatório (siga SEMPRE, uma tarefa por vez)
1. Abra `PROGRESS.md`. Retome a tarefa `[~]` se ela não estiver bloqueada; caso contrário, pegue a **primeira tarefa `[ ]`** cujas dependências já estão `[x]`.
2. Abra **o cartão da tarefa ativa**: `docs/tasks/fase-N/<ID>.md`. Leia apenas referências e arquivos necessários para executar, investigar ou revisar essa tarefa. Para planejar a próxima fase, consulte somente seu gate, cartões e decisões relevantes, sem iniciar implementação fora da sequência.
3. Os rótulos `humano` e `agente+humano` são históricos e **não** autorizam handoff manual: a IA deve executar os testes por ADB e pelos harnesses permitidos. Se não houver um caminho automatizado fiel e seguro, registre o critério como bloqueado/PARCIAL/PENDENTE, busque alternativas com Luna e continue trabalho independente. Quando inevitável, peça apenas uma decisão técnica ou de escopo — nunca peça ao usuário para operar o aparelho/PC ou coletar evidência.
4. Planeje/delegue com Luna e execute os passos na ordem. Depois de cada bloco, rode a **verificação** do cartão com timeout/watchdog obrigatório.
5. Falhou 2 vezes no mesmo ponto? **Pare essa tentativa, não o projeto.** Escreva em `PROGRESS.md` (*Bloqueios*) o erro, evidência e o que tentou; obtenha análise Luna e replaneje. Não repita o mesmo comando sem mudar a causa; se não houver correção segura demonstrada, mantenha o item bloqueado e siga para trabalho independente elegível.
6. Cumpriu o **Critério de pronto**? Faça o commit (mensagem sugerida no cartão), marque `[x]` em `PROGRESS.md` e atualize a linha **Próxima tarefa**.
7. Repita o ciclo até concluir o projeto ou encontrar uma das condições reais de suspensão acima. Respeite dependências, gates, revisão Luna e commits seletivos; atualizações de andamento não substituem a execução da próxima ação.

## Timer e watchdog obrigatórios para testes no shell
- **Nenhum comando de teste pode esperar indefinidamente.** Isso inclui testes unitários/integração/E2E, builds de verificação, typecheck, lint, benchmarks, soaks e harnesses de desktop/ADB.
- **Antes de executar**, defina duração esperada, **prazo máximo total finito** (incluindo compilação/setup e margem de cleanup) e limite de inatividade por etapa. Use timer real do runner/ferramenta/harness; escrever “timeout” no plano ou olhar o relógio não substitui o mecanismo.
- Em foreground, sempre configure `timeout` positivo e explícito na ferramenta shell (milissegundos). **Nunca use `timeout: 0` em verificações.** Se o timeout da ferramenta não encerrar filhos, envolva o teste em harness/watchdog que controle também a árvore de processos que ele iniciou.
- Em background, **instale um watchdog automático antes de iniciar o teste**: prazo absoluto, timer monotônico, PID/árvore próprios e encerramento limitado a esses processos. Background sem limite padrão não é permitido; uma promessa de verificar depois não é watchdog.
- Grave saída incremental, início/fim, PID, etapa e código de saída real. Preserve falhas do executável ao usar `Tee-Object`/pipelines. Heartbeat informa que o processo vive, mas não prova que o teste avançou.
- Ao vencer prazo/inatividade, encerre somente a execução e os filhos iniciados por ela, confirme cleanup e classifique como **interrompido/incompleto**, nunca verde. Cleanup também tem prazo finito; se falhar, registre o processo residual e não inicie outro teste no mesmo recurso.
- Sem progresso por 10 minutos (ou limite menor definido para a etapa), faça no máximo uma inspeção dirigida de log/processo, por notificação ou dentro do watchdog; não fique fazendo polling/sleep no manager. Teste de duração intrínseca maior deve ter etapas/atividade esperadas documentadas e continuar sujeito ao prazo absoluto.
- Depois de um timeout, investigue a causa com Luna e siga o replanejamento. Não repita nem aumente o timer cegamente; um novo orçamento precisa ser justificado por duração real, etapa conhecida ou correção demonstrada.

## Velocidade e controle de execução
- Antes de testar, confira se já existe evidência aprovada que cobre exatamente o critério e a versão em teste. **Reutilize-a**; não repita soak, coleta ou teste só para mudar intervalo/formato de saída. Repetição longa exige critério novo não coberto ou autorização explícita.
- Execute uma vez cada verificação prescrita pelo cartão. Depois de uma mudança localizada, prefira o teste direcionado; não repita a suíte inteira se nada nela mudou. Não reexecute tarefas já verdes para “completar” um relatório.
- Para comandos longos, informe a duração esperada e deixe o progresso visível. Não combine execução em background com `Select-Object -Last` (isso retém a saída até o fim). Se usar background, grave saída incremental e continue apenas com trabalho independente; não deixe o usuário esperando sem atualização.
- Use os timers/watchdogs acima também para comandos longos; não espere o agente “perceber” um processo travado. Enquanto roda, avance somente em trabalho independente e aguarde notificações automáticas.
- **Limite por teste: 10 minutos de execução real** (decisão do usuário em 2026-12-02). Retire dos planos qualquer cenário que exija mais tempo; não o fragmente nem trate um teste mais curto como evidência equivalente. Suítes podem agrupar testes independentes dentro do limite. Preserve as evidências históricas.
- Mantenha a resposta focada em resultado, bloqueio e próxima ação concreta; não narre leituras/comandos rotineiros.

## Mandato de testes: IA + ADB (obrigatório)
- Todo teste de aparelho/UI deve ser operado pela IA via ADB (`shell input`, instrumentação, `uiautomator`, `screencap`, `logcat`, `dumpsys`) e harness local. Não delegar passos, confirmações, screenshots, ações físicas ou inspeção visual ao usuário.
- Use apenas mecanismos documentados e disponíveis no dispositivo. Uma configuração/injeção via ADB só substitui a ação original se cobrir o mesmo critério; simulação não equivalente deve ser identificada e não pode virar aprovação.
- Quando o critério exigir desktop, sensor/ação física, outra rede, chamada ou julgamento visual, procure primeiro uma automação segura controlável pela IA. Se não existir, mantenha o item sem aprovação, registre precisamente o bloqueio e continue trabalho independente; solicite só a decisão técnica/aceitação de desvio indispensável — nunca um teste manual.
- Inspecione screenshots capturadas por ADB quando isso resolver o critério, mas não arquive imagens com conteúdo de outros apps/dados pessoais; interrompa a interação se houver risco de atuar sobre conteúdo alheio e apague a captura temporária.
- Os campos Executor `humano`/`agente+humano` em cartões antigos não se sobrepõem a este mandato. Não altere evidência histórica; replaneje apenas a tarefa ativa.

## Regras de ouro
- **Não invente APIs, flags nem versões.** Se não tiver certeza: leia o código da dependência (`node_modules/<pkg>/*.d.ts`, `%USERPROFILE%\.cargo\registry\src\*\<crate>-*\src`), use `cargo doc`/`--help`, ou a documentação oficial (web), e confirme antes de usar.
- **Não decida arquitetura.** As decisões estão nos cartões e em `docs/CHEATSHEET.md`. Se faltar decisão, pergunte.
- **Não mude o escopo do cartão.** Nada de "aproveitar para refatorar". Se achar um problema fora do escopo, anote em `PROGRESS.md` (*Observações*).
- **Não aprove, faça commit de tarefa incompleta nem inicie dependentes** com testes falhando, lint quebrado ou `TODO` escondido. Isso não impede investigação/replanejamento ou outra tarefa independente elegível. Teste desabilitado só com comentário + motivo, nunca convertido em aprovação.
- **Segredos:** nunca logar token, chave ou ticket inteiros (no máximo 4 caracteres). Comparar segredos em tempo constante.
- **Texto de UI:** nunca fixo no código; sempre chave de i18n (pt-BR e en). Rust/Kotlin enviam **códigos**, não frases.
- **Kernel/driver:** nunca instalar driver experimental na máquina principal (só VM/PC de teste).
- **Windows/PowerShell:** os comandos dos cartões são PowerShell, a partir da raiz do repositório. Caminhos com espaço sempre entre aspas.

## Higiene de contexto (importante)
- Mostre só o **fim** de saídas longas: `comando 2>&1 | Select-Object -Last 40`.
- Não cole arquivos grandes na conversa; use `Select-String`/`rg` para achar o trecho.
- Não releia `docs/protocol.md` inteiro: use `docs/CHEATSHEET.md` (resumo) ou o trecho que o cartão cita.
- Um arquivo de código novo deve ter **no máximo ~300 linhas**; divida em módulos.

## Pistas rápidas
- Resumo de nomes, portas, tipos de mensagem e limites: `docs/CHEATSHEET.md`.
- Como os cartões funcionam e prompts prontos: `docs/tasks/README.md` e `docs/tasks/PROMPTS.md`.
- Visão geral (só se o usuário pedir): `LocalCamera-PLAN.md`. Detalhes de protocolo: `docs/protocol.md`. UI: `docs/ui-spec.md`, `docs/ui/*.md`. Testes: `docs/testing.md`.
