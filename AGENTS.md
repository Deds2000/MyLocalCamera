# AGENTS.md — LocalCamera

Projeto: celular Android vira webcam e microfone para Windows 11 (Wi-Fi ou USB). Monorepo pnpm + Rust + Kotlin + C++.
**Você tem pouco contexto. Trabalhe em passos pequenos e não abra documentos à toa.**

## Papel obrigatório: execução direta pelo agente principal (sem workers Luna)
- **Decisão do usuário (2026-12-09):** o worker `worker-luna` (modelo OpenAI) foi descontinuado — a API não é mais paga. Não use `worker-luna` nem qualquer delegação que dependa dele e não o cite como autoridade em trabalho novo. O agente principal executa diretamente todo o projeto: implementação, investigação, testes, revisão e integração, uma tarefa por vez, sem pedir autorização para trabalho já autorizado pelos cartões.
- A disciplina de processo permanece integral: cartões como fonte de escopo, verificação prescrita com timeout/watchdog real, evidência sanitizada, critérios de pronto, commits seletivos e `PROGRESS.md` atualizado a cada tarefa. Nenhum relato substitui verificação: só aprove com evidência executada e conferida por você mesmo.
- **Revisão sem worker independente:** a revisão passa a ser do próprio autor e deve ser registrada honestamente como "revisão do próprio agente"; nunca finja revisão independente nem reaproveite o rótulo "Luna" em registros novos. Para mudanças sensíveis (segurança, elevação, registro, firewall, ciclo de vida da câmera), reforce com inspeção completa do diff, testes e harnesses antes de aprovar.
- Mantenha a serialização de recursos mutáveis (build, aparelho, porta, app, fixture): um comando por vez sobre o mesmo recurso, mesmo sem workers.
- Menções a "Luna" em `PROGRESS.md`, evidências, cartões concluídos e arquivos históricos descrevem o processo da época: não as reescreva. Em trabalho novo, siga este fluxo direto.

## Economia de tokens: Qwen local primeiro, Sonnet quando ele não progride
- **Decisão do usuário (2026-12-09):** trabalho auxiliar vai primeiro ao **Qwen4 local** (Strata no Docker, contêiner `strata_qwen4_8892`, 256k de contexto), via `pwsh -File scripts/agentes/Invoke-QwenTask.ps1 -PromptFile <tarefa.md> -OutFile <resposta.txt> -TimeoutSeconds 480`. O script chama a skill `qwen-local` com prazo e encerra a própria árvore ao vencer.
- **O que delegar:** leitura e busca no repositório, resumo de arquivos/logs/evidências, extração de trechos, rascunho de texto ou de código pequeno e revisão de diff com perguntas objetivas. O Qwen só lê (`Read`/`Glob`/`Grep`); `-Edit` apenas para mudanças já autorizadas, sempre com revisão do diff.
- **O que nunca delegar:** comandos, builds, testes, ADB/Samsung, elevação/E1, câmera virtual, commits e decisões de aprovação. Recursos mutáveis continuam com o agente principal, um comando por vez.
- **Tarefa autocontida:** o Qwen não vê a conversa. Escreva no scratchpad um arquivo com arquivos, o que fazer e o formato da resposta. Não inclua segredos, serial, IP nem dados pessoais.
- **Escalar para o Sonnet** (ferramenta Agent, `model: sonnet`) quando o Qwen: vencer o prazo, travar (`no progress` no log do Strata), devolver resposta vazia/errada na conferência ou declarar que não consegue. Uma nova tentativa no máximo, e só com causa nova (motor reiniciado, tarefa menor). Opus só quando o Sonnet também não resolver.
- **Conferir sempre:** a resposta do Qwen é dado, não evidência. Confira por grep/leitura direcionada antes de usar; não aprove critério com base nela.
- **Motor compartilhado:** outro cliente pode estar usando o Strata com uma conversa longa no cache. Um prompt novo pode esgotar a VRAM e o motor reinicia sozinho, perdendo esse cache (observado em 2026-12-09). Uma chamada por vez; não insista após um travamento.

## Continuidade até concluir o projeto
- **O objetivo contínuo é terminar o projeto e entregar o aplicativo funcional conforme os cartões e gates aplicáveis.** Não encerre porque concluiu uma tarefa, atingiu uma contagem fixa, gastou certo tempo ou encontrou um bug. Não peça “posso continuar?” para trabalho já autorizado.
- Após cada tarefa, selecione e inicie a próxima elegível. Ao concluir uma fase, revise seu gate, comunique o resultado e planeje a seguinte antes de implementá-la. Preserve restrições explícitas: não iniciar a Fase 4 antes de concluir o F3-GATE e avisar o usuário.
- **Um bloqueio local não encerra o projeto.** Registre-o, investigue a causa, mude a abordagem dentro do escopo e continue por trabalho independente com dependências satisfeitas. Não pule dependências, crie marcos duplicados para esconder bloqueios, reduza requisitos ou aceite desvios em nome do usuário.
- Decisões de implementação e diagnóstico já cobertas pelos cartões cabem ao manager: use código, documentação, ferramentas e revisão crítica do seu próprio trabalho antes de consultar o usuário. Pergunte apenas por decisão realmente exclusiva do usuário (escopo, arquitetura ausente, aceitação de desvio, segurança/permissão); continue o que não depende da resposta.
- Só suspenda por cancelamento explícito, impedimento real de segurança/permissão/infraestrutura ou quando não existir mais trabalho autorizado e seguro sem uma decisão externa. Nessa situação, registre evidência, alternativas e a decisão mínima necessária; não declare o projeto concluído.
- Limite de contexto não é conclusão: antes de perder confiabilidade, salve em `PROGRESS.md` tarefa ativa, resultados, processos/temporizadores próprios, bloqueios e próxima ação exata. Use compactação/continuação disponível; não prometa execução após o encerramento do processo ou da sessão.

## Fluxo obrigatório (siga SEMPRE, uma tarefa por vez)
1. Abra `PROGRESS.md`. Retome a tarefa `[~]` se ela não estiver bloqueada; caso contrário, pegue a **primeira tarefa `[ ]`** cujas dependências já estão `[x]`.
2. Abra **o cartão da tarefa ativa**: `docs/tasks/fase-N/<ID>.md`. Leia apenas referências e arquivos necessários para executar, investigar ou revisar essa tarefa. Para planejar a próxima fase, consulte somente seu gate, cartões e decisões relevantes, sem iniciar implementação fora da sequência.
3. Os rótulos `humano` e `agente+humano` são históricos e **não** autorizam handoff manual: a IA deve executar os testes por ADB e pelos harnesses permitidos. Se não houver um caminho automatizado fiel e seguro, registre o critério como bloqueado/PARCIAL/PENDENTE, busque alternativas e continue trabalho independente. Quando inevitável, peça apenas uma decisão técnica ou de escopo — nunca peça ao usuário para operar o aparelho/PC ou coletar evidência.
4. Planeje e execute os passos na ordem. Depois de cada bloco, rode a **verificação** do cartão com timeout/watchdog obrigatório.
5. Falhou 2 vezes no mesmo ponto? **Pare essa tentativa, não o projeto.** Escreva em `PROGRESS.md` (*Bloqueios*) o erro, evidência e o que tentou; reanalise a causa e replaneje. Não repita o mesmo comando sem mudar a causa; se não houver correção segura demonstrada, mantenha o item bloqueado e siga para trabalho independente elegível.
6. Cumpriu o **Critério de pronto**? Faça o commit (mensagem sugerida no cartão), marque `[x]` em `PROGRESS.md` e atualize a linha **Próxima tarefa**.
7. Repita o ciclo até concluir o projeto ou encontrar uma das condições reais de suspensão acima. Respeite dependências, gates, revisão e commits seletivos; atualizações de andamento não substituem a execução da próxima ação.

## Timer e watchdog obrigatórios para testes no shell
- **Nenhum comando de teste pode esperar indefinidamente.** Isso inclui testes unitários/integração/E2E, builds de verificação, typecheck, lint, benchmarks, soaks e harnesses de desktop/ADB.
- **Antes de executar**, defina duração esperada, **prazo máximo total finito** (incluindo compilação/setup e margem de cleanup) e limite de inatividade por etapa. Use timer real do runner/ferramenta/harness; escrever “timeout” no plano ou olhar o relógio não substitui o mecanismo.
- Em foreground, sempre configure `timeout` positivo e explícito na ferramenta shell (milissegundos). **Nunca use `timeout: 0` em verificações.** Se o timeout da ferramenta não encerrar filhos, envolva o teste em harness/watchdog que controle também a árvore de processos que ele iniciou.
- Em background, **instale um watchdog automático antes de iniciar o teste**: prazo absoluto, timer monotônico, PID/árvore próprios e encerramento limitado a esses processos. Background sem limite padrão não é permitido; uma promessa de verificar depois não é watchdog.
- Grave saída incremental, início/fim, PID, etapa e código de saída real. Preserve falhas do executável ao usar `Tee-Object`/pipelines. Heartbeat informa que o processo vive, mas não prova que o teste avançou.
- Ao vencer prazo/inatividade, encerre somente a execução e os filhos iniciados por ela, confirme cleanup e classifique como **interrompido/incompleto**, nunca verde. Cleanup também tem prazo finito; se falhar, registre o processo residual e não inicie outro teste no mesmo recurso.
- Sem progresso por 10 minutos (ou limite menor definido para a etapa), faça no máximo uma inspeção dirigida de log/processo, por notificação ou dentro do watchdog; não fique fazendo polling/sleep no manager. Teste de duração intrínseca maior deve ter etapas/atividade esperadas documentadas e continuar sujeito ao prazo absoluto.
- Depois de um timeout, investigue a causa e siga o replanejamento. Não repita nem aumente o timer cegamente; um novo orçamento precisa ser justificado por duração real, etapa conhecida ou correção demonstrada.

## Velocidade e controle de execução
- Antes de testar, confira se já existe evidência aprovada que cobre exatamente o critério e a versão em teste. **Reutilize-a**; não repita soak, coleta ou teste só para mudar intervalo/formato de saída. Repetição longa exige critério novo não coberto ou autorização explícita.
- Execute uma vez cada verificação prescrita pelo cartão. Depois de uma mudança localizada, prefira o teste direcionado; não repita a suíte inteira se nada nela mudou. Não reexecute tarefas já verdes para “completar” um relatório.
- Para comandos longos, informe a duração esperada e deixe o progresso visível. Não combine execução em background com `Select-Object -Last` (isso retém a saída até o fim). Se usar background, grave saída incremental e continue apenas com trabalho independente; não deixe o usuário esperando sem atualização.
- Use os timers/watchdogs acima também para comandos longos; não espere o agente “perceber” um processo travado. Enquanto roda, avance somente em trabalho independente e aguarde notificações automáticas.
- **Limite por teste: 10 minutos de execução real** (decisão do usuário em 2026-12-02). Retire dos planos qualquer cenário que exija mais tempo; não o fragmente nem trate um teste mais curto como evidência equivalente. Suítes podem agrupar testes independentes dentro do limite. Preserve as evidências históricas.
- Mantenha a resposta focada em resultado, bloqueio e próxima ação concreta; não narre leituras/comandos rotineiros.

## Testes reais primeiro; não gastar esforço em mocks
- Para critérios sobre comportamento no Android ou integração ponta a ponta — incluindo câmera/microfone, permissões, ciclo de vida, USB/Wi-Fi, estabilidade e desempenho — a evidência decisiva deve vir do app real executado no Samsung físico selecionado, conectado e operado pela IA via ADB. Siga primeiro as pré-condições, autorizações, seletores de dispositivo e gates do cartão/`PROGRESS.md`; esta prioridade não autoriza contorná-los nem agir sobre outro aparelho.
- Não criar, ampliar nem gastar tempo/token executando mocks, stubs, fixtures ou simuladores para validar comportamento que precisa ser provado no Android real. Eles não são etapa prévia, substituto, repetição de confiança nem gate para o teste no Samsung. Quando houver acesso autorizado ao aparelho e o critério exigir comportamento real, vá direto ao teste real prescrito via ADB.
- Só executar um teste mock/unitário se o cartão ativo exigir explicitamente aquele critério isolado de lógica; mantenha-o mínimo, classifique-o como `mock`/`unitário` e não deixe seu resultado bloquear, substituir ou aprovar teste de integração/aparelho. Não criar harness sintético adicional “por garantia”.
- Antes de iniciar uma coleta real, reutilize evidência aprovada que corresponda exatamente ao critério, versão/build e configuração. Se não houver, planeje e execute o teste real prescrito pelo cartão. Respeite a ordem e a quantidade de execuções prescritas e não repita testes longos sem causa nova ou autorização.
- Esta prioridade não reabre bloqueios nem concede autorização para novas sondagens: siga a próxima ação segura explicitamente registrada em `PROGRESS.md`. Em particular, F3-T10/LT-3.02 continua bloqueada; não repetir consulta USB nem iniciar app/stream/soak sem a decisão técnica/autorização específica exigida no bloqueio.
- Para evidência de aparelho real, registre o critério e os passos exercitados, versão/build, resultado observável, início/fim, código de saída e estado de cleanup; registre também, de forma sanitizada, que o Samsung alvo foi identificado e selecionado sem ambiguidade pelo método autorizado. Não persista serial, IP, saída ADB bruta ou dados pessoais quando as regras de privacidade os proíbem.
- Todo teste de aparelho/UI deve ser operado pela IA via ADB (`shell input`, instrumentação, `uiautomator`, `screencap`, `logcat`, `dumpsys`) e harness local. Não delegar passos, confirmações, screenshots, ações físicas ou inspeção visual ao usuário.
- Use apenas mecanismos documentados e disponíveis no dispositivo. Uma configuração/injeção via ADB só substitui a ação original se cobrir o mesmo critério; simulação não equivalente deve ser identificada e não pode virar aprovação.
- Se um critério exigir o Samsung real e o aparelho/ADB não estiver acessível, a seleção não for inequívoca, faltar autorização ou o teste não puder ser automatizado com segurança, marque somente esse critério como bloqueado/PARCIAL/PENDENTE, registre a evidência do impedimento e a próxima ação segura, busque alternativa e continue trabalho independente elegível. Não substitua por mock, não contorne gates e não peça ao usuário para operar o aparelho/PC ou coletar evidência.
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
- **Kernel/driver:** nunca instalar driver de **kernel** experimental. Assinatura de teste, `bcdedit`/testsigning e desativação de Secure Boot/HVCI também são proibidos.
- **Câmera virtual na máquina principal (decisão do usuário, 2026-12-09):** a DLL Media Foundation da câmera virtual (modo usuário, carregada pelo Frame Server) pode ser testada no PC principal, sem VM, com estas travas:
  - **Antes de cada teste:** registrar uma linha de base da enumeração de câmeras (contagem e nomes sanitizados; incluir a webcam física, se houver) e o estado do Frame Server.
  - **Ao final do teste:** provar o retorno exato a essa base. Se não voltar, parar e não iniciar outro teste.
  - **Registro da câmera:** preferir o tempo de vida de **sessão**, que o Windows remove ao fechar o processo de teste. Usar registro persistente ou para todos os usuários apenas nos cartões que o exigem (T06/T09), sempre com script de remoção idempotente e verificação de resíduos (CLSID/registro COM, arquivos, regras de firewall, câmera órfã).
  - **Ações que exigem elevação:** registro em HKLM, firewall e reinício do Frame Server. A IA não aprova UAC nem altera permissões. Sem um caminho elevado autorizado, o critério fica bloqueado/PENDENTE.
  - **A IA nunca executa no host:** reinício, suspensão, logoff, troca de usuário, criação de contas permanentes ou mudanças de política do sistema, porque isso encerra ou compromete a própria sessão do usuário. Esses critérios ficam PENDENTE/desvio para decisão.
  - **Degradação do Frame Server** (travamento, câmera física indisponível, erro persistente): interromper, remover o registro, confirmar a recuperação e registrar o bloqueio.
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
