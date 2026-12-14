# Delta por host da skill `blueprint`: fan-out e disparo pelo modelo (Pi, Codex, Cursor, Antigravity)

Data: 2026-10-21. Ticket: groundfast/groundfast#198. Método: docs oficiais lidas hoje (Firecrawl, `maxAge: 0`), `--help`/`features list` locais (só leitura), snapshots de `docs/research/` e código do repo. Rótulos: **Fato** = lido na fonte citada; **Inferência** = conclusão minha; **Não encontrado** = procurado e ausente.

Premissa do ticket: `blueprint` investiga um repo com 1 agente read-only por camada (runtime, assembly, flows), ~300k tokens/execução (~100k e 1–2,5 min por agente). Sem fan-out, as 3 camadas rodam em sequência na sessão. Se o MODELO dispara a skill, ela pergunta antes, citando o custo.

## Resumo

| | Claude Code (ref.) | Pi | Codex | Cursor | Antigravity (`agy`) |
| :-- | :-- | :-- | :-- | :-- | :-- |
| Subagente paralelo nativo | sim, tool `Agent` | **não nativo**; só via extensão de terceiros (`subagent`) | sim, `multi_agent` estável | sim, `Task`, várias chamadas numa mensagem | sim, `invoke_subagent` |
| Como pedir | `Agent` ×3 numa mensagem | tool `subagent` (extensão) | pedir em texto; skill/AGENTS.md pode pedir | pedir em texto; `/nome` de subagente | pedir; `Subagents[]` aceita lista |
| Concorrência | 3 por política do kit | 4 por padrão (extensão, configurável) | `agents.max_concurrent_threads_per_session`, default "Codex escolhe" | não documentada | não documentada |
| Profundidade | 1 (casa) | não documentada | não documentada | 2 níveis (subagente não aninha mais) | "nesting limits" sem número |
| Só-leitura garantido | não (prompt) | não (`Explore` tem `bash`) | **não**: herda sandbox do pai | sim, `readonly: true` em arquivo de agente custom | parcial: `tools:` em agente custom; pai define o resto |
| Distingue modelo vs usuário | não observável; `disable-model-invocation` | não observável pela skill; `disable-model-invocation`; header da extensão (inferência) | não observável; `allow_implicit_invocation: false` | não observável; `disable-model-invocation` | **não** (nenhum flag) |
| Freio neutro | `invocation: user` | `invocation: user` | `openai.yaml` + perguntar | `invocation: user` | perguntar sempre + guarda na description |
| Linhas em `host.md` hoje / sobram | 10 / 0 | 8 / 2 | 8 / 2 | 8 / 2 | 8 / 2 |

Conclusão curta: o freio do disparo é 90% mecanismo de host já existente (`metadata.invocation: user` do `gf-build`) e 10% regra neutra no corpo da skill; o fan-out cabe em 1–2 linhas por host, mas **read-only só é garantia de prompt** em Pi, Codex e Claude.

## Claude Code (referência)

- **Fato** (local): `host.md` já libera "até 3 `Agent` numa mensagem" para análise read-only, com `scripts/mem-avail.sh` ≥ 2000 MiB, senão "você é o executor". `plugins/claude/host.md:10`.
- **Fato** (local, snapshot; não reconfirmado na web nesta rodada, a consulta ao doc oficial falhou): `disable-model-invocation: true` → só o usuário invoca, description fora do contexto, bloqueia preload em subagente. `docs/research/agent-skills-spec.md:35`.
- **Fato** (código): o `gf-build` emite `disable-model-invocation: true` em `claude`, `pi` e `cursor` quando `metadata.invocation == "user"`. `tools/build-adapters/src/canonical.rs:362-370`. Já em uso: `plugins/{claude,pi,cursor}/skills/pipeline/SKILL.md:8`.
- **Inferência**: Claude não expõe à skill se foi o modelo ou o usuário; o mecanismo é impedir o disparo do modelo, não detectá-lo.
- **Sem mudança em `host.md`**: a linha 10 já cobre `blueprint` ("análise read-only", ≤ 3 `Agent`).

## Pi

### Fan-out
- **Fato**: o Pi não tem subagente nativo. "pi does not have a dedicated sub-agent tool"; para criar um, peça ao Pi rodar a si mesmo por bash, ou use extensão. https://mariozechner.at/posts/2025-11-30-pi-coding-agent/ (autor do Pi); https://pi.dev/ ("No sub-agents").
- **Fato**: no ambiente de teste há `npm:@gotgenes/pi-subagents@21.8.1` instalado (`pi list`). Ele registra a tool `subagent({subagent_type, prompt, description, run_in_background, ...})`, agentes em processo, fila automática com limite de concorrência padrão 4. `~/.pi/agent/npm/node_modules/@gotgenes/pi-subagents/README.md:18-19,51-60,116-130`.
- **Fato**: tipos padrão `Explore` e `Plan` são descritos como read-only mas têm `read, bash, grep, find, ls`. Mesmo arquivo `docs/configuration.md:10-14`. **Inferência**: com `bash`, read-only é contrato de prompt, igual ao Claude (`CHANGELOG.md:347`).
- **Fato**: o `host.md` do Pi já diz "Só no Pi TUI, com MemAvailable ≥ 2000 MiB, análise read-only pode usar até 3 subagentes in-process… Subagente só lê: não edita e não abre outro". `plugins/pi/host.md:7`.
- **Não encontrado**: limite de profundidade da extensão; documentação do `max_depth`. **Risco**: a tool `subagent` não é do Pi; num Pi sem a extensão o fan-out some e o fallback sequencial tem de ser o caminho padrão (já é, `host.md:7` "caso contrário, tudo em sequência").

### Disparo pelo modelo vs usuário
- **Fato**: o modelo vê `<available_skills>` no system prompt e carrega a skill lendo `SKILL.md`; `/skill:nome` força; `disable-model-invocation: true` esconde a skill do modelo (só `=== true`). https://raw.githubusercontent.com/badlogic/pi-mono/main/packages/coding-agent/docs/skills.md §"Understand how skills load".
- **Fato**: a extensão do repo registra `/<skill>` por comando e envia `# Groundfast: <skill>\n\nArgumentos: …` como mensagem do usuário (`pi.sendUserMessage`). `plugins/pi/extensions/index.ts:218,367,406`.
- **Inferência**: quando o usuário digita `/blueprint`, a mensagem que a skill vê abre com `# Groundfast: blueprint`; quando o modelo dispara, ele só lê o `SKILL.md` e esse cabeçalho não existe. É um sinal observável no contexto, mas frágil (depende de a extensão estar carregada e de nenhum outro caminho emitir o mesmo cabeçalho). Não usar como único freio.
- **Freio**: `metadata.invocation: user` → `disable-model-invocation: true` no Pi (`canonical.rs:362-370`).

## Codex (OpenAI Codex CLI)

### Fan-out
- **Fato**: subagentes habilitados por padrão; "Codex delegates when you ask directly or when applicable `AGENTS.md` or skill instructions request it". https://developers.openai.com/codex/subagents (redireciona a https://learn.chatgpt.com/docs/agent-configuration/subagents) §Availability, §Orchestration.
- **Fato**: pede-se em texto ("spawn one agent per point, wait for all of them, and summarize"). Mesma página, §Triggering. Built-ins: `default`, `worker`, `explorer` (read-heavy). `/subagents` no CLI.
- **Fato**: limite: `agents.max_concurrent_threads_per_session` ("When unset, Codex chooses the default"). `agents.max_threads` é alias legado. Mesma página §Global settings; https://learn.chatgpt.com/docs/config-file/config-reference. **Não encontrado**: `max_depth` e valor do default.
- **Fato**: "Subagents inherit your current sandbox policy… Custom agent instructions can ask an agent to avoid edits, but they don't create a separate read-only sandbox." Mesma página §Approvals. **Atenção, drift**: o snapshot local lista `sandbox_mode` como campo do agente custom (`docs/research/codex-skills.md:30`); a doc de hoje diz que `sandbox_mode` no arquivo do agente **não** sobrescreve o pai.
- **Fato**: `codex features list` local: `multi_agent stable true`, `multi_agent_v2 stable false`. (verificado hoje)
- **Fato**: o `host.md` atual manda tudo em sequência: "faça as lentes de review em sequência". `plugins/codex/host.md:7`.
- **Inferência**: o custo de ~300k tokens é o mesmo; em Codex o ganho do fan-out é tempo e contexto isolado. Como read-only não é garantido, valem as mesmas salvaguardas do Claude (contrato do revisor no prompt, `skills/pr/references/review-fanout.md`).

### Disparo pelo modelo vs usuário
- **Fato**: dois modos: explícito (`$skill` ou `/skills`) e implícito (por `description`). https://developers.openai.com/codex/skills §"How ChatGPT and Codex use skills".
- **Fato**: `agents/openai.yaml` → `policy.allow_implicit_invocation: false` impede o disparo implícito; `$skill` continua funcionando. Mesma página §Optional metadata.
- **Fato** (local, teste): `disable-model-invocation` do frontmatter é ignorado pelo loader; o validador de plugin exige `false`. `docs/research/codex-skills.md:26,90`.
- **Não encontrado**: variável ou marca que diga à skill se o disparo foi implícito ou explícito. **Inferência**: o `host.md` do Codex já define comandos como `$groundfast:<skill>`; o texto do usuário é a única pista e a skill não a lê de forma confiável.
- **Freio**: `agents/openai.yaml` com `allow_implicit_invocation: false` na skill `blueprint` (Fato do doc; o `gf-build` já emite esse arquivo a partir de `metadata.invocation: user`: `tools/build-adapters/src/main.rs:80`, `canonical.rs:438`, ex. `plugins/codex/skills/ship/agents/openai.yaml:5`) mais a regra neutra "perguntar".

## Cursor

### Fan-out
- **Fato**: subagentes em editor, CLI e Cloud; "Agent sends multiple Task tool calls in a single message, so subagents run simultaneously"; foreground/background; contexto limpo; cada subagente consome tokens independentes. https://cursor.com/docs/subagents.md §Parallel execution, §How subagents work, §Performance and cost.
- **Fato**: built-in `Explore` ("uses a faster model to run many parallel searches"). Mesma página §Built-in subagents.
- **Fato**: `readonly: true` no frontmatter de agente custom ("no file edits, no state-changing shell commands") em `.cursor/agents/*.md`, `.claude/agents/`, `.codex/agents/`. Mesma página §Configuration fields. **Inferência**: dá read-only real, mas exige arquivo de agente que o plugin Cursor teria de entregar; **Não encontrado** se plugin Cursor distribui `agents/` (não li `cursor.com/docs/plugins.md`).
- **Fato**: aninhamento: "a subagent launched by another subagent can't launch further ones" (2 níveis abaixo da sessão: subagente e o filho dele). Mesma página §FAQ. Concorrência máxima: **Não encontrado**.
- **Fato**: o `host.md` atual manda em sequência. `plugins/cursor/host.md:7`.

### Disparo pelo modelo vs usuário
- **Fato**: o agente vê name+description e decide; `/nome` anexa a skill a uma mensagem; `disable-model-invocation: true` → só `/skill-name`. https://cursor.com/docs/skills.md §How skills work, §Disabling automatic invocation.
- **Fato** (smoke local, `agent -p`): `/gf-smoke` injeta o corpo sem `readToolCall`; com `disable-model-invocation: true`, linguagem natural não injeta a skill, o agente só a achou vasculhando o disco. `docs/research/cursor-skills.md:67-71`.
- **Inferência**: diferença observável existe só de fora (injeção vs leitura de arquivo), não como variável para a skill. Nota: o modelo ainda pode ler o `SKILL.md` do disco mesmo com a flag (smoke 2): a flag não é barreira dura.
- **Freio**: `metadata.invocation: user` → flag (`canonical.rs:362-370`) + regra neutra de perguntar para cobrir o caso de o modelo achar o `SKILL.md` no disco.

## Antigravity (`agy`)

### Fan-out
- **Fato**: o pai chama `invoke_subagent`, "A parent agent can invoke multiple subagents concurrently"; subagente começa limpo, roda em segundo plano, estados running/idle/killed; workspace `inherit`, `branch` (worktree) ou `share`. https://antigravity.google/docs/subagents/ §Invoking subagents, §Lifecycle.
- **Fato** (local): `invoke_subagent` recebe `Subagents[]{Prompt, Role, TypeName, Workspace}`, ou seja, vários numa chamada. `docs/research/antigravity-skills.md:206`.
- **Fato**: built-ins `research` ("codebase research, file navigation, and structural exploration"), `browser`, `self`. Mesma página §Built-in subagents.
- **Fato**: agente custom em `.agents/agents/<n>.md` ou `plugins/<plugin>/agents/` com `tools: [...]` (lista explícita), `subagent: true`, `model: inherit|flash|pro`. §Frontmatter. **Inferência**: `tools:` sem `replace_file_content`/`write_to_file` dá read-only real; **Fato** de risco: nome de tool errado "may cause the subagent process to hang".
- **Fato**: subagentes herdam escopos de leitura/escrita, prefixos de terminal e sandbox do pai; "Inter-agent communication and nesting limits" tem título, mas a seção não traz número. **Não encontrado**: limite de concorrência e profundidade.
- **Não verificado**: um relato (Reddit, secundário) diz que subagentes custom exigem plano Ultra; tratar como risco, não como fato. https://www.reddit.com/r/GeminiCLI/comments/1tmcu0t/
- **Fato**: `host.md` atual manda em sequência. `plugins/agy/host.md:7`.

### Disparo pelo modelo vs usuário
- **Fato**: o agente vê nome+descrição, "You don't need to explicitly tell the agent to use a skill — it decides based on context"; no CLI toda skill vira slash `/<nome>`. Frontmatter documentado: só `name` e `description`. https://antigravity.google/docs/skills/ §Frontmatter fields, §Slash command conversion.
- **Fato** (local): nenhum flag de invocação; `disable-model-invocation` não está nas docs nem nas strings do binário; a proteção tem de vir do texto da `description`. `docs/research/antigravity-skills.md:13,96-98,216`. O único sinal é o log `Print mode: expanded slash command` (mesmo doc, §7), fora do alcance da skill.
- **Freio**: não há mecanismo de host. Resta (a) cláusula na `description`, que o `gf-build` já prefixa a partir de `metadata.invocation: user` ("Use somente quando o usuário pedir /<nome> explicitamente.", `tools/build-adapters/src/canonical.rs:378`), e (b) a pergunta neutra.

## Freio neutro (vale para os 4 hosts)

Nenhum host entrega à skill um sinal confiável de "fui disparada pelo modelo". Duas camadas, na ordem:

1. **Mecanismo de host, onde existe** (Fato): Claude/Pi/Cursor via `metadata.invocation: user` (já no `gf-build`); Codex via `openai.yaml`; Antigravity sem flag, só `description`.
2. **Regra no corpo neutro de `skills/blueprint/SKILL.md`** (Inferência, recomendada): "Antes de tocar o repo, pergunte uma vez, com o custo (~300k tokens, 3 agentes de ~100k, 1–2,5 min), salvo se os argumentos da invocação trazem `--sim`." Custo para quem digitou o comando: uma pergunta; custo de não ter: 300k tokens gastos sem consentimento. A exceção por argumento explícito é neutra (cada `host.md` já define "argumentos da invocação").

Esta regra mora no corpo (host-neutro), **não** em `host.md`: o `gf-build` rejeita só `$ARGUMENTS`, `${CLAUDE_*}` e `` !` `` no corpo, e "argumentos da invocação" é prosa neutra permitida (`AGENTS.md`, regras do kit).

## Proposta de linhas por `host.md` (teto: 10 linhas por arquivo)

Todas substituem ou estendem a linha 7 (a de execução/fan-out); nenhuma toca o resto. O gate de memória segue o padrão já usado (`scripts/mem-avail.sh`), e o contrato do subagente (read-only por prompt, não abre outro) já está em `skills/pr/references/review-fanout.md`.

**Claude** (10/10): nenhuma mudança. A linha 10 já cobre `blueprint` (análise read-only, ≤ 3 `Agent`, gate de memória).

**Pi** (8 → 8): editar a linha 7, acrescentar `blueprint` à lista e o nome da tool:

```
Execute nesta sessão. Só no Pi TUI, com MemAvailable ≥ 2000 MiB e a tool `subagent` presente, análise read-only pode usar até 3 subagentes in-process — revisão por lente, cobertura interna (`references/coverage.md`, uma lente por subagente), triagem de threads por arquivo, diagnóstico de CI vermelho, verificação de fix e as 3 camadas do `blueprint`; caso contrário, tudo em sequência nesta sessão. Subagente só lê: não edita e não abre outro. Nada de `bg_delegate` nem de outro terminal.
```

**Codex** (8 → 9): trocar a linha 7 por duas:

```
Execute nesta sessão. Fan-out só no `blueprint`, e só com `scripts/mem-avail.sh` ≥ 2000: peça em texto "um agente por camada, espere os três" (até 3, nenhum abre outro); eles herdam o sandbox da sessão, então read-only é contrato do prompt, não do host. O resto, em sequência.
Esperas longas: rode o comando e aguarde; sem mecanismo de segundo plano.
```

**Cursor** (8 → 9):

```
Execute nesta sessão. Fan-out só no `blueprint`, e só com `scripts/mem-avail.sh` ≥ 2000: três subagentes `explore` na mesma mensagem (um por camada, nenhum abre outro); read-only é contrato do prompt (o `readonly: true` exige arquivo em `.cursor/agents/`). O resto, em sequência.
Esperas longas: rode o comando e aguarde; sem mecanismo de segundo plano.
```

**Antigravity** (8 → 9):

```
Execute nesta sessão. Fan-out só no `blueprint`, e só com `scripts/mem-avail.sh` ≥ 2000: um `invoke_subagent` com 3 entradas em `Subagents[]` (role `research`, uma camada cada, nenhum abre outro); read-only é contrato do prompt. O resto, em sequência.
Esperas longas: rode o comando e aguarde; sem mecanismo de segundo plano.
```

Sobram 1 linha (Codex, Cursor, Antigravity) e 2 (Pi). Alternativa mais barata (0 linhas novas): manter Codex/Cursor/Antigravity sequenciais, como hoje, e liberar fan-out só quando houver medição de ganho. **Inferência**: para um ticket de ~300k tokens, o sequencial custa o mesmo em tokens (as 3 camadas leem o mesmo) e só perde tempo e isolamento de contexto.

### Mudanças fora de `host.md` que a proposta pressupõe
- `skills/blueprint/SKILL.md`: `metadata.invocation: user` e a regra de pergunta com custo.
- Codex: `agents/openai.yaml` com `allow_implicit_invocation: false` (já emitido pelo `gf-build` a partir de `invocation: user`).
- Antigravity: cláusula na `description` (já prefixada pelo `gf-build` a partir de `invocation: user`; não escrever à mão).

## Resposta ao ticket

- **Fan-out**: Claude (já), Codex, Cursor e Antigravity rodam subagentes paralelos nativos (`multi_agent`, `Task` numa mensagem, `invoke_subagent` com `Subagents[]`); o Pi só tem fan-out com a extensão de terceiros `subagent` (padrão 4 em paralelo), sem ela cai em sequência. Em nenhum host o read-only é garantido por host sem arquivo de agente custom (Cursor `readonly: true`, Antigravity `tools:`): em Pi, Codex e Claude é contrato de prompt. Limites de concorrência/profundidade só são documentados em Pi (4), Codex (config, default não publicado) e Cursor (2 níveis).
- **Disparo**: nenhum host entrega à skill um sinal confiável de "modelo vs usuário". Freio por host: `metadata.invocation: user` (Claude, Pi, Cursor, já no `gf-build`), `allow_implicit_invocation: false` (Codex), só `description` (Antigravity). Freio neutro que cobre os quatro: o corpo pergunta uma vez citando o custo, salvo argumento explícito `--sim`.
- **host.md**: Claude sem mudança (10/10); Pi troca 1 linha (8/10); Codex, Cursor e Antigravity ganham 1 linha cada (9/10), com texto na seção acima.

## Fontes

- Codex: https://developers.openai.com/codex/subagents · https://developers.openai.com/codex/skills · https://learn.chatgpt.com/docs/config-file/config-reference
- Cursor: https://cursor.com/docs/subagents.md · https://cursor.com/docs/skills.md
- Antigravity: https://antigravity.google/docs/subagents/ · https://antigravity.google/docs/skills/
- Pi: https://raw.githubusercontent.com/badlogic/pi-mono/main/packages/coding-agent/docs/skills.md · https://mariozechner.at/posts/2025-11-30-pi-coding-agent/ · https://pi.dev/ · README e `docs/configuration.md` de `@gotgenes/pi-subagents` (instalado localmente)
- Locais: `plugins/{claude,pi,codex,cursor,agy}/host.md`, `plugins/pi/extensions/index.ts`, `tools/build-adapters/src/canonical.rs:362-370`, `docs/research/{codex,cursor,antigravity}-skills.md`, `docs/research/agent-skills-spec.md`, `skills/pr/references/review-fanout.md`, `CHANGELOG.md:347`
