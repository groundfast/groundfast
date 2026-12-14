# Research: como o Cursor (CLI e IDE) lê Agent Skills

- Issue: groundfast/groundfast#16 (mapa wayfinder #14)
- Data: 2026-09-06
- Método: docs oficiais (cursor.com/docs, variante `.md`) via Firecrawl; spec agentskills.io; estado local em `~/.cursor/`; `agent --help` (2026.09.02-c22c1a3); 4 smokes headless com skill de teste em `.cursor/skills/`.
- Marcação: **Fato** (fonte citada) · **Inferência** (dedução minha) · **Não encontrado** (procurei e não há fonte).
- Atualização: T125, 2026-12-13 — o `agent` passou a ser o CLI do Grok Build (`grok 2.0.15`): `--plugin-dir` só carrega hooks, não há `--workspace` (é `--cwd`), e o headless recusa shell sem `--allow`. O smoke atual (`tools/smoke/cursor.sh`) copia o adaptador para `.grok/plugins/groundfast` da fixture, habilita em `.grok/config.toml` e roda `agent -p --trust --cwd <dir> --allow Bash --output-format stream-json "/groundfast:pr"`. As linhas abaixo descrevem o runtime de 2026-09.

## Resumo executivo

**Um alvo.** CLI (`cursor-agent`/`agent`) e IDE leem os mesmos diretórios, o mesmo `SKILL.md` e o mesmo frontmatter; o que difere é a superfície de instalação/UI, não o mecanismo de skill. Para o adaptador Groundfast:

- Alvo de escrita: `.cursor/skills/<nome>/SKILL.md` (projeto) ou `~/.cursor/skills/<nome>/` (usuário). `.agents/skills/` e `.claude/skills/` também são lidos.
- Frontmatter: `name` + `description` (spec agentskills.io, `description` ≤ 1024 chars) mais extensões Cursor `disable-model-invocation`, `paths`, `user-invocable`, `icon`, `color`, `metadata`.
- Invocação: `/nome args` (funciona em `-p`), automática por description, `$ARGUMENTS` substituído no corpo (verificado por smoke, não documentado).
- Não existe `` !`cmd` ``; o bootstrap vai por hook `sessionStart` → `additional_context` (verificado headless) ou por instrução "rode `scripts/x.sh` primeiro".
- Distribuição: copiar diretório, plugin local (`~/.cursor/plugins/local`, `--plugin-dir`), marketplace por git URL (`agent plugin marketplace add`), ou marketplace oficial com review manual.
- Smoke: `agent -p --trust --workspace <dir> --output-format stream-json "/nome"`; a skill disparou quando o `result` obedece o corpo sem `readToolCall` do `SKILL.md`.

## 1. Diretórios de skills e relação com rules e commands

**Fato** — Diretórios carregados automaticamente: `.agents/skills/`, `.cursor/skills/` (projeto), `~/.agents/skills/`, `~/.cursor/skills/` (usuário). Compatibilidade: `.claude/skills/`, `.codex/skills/`, `~/.claude/skills/`, `~/.codex/skills/`. Fonte: https://cursor.com/docs/skills.md §Skill directories.

**Fato** — Subdiretórios são varridos recursivamente (categoria é só organização; identidade = pasta que contém `SKILL.md`). `.cursor/skills/` em subpastas do repo também é descoberto e fica escopado aos arquivos daquela subpasta (monorepo). Fonte: skills.md §Nested skill directories. Varredura pula dot-directories ocultas e segue symlinks. Fonte: https://cursor.com/docs/cli/changelog.md (Aug 11 e Jun 22, 2026).

**Fato** — `~/.cursor/skills-cursor/` é reservado às skills built-in gerenciadas pelo Cursor (`.sync-manifest.json` local mostra 25 skills sincronizadas). Fonte: `~/.cursor/skills-cursor/`, `~/.cursor/skills-cursor/create-skill/SKILL.md` ("Never create skills in ~/.cursor/skills-cursor/").

**Fato** — Rules (`.cursor/rules/*.mdc`, frontmatter `description`/`globs`/`alwaysApply`) continuam existindo como sistema separado; `AGENTS.md`/`CLAUDE.md` na raiz são lidos como rules. Fonte: https://cursor.com/docs/rules.md; https://cursor.com/docs/cli/using.md §Rules.

**Fato** — Commands (`.cursor/commands/*.md`, `~/.cursor/commands/*.md`) são o formato legado de slash; a skill built-in `/migrate-to-skills` converte rules "Apply Intelligently" e commands para `SKILL.md` com `disable-model-invocation: true`. Fonte: skills.md §Migrating rules and commands to skills; `~/.cursor/skills-cursor/migrate-to-skills/SKILL.md`. A página `docs/commands` não existe mais (404 em https://cursor.com/docs/commands.md); commands só aparecem como componente de plugin (`commands/*.md`, frontmatter `name`/`description`). Fonte: https://cursor.com/docs/reference/plugins.md §Commands format.

**Inferência** — Skill é o superset: rule "Apply Intelligently" ≈ skill sem `disable-model-invocation`; command ≈ skill com `disable-model-invocation: true`. Para o adaptador, escrever só skills cobre os dois casos.

## 2. CLI e IDE: um alvo ou dois?

**Fato** — "Skills load in interactive, headless, and editor-integration modes; `/skill-name` invocations work in `-p` print mode." Fonte: cli/changelog.md (May 7, 2026). "Nested rules and skills ... discovered everywhere, matching the IDE." (May 14, 2026). A página skills.md é única, sem seção por host.

**Fato** — CLI lê `.cursor/rules`, `AGENTS.md`, `CLAUDE.md` e o mesmo `mcp.json` do editor. Fonte: cli/using.md §Rules, §MCP.

**Fato (smoke)** — Skill em `.cursor/skills/gf-smoke/` disparou em `agent -p` sem nenhuma configuração extra (smoke 1, abaixo).

**Diferenças concretas (Fato):**

| Aspecto | IDE | CLI |
| :-- | :-- | :-- |
| Instalar de GitHub | Customize → Rules → Remote Rule (GitHub) (skills.md §Installing skills from GitHub) | `agent plugin marketplace add <gitUrl>` (`agent plugin marketplace --help`; changelog Jul 2026) |
| Plugin local | `~/.cursor/plugins/local/<p>` + Reload Window (plugins.md §Test plugins locally) | `--plugin-dir <path>` (repetível) ou `~/.cursor/settings.json` `enabled_plugins` (changelog May 20, 2026) |
| Sync/publish de `~/.cursor/skills/` | Settings → Agents → Sync; Customize → Skills → Publish | Não encontrado na CLI |
| Custom Mode (skill sticky) | Option/Alt+Enter | Option+Enter (cli/using.md §Custom Modes) |
| Hooks de usuário | `~/.cursor/hooks.json` | idem (smoke 4 confirma hooks de projeto em headless) |

**Veredito: um alvo** (mesmo loader, mesmo arquivo). Duas superfícies de instalação.

## 3. Frontmatter aceito, campos ignorados, limite de description

**Fato** — Spec agentskills.io: `name` (obrigatório, ≤ 64, `a-z0-9-`, sem hífen nas pontas nem `--`, igual ao nome da pasta), `description` (obrigatório, 1–1024 chars), `license`, `compatibility` (≤ 500), `metadata` (map string→string), `allowed-tools` (experimental). Fonte: https://agentskills.io/specification §Frontmatter.

**Fato** — Cursor documenta: `name`, `description`, `paths` (globs, string CSV ou lista; substitui o legado `globs`), `disable-model-invocation`, `icon`, `color`, `metadata`. Fonte: skills.md §Frontmatter fields. Também `user-invocable: false` (esconde do `/` mas mantém para o modelo). Fonte: cli/changelog.md (Jul 6, 2026).

**Fato** — Limites que o Cursor enuncia: `name` ≤ 64, `description` ≤ 1024 e não vazia. Fonte: `~/.cursor/skills-cursor/create-skill/SKILL.md` §Required Metadata Fields (skill built-in, mantida pelo Cursor).

**Não encontrado** — Comportamento de `license`, `compatibility` e `allowed-tools` no Cursor (se ignora silenciosamente ou aplica). Nenhuma menção em skills.md nem no changelog. **Inferência**: são ignorados sem erro (a skill `use-railway` instalada em `~/.cursor/skills/` carrega `metadata` extra e funciona).

## 4. Invocação: slash, automática, argumentos

**Fato** — Por padrão o agente vê `name`+`description` de todas as skills e decide sozinho; `/nome` no chat anexa a skill a uma mensagem; `disable-model-invocation: true` torna a skill só-slash. Fonte: skills.md §How skills work, §Disabling automatic invocation. O "Context usage" do IDE mostra "Skills: skill descriptions injected into the system context". Fonte: https://cursor.com/docs/agent/prompting.md §Context usage.

**Fato (smoke 1)** — `agent -p "/gf-smoke alfa beta"`: o evento `user` traz o texto literal `/gf-smoke alfa beta`; não houve `readToolCall`; o `result` obedeceu o formato do corpo (`GF_SMOKE_OK args=alfa beta`). Corpo foi injetado fora da mensagem do usuário.

**Fato (smoke 3)** — Corpo `RAW=[$ARGUMENTS]` + prompt `/gf-args alfa beta` → `result` = `RAW=[alfa beta]`. `$ARGUMENTS` é substituído pelo resto da linha. **Não encontrado** nas docs (só aparece documentado para prompt hooks, hooks.md §Prompt-Based Hooks). Tratar como comportamento observado, não contrato.

**Fato (smoke 2)** — Com `disable-model-invocation: true`, prompt em linguagem natural ("marcador de fumaça") não injetou a skill: o agente fez `globToolCall`/`grepToolCall`, achou o `SKILL.md`, leu e executou o script. **Inferência**: a skill ficou fora da lista de descrições; o modelo só a achou vasculhando o disco.

**Fato** — Skill "Apply Intelligently" (sem o flag) é oferecida por description; o Cursor também pode usar built-ins automaticamente "when your request clearly matches". Fonte: skills.md §Built-in Cursor skills.

## 5. Injeção de contexto por script antes do corpo

**Não encontrado** — Não existe equivalente ao `` !`cmd` `` do Claude Code em `SKILL.md`. Nada em skills.md, reference/plugins.md ou changelog.

**Fato** — Scripts são executados pelo agente, sob instrução do corpo: "The agent reads these instructions and executes the referenced scripts when the skill is invoked." Fonte: skills.md §Including scripts in skills. Caminhos relativos à raiz da skill.

**Fato (smoke 4)** — `.cursor/hooks.json` com `sessionStart` → script devolvendo `{"additional_context":"HOOK_MARKER=QUARTZO-7731"}`; `agent -p --mode ask "Qual é o valor de HOOK_MARKER?"` respondeu `QUARTZO-7731` sem tool calls. Hook de projeto roda em headless e injeta no contexto inicial. Fonte do contrato: hooks.md §sessionStart (`additional_context`), §Project hooks (roda da raiz do projeto; caminho `.cursor/hooks/x.sh`).

**Fato** — `postToolUse` também aceita `additional_context` (após o resultado da tool); `preToolUse` aceita `updated_input`. Fonte: hooks.md §postToolUse, §preToolUse. Os eventos `tool_call` do stream-json carregam `hookAdditionalContexts: []` (observado nos smokes).

**Como o adaptador roda o bootstrap (Inferência, ordem de preferência):**
1. Corpo da skill começa com "Rode `scripts/repo-state.sh` e use a saída como contexto" — igual ao que `use-railway` já faz; custo: 1 tool call e depende do modelo obedecer.
2. Hook `sessionStart` em `.cursor/hooks.json` do repo (ou no plugin, `hooks/hooks.json`) para contexto que vale a sessão inteira — custo: roda em toda sessão, não só quando a skill dispara.
3. Não há terceira opção sem mudar o Cursor.

## 6. Publicação e instalação

**Fato** — Quatro canais:
- Copiar diretório para `.cursor/skills/` ou `~/.cursor/skills/` (skills.md §Skill directories).
- "Installing skills from GitHub": Customize → Rules → Add Rule → Remote Rule (GitHub) (skills.md; rules.md diz que o scan procura `.mdc`, cai em `.cursor/rules/imported/`). **Inferência**: esse fluxo é de rules, não de skills; docs ambíguas.
- Plugin (Agent Plugins `plugin.json` na raiz ou Cursor Plugin `.cursor-plugin/plugin.json`; `skills/` descoberto por pasta). Local: `~/.cursor/plugins/local/<p>` (symlink aceito) ou `--plugin-dir`. Marketplace privado: `agent plugin marketplace add <gitUrl>` (`--git-ref` para pinar), `list --format json`, `update`, `remove`. Fonte: plugins.md, reference/plugins.md, `agent plugin marketplace --help`, cli/changelog.md (Jul 2026).
- Marketplace oficial (cursor.com/marketplace): repositório público, review manual, submissão em cursor.com/marketplace/publish; Team marketplace em Teams/Enterprise; "Publish a skill to your team" empacota uma skill pessoal em plugin. Fonte: plugins.md §The marketplace, §Publish a skill to your team.

**Fato** — Plugin instalado fica em `~/.cursor/plugins/cache/<marketplace>/<plugin>/<sha>/`; o `railway` instalado aqui traz `.cursor-plugin/plugin.json` com `"skills": "./skills/"` e `hooks/hooks.json` no formato Claude (`PreToolUse` + `${CLAUDE_PLUGIN_ROOT}`), que o Cursor mapeia (reference/third-party-hooks.md). Fonte: `~/.cursor/plugins/cache/cursor-public/railway/5d1e…/`.

**Inferência para o Groundfast** — O `plugins/groundfast/` já tem `.claude-plugin/plugin.json` + `skills/`; adicionar `.cursor-plugin/plugin.json` (só `name` obrigatório) ou `plugin.json` raiz no formato Agent Plugins torna o mesmo repo instalável no Cursor via `agent plugin marketplace add`. Manifesto oficial `cursor-public` mostra plugins declarando `.claude-plugin`, `.codex-plugin`, `.cursor-plugin` e `.grok-plugin` lado a lado — é o padrão do mercado.

## 7. Headless para smoke

**Fato** — `agent -p|--print` (não interativo, acesso a todas as tools), `--output-format text|json|stream-json`, `--stream-partial-output`, `--mode plan|ask`, `--force|--yolo` (sem --force as edições só são propostas), `--trust` (workspace sem prompt), `--workspace <dir>`, `--add-dir`, `--plugin-dir`, `--model`, `--api-key`/`CURSOR_API_KEY`. Fonte: `agent --help`; https://cursor.com/docs/cli/headless.md; https://cursor.com/docs/cli/reference/parameters.md.

**Fato** — `json`: um objeto `{"type":"result","subtype":"success","result":…,"session_id":…}` no fim; erro = exit ≠ 0 e stderr, sem JSON. `stream-json`: NDJSON com `system/init`, `user`, `assistant`, `tool_call started|completed` (`readToolCall`, `writeToolCall`, `shellToolCall`, `globToolCall`, `grepToolCall`, ou `function`), `result`. Fonte: https://cursor.com/docs/cli/reference/output-format.md.

**Fato (divergência)** — Docs dizem "`thinking` events are suppressed in print mode"; nos 4 smokes apareceram eventos `{"type":"thinking","subtype":"delta|completed"}`. Filtrar por `type` em vez de assumir ausência.

**Como saber que a skill disparou (Inferência, validada nos smokes):**
1. Corpo da skill exige um marcador único na resposta (ex.: `GF_SMOKE_OK`) → `jq -r 'select(.type=="result")|.result'` contém o marcador.
2. Ausência de `readToolCall` sobre `SKILL.md` = corpo foi injetado (invocação real), presença = o modelo achou por busca (smoke 2, falso positivo).
3. `session_id` do `result` serve para `--resume` se precisar inspecionar.

Comando de referência:

```bash
agent -p --trust --workspace "$dir" --mode ask --output-format stream-json "/nome args" > out.ndjson
jq -r 'select(.type=="result") | .result' out.ndjson
jq -c 'select(.type=="tool_call" and .subtype=="started") | .tool_call | keys[0]' out.ndjson
```

## 8. Tools do host

**Fato** — Pergunta ao usuário: existe tool `AskQuestion` ("use the AskQuestion tool when available", "Use the ask questions tool"). Fonte: `~/.cursor/skills-cursor/create-skill/SKILL.md`; skills.md §SKILL.md file format. **Não encontrado**: comportamento em `-p` (não há prompt interativo; docs de headless não mencionam). **Inferência**: em headless a pergunta não chega a ninguém — o corpo deve evitar perguntas ou tratar ausência.

**Fato** — Subagentes: `.cursor/agents/*.md` (projeto) e `~/.cursor/agents/` (usuário), mais `.claude/agents/` e `.codex/agents/`; frontmatter `name`, `description`, `model`, `readonly`, `is_background`; invocação `/nome` ou por description; built-ins `explore`, `bash`, `browser`; funcionam em editor, CLI e Cloud. Fonte: https://cursor.com/docs/subagents.md. Local: `~/.cursor/agents/` vazio.

**Fato** — Restrição de tools por skill: **não existe campo Cursor**; `allowed-tools` da spec é experimental e não é citado pelo Cursor (§3). O que existe é permissão global/projeto: `permissions.allow|deny` com `Shell(cmd)`, `Read(glob)`, `Write(glob)`, `WebFetch(domain)`, `Mcp(server:tool)` em `~/.cursor/cli-config.json` ou `<proj>/.cursor/cli.json`; modos `allowlist`, `auto-review`, `unrestricted`. Fonte: https://cursor.com/docs/cli/reference/permissions.md; configuration.md. `cli-config.json` local está em `approvalMode: allowlist` com `Shell(ls)`, `Shell(tmux)` etc.

**Fato** — Hooks: `hooks.json` (versão 1) em `.cursor/hooks.json` (projeto, roda da raiz) e `~/.cursor/hooks.json` (usuário, roda de `~/.cursor/`), ou em plugin `hooks/hooks.json`. Eventos: `sessionStart|End`, `preToolUse`, `postToolUse`, `postToolUseFailure`, `subagentStart|Stop`, `beforeShellExecution`, `afterShellExecution`, `beforeMCPExecution`, `afterMCPExecution`, `beforeReadFile`, `afterFileEdit`, `beforeSubmitPrompt`, `preCompact`, `stop`, `afterAgentResponse`, `afterAgentThought`, `beforeTabFileRead`, `afterTabFileEdit`, `workspaceOpen`. JSON por stdin/stdout; exit 2 = bloquear; `matcher` é regex JS; `type: "prompt"` para hook avaliado por LLM; `failClosed`, `timeout`, `loop_limit`. Hooks Claude Code (`.claude/settings.json`, `PreToolUse`) são carregados com mapeamento de nomes quando "Include third-party Plugins, Skills, and other configs" está ligado. Fonte: https://cursor.com/docs/hooks.md; reference/third-party-hooks.md; `~/.cursor/skills-cursor/create-hook/SKILL.md`. Local: `~/.cursor/hooks.json` tem só `sessionStart` → `herdr-agent-state.sh`.

## Fontes

- https://cursor.com/docs/skills.md
- https://cursor.com/docs/rules.md
- https://cursor.com/docs/plugins.md · https://cursor.com/docs/reference/plugins.md
- https://cursor.com/docs/hooks.md · https://cursor.com/docs/reference/third-party-hooks.md
- https://cursor.com/docs/subagents.md · https://cursor.com/docs/agent/prompting.md · https://cursor.com/docs/customize-cursor.md
- https://cursor.com/docs/cli/overview.md · using.md · headless.md · changelog.md · reference/{parameters,output-format,configuration,permissions,slash-commands}.md
- https://agentskills.io/specification
- Local: `~/.cursor/{skills,skills-cursor,agents,plugins,hooks.json,mcp.json,cli-config.json,agent-cli-state.json}`, `~/.config/cursor/cli-config.json`; `~/.local/bin/{agent,cursor-agent}` → `cursor-agent 2026.09.02-c22c1a3`; IDE `cursor 3.19.7`.
- Smokes (scratchpad, não versionados): skill `gf-smoke`/`gf-args` em `.cursor/skills/`, hook `sessionStart` em `.cursor/hooks.json`; comandos `agent -p --trust --workspace … --output-format stream-json`.

## Não encontrado (consolidado)

1. Equivalente de `` !`cmd` `` em `SKILL.md`.
2. Documentação de `$ARGUMENTS` em skills (só observado).
3. Tratamento Cursor de `license`, `compatibility`, `allowed-tools`.
4. Comportamento de `AskQuestion` em `-p`.
5. Sync/publish de skills pessoais pela CLI.
6. Página oficial de `.cursor/commands` (removida; só via plugin e migração).
