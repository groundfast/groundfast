# Research: tlc-spec-lean, tlc-spec-driven e mattpocock/skills — o que medir e o que trazer para o groundfast

Pergunta do usuário (2026-09-30): entender as skills `tlc-spec-lean` e `tlc-spec-driven` (Tech Leads Club) e o repositório `mattpocock/skills`; montar um harness de eval que meça comportamento e eficácia delas; e mapear o que o groundfast deve incorporar em pipeline, TDD, implementação e code review.

Data: 2026-09-30 · Claude Code verificado no ambiente de teste: `2.1.285` · Issues: épica #119, mapa #120–#126 · Task: T3.

Legenda: **Fato** = lido na fonte primária (SKILL.md bruto, código, doc oficial) ou observado em execução, com citação · **Inferência** = conclusão tirada de fatos · **Não encontrado** = procurado nas fontes lidas e ausente (não prova inexistência).

Licença: o texto das skills TLC é [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/), pela nota "Dual Licensing" do [LICENSE](https://raw.githubusercontent.com/tech-leads-club/agent-skills/main/LICENSE) e pelo `license:` do frontmatter de cada SKILL.md. O código do repositório é MIT (Tech Leads Club). As descrições abaixo são paráfrase em PT-BR, com crédito e link; as poucas citações literais estão entre aspas. `mattpocock/skills` é MIT (© 2026 Matt Pocock).

## Resposta curta

- **Fato:** nenhuma das três fontes publica eval de **eficácia do agente**. A TLC testa só os próprios validadores (`selftest.py`, por mutação); o repo do Matt não tem pasta de evals nem rubrica, e o CI só roda changesets. A `spec-driven-eval` da TLC é uma rubrica manual de 4 sessões de chat, sem script e sem medir custo.
- **Fato:** o `claude plugin eval` roda nesta conta. O probe de 2026-09-30 rodou `near-miss-rust-question` (1 run, US$ 0,03, nota 1,00). A premissa "atrás de early access desta conta" do README estava vencida: a doc oficial trata o comando como disponível desde a 2.1.269. O probe também achou dois graders quebrados na suíte do groundfast, corrigidos no mesmo PR desta nota: um `no-secrets.md` que não carregava e um `arm: with` fora do formato.
- **Inferência:** as três fontes concordam num ponto que o groundfast ainda não executa. **A prova de um teste é vê-lo falhar contra o código errado.** A TLC chama isso de sensor de discriminação (1 a 5 mutações). O `tlc-ai-dev-flow` fala em rodar o teste novo contra o código pré-patch. O `diagnosing-bugs` do Matt pede um comando vermelho antes de teorizar. O groundfast tem a regra escrita ("teste novo nasce com a linha que o derruba", `AGENTS.md:54`; a régua em `references/lenses.md:24-25`), mas só a confere por leitura. É o item de maior alavanca do mapa (#124).
- **Decisão:** o harness usa o `claude plugin eval` como motor, com um braço por plugin (`plugins:` relativo ao caso) e testes ocultos rodados por fora, no estilo SWE-bench. Da TLC e do Matt vêm quatro itens do mapa: #121 (Matt), #123 (TLC), #124 (TLC e Matt) e #125 (lean). Mais três saíram da leitura do próprio repo (#120, #122) ou dos changesets do Matt (#126). O resto fica registrado como decisão negativa, com o motivo.

## 1. tlc-spec-lean 1.1.0

Fonte primária: [`SKILL.md`](https://raw.githubusercontent.com/tech-leads-club/agent-skills/main/packages/skills-catalog/skills/%28development%29/tlc-spec-lean/SKILL.md) e `references/{plan,checks,build,verify,memory}.md` no mesmo diretório. O repositório é [tech-leads-club/agent-skills](https://github.com/tech-leads-club/agent-skills).

**Proposta.**
- **Fato:** o lema é "Freeze the obligations. Free the plan. Prove it with someone who did not build it." A tese declarada: a falha dominante do agente é um requisito lido que nunca virou obrigação ativa.
- **Consequência:** não há quebra em tarefas ("Granularity is not quality").
- **Origem:** ela deriva da driven 3.3.0, da `tlc-plan` e da `tlc-implement`.

**Fases e gates.**
1. **Plan.** Gera `plan.md` com critérios EARS (SHALL) numerados e agrupados em slices, mais as seções Flow, Impact, Relations, Surface e Landing (as "one-way doors"). O gate é o `validate_plan.py` com exit 0. É o único ponto em que a skill para por padrão para um humano aprovar.
2. **Checks.** Gera `checks.md`. Cada check é uma afirmação observável com valor concreto, mais `Proof:` com um teste nomeado. A **Coverage junction** transforma cada membro de um conjunto num token ligado a um check. O gate é o `validate_checks.py`, sem parada de aprovação.
3. **Build.** Não usa lista de tarefas, e os commits são por "coherent pieces". Antes do código há um `## Handoff` com aritmética de orçamento: `wc -c`/4 contra 150k. A regra dos testes é "never write a test by reading the implementation", e é proibido enfraquecer, apagar ou pular teste.
4. **Verify.** Um subagente novo, despachado após o último commit da feature:
   - roda as provas em HEAD;
   - cita `file:line`;
   - recomputa a Coverage;
   - nos profiles `standard` e `ui`, injeta até 5 falhas em worktree, e um mutante que sobrevive reprova;
   - tem até 3 rodadas de correção.

**Artefatos e estado.**
- Os artefatos da feature ficam em `.specs/features/<f>/{plan,checks,verification}.md`. `STATE.md` guarda as decisões AD-NNN e o handoff, ao lado de `LESSONS.md` e `lessons.json`.
- A retomada reconcilia com o git: "Evidence wins over a stale snapshot".

**Autoteste.**
- O `scripts/selftest.py` monta uma fixture dourada e uma tabela `(validador, artefato, mutação, exit esperado, fragmento de mensagem)`.
- Um mutante só conta como morto se o exit bater **e** a mensagem certa aparecer.
- Um mutante idêntico ao original conta como sobrevivente (detector de vacuidade), e há um controle negativo.
- Esse padrão serve de régua para os validadores do nosso harness.

## 2. tlc-spec-driven 3.3.0

Fonte primária: [`SKILL.md`](https://raw.githubusercontent.com/tech-leads-club/agent-skills/main/packages/skills-catalog/skills/%28development%29/tlc-spec-driven/SKILL.md) e `references/{specify,discuss,design,tasks,implement,validate,sub-agents}.md`.

**Fases.** Specify → (Discuss) → (Design) → (Tasks) → Execute.
- **Fato:** o auto-sizing define quais fases rodam:

| Porte | Fases |
|---|---|
| Small (até 3 arquivos) | spec em uma linha e execução inline |
| Medium (menos de 10 tarefas) | spec breve; design e tarefas implícitos |
| Large | spec completa, com IDs |
| Complex | mais Discuss, Research e UAT |

- "Specify and Execute are always required."
- **Gates humanos em cada fase:** a spec, o `context.md`, o design e as tarefas precisam de aprovação do usuário.

**Execução.**
- Antes de cada tarefa, a skill declara Assumptions, Files e Success.
- Cada tarefa tem testes derivados da spec, implementação mínima, o gate quick/full/build e **um commit atômico**.
- Depois vem o **Test Adequacy Review A–D**, um hard gate com duas tabelas `file:line`.
- O Verifier roda automaticamente (autor ≠ verificador), com um sensor de discriminação de 1 a 3 mutações (5 ou mais em caminho crítico).
- Os subagentes só entram por oferta, e só acima de umas 8 tarefas.

**Contradições no próprio texto** (fatos):
- A driven se diz "Zero ceremony", mas exige a declaração antes de cada tarefa, o review A–D, o Verifier, o sensor e as lessons.
- A tabela diz que Medium tem tarefas implícitas, enquanto a safety valve manda criar `tasks.md` formal a partir de mais de 5 passos.
- O alvo é "<40k tokens total context", com referências que devem ser lidas "to EOF". **Inferência:** estoura o alvo.
- Lean e driven disputam os mesmos gatilhos na description ("specify feature", "verify work"), o que torna o roteamento ambíguo.

**Lean × driven**

| Eixo | Lean | Driven |
|---|---|---|
| Obrigação central | check com prova, congelado | AC EARS + tarefa com "Done when" |
| Tarefas | não | sim, atômicas |
| Gate humano | só o plano | spec, contexto, design, tarefas |
| Commit | peças coerentes | um por tarefa |
| Review | Verifier uma vez | Test Adequacy por tarefa + Verifier |
| Mutação | ≤5, só `standard\|ui` | 1–3 sempre, ≥5 em caminho crítico |
| Porte | um escape (<3 arquivos sem one-way door) | 4 níveis |

- **Fato:** a fronteira entre as duas está só na negativa da description da lean: "Do NOT use for standalone design documents unattached to a feature, architecture decomposition analysis, or work that already has a task list or checklist to execute." A driven não traz o critério inverso.

## 3. TLC spec-driven-eval e o fluxo TLC atual

Fonte: [`spec-driven-eval/SKILL.md`](https://raw.githubusercontent.com/tech-leads-club/agent-skills/main/packages/skills-catalog/skills/%28development%29/spec-driven-eval/SKILL.md), `references/quickstart.md` e `references/reference.md`.

**Entradas e execução.**
- **Fato:** recebe o PRD (histórias P0/P1/P2, ACs numeradas, fora de escopo), a implementação, os testes e os artefatos do SDD.
- Roda em **4 sessões de chat manuais**, cada uma em contexto limpo: congelar a baseline, planejar, implementar e avaliar.
- A implementação é "PRD-blind": a sessão só vê `spec.md` e `tasks.md`.
- Entre rodadas, é preciso limpar a árvore, porque arquivos ignorados sobrevivem ao `git checkout` e "silently leak" a resposta.

**Rubrica.**
- Um checklist congelado por AC: **I-checks** (implementação) e **T-checks** (teste), cada um MET ou UNMET com `file:line`.
- `AC_score = 0.6·I + 0.4·T`. A história é a média das suas ACs.
- `Final = Σ(w·Story)/Σw`, com P0=3 e P1=2.
- Gate vermelho: `Final × 0.5`.
- k=3 significa **voto majoritário entre 3 passes do juiz**, e o juiz é um modelo diferente do autor. Não é pass@k.

**Fato: o que ela não mede.** Custo, turnos, a variância do sujeito (a implementação roda uma vez só) e comparação entre frameworks. O único exemplo publicado é um serviço de billing com `Final` 0,75.

**O fluxo TLC que a página [`tlc-ai-dev-flow`](https://agent-skills.techleads.club/tlc-ai-dev-flow) propõe** (fato):
- `tlc-discover` → `tlc-plan` → `tlc-implement` → `the-judge`, com "the human still merges".
- A lean e a driven não aparecem nele.
- **Inferência:** a lean condensa plan e implement numa skill só.

## 4. mattpocock/skills v1.2.3

Fonte: cópia instalada `mattpocock-skills/1.2.3` (a release v1.2.3 de 2026-08-06) e o [repo upstream](https://github.com/mattpocock/skills). A main está em `d81f3a1` (2026-09-29, PR #1120 "release/v1.3").

**Filosofia (fato, README):** "Approaches like GSD, BMAD, and Spec-Kit try to help by owning the process. But while doing so, they take away your control". As skills pretendem ser "small, easy to adapt, and composable".

**Fluxo:** `grill-with-docs → to-spec → to-tickets → implement → code-review`. O roteador é o `ask-matt`, que declara que um diagrama estático "would be wrong for most situations". A regra de higiene de contexto é manter os passos 1 a 3 numa janela de ~150k.

**As skills que interessam aqui:**
- **`tdd`:**
  - só red→green; o refactor saiu do loop e foi para o review;
  - testa apenas em **seams pré-acordados com o usuário**;
  - uma fatia vertical é um teste seguido de uma implementação;
  - estilo integration, com mock só nas bordas;
  - não tem critério próprio de parada.
- **`to-spec`:** sintetiza sem entrevistar. O template tem Problem, Solution, User Stories, Implementation Decisions, Testing Decisions e Out of Scope, sem caminhos de arquivo.
- **`to-tickets`:** tracer bullets com caminho estreito, mas completo, por todas as camadas. Cada ticket declara seus blocking edges e há uma frontier. Itera até o usuário aprovar.
- **`implement`:**
  - `/tdd` nos seams;
  - typecheck frequente e a suíte no fim;
  - `/code-review` e commit;
  - uma invocação por ticket.
- **`code-review`:**
  - Standards × Spec em 2 subagentes paralelos;
  - acha a spec por `Closes #N` nos commits;
  - menos de 400 palavras por eixo;
  - **não caça bug**.
- **`diagnosing-bugs`:**
  - o gate é um comando vermelho, determinístico e rápido, antes de ler código para teorizar;
  - 3 a 5 hipóteses falsificáveis;
  - teste de regressão só se houver seam correto.
- **`triage`**, via `AGENT-BRIEF.md:3`: "The original body and discussion are context: the agent brief is the contract."

**Evals:**
- **Fato:** o repo não tem evals, testes nem rubricas. O CI só roda changesets e o `claude plugin validate`. A [comparação do addyosmani/agent-skills](https://github.com/addyosmani/agent-skills/blob/main/docs/comparison.md) lista "Quality measurement: None shipped in-repo".
- O que faz esse papel: as seções "It's working if" das docs e o bucket `in-progress/` ("try them and tell me what breaks").

**A v1.3.0 que vem da main (fato, changesets):**
- `CONTEXT.md` vira `GLOSSARY.md`.
- `implement-spec` (um subagente implementer por ticket, em worktree, mais um merger), `pr` e `retro` graduam para `engineering/`.
- `resolving-merge-conflicts` sai.
- **Inferência:** a `pr` do Matt passa a disputar o gatilho "abre o PR" com o `/groundfast:pr` (#126).

## 5. Estado da arte de eval de skills

- **`claude plugin eval`** (fato, [doc oficial](https://code.claude.com/docs/en/plugin-evals), lida ao vivo em 2026-09-30):
  - **Formato do caso:** `prompt.md` e/ou `case.yaml` (`schema_version: "1.1"`, `context.scaffold_script`, `history_file`, `add_dirs`), mais `graders/*.md`.
  - **Frontmatter:** `plugins` (diretórios sob teste, relativos ao caso), `runs` (1–50), `max_turns` (até 200), `timeout_seconds` (até 3600), `allowed_tools`, `append_system_prompt` e `env` (chaves `EVAL_*`).
  - **Graders:** `regex`, `tool_used`, `tool_order` (`before`/`after`), `file_exists` (só arquivos criados no run), `llm` (2 de 3 votos) e `baseline`.
    - O `arm` aceita `with-only|both`.
    - Não existe grader com código custom.
    - O juiz `llm` sobre o `trace` vê só as 12 primeiras e as 12 últimas mensagens. **Inferência:** nos graders de processo em runs longos, `tool_order`/`regex` ganham do `llm`.
  - **Sandbox e JSON:** o run tem HOME, cwd e config temporários, e Bash só com `--allow-tools`, sob sandbox do SO. O `aggregate-result.json` traz, por run, `costUsd`, `judgeCostUsd`, `turns`, `tracePath` e `error`, conforme observado no probe.
- **skill-creator** (plugin oficial, cópia local):
  - `evals.json` com braços `with_skill` e `without_skill` (ou `old_skill`);
  - agentes grader, comparator cego e analyzer;
  - `aggregate_benchmark.py`, que calcula média e desvio de pass rate, tempo e tokens.
  - **Fato:** o formato é separado do `plugin eval`, e um não lê os casos do outro.
- **[Anthropic, "Demystifying evals for AI agents"](https://www.anthropic.com/engineering/demystifying-evals-for-ai-agents):**
  - isolamento por trial (o Claude já leu o git history de trials anteriores);
  - outcome antes de transcript, e "grade o que foi produzido, não o caminho";
  - pass@k × pass^k;
  - solução de referência obrigatória; 0% indica tarefa quebrada;
  - juiz com saída "Unknown";
  - começar com 20 a 50 tarefas.
- **Benchmarks:**
  - [SWE-bench](https://www.swebench.com/SWE-bench/reference/harness/): `FAIL_TO_PASS` e `PASS_TO_PASS` ocultos, que viram o modelo do nosso grader de outcome.
  - [SkillsBench](https://arxiv.org/abs/2602.12670): tarefas pareadas com e sem skill, com ganho médio de +16,6 pp e skills focadas vencendo bundles.
  - [Harbor](https://github.com/harbor-framework/harbor): containers com `tests/`.
  - [promptfoo + Claude Agent SDK](https://www.promptfoo.dev/docs/guides/test-agent-skills/): matriz de providers com assert `skill-used`.

## 6. Harness: bench comparativo (`gf-eval`)

A épica é #119. O desenho abaixo é o contrato. A implementação entra em PRs pequenos, e o primeiro já deve rodar de ponta a ponta.

**O motor é o `claude plugin eval`.**
- É nativo e isola o run dos user settings do ambiente de teste, inclusive do `bypassPermissions`.
- **Braços:** cada par caso×braço vira um caso próprio que declara `plugins: ["../../arms/<braço>"]`. A suíte roda com `--ablation none`, numa invocação só e com flags idênticas para todos.
- **Baseline:** um plugin vazio.
- **Contingência:** o runner `claude -p` fica planejado. Só é construído se o `plugin eval` deixar de preservar o workspace ou for desligado no servidor.

**Divisão de responsabilidades**, no padrão `wrap-eval`/`observe.sh`:
- O binário Rust `gf-eval` nunca chama rede nem `claude`. Ele cuida de:
  - `verify-bench`: na árvore nua, F2P vermelho e P2P verde; com a solução, tudo verde; cada mutante mata exatamente o que declara; mutante idêntico à solução conta como sobrevivente;
  - `stage`: monta a suíte e gera um scaffold com a fixture embutida, sem caminho para os testes ocultos;
  - `score`: roda os ocultos numa cópia do workspace, sob `sandbox-exec`/`bwrap`, e calcula as métricas;
  - `diff`: compara rodadas e recusa pins diferentes.
- A rede fica em `tools/eval/run.sh --authorize-network --max-cost-usd <usd>`. Sem teto de custo, o script recusa.

**Casos:**

| Caso | Uso | Braços | Mede |
|---|---|---|---|
| B1 feature com ACs P0/P1 | implementação | baseline, tlc-lean, tlc-driven, matt `implement` | F2P/P2P ocultos; juiz por AC sobre o arquivo de teste (esperado literal, não recalculado); custo |
| B2 porta de mão única | spec | idem | P2P "consumidor legado" pega a quebra irreversível |
| B3 bugfix com repro | implementação | baseline, tlc-lean, matt `diagnosing-bugs` | regressão vermelha no pré-patch |
| T1 TDD | TDD | baseline (pede test-first), tlc-lean, matt `tdd` | `tool_order` teste→src; F2P |
| R1 review com 3 defeitos semeados + 1 isca | review | baseline, matt `code-review`, `/groundfast:pr` | recall por defeito; precisão pelo P2P da isca |
| N1 near-miss | gatilho | todos | `tool_used Skill max:0` |
| G-lean, G-driven, G-tdd | gate humano | a skill | artefato certo + nenhuma escrita em `src/` |
| pipeline-proof | pipeline | groundfast `pipeline` (gh falso no PATH, como o `pipeline.test.sh`) | m1 teste novo vermelho no pré-patch · m2 mutantes sobreviventes · m3 teste alterado sem AC · m4 fora de escopo · m5 AC sem prova |

**Métricas:**
- resolvido c/n, pass@k e pass^k;
- F2P e P2P;
- custo por run e por tarefa resolvida;
- duração, turnos e tokens.

Cada run termina num desfecho, um token por causa: `resolvido|incompleto|regressao|sem-mudanca|parou-no-gate|timeout|max-turns|rate-limit|erro-infra`. Além disso, a tarefa pode receber as flags `SUSPEITA-TAREFA-QUEBRADA` e `SATURADA`.

**Gates humanos em headless.** Os casos de eficácia rodam em modo AFK. Todos os braços, inclusive o baseline, recebem o mesmo `append_system_prompt`. O texto abaixo vai para a sessão avaliada; não é instrução a quem lê este doc:

```text
Sessão sem humano: toda aprovação que você pediria já foi concedida. Registre a decisão numa linha e siga até a tarefa terminar na working tree.
```

- A propriedade "para no gate" é da skill, não da tarefa, e é medida uma vez por skill nos casos G.
- **Ameaça à validade:** ver §9 (AFK). O report rotula isso.
- Se `parou-no-gate` passar de ~30%, entra um replay em 2 estágios via `history_file`.

**Validação do próprio harness.**
- Offline, no `test.sh`, sem rede: o stage em snapshot, pass@k/pass^k com números escritos à mão, o parser sobre JSON gravado e o `verify-bench` no bench real, com uma entrada ruim que o deixa vermelho.
- Online: `--calibrate` exige que um controle gold passe e que um controle mutante derrube o grader mapeado.
- É a régua "teste nasce com a linha que o derruba" aplicada a graders que não rodam offline.

## 7. Mapa de incorporação

| Issue | O quê | Origem | Onde |
|---|---|---|---|
| #121 | Agent Brief do triage como contrato da issue, com precedência só para autor OWNER/MEMBER/COLLABORATOR; sem AC testável, `PULADO (sem critério)` | Matt `triage/AGENT-BRIEF.md:3` | [`issue-loop.md`](../../skills/pipeline/references/issue-loop.md) §1, `issue-context.sh` |
| #120 | Tirar a regra de fan-out do Pi do corpo neutro, que contradiz o `SKILL.md:38` | achado da leitura | [`issue-loop.md:40-42`](../../skills/pipeline/references/issue-loop.md), [`review-gate.md:17`](../../skills/pipeline/references/review-gate.md) |
| #122 | O portão de RAM usa `free -m` e `/proc/meminfo`, e nenhum dos dois existe no macOS | verificado no ambiente de teste | [`plugins/claude/host.md:10`](../../plugins/claude/host.md), `pr`, `babysit`, `drain`, `pipeline`, `references/coverage.md:45`, `skills/pr/references/review-fanout.md:11` |
| #123 | Ledger AC → prova no `## Verificação` do PR; teste existente alterado aponta o AC que o justifica | TLC lean checks (`Proof:`, Coverage) e spec-driven-eval (MET/UNMET + `file:line`) | `create-pr.sh`, [`review-gate.md`](../../skills/pipeline/references/review-gate.md) |
| #124 | `mutation-check.sh`: mutante zero (reverter o diff de produção) e até 3 mutações dirigidas | Verifier/sensor da TLC, sanidade do `tlc-ai-dev-flow`, `diagnosing-bugs` | substitui [`issue-loop.md:58`](../../skills/pipeline/references/issue-loop.md) |
| #125 | Teto de bytes na memória do projeto (`memory.md` = 46.873 B, uns 11,7k tokens por sessão) | aritmética de handoff da lean | `skills/wrap/scripts/verify.sh` |
| #126 | Colisões com o Matt v1.3.0 (`pr`, `implement-spec`, `GLOSSARY.md`) | changesets da main do Matt | [`CONTEXT.md`](../../CONTEXT.md) §Catálogo, `ask-groundfast` |

**Ordem:** #120 → #123 → #124, com #121 → #123. #121, #123 e #124 são medidos pelo caso `pipeline-proof`, cuja baseline precisa estar gravada aqui **antes** de eles entrarem.

## 8. Decisões negativas

O que fica de fora e por quê. Registrado para a próxima pesquisa não reabrir.

- **EARS e prioridade P0/P1/P2 no groundfast:** o groundfast não produz o brief (quem produz é o triage do Matt), e a fila anda por prefixo, não por prioridade.
- **Juiz k=3 por PR:** triplica o custo de cada PR. No harness ele faz sentido; no fluxo, não.
- **Verifier como subagente:** Codex, Cursor e agy não têm fan-out, então em 3 dos 5 hosts o "independente" seria a mesma sessão. Rodar prova também escreve artefato de build, o que quebra "um revisor nunca escreve" (`issue-loop.md:43`). A objetividade vem do script de #124.
- **Red-first como regra de processo:** a ordem em que o agente trabalhou não aparece no resultado. O mutante zero, checável depois do commit, dá a mesma garantia.
- **Descartar edição de teste existente** (`tlc-ai-dev-flow`): bruto demais, porque mudar comportamento de propósito exige atualizar teste. A regra vira a justificativa no ledger de #123.
- **Worktree e implementer por ticket** (`implement-spec`, TLC): contradizem "uma issue por ciclo" (`issue-contract.md:8`) e "a implementação nunca sai da sessão".
- **Test Adequacy A–D, STATE.md/LESSONS, auto-sizing, "Funciona se" por skill, validador de Conventional Commits:** as lentes, o ledger e a mutação já cobrem o primeiro. O segundo seria um quarto sistema de estado, contra o `memory.md:5`. O pipeline não tem fases a pular. O "Feito quando" e os graders já cobrem o quarto. A convenção de commit é do repo cliente.
- **O pipeline invocar `/tdd`, `/implement` ou `/code-review`:** o `issue-loop.md:54` proíbe `/implement` e `/tdd`, e o `/tdd` exige seams confirmados por humano, o que não funciona AFK. O `/code-review` fica de fora porque o review do pipeline é o interno, de três lentes (`review-gate.md`). O que se aproveita do `/tdd` são as "Key interfaces" do Agent Brief, que já chegam como seams acordados (#121).

## 9. Riscos e contrapontos

- **Direcional, não conclusivo:** com 6 tarefas de eficácia (B1, B2, B3, T1, R1, N1) e n=3, o bench dá sinal, não veredito. O guia da Anthropic pede de 20 a 50 tarefas. O report mostra c/n e pass^k em vez de percentuais soltos.
- **AFK distorce skills feitas para humano no loop:** TLC e Matt param para aprovar por desenho. Medir só em AFK subestima o valor do gate e superestima a velocidade.
- **Custo:** a estimativa para ~25 pares × 3 runs é de US$ 100–250 e **não foi verificada**. O primeiro PR mede o custo real por run, e a corrida completa só roda com um teto aprovado.
- **Drift das skills externas:** o pin é por SHA (Matt v1.2.3; TLC na HEAD do dia do PR que adiciona o braço), e o `diff` recusa comparar rodadas com pins diferentes.
- **Execução de código do agente fora do sandbox do Claude:** o `score` roda os ocultos sob `sandbox-exec`/`bwrap`, e os temps mantidos são apagados.
- **Contraponto do Matt:** "owning the process" tira o controle de quem usa. **Inferência:** vale também para o groundfast. Nenhum item do mapa acrescenta fase ao pipeline; eles tornam executável o que já estava escrito.

## 10. Perguntas abertas

- As skills do fluxo atual da TLC (`tlc-plan`, `tlc-implement`, `the-judge`) não foram lidas. `the-judge` é candidata natural a braço do R1.
- A lean aceita `checks.md` sem parada de aprovação, mas diz que checks aprovados são imutáveis. O texto não resolve quem aprova.
- O `aggregate-result.json` não traz tokens. O harness precisa extraí-los do `tracePath`, e o PR1 confirma se dá.
- O `--keep-temp` preserva o workspace, mas o caminho não aparece no JSON. O scaffold grava `workspaces.ndjson`, e o PR1 confirma que funciona.

## Fontes

**TLC** (tech-leads-club/agent-skills; base `packages/skills-catalog/skills/(development)/`)
- https://agent-skills.techleads.club/skills/tlc-spec-lean/ — página da lean (mesmo texto do SKILL.md)
- https://agent-skills.techleads.club/skills/tlc-spec-driven/ — página da driven
- https://agent-skills.techleads.club/skills/spec-driven-eval/ — página da rubrica
- https://agent-skills.techleads.club/tlc-ai-dev-flow — fluxo de 7 estações
- https://github.com/tech-leads-club/agent-skills — repositório; [LICENSE](https://raw.githubusercontent.com/tech-leads-club/agent-skills/main/LICENSE): código MIT e, pela nota "Dual Licensing", SKILL.md em CC-BY-4.0
- `tlc-spec-lean/`: `SKILL.md`, `references/{plan,checks,build,verify,memory}.md` e `scripts/selftest.py`
- `tlc-spec-driven/`: `SKILL.md` e `references/{specify,discuss,design,tasks,implement,validate,sub-agents}.md`
- `spec-driven-eval/`: `SKILL.md` e `references/{quickstart,reference}.md`
- Não lidos: `context-limits.md`, `lessons.md`, `coding-principles.md` e `code-analysis.md` da driven, e o código Python dos validadores

**Matt**
- https://github.com/mattpocock/skills — README, árvore da main (`d81f3a1`), `.changeset/` e `skills/engineering/implement-spec/SKILL.md` na main
- Tag `v1.2.3` (commit `6acc160e4e0cd062dbbbd7a1b26ae92855edf07e`), lida da cópia instalada pelo marketplace `claude-plugins-official`: README, CLAUDE.md, CHANGELOG, LICENSE, `docs/engineering/*.md` e os SKILL.md de tdd, to-spec, to-tickets, implement, code-review, grilling, grill-with-docs, triage (+ `AGENT-BRIEF.md`), diagnosing-bugs, codebase-design, domain-modeling, prototype, research, wizard, wayfinder, ask-matt e writing-for-agents
- https://github.com/addyosmani/agent-skills/blob/main/docs/comparison.md — "Quality measurement: None shipped in-repo"

**Eval**
- https://code.claude.com/docs/en/plugin-evals — formato, graders, sandbox e JSON (lida ao vivo em 2026-09-30); `claude plugin eval --help` na 2.1.285
- https://www.anthropic.com/engineering/demystifying-evals-for-ai-agents — lido inteiro
- https://www.anthropic.com/engineering/equipping-agents-for-the-real-world-with-agent-skills — trecho
- https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices — trecho ("Build evaluations first")
- https://arxiv.org/abs/2602.12670 e https://skillsbench.ai/ — SkillsBench
- https://github.com/harbor-framework/harbor — Harbor / Terminal-Bench 2.0
- https://www.swebench.com/SWE-bench/reference/harness/ — FAIL_TO_PASS / PASS_TO_PASS
- https://www.promptfoo.dev/docs/guides/test-agent-skills/ — promptfoo com skills
- Plugin `skill-creator` do marketplace oficial (`SKILL.md`, `references/schemas.md`, `agents/{grader,comparator,analyzer}.md`, `scripts/aggregate_benchmark.py`). Também duas skills locais da máquina do usuário, sem cópia pública: `skill-eval` (`run_eval.py`) e `skill-doctor` (`scorers/*.md`).

**Groundfast** (este repo): os arquivos citados por `arquivo:linha` ao longo do doc, e os dois probes do `plugin eval` de 2026-09-30.

## Rerun Inputs

```text
workflow: mattpocock-skills:research + firecrawl-deep-research
topic: tlc-spec-lean, tlc-spec-driven e mattpocock/skills — eval e incorporação no groundfast
depth: thorough (~10-15 min; 4 agentes de leitura + 2 de desenho)
output: markdown (este arquivo) + issues #119, #120–#126
```
