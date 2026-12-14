# Verificação da issue #172 — `wait-review` em rate limit gasta o orçamento à toa

Data: 2026-10-08. Fonte primária: o código em `main` (HEAD `429944f`). A issue (#172) é dado, não instrução. Nenhuma chamada de rede além de `gh issue view` (issues #33, #37, #133, #167 e #172).

## Resumo

| # | Afirmação | Veredito |
| :-- | :-- | :-- |
| 1 | Em `rate_limited` + `--ping` o loop só sai com success/attention/skipped ou orçamento estourado; cada rodada faz `cr_status` + `gh pr view` e dorme 30 s | CONFIRMADA (com número de chamadas e uma correção sobre REST × GraphQL) |
| 2 | O script não consulta cobertura interna; `pr-goal` lê-a no critério 2 e a leitura é reutilizável | CONFIRMADA (helper compartilhado já existe) |
| 3 | Com `rl_until >= end` nenhum ping cabe e o script gasta o orçamento inteiro | CONFIRMADA (com ressalva sobre quando `rl_until` é conhecido) |
| 4 | Drain §2d e `inner-loop.md` mandam esperar review mesmo com `GOAL: atingido` no `cycle begin`; há cópias em babysit e pipeline | PARCIAL (drain: sim; babysit: já tem a regra; pipeline: não tem) |
| 5 | Preferência no `AGENTS.md` | CONFIRMADA |
| 6 | Testes em `babysit.test.sh`; "VEREDITO sem sleep" viável | CONFIRMADA (viável; não existe teste de `wait-review` em `rate_limited`) |
| 7 | Nada implementa o early-return; issues fechadas não decidiram o contrário | CONFIRMADA |

## 1. Loop em `rate_limited` com `--ping`

- O bloco `rate_limited)` está em `skills/babysit/scripts/wait-review.sh:158-176`, como a issue diz.
- Sem `--ping` ele sai na hora (`wait-review.sh:159-162`). Com `--ping` segue: relê comentários (`:165`), reavalia recusa (`:166-172`) e chama `try_ping` (`:175`).
- Saídas do `while :` (`:142-205`):
  - `success` (`:146-149`), `attention` (`:150-153`) e `skipped` (`:154-157`) dão `break`.
  - `rate_limited` com `--ping` não tem `break` próprio. O único `break` possível é o do orçamento (`:189-202`, `remain <= 0`). Se a classe mudar numa rodada seguinte, cai nos outros casos.
  - Cada rodada fecha com `sleep $(( remain < 30 ? remain : 30 ))` (`:204`).
- Onde `cr_status` é definida: `scripts/cr-status.sh:40`. O `wait-review` a carrega por `source` em `wait-review.sh:21-22`.

### Chamadas `gh` por rodada em `rate_limited` com `--ping`

| Chamada | Local |
| :-- | :-- |
| `gh api graphql` (rollup do head) | `scripts/cr-status.sh:54` |
| `gh pr checks --json ...` | `scripts/cr-status.sh:70` |
| `gh pr view --json comments` | `skills/babysit/scripts/wait-review.sh:165` |

- Total: 3 chamadas por rodada. O `grep -n "gh "` em `scripts/cr-status.sh` e `scripts/cr-comment.sh` só acha essas duas no `cr_status`.
- `try_ping` (`wait-review.sh:114-126`) só chama o `gh-thread` quando `fired=0`, `now >= rl_until` e `now >= ping_hold` (`:117`). Em rate limit com janela futura ele não faz chamada nenhuma.
- Antes do loop há 2 chamadas únicas: `gh pr view --json commits,comments` (`:127`) e `gh api graphql` do force-push (`:130`).
- Cadência: 3 chamadas a cada ~30 s, cerca de 6 por minuto. Em 900 s são ~30 rodadas e ~90 chamadas, mais as 2 iniciais.
- Correção à issue (inferência, não verificável no repo): a issue fala em "cota da API REST". `gh api graphql`, `gh pr view` e `gh pr checks` usam, pelo que sei do `gh`, a API GraphQL, cuja cota (5.000 pontos/h) é separada da REST. Este código não faz chamada REST nesse loop; a única `gh api` REST do fluxo é a do `.coderabbit.yaml` em `pr-goal.sh:67`, fora do `wait-review`. A afirmação de que o `wait-review` contribuiu para o estouro REST fica sem suporte; a conta acima é o dado que a issue disse não ter medido.

## 2. Leitura da cobertura interna no `pr-goal`

- Fonte do dado: comentário de issue do PR, não arquivo nem status check. Vem do mesmo `gh pr view --json ...,comments,...` (`skills/babysit/scripts/pr-goal.sh:32-33`).
- O helper compartilhado é `cov_status` em `scripts/cov-marker.sh:19`. O formato do marcador é `cov_marker` em `scripts/cov-marker.sh:8-9`, com prefixo `groundfast-cobertura-interna` (`:7`). Entradas: o JSON do PR e o sha de 40 caracteres. Saídas: `ok | edited | other:<logins> | old | none | error` (documentadas em `:10-18`).
- `ok` exige comentário com `viewerDidAuthor == true`, sem `includesCreatedEdit` e sem `isMinimized`, com o marcador do sha em linha própria fora de fence (`cov-marker.sh:35-37`).
- Uso no `pr-goal.sh`:
  - O script carrega o helper em `:15-16`.
  - Pega o sha completo em `:41-42` (`head_full`).
  - Só lê a cobertura quando a classe do bot é `rate_limited|skipped|absent|success` (`:119-120`).
  - Chama `cov_status "$pv" "$head_full"` em `:124` e traduz `ok` para `cov_ok=1` (`:126`).
  - `internal=1` quando `cov_ok` e a classe é `rate_limited|skipped|absent` (`:135`). O PASS `2 review cobre (interno)` está em `:142`.
- Reutilizável pelo `wait-review`: sim, `scripts/cov-marker.sh` já é compartilhado com `skills/babysit/scripts/cov-comment.sh:90` e `:111`. Pontos de atenção:
  - O `wait-review` não carrega `cov-marker.sh` hoje (fontes em `wait-review.sh:15-24`).
  - O `pv` inicial só pede `commits,comments` (`:127`). `cov_status` precisa do sha de 40 caracteres: acrescentar `headRefOid` a esse `--json`, ou a relida do `:165`. `CR_HEAD` só traz 7 caracteres (`cr-status.sh:108-110`).
  - Os campos `viewerDidAuthor`, `includesCreatedEdit` e `isMinimized` já vêm em `comments` do `gh pr view`, como o `pr-goal` usa.
  - O `parse_rl_from_comments` e o `pv` são globais no script (`:73`, `:127`, `:165`), então a leitura pode reaproveitar a relida do `:165` sem chamada extra.

## 3. `rl_until` × `end`

- `rl_until` é definido em dois lugares:
  - `wait-review.sh:84`: `rl_until=$((rl_epoch + ${CR_WINDOW_MIN:-60} * 60))`, a partir do comentário de recusa do bot. Sem janela no texto, vale 60 min (`CR_WINDOW_MIN` vazio, `:84`; origem `estimada`, `:83`).
  - `wait-review.sh:103`: `rl_until=$(( $(date +%s) + ${n:-60} * 60 ))`, quando o `gh-thread` sai 5 (recusa).
- `end` é calculado em `wait-review.sh:139-140` (`start=$(date +%s)`; `end=$((start + budget))`), depois da primeira leitura de `rl_until` (`:132`). Orçamento padrão 900 s (`:31`).
- Nada no script compara `rl_until` com `end`. A única comparação é `now >= rl_until` dentro do `try_ping` (`:117`), que apenas adia o ping. Janela de 60 min contra orçamento de 900 s cai sempre em `rl_until >= end`.
- Ressalva: `rl_until` só é conhecido antes do loop se já houver comentário de recusa do bot no PR (`:132`). Sem comentário, `rl_until=0`, o `try_ping` pinga logo, e a janela vem do `gh-thread` depois (`:103`). O early-return por janela deve ser avaliado no começo do loop e de novo depois de `try_ping`/`apply_ping_result` mudarem `rl_until`.

## 4. Textos que mandam esperar

| Onde | Linha | Situação |
| :-- | :-- | :-- |
| `skills/drain/SKILL.md` §2d | `:68-76` (bloco com `cycle begin`, `push-pr`, `wait-ci`, `wait-review --ping`); `:78` ("Nesta ordem: push, espera de CI, espera de review") | CONFIRMADA: nada diz "pule as esperas com `GOAL: atingido`" |
| `skills/drain/SKILL.md` §2f | `:111-113` | decide o merge só pelo `pr-goal`; a ordem do 2d não tem exceção |
| `skills/drain/references/inner-loop.md` | `:15` (tabela), `:42` ("Ordem: `push-pr` → `wait-ci` → `wait-review --ping` → `pr-goal` → `merge-pr.sh`"), `:25-35` (§Review rate limited), `:22-23` (orçamento 900 s) | CONFIRMADA |
| `skills/babysit/SKILL.md` | `:66` (`wait-review.sh --ping`), `:125` (Parada) | já cita a espera; a regra de pular está em `loop.md` |
| `skills/babysit/references/loop.md` | `:18`: "Se `pr-goal.sh` já diz `GOAL: atingido`: parada, sem esperar nada" | REFUTADA para o babysit: a regra já existe (`:18`) e o `:41` descreve a linha de rate limited |
| `skills/babysit/references/coderabbit.md` | `:28-35`, `:50` | descreve o comportamento de `wait-review` em rate limit ("repete o pedido quando ela reabre ... janela maior que o orçamento cai no ciclo seguinte"); precisa refletir o veredito novo |
| `skills/pipeline/references/issue-loop.md` | `:94-96` (passo 3 do §5: `wait-ci.sh` e `wait-review.sh --ping`); `:98-107` (passo 6) | CONFIRMADA: sem condição de pular |
| `skills/pipeline/SKILL.md` | `:40` | só diz que as esperas rodam em segundo plano |
| `skills/drain/references/threads.md` | `:25` | cita o `VEREDITO:` de `wait-review` como sinal de threads |

- O `cycle begin` não imprime uma linha de decisão para `GOAL: atingido`. A linha `CICLO:` (`skills/babysit/scripts/cycle.sh:14`, `:237`) só traz `PROGRESSO: início|mudou|aguardando|ESTAGNADO|indeterminado|ORÇAMENTO ESTOURADO`. O texto "GOAL: atingido" aparece na saída repetida do `pr-goal` que o `begin` imprime. No drain, a decisão de "ir direto ao 2f" depende dessa linha `GOAL:`, e hoje nenhum texto do drain manda lê-la nesse ponto.
- "Head já pushado": depois de um push o head muda e a cobertura interna é por sha (`cov-marker.sh:12-13`, `pr-goal.sh:124`). Pular as esperas só vale quando o `GOAL: atingido` do `begin` foi medido no head que já está no GitHub.
- Cópias geradas (não editar à mão): `plugins/claude/skills/{babysit,drain,pipeline}/`, e os equivalentes dos outros hosts. O `--check` do `test.sh` acusa edição manual (AGENTS.md, seção Mapa).

## 5. Preferência no `AGENTS.md`

- CONFIRMADA: `AGENTS.md:123` — "CodeRabbit em rate limit: não esperar o bot; cobrir o head pela casa e seguir." Está em `## Learned User Preferences`.
- A issue #33 já tinha a mesma intenção: "cobrir o head internamente ... sem eu esperar a janela do bot" e "não se queime orçamento esperando" (histórias 1 e 10). A #33 também diz que o `--ping` continua pedindo review ao bot depois da cobertura (história 11), o que o early-return precisa respeitar: com cobertura no head, o `wait-review` volta e o `pr-goal` decide.

## 6. Testes

- Arquivo: `skills/babysit/scripts/babysit.test.sh` (1.780 linhas). Há também `skills/pipeline/scripts/pipeline.test.sh`, que cobre o dispatcher.
- Padrão de fixture:
  - Um `gh` falso em `cycle_bin` (`babysit.test.sh:540-542`, depois `:549` em diante) que responde por `pr view`, `api graphql`, `pr comment` e outros.
  - Variáveis do mock: `GH_MOCK_CR` (`rate_limited|skipped|success`, rollup em `:589-596`), `GH_MOCK_COV` (`head|old|other|edited|quoted|fenced|tilde|mixed|longer|closed`, `:568-578`), `GH_MOCK_COMMENTS` (sobrescreve o array de comentários inteiro, `:580`), `GH_MOCK_HEAD`, `GH_MOCK_CR_DESC`.
  - O sha da fixture é `deadbeef12345678deadbeef12345678deadbeef` (`:545`, `:570`).
  - Para `sleep`, o teste do `wait-ci` usa um `sleep` falso que sai 0 (`nosleep_bin`, `:893-895`). Há outro `sleep` falso em `thread_bin` (`:490-494`).
- Testes atuais de `wait-review` (`rg -n wait-review babysit.test.sh`):
  - `:975-982`: recusa sem `GROUNDFAST_WAIT_BG`.
  - `:1018-1024`: `VEREDITO: pausado`.
  - `:1253-1265`: `review skipped` sai com `VEREDITO` imediato, sem ping, chamado com `PATH="$cycle_bin:$PATH" GH_MOCK_CR=skipped GROUNDFAST_WAIT_BG=1 timeout 20`.
  - Não existe teste de `wait-review` em `rate_limited` (`rg rate_limited` só acha `pr-goal`, `cycle`, `cr_status` e `gh-thread`: linhas `:304`, `:341`, `:388-391`, `:464`, `:508`, `:590`, `:674-682`, `:775-779`, `:1069-1133`).
- Viabilidade de "VEREDITO sem sleep": sim, com o harness existente.
  - Caso do #170: `GH_MOCK_CR=rate_limited`, mais `GH_MOCK_COMMENTS` com o comentário de cobertura (mesmo corpo de `GH_MOCK_COV=head`, `:570`) e `--ping`, rodando com um `sleep` falso que registra a chamada e falha o teste se for chamado, e com `timeout` curto. Hoje fica vermelho porque cai no `sleep` do `:204`.
  - Caso `rl_until >= end`: `GH_MOCK_COMMENTS` com um comentário de recusa do `coderabbitai` (formato como o do `thread_bin`, `:465`: "Review rate limited ... available in N minutes"), com `createdAt` recente e orçamento pequeno (ex.: 60). `parse_rl_from_comments` (`wait-review.sh:71-88`) calcula `rl_until` pelo `CR_WINDOW_MIN`. Pelas mesmas razões, vermelho hoje. Ponto de atenção: `GH_MOCK_COMMENTS` precisa de `createdAt` relativo ao relógio, então o JSON é montado em tempo de execução (como `:458-465`).
  - Cuidado: o mock de `gh pr checks` e o do rollup precisam devolver `rate_limited`; hoje o rollup devolve `rate_limited` por `GH_MOCK_CR=rate_limited`. O caminho de `gh pr checks` no mock deve ser conferido ao escrever o teste (`check_cr`, `:374-391`).
  - Não executei os testes novos nem a suíte: esta tarefa é só pesquisa.

## 7. Redundância e decisões anteriores

- `rg -n "rl_until|interno|coverage|cobertura"` em `skills/babysit/scripts/wait-review.sh`, `scripts/cr-*.sh`: `wait-review.sh` só usa `rl_until` para adiar o ping (`:70`, `:75`, `:84`, `:103`, `:117`, `:194`, `:198`); não há menção a cobertura interna. Nenhum early-return existe. REDUNDÂNCIA: nenhuma.
- Issues fechadas (estado `CLOSED` via `gh issue view`):
  - #33 "Spec: cobertura interna quando o CodeRabbit está rate-limited (babysit, drain, pipeline)": histórias 1, 10 e 11 (citadas acima). Alinhada à #172; não decide contra.
  - #37 "Cobertura interna fim a fim: procedimento, gatilho em rate limited e paridade Claude+Pi": o corpo não menciona `wait-review`, espera ou janela.
  - #133 "Critério 6 N-A quando a review é coberta internamente (rate limit do CodeRabbit)": idem, sem menção a espera.
  - #167 "fix(babysit): PR de bot com 'Review skipped' dispara a cobertura interna no ciclo 1": diz que a cobertura "dispara no ciclo em que a recusa é lida, sem esperar um full-review que nunca vai rodar". Alinhada: `skipped` já tem VEREDITO imediato (`wait-review.sh:154-157`).
- Nenhuma decisão contrária. O que as issues não cobrem é o caso rate limited com janela longa e o caso do head já coberto.

## Escopo de mudança sugerido

Arquivos de fonte a tocar (as árvores `plugins/*/skills|scripts|references` são geradas pelo `gf-build`):

1. `skills/babysit/scripts/wait-review.sh`
   - Carregar `scripts/cov-marker.sh` (`source`) e pedir `headRefOid` no `gh pr view` do `:127` (e/ou no `:165`).
   - Em `rate_limited` com `--ping`, antes do `sleep`: se `cov_status` = `ok`, `VEREDITO` próprio e `break`; se `rl_until >= end`, `VEREDITO` próprio e `break`. Reavaliar depois de `try_ping`/`apply_ping_result` (que mexem em `rl_until`, `:103`).
   - Atualizar o cabeçalho (`:8-13`) e o formato do veredito (coluna 0, para o roteamento por `VEREDITO:`).
2. `skills/babysit/scripts/babysit.test.sh`: dois testes novos (cobertura interna + `rl_until >= end`), cada um com `sleep` falso que falha se chamado e o teste vermelho no código atual, conforme a regra "Teste novo nasce com a linha que o derruba" do `AGENTS.md`. O mock reaproveita `GH_MOCK_CR`, `GH_MOCK_COMMENTS` e `GH_MOCK_COV`.
3. `skills/drain/SKILL.md` §2d (`:68-80`): quando pular `wait-ci`/`wait-review` (head já no GitHub e `GOAL: atingido` do `cycle begin`), indo direto ao 2f; tratar os novos `VEREDITO:` de rate limited (`:78`).
4. `skills/drain/references/inner-loop.md`: tabela (`:15`), §Review rate limited (`:25-35`) e ordem (`:42`).
5. `skills/pipeline/references/issue-loop.md` §5, passos 3 e 6 (`:94-107`): a mesma condição.
6. `skills/babysit/references/loop.md` e `skills/babysit/references/coderabbit.md` (`:28-35`, `:50`): o `loop.md:18` já cobre a parada com `GOAL: atingido`; ajustar a linha do `VEREDITO: rate limited` (`:41`) e o parágrafo de rate limit do `coderabbit.md` para os dois vereditos novos. O `babysit/SKILL.md` só se a regra de pular precisar aparecer no corpo.
7. Opcional: `references/pr-goal.md:13` (critério 2) se o veredito novo for citado como sinal de `cobre (interno)`.

Depois: `cargo run -q --locked --manifest-path tools/build-adapters/Cargo.toml -- --root "$PWD"` (gera os 5 adaptadores), `bash -n` nos scripts, `bun run test` com a árvore commitada (armadilha da tríade) e `claude plugin validate ./plugins/claude --strict`. Commitar o gerado junto.

Riscos:

- Falso positivo na cobertura: `cov_status` exige o sha de 40 caracteres do head atual. Se o `wait-review` usar um head velho, um comentário `old` não pode virar "coberto". Usar a mesma régua do `pr-goal.sh:124`.
- Pular a espera por `rl_until >= end` deixa o bot sem ping nesse ciclo (a #33, história 11, quer o `--ping` seguindo depois). O `cycle.sh:210-212` estagna depois de 3 ciclos em rate limit sem push (`rl_streak`), então o veredito novo precisa ser decidível pelo drain (cobrir pela casa) e não só informativo.
- O `pipeline-cmd.sh:24-45` corta a espera no menor de 900 s e o tempo restante da issue; `end` do `wait-review` já recebe esse orçamento, então `rl_until >= end` fica mais frequente no pipeline.
- Documentação e script em desacordo se o texto do drain/pipeline mudar sem o `gf-build`: o `--check` do `test.sh` quebra.
- A janela estimada de 60 min (`CR_WINDOW_SRC=estimada`) pode ser pessimista; o veredito deve dizer que é estimada (já há `est` em `:197`).
- A cota de API: reduzir as 3 chamadas por rodada (sleeps de 30 s) ajuda, mas só o early-return elimina o gasto no caso do #170.
