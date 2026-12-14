# Research: como o Antigravity lê, invoca e publica skills

Issue: groundfast/groundfast#17 (mapa wayfinder #14). Data: 2026-09-06.
Binário local: `agy 1.1.25` (`~/.local/bin/agy`). Docs oficiais lidas via Firecrawl.
Atualização: groundfast/groundfast#24, 2026-09-24, `agy 1.2.7` — descoberta de skill em print mode reproduzida (§7).
Atualização: T125, 2026-12-13, `agy 1.5.30` — symlink em `.agents/plugins/` não é mais seguido (a skill some do `/skills` e sobra o groundfast global, se houver); `tools/smoke/agy.sh` copia o adaptador para a fixture, e a cópia do workspace vence o plugin global de mesmo nome. Onde este documento diz symlink na fixture, leia cópia.

Legenda: **Fato** = citado em fonte primária ou reproduzido aqui · **Inferência** = dedução a partir de fatos · **Não encontrado** = nenhuma fonte primária responde.

## Resumo executivo

- **Fato.** Skills de workspace vivem em `<ws>/.agents/skills/<nome>/SKILL.md` (com compat para `.agent/`, `_agents/`, `_agent/`); globais em `~/.gemini/config/skills/<nome>/SKILL.md`. A doc do CLI cita também `~/.gemini/antigravity-cli/skills/` para skills globais do `agy` e admite `.md` solto em `.agents/skills/`.
- **Fato.** `plugin.json` **é** manifest real do Antigravity — não é invenção. Schema oficial: `name` (obrigatório, `^[a-zA-Z0-9-_]+$`) e `description` (opcional), `additionalProperties: false`. O `version` do nosso `plugins/agy/plugin.json` está fora do schema; `agy plugin validate ./plugins/agy` passa mesmo assim (`[ok]`, `skills: 1 processed`).
- **Fato.** Frontmatter documentado pelo Antigravity: só `name` e `description`. `disable-model-invocation`, `argument-hint`, `allowed-tools`, `$ARGUMENTS` não aparecem em nenhuma doc nem em strings do binário. **Inferência:** são ignorados (o `disable-model-invocation: true` de `plugins/agy/skills/pipeline/SKILL.md` não bloqueia nada).
- **Fato.** Invocação: skill vira slash command `/<nome>` na TUI; ativação automática pela `description` (progressive disclosure). `--disable-slash-commands` existe no `agy --help` para print mode, o que **implica** expansão de slash também em `-p`.
- **Fato.** Não existe injeção de contexto por script na skill (nada como `` !`cmd` ``). O mecanismo equivalente é o hook `PreInvocation` em `hooks.json` (do workspace, global ou do plugin), que devolve `injectSteps` com `ephemeralMessage`/`userMessage`/`toolCall`.
- **Fato.** Canais de instalação: (1) cópia em `.agents/plugins/<nome>/` ou `~/.gemini/config/plugins/<nome>/` (descoberta automática); (2) `agy plugin install <dir-local>` (estágio em `~/.gemini/antigravity-cli/plugins/<nome>/`); (3) `agy plugin install plugin@marketplace` + `agy plugin link <mp> <target>` (marketplace existe no CLI, sem doc pública encontrada); (4) `agy plugin import [gemini|claude]`; (5) `skills.json`/`plugins.json` apontando para paths arbitrários.
- **Fato.** Headless: `agy -p "<prompt>" --output-format stream-json` emite NDJSON com `init` (lista de tools), `step_update` (`user_input`, `agent_response`, `tool` com `tool_name` e parâmetros, `system_message`) e `result` (`status`, `response`, `usage`, `num_turns`).
- **Fato (reproduzido, #24, `agy 1.2.7`).** Em print mode, skills de workspace só carregam quando o workspace entra por `--add-dir <caminho absoluto>`; o cwd sozinho e `--add-dir .` não bastam. `trustedWorkspaces` não influi. Globais (`~/.gemini/config/skills/`, `~/.gemini/antigravity-cli/skills/`) e `agy plugin install` carregam sem flag. Prova de disparo: a linha `Print mode: expanded slash command "<skill>" (skill)` no `--log-file` e o marcador no `result.response`; o stream-json não tem evento de skill. Detalhes em §7. (Em 1.1.25, o research #17 não reproduziu nenhum caminho.)
- **Fato.** Tools do host relevantes: `ask_question` (múltipla escolha), `invoke_subagent`/`define_subagent`/`manage_subagents`/`send_message`, `ask_permission`/`list_permissions`. Restrição de tools **por skill** não existe; restrição é global (`toolPermission`, `permissions.allow/deny` em `settings.json`) ou por hook `PreToolUse` (`decision: deny`).

## Fontes

| ID | Fonte |
| :-- | :-- |
| D-SK | https://antigravity.google/docs/skills |
| D-PL | https://antigravity.google/docs/plugins |
| D-RW | https://antigravity.google/docs/rules-workflows |
| D-HK | https://antigravity.google/docs/hooks |
| D-CP | https://antigravity.google/docs/cli/plugins |
| D-CF | https://antigravity.google/docs/cli/features |
| D-CR | https://antigravity.google/docs/cli/reference |
| D-CB | https://antigravity.google/docs/cli/best-practices |
| D-CS | https://antigravity.google/docs/cli/sandbox |
| SPEC | https://agentskills.io/specification |
| B-CUST | `~/.gemini/antigravity-cli/builtin/skills/agy-customizations/SKILL.md` + `docs/{skills,plugins,json_configs,rules,hooks}.md` (builtin do agy 1.1.25) |
| B-MIG | `~/.gemini/antigravity-cli/builtin/skills/migrate-workflows/SKILL.md` |
| B-GUIDE | `~/.gemini/antigravity-cli/builtin/skills/antigravity_guide/SKILL.md` + `references/cli.md` |
| CLI | `agy --help`, `agy plugin --help`, `agy plugin validate`, `agy plugin list` (1.1.25) |
| LOCAL | `~/.gemini/config/{config.json,hooks.json,mcp_config.json,projects/}`, `~/.gemini/antigravity-cli/settings.json` (só nomes de chave) |
| SMOKE | runs headless descritos em §7, saídas no scratchpad da sessão |

## 1. Diretórios de skills e relação com rules/workflows

**Fato.**

| Escopo | Path | Fonte |
| :-- | :-- | :-- |
| Workspace | `<ws>/.agents/skills/<skill>/SKILL.md` (default); `.agent/skills` mantido por compat | D-SK "Where skills live" |
| Workspace (roots aceitos) | `.agents/`, `.agent/`, `_agents/`, `_agent/` na raiz do projeto; o agente sobe do cwd até a raiz do repo (pasta com `.git`) | B-CUST "Discovery Locations". Em print mode no 1.2.7 só `.agents/` e `.agent/` carregaram, e só via `--add-dir` absoluto (§7) |
| Global | `~/.gemini/config/skills/<skill>/SKILL.md` | D-SK; B-MIG (target de migração) |
| Global (CLI) | `~/.gemini/antigravity-cli/skills/` — "any markdown skill in this directory is automatically imported as a global slash command" | D-CP "Sharing global skills" |
| Plugin | `plugins/<nome>/skills/<skill>/SKILL.md` dentro de um root de customização | D-PL; B-CUST docs/plugins.md |
| Declarado | qualquer path listado em `skills.json` (`entries[].path`, `inherits[]`, `include_only`, `exclude` regex) em `.agents/` ou `~/.gemini/config/` | B-CUST docs/json_configs.md |
| Builtin | `~/.gemini/antigravity-cli/builtin/skills/` — "mounted by name rather than discovered" | B-CUST; listagem local |

Prioridade em conflito de nome (maior → menor): workspace → declarado em `skills.json`/`plugins.json` do workspace → global `~/.gemini/config/` → builtin → declarado global. (B-CUST "Loading Priority")

**Rules.** `GEMINI.md`/`AGENTS.md` em qualquer diretório (walk-up do cwd até a raiz), e `.agents/rules/*.md`; global em `~/.gemini/GEMINI.md`. Limite de 12.000 caracteres por arquivo. Modos de ativação: Manual (`@` mention), Always On, Model Decision, Glob. Arquivos `GEMINI.md`/`AGENTS.md` soltos não aceitam frontmatter. (D-RW; B-CUST docs/rules.md)

**Workflows.** Deprecados. `.agents/workflows/*.md` e `~/.gemini/config/{global_workflows,workflows}/*.md` (+ `workflows.json`) migram para skills via skill builtin `migrate-workflows`. Skills têm o que workflows tinham mais slash command, descoberta semântica e multi-arquivo. (B-MIG)

**Relação.** Skill = procedimento on-demand (só name+description no contexto até ativar); rule = restrição sempre-on ou por trigger; plugin = bundle de ambos + hooks + MCP. (B-CUST "Quick Reference")

## 2. Manifest e o `plugin.json` atual

**Fato.** `plugin.json` é o marcador obrigatório de plugin. Schema oficial (D-CP):

```json
{ "$schema": "https://antigravity.google/schemas/v1/plugin.json", "name": "my-plugin", "description": "..." }
```

- `name`: string, **obrigatório** no schema (`^[a-zA-Z0-9-_]+$`); D-PL e B-CUST dizem "opcional, default = nome da pasta". Divergência entre docs.
- `description`: opcional.
- `additionalProperties: false` no schema publicado.
- `"disabled": true` no manifest faz o plugin nascer desligado; estado efetivo fica em `config.json` → `plugins.<dir>.enabled` (B-CUST docs/plugins.md). Isso contradiz o `additionalProperties: false` — mais uma divergência doc vs doc.

Layout de plugin: `plugin.json`, `mcp_config.json`, `hooks.json`, `skills/`, `rules/` (D-PL); a doc do CLI adiciona `agents/` (subagentes) (D-CF, D-CP).

**Fato (CLI).** `agy plugin validate ./plugins/agy` → `[ok]`, `skills: 1 processed`, `agents/commands/mcpServers/hooks: skipped (not found)`. O validador reconhece `commands/` e `agents/` — vocabulário de plugin Claude Code — coerente com `agy plugin import claude`.

**Veredito sobre `plugins/agy/plugin.json`.** Tem significado real: `name` e `description` são os campos do schema. `version` não está no schema (e o schema fecha propriedades); o validador não reclamou. **Inferência:** `version` é ignorado. Recomendação: manter `name`+`description`, adicionar `$schema`, decidir se `version` fica (documentação humana) ou sai (conformidade estrita).

## 3. Frontmatter aceito

**Fato.** Antigravity documenta apenas (D-SK "Frontmatter fields"):

| Campo | Obrigatório | Nota |
| :-- | :-- | :-- |
| `name` | não (default = pasta) | lowercase, hífens |
| `description` | sim | o que o agente lê para decidir ativar |

B-CUST docs/skills.md diz `name` **obrigatório**. Divergência menor.

**Fato (SPEC).** agentskills.io define `name` (≤64, obrigatório, = nome da pasta), `description` (≤1024, obrigatório), `license`, `compatibility` (≤500), `metadata` (map string→string), `allowed-tools` (experimental).

**Não encontrado.** Nenhuma doc do Antigravity menciona `license`, `compatibility`, `metadata`, `allowed-tools`, `disable-model-invocation`, `argument-hint`, `$ARGUMENTS`. `strings` no binário `agy` não contém `disable-model-invocation`, `argument-hint`, `allowed-tools` nem `$ARGUMENTS` (contém `.agents/skills`, `skills.json`, `plugins.json`, `import_manifest.json`).

**Inferência.** Campos extras são tolerados (YAML válido) e ignorados. Consequência direta para o adaptador: `disable-model-invocation: true` em `plugins/agy/skills/pipeline/SKILL.md` não impede ativação automática pela description — a proteção tem de vir do texto da `description` e do corpo.

## 4. Invocação

**Fato.**
- Slash: "Skills convert automatically into slash commands inside the TUI (e.g. typing `/refactor-ui`)" (D-CP). `/skills` lista as carregadas (D-CR).
- Automática: o agente vê name+description de todas as skills no início da conversa e lê o `SKILL.md` se julgar relevante; "you can mention a skill by name if you want to ensure it's used" (D-SK "How the agent uses skills").
- Print mode: flag `--disable-slash-commands` = "Disable slash command and skill expansion in print mode" (CLI `agy --help`). **Inferência:** expansão de `/<skill>` também vale em `-p`.

**Não encontrado.** Sintaxe de argumentos (`$ARGUMENTS`, `argument-hint`). No SMOKE, `/gf-smoke banana` chegou ao modelo como texto bruto — mas a skill não tinha sido descoberta (§7), então o teste não separa "sem expansão" de "sem skill".

## 5. Injeção de contexto por script

**Fato.** Não existe. D-SK recomenda scripts em `scripts/` tratados como caixa-preta ("run them with `--help` first"), linkados por path relativo; o agente decide executar (B-CUST docs/skills.md "Executable Helpers").

**Fato — o equivalente:** hook `PreInvocation` (D-HK; B-CUST docs/hooks.md):
- `hooks.json` em `.agents/`, `~/.gemini/config/`, ou `plugins/<nome>/hooks.json`; cwd do comando = pasta do `hooks.json`; stdin JSON (`conversationId`, `workspacePaths`, `invocationNum`, …); stdout `{"injectSteps":[{"ephemeralMessage":"..."}]}` ou `userMessage`/`toolCall`.
- Roda **antes de cada chamada ao modelo**, não só na ativação da skill. Também há `PreToolUse` (`allow|deny|ask|force_ask`, `overwrite` de args), `PostToolUse`, `PostInvocation` (`force_continue`), `Stop` (`continue`). Só `type: command`, síncrono, timeout default 30 s.
- Exemplo real na máquina: `~/.gemini/config/hooks.json` registra `PreInvocation` → `herdr-agent-state.sh session` (LOCAL).

**Inferência para o adaptador.** Bootstrap do `pipeline` no agy = (a) corpo da skill manda rodar `scripts/pipeline-cmd.sh …` explicitamente (já é assim), ou (b) `plugins/agy/hooks.json` com `PreInvocation` que injeta o estado como `ephemeralMessage` — pagando execução a cada turno. (a) é o mais barato; (b) só se o estado precisar chegar antes do primeiro turno.

## 6. Publicação e instalação

**Fato.**
1. Cópia de diretório: `.agents/plugins/<nome>/` ou `_agents/plugins/` (workspace) e `~/.gemini/config/plugins/<nome>/` (global) — descoberta automática (D-PL "Manually Adding Plugins").
2. `agy plugin install /path/to/local/plugin` — estágio em `~/.gemini/antigravity-cli/plugins/<nome>/` + `import_manifest.json` (D-CP, D-CF). `agy plugin list|enable|disable|uninstall|validate [path]`.
3. `agy plugin install plugin@marketplace` e `agy plugin link <mp> <target>` (CLI `agy plugin --help`). **Não encontrado:** doc pública do formato de marketplace do Antigravity.
4. `agy plugin import [gemini|claude]` — importa plugins do Gemini CLI ou do Claude Code (CLI). **Não encontrado:** doc do que exatamente é traduzido (`commands/` → skills?).
5. `plugins.json`/`skills.json` com `entries[].path` (absoluto, `~/`, ou relativo à raiz do repo) e `inherits[]` — jeito documentado de compartilhar via VCS sem copiar (B-CUST docs/json_configs.md).
6. Bundled "Build with Google" via UI Customizations (D-PL) — não se aplica.

**Não testado.** `agy plugin install ./plugins/agy` altera `~/.gemini/antigravity-cli/plugins/` (fora do worktree). `agy plugin list` hoje: "No imported plugins."

## 7. Modo headless e smoke

**Fato (CLI `agy --help`).** `-p/--print "<prompt>"`, `--output-format text|json|stream-json`, `--input-format text|stream-json` (NDJSON por linha, exige `--output-format stream-json`; cada mensagem precisa do campo `event` — formato das mensagens **não encontrado** na doc), `--print-timeout` (default 5m), `--json-schema`, `--dangerously-skip-permissions`, `--mode accept-edits|plan`, `--effort`, `--model`, `--add-dir`, `--continue`/`-c`, `--conversation <id>`, `--disable-slash-commands`, `--sandbox`. Doc: D-CB "Run non-interactive commands (-p)".

**Fato (SMOKE, stream-json).** Eventos observados:
- `{"event":"init","init":{"cwd","permission_mode","tools":[…57 nomes…]}}` — a lista **não** inclui skills nem slash commands.
- `{"event":"step_update","step_update":{"step_type":"user_input"|"agent_response"|"tool"|"system_message","state":"ACTIVE|DONE|ERROR","tool_name","tool_info":{"parameters","output"},"usage"}}`.
- `{"event":"result","result":{"status":"SUCCESS|ERROR","response","error","num_turns","usage"}}`.

**Como saber que a skill disparou (Inferência).** Não há evento dedicado. Sinais: `step_type: tool` com `tool_name: view_file` e `AbsolutePath` terminando em `<skill>/SKILL.md` (D-HK documenta o arg `IsSkillFile` em `view_file`), seguido do `run_command` esperado pelo corpo. Alternativa determinística: corpo da skill manda emitir um marcador (`GF_SMOKE_OK`) e o smoke procura no `result.response`.

**Não reproduzido (5 runs, agy 1.1.25, `toolPermission: always-proceed`).**

| # | Workspace | Skill | Prompt | Resultado |
| :-- | :-- | :-- | :-- | :-- |
| 1 | scratch em `/tmp` (com `git init`) | `.agents/skills/gf-smoke/SKILL.md` | `/gf-smoke banana` | modelo procurou "gf" com 40+ tools; não achou |
| 2 | idem | `.agents/skills/gf-flat.md` | `/gf-flat` | respondeu certo só após achar o arquivo com 30 tools |
| 3 | `<worktree>/.smoke-tmp` (repo aninhado; path sob `trustedWorkspaces`) | SKILL.md | `/gf-smoke banana` | idem #1 |
| 4 | idem | idem | "liste suas skills sem tools" | só `agy-customizations`, `antigravity-guide` |
| 5 | raiz do worktree (`.git` é arquivo) | `.agents/skills/gf-smoke/SKILL.md` | "liste suas skills" | idem #4 |
| 6 | `.smoke-tmp` + `--continue` | SKILL.md | `/gf-smoke banana` | idem #1 |

`cli.log` mostra `Initializing CLI store manager for workspace <cwd>` e `Reloading system slash commands and skills`, sem contagem nem erro. `settings.json` tem `trustedWorkspaces` com 3 paths exatos (`~`, `~/projects/groundfast`, outro).

**Hipóteses (Inferência), em ordem:**
1. Gate de trust por **match exato** de `trustedWorkspaces` — nenhum dos 3 cwds testados é entrada exata. Teste que decide: rodar de `~/projects/groundfast` com `.agents/skills/gf-smoke/` lá (fora do escopo deste worktree).
2. A CLI só carrega skills globais de `~/.gemini/antigravity-cli/skills/` e `~/.gemini/config/skills/` e ignora `.agents/skills` em print mode. Teste: copiar `gf-smoke` para `~/.gemini/config/skills/` (altera a máquina; não feito).
3. Corrida: reload de skills ocorre ~7 ms antes do envio do prompt (log run #1). Enfraquecida pelo run #6 (`--continue`).

### Reprodução #24 (`agy 1.2.7`, 2026-09-24)

**Fato (CHANGELOG `agy changelog`, 1.1.12).** `agy -p "/skills" --output-format json` responde sem turno de agente, sem cota e sem conversa: `command.data.skills[]` com `name`, `path`, `builtin`, `model_invocable`. É o teste de descoberta determinístico; o turno de agente só confirma o disparo.

**Fato (reproduzido).** Skill de teste `gf-smoke` (corpo: responder `GF_SMOKE_OK <argumentos>` sem tools). Cada linha é um `/skills` no cwd indicado; "não builtin" é o que apareceu além das 6 builtin.

| cwd | Flag | Onde está a skill | Não builtin |
| :-- | :-- | :-- | :-- |
| `~/projects/groundfast` (trusted exato) | — | `.agents/skills/gf-smoke/` | nenhuma (nem a `typesafe-ai` versionada) |
| scratch com `git init` (fora de `trustedWorkspaces`) | — | `.agents/`, `_agents/`, `.agent/`, `_agent/` | nenhuma |
| scratch | `--add-dir .` | idem | nenhuma |
| scratch | `--add-dir <scratch absoluto>` | idem | só `.agents/` e `.agent/` |
| repo trusted | `--add-dir .` | `.agents/skills/gf-smoke/` | nenhuma |
| repo, `/tmp` ou `repo/tools` | `--add-dir <repo absoluto>` | idem | `gf-smoke`, `typesafe-ai` |
| repo | — | `~/.gemini/config/skills/` ou `~/.gemini/antigravity-cli/skills/` | a skill global |
| `/tmp` | — | `agy plugin install ./plugins/agy` | as 10 como `groundfast:<skill>` |
| scratch | `--add-dir <scratch absoluto>` | symlink `.agents/plugins/groundfast` → `plugins/agy` | as 10 como `groundfast:<skill>`, com `path` dentro do symlink |

Turno real, cwd no repo:
- Sem flag: o modelo caçou "gf-smoke" com `find`/`grep` em `~/.gemini`; nenhuma linha `expanded slash command` no log. Run interrompido.
- Com `--add-dir <repo absoluto>`: `result.status SUCCESS`, `response "GF_SMOKE_OK banana"`, `num_turns 1`, **zero** steps `tool`. O log tem `printmode.go … Print mode: expanded slash command "gf-smoke" (skill)`.

**Conclusões.**
- Hipótese 1 (trust) **descartada**: path trusted exato sem `--add-dir` falha; scratch não trusted com `--add-dir` carrega.
- Hipótese 2 **em parte**: globais carregam em print mode, mas `.agents/skills` também carrega quando o workspace chega por `--add-dir` absoluto. O log do run sem flag já mostrava `workspaceDirs=[<cwd>]` — o cwd vira workspace, só não é varrido atrás de customizações. **Inferência:** bug ou comportamento não documentado do print mode; a doc não fala nisso.
- Hipótese 3 (corrida) **descartada**: com `--add-dir` a expansão acontece no primeiro turno.
- `_agents/` e `_agent/`, que a B-CUST lista, não carregaram no 1.2.7.
- `/<skill>` em print mode **expande o corpo direto no prompt**: não há `view_file` do `SKILL.md`. O sinal do §7 anterior (`view_file` com `IsSkillFile`) não vale para slash; vale o log e o marcador.
- `agy plugin install <dir>` **copia** para `~/.gemini/config/plugins/<nome>/` (diretório comum, não symlink); `agy plugin uninstall <nome>` remove. Uma cópia instalada não prova "esta cópia": para o smoke, copie o adaptador para `.agents/plugins/` da fixture e confira com `diff -r` (até o 1.2.7 valia o symlink; o 1.5.30 não o segue).

**`trustedWorkspaces`.** Não gateia descoberta de skill em print mode; nada a fazer com ele para o smoke.

**Receita para o smoke da #67 (Inferência a partir dos fatos acima).** Fixture git temporária com `.agents/plugins/groundfast` → symlink para `plugins/agy` desta cópia. Rode de dentro dela `agy -p "/groundfast:pr" --add-dir "$FIXTURE" --output-format stream-json --log-file "$LOG"`. Critérios:
- `/skills` com o mesmo `--add-dir` lista `groundfast:pr` com `path` sob `$FIXTURE/.agents/plugins/groundfast/`.
- O log tem `expanded slash command "groundfast:pr" (skill)`.
- O primeiro `run_command` do stream é o bootstrap, com `Cwd` na fixture.

Nada é instalado na máquina.

**Fato (#67, `agy 1.2.10`, `tools/smoke/agy.sh`).** O `run_command` do bootstrap sai só com `CommandLine`, sem `Cwd`, e roda no diretório do chamador: a saída traz a `Branch:` da fixture. O caminho varia entre corridas (absoluto pelo symlink ou `bash .agents/plugins/groundfast/...` relativo à fixture), e os dois contam como esta cópia. A suspeita do cwd herdada do Cursor fica **descartada** para o agy, e o preâmbulo não muda. O stream não traz exit code, e `Cwd` só aparece quando o modelo o passa; o smoke prova o cwd pela `Branch:` e a conclusão pela última linha do `pre-pr-state`.

## 8. Tools do host

**Fato (D-HK "Supported Tools" + `init.tools` do SMOKE).**
- Pergunta ao usuário: `ask_question` (`questions[]{question, options, is_multi_select}`) — múltipla escolha, casa com o contrato do usuário. Também `ask_permission` / `ask_custom_permission` / `list_permissions`.
- Subagentes: `invoke_subagent` (`Subagents[]{Prompt, Role, TypeName, Workspace}`), `define_subagent` (`name, description, system_prompt, enable_mcp_tools, enable_write_tools, enable_subagent_tools`), `manage_subagents`, `send_message`, `browser_subagent`. "The main agent decides what tools and permissions subagents get" (D-CF). Plugins podem trazer `agents/` (D-CP) — **não encontrado** o formato desses arquivos.
- Execução: `run_command` (`CommandLine, Cwd, WaitMsBeforeAsync, RunPersistent`), `manage_task`, `schedule`, `command_status`, `send_command_input`.
- Arquivos: `view_file` (`IsSkillFile`), `write_to_file`, `replace_file_content`, `multi_replace_file_content`, `sed_file`, `list_dir`, `find_by_name`, `grep_search`.
- Web/MCP: `search_web`, `read_url_content`, `call_mcp_tool`, `list_resources`, `read_resource`; browser `browser_*`, `open_browser_url`, `capture_browser_screenshot`.

**Restrição de tools por skill: Não encontrado.** O que existe: `toolPermission` global (`request-review|proceed-in-sandbox|always-proceed|strict`), `permissions.allow/deny` com `command(...)`, `unsandboxed(...)`, `read_file`, `write_file`, `read_url` em `settings.json` (D-CR, D-CS, D-CF), `--sandbox`/`enableTerminalSandbox` (nsjail no Linux), e hook `PreToolUse` com `decision: deny` por regex de tool (D-HK). Para o adaptador, o "só pelo dispatcher" do `pipeline` fica no texto ou num `hooks.json` do plugin com `PreToolUse` em `run_command` que nega tudo que não começa por `scripts/pipeline-cmd.sh`.

## Implicações para `plugins/agy/` (Inferência)

- Manter `plugin.json` com `name`+`description`; adicionar `$schema`; `version` é ruído para o Antigravity.
- Remover ou não confiar em `disable-model-invocation`/`argument-hint` no `SKILL.md`; colocar a guarda na `description` ("só quando o usuário digitar /pipeline").
- Instalação de dev: `agy plugin install ./plugins/agy` (cópia em `~/.gemini/config/plugins/groundfast/`, testado no #24) ou symlink `.agents/plugins/groundfast` → `plugins/agy` com `--add-dir` absoluto (testado no #24). `plugins.json` não foi testado.
- Smoke: receita no fim do §7 — `/groundfast:pr` com `--add-dir` absoluto; o sinal de disparo é o log `expanded slash command`, não `view_file`.

## Não encontrado (consolidado)

1. Sintaxe de argumentos em slash de skill (`$ARGUMENTS`, `argument-hint`) — sem doc, sem string no binário.
2. Suporte a `allowed-tools`, `license`, `compatibility`, `metadata` do SPEC — sem menção.
3. Formato das mensagens NDJSON de `--input-format stream-json` (só se sabe que exige campo `event`).
4. Formato de marketplace (`plugin@marketplace`, `agy plugin link`).
5. O que `agy plugin import claude` traduz (commands → skills?).
6. Formato dos arquivos em `plugins/<nome>/agents/`.
7. Evento explícito de "skill ativada" no stream-json (confirmado ausente no 1.2.7; o sinal está no `--log-file`).
8. Doc de por que o print mode só varre o workspace vindo de `--add-dir` absoluto (§7, reprodução #24).

## Próxima ação física

#67 entregou `tools/smoke/agy.sh` e descartou a suspeita do cwd (fim do §7). Rode o smoke após mudar `plugins/agy/host.md` ou o corpo do `pr`.
