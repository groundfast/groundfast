# Research: como o Codex descobre, invoca e publica skills/plugins

Ticket: groundfast/groundfast#15 (parte do mapa #14). Data: 2026-09-06.
Codex CLI verificado no ambiente de teste: `codex-cli 0.153.4` (`codex --version`).

Legenda: **Fato** = lido em fonte primária ou observado em execução, com citação · **Inferência** = conclusão a partir de fatos, marcada · **Não encontrado** = procurado e não achado.

Fontes primárias usadas:

- Docs oficiais (Firecrawl). `developers.openai.com/codex/*` redireciona hoje para `learn.chatgpt.com/docs/*`; as páginas de plugins vivem em `developers.openai.com/plugins/build/*`.
  - Build skills: https://learn.chatgpt.com/docs/build-skills
  - Plugins (uso): https://learn.chatgpt.com/docs/plugins
  - Package your plugin: https://developers.openai.com/plugins/build/plugins
  - Non-interactive mode: https://learn.chatgpt.com/docs/non-interactive-mode
  - Developer commands (`codex exec`, `/skills`): https://learn.chatgpt.com/docs/developer-commands
  - Configuration reference: https://learn.chatgpt.com/docs/config-file/config-reference
  - Hooks: https://learn.chatgpt.com/docs/hooks
  - Subagents: https://learn.chatgpt.com/docs/agent-configuration/subagents
- Máquina: `~/.codex/config.toml`, `~/.codex/skills/.system/{plugin-creator,skill-creator,skill-installer}`, marketplaces em `~/.codex/.tmp/` e `~/.cache/codex-runtimes/`, `codex --help`, `codex exec --help`, `codex plugin --help`, `codex features list`, `codex debug prompt-input`, e um smoke real com `codex exec --json` (seção 7).

## Resumo executivo

- `plugins/codex/.codex-plugin/plugin.json` do repo tem o **shape mínimo documentado** (`name`, `version`, `description`, `skills`) e carrega no CLI. **Falha no validador oficial** (`plugin-creator/scripts/validate_plugin.py`) por faltar `author` e `interface`, e porque a skill `pipeline` usa `disable-model-invocation: true`, que o validador exige `false`. Isso só importa para submissão ao diretório/app; para marketplace de repo + CLI, o mínimo basta.
- Codex lê skills de `$CWD/.agents/skills` (subindo até a raiz do repo), `~/.agents/skills`, `~/.codex/skills`, `~/.codex/skills/.system`, `/etc/codex/skills` e do cache de plugins instalados. Não lê `.codex/skills` nem `.claude/skills`.
- Invocação: `$nome` no prompt (explícita) ou por `description` (implícita). Não existe sintaxe de argumento: o texto após `$nome` fica no prompt como texto livre e o modelo repassa (smoke confirmou o argumento chegando ao script).
- Frontmatter honrado: `name`, `description`. `allowed-tools`, `argument-hint`, `disable-model-invocation` são **ignorados** pelo loader (a skill com esses campos carregou e rodou fora do `allowed-tools`). O equivalente de `disable-model-invocation` é `agents/openai.yaml` → `policy.allow_implicit_invocation: false`.
- Não há `` !`cmd` ``. O bootstrap é feito pelo corpo mandando rodar o script (como o `pipeline` já faz) ou, para injeção incondicional, por hook `SessionStart`/`UserPromptSubmit` com `additionalContext` (exige trust review do usuário).
- Publicação: `.agents/plugins/marketplace.json` na raiz do repo; `codex plugin marketplace add <path|owner/repo>` + `codex plugin add <plugin>@<marketplace>`. Instala em `~/.codex/plugins/cache/<mkt>/<plugin>/<versão|local>/`; nova sessão para enxergar.
- Headless: `codex exec --json --ephemeral -s read-only -C <dir> '$skill ...'`; JSONL sem evento de skill — a prova de disparo é o `command_execution` com o script da skill e a `agent_message` final; `codex debug prompt-input` mostra o catálogo antes de gastar tokens.
- Host tools: pergunta ao usuário = `request_user_input` (existe no binário; em modo padrão está atrás de feature flag em desenvolvimento e em `exec` não há quem responda). Subagentes: `spawn_agent`/`wait_agent` etc., estáveis; agentes custom em `.codex/agents/*.toml`. Restrição de tools por skill: não existe.

## 1. `.codex-plugin/plugin.json` — formato e campos

**Fato.** Manifesto obrigatório em `.codex-plugin/plugin.json`; só ele fica em `.codex-plugin/`, o resto (`skills/`, `hooks/`, `assets/`, `.mcp.json`, `.app.json`) na raiz do plugin. Exemplo mínimo da doc: `{"name","version","description","skills":"./skills/"}`. Fonte: https://developers.openai.com/plugins/build/plugins §"Create a plugin manually" e §"Plugin structure".

**Fato.** Campos top-level: `name` (kebab-case, vira namespace), `version`, `description`, `author{name,email,url}`, `homepage`, `repository`, `license`, `keywords[]`, `skills` (path), `mcpServers` (path `./.mcp.json` ou objeto inline), `apps` (path `./.app.json`, compatibilidade), `hooks` (path, array de paths, objeto inline ou array), `interface{displayName, shortDescription, longDescription, developerName, category, capabilities[], websiteURL, privacyPolicyURL, termsOfServiceURL, defaultPrompt[≤3, ≤128 chars], brandColor, composerIcon, logo, logoDark, screenshots[]}`. Paths relativos, começando com `./`, dentro da raiz do plugin. Fonte: mesma página §"Manifest fields" + §"Path rules"; `~/.codex/skills/.system/plugin-creator/references/plugin-json-spec.md`.

**Fato.** O validador oficial `~/.codex/skills/.system/plugin-creator/scripts/validate_plugin.py` ("mirrors the workspace plugin ingestion schema") exige `name`, `version` (semver estrito), `description`, `author.name`, `interface` com `displayName`, `shortDescription`, `longDescription`, `developerName`, `category`, `capabilities` (array) e `defaultPrompt`; **rejeita** `hooks` no manifesto e qualquer chave fora de `{id,name,version,description,skills,apps,mcpServers,interface,author,homepage,repository,license,keywords}`; nas skills bundladas exige `disable-model-invocation` ausente ou `false`.

**Fato.** Rodado contra o repo (`uvx --with pyyaml python3 validate_plugin.py plugins/codex`):

```
- plugin.json field `author` must be an object
- skill `pipeline` frontmatter field `disable-model-invocation` must be false
- plugin.json field `interface` must be an object
```

**Inferência.** O manifesto do repo está correto para carregar via marketplace de repo no CLI (mesmo shape do exemplo mínimo da doc), mas não passa na ingestão do app/diretório. Se a meta for só CLI + repo marketplace, basta remover `disable-model-invocation` (é ignorado de qualquer forma, ver §4); se a meta incluir o app, adicionar `author` e `interface`. A doc e o validador divergem sobre `hooks` no manifesto (doc aceita, validador rejeita) — sinal de que o validador cobre o diretório público, não o loader local.

**Fato.** `plugin-creator` exige que a pasta do plugin tenha o mesmo nome do `name` do manifesto (`Outer folder name and plugin.json "name" are always the same`), e o guia de marketplace pede `name` da entrada igual ao nome da pasta e ao `plugin.json`. O repo usa pasta `plugins/codex` com `name: groundfast`. O validador não checa isso. **Inferência:** risco baixo para o CLI (o `source.path` é o que resolve), mas vale renomear ou apontar o marketplace para a pasta certa antes de publicar.

## 2. Diretórios de skills e ordem

**Fato (doc).** Tabela de escopos: `REPO` = `$CWD/.agents/skills`, cada pasta acima até `$REPO_ROOT/.agents/skills`; `USER` = `$HOME/.agents/skills`; `ADMIN` = `/etc/codex/skills`; `SYSTEM` = bundladas. Symlinks são seguidos. Skills com o mesmo `name` não são mescladas — ambas aparecem. Fonte: https://learn.chatgpt.com/docs/build-skills §"Where Codex loads local skills".

**Fato (observado, `codex debug prompt-input` na 0.153.4).** Roots reais que entram no catálogo, na ordem em que as skills aparecem no prompt:

| ordem | root | origem |
| :-- | :-- | :-- |
| 1 | `~/.codex/skills/.system` | SYSTEM (skill-creator, plugin-creator, skill-installer, imagegen, openai-docs) |
| 2 | `$CWD/.agents/skills` | REPO (só apareceu quando o cwd tinha a pasta) |
| 3 | `~/.agents/skills` | USER |
| 4 | `~/.codex/plugins/cache/<marketplace>/…/skills` | plugins instalados (openai-bundled, openai-primary-runtime) |
| 5 | `~/.codex/skills` | onde `$skill-installer` instala (`$CODEX_HOME/skills`) |

`~/.codex/skills` não está na tabela da doc, mas é lido (skills `use-railway`, `omarchy`, `diagnose-crash` listadas como `r0/...`). Fonte: dumps `prompt-input-probe.json`/`prompt-input-repo.json` no scratchpad da sessão; instalador: `~/.codex/skills/.system/skill-installer/SKILL.md`.

**Fato.** Orçamento do catálogo: 2% da janela de contexto (ou 8.000 chars), descrições encurtadas primeiro, skills omitidas com aviso se estourar; `skills.max_context_tokens` (cap 10.000). Cada entrada é `- nome: description (file: rN/nome/SKILL.md)` com tabela de aliases `rN` → path absoluto. Fonte: build-skills §"How ChatGPT and Codex use skills"; config-reference `skills.max_context_tokens`; dump do prompt.

**Fato.** Desligar sem apagar: `[[skills.config]] path = "/path/SKILL.md" enabled = false` em `~/.codex/config.toml`. Codex detecta mudanças em skills automaticamente; reiniciar se não aparecer. Fonte: build-skills §"Enable or disable local Codex skills".

**Não encontrado.** `$REPO_ROOT/.codex/skills` ou `.claude/skills` como fonte de skills; e se `projects.<path>.trust_level = "untrusted"` bloqueia `.agents/skills` do repo (a doc só diz que bloqueia as camadas `.codex/`).

## 3. Invocação e argumentos

**Fato.** Explícita: no CLI/IDE, `/skills` ou digitar `$` e escolher; em ChatGPT, `@`. Implícita: o modelo escolhe pela `description`. `/skills` "insere o contexto da skill para o próximo pedido". Fonte: build-skills §"How ChatGPT and Codex use skills"; developer-commands §"Use skills with /skills".

**Fato (observado).** Em `codex exec` e em `codex debug prompt-input`, `$hello-probe` permanece **texto plano** na mensagem do usuário (`"Use $hello-probe with the argument XYZ123"`), sem tag ou expansão; a instrução de sistema manda o modelo abrir o `SKILL.md` inteiro antes de agir. O argumento em texto livre chegou ao script (`probe-ran arg=XYZ123`). Fonte: smoke em §7.

**Inferência.** Não há sintaxe formal de argumentos nem `$ARGUMENTS`; o contrato é "o que vier depois da menção é argumento em linguagem natural", exatamente o que o corpo do `pipeline` do repo já assume (`#N`, `owner/name`, quantidade).

## 4. Frontmatter Agent Skills: o que o Codex honra

| campo | status | evidência |
| :-- | :-- | :-- |
| `name`, `description` | **honrados, obrigatórios** | doc build-skills; `quick_validate.py` |
| `metadata` | aceito (preservado; `metadata.short-description` usado pelas system skills) | `skill-creator/SKILL.md`; `quick_validate.py` allowed = `{name, description, license, allowed-tools, metadata}` |
| `license` | aceito pelo validador | `quick_validate.py` — efeito no runtime: **Não encontrado** |
| `allowed-tools` | aceito pelo validador, **não aplicado** | skill de teste com `allowed-tools: Bash(echo:*)` rodou `bash -lc '<script>.sh'` sem bloqueio; nenhuma string do loader referencia a chave (só o texto embutido do skill-creator) |
| `disable-model-invocation` | **ignorado** pelo loader; validador de plugin exige `false` | skill com `true` apareceu no catálogo e foi invocável; `validate_plugin.py` |
| `argument-hint` | **ignorado** | skill de teste carregou normalmente; chave não existe no loader |
| chaves extras em geral | toleradas pelo loader; `quick_validate.py` reprova | idem |

**Fato.** O equivalente Codex de "não invocar automaticamente" é `agents/openai.yaml`:

```yaml
policy:
  allow_implicit_invocation: false   # default true; $skill explícito continua funcionando
interface:
  display_name: ...
  short_description: ...
  default_prompt: "Use $nome para ..."
dependencies:
  tools:
    - type: "mcp"
      value: ...
```

Fonte: build-skills §"Optional metadata"; `~/.codex/skills/.system/skill-creator/references/openai_yaml.md`.

## 5. Injeção de contexto por script

**Não encontrado.** Nenhum equivalente de `` !`cmd` `` no corpo do `SKILL.md`: a doc, o `skill-creator` e o loader tratam o corpo como markdown estático lido pelo modelo. Aprovação de script de skill existe como categoria (`approval_policy.granular.skill_approval`, config-reference), mas é permissão, não pré-processamento.

**Fato.** O que existe é hook de ciclo de vida: `SessionStart` (matcher `startup|resume|clear|compact`), `UserPromptSubmit` (sem matcher), `SubagentStart`, etc., em `~/.codex/hooks.json`, `<repo>/.codex/hooks.json` ou `[hooks]` no `config.toml`, e `hooks/hooks.json` dentro de plugin (env `PLUGIN_ROOT`, `PLUGIN_DATA`, mais `CLAUDE_PLUGIN_ROOT`/`CLAUDE_PLUGIN_DATA` por compatibilidade). O comando devolve `{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"..."}}`; `additionalContextLimit` (default 2.500 tokens) trunca e salva em disco acima disso. Hooks não gerenciados exigem **trust review** (`/hooks`), hooks de plugin idem; em automação, `--dangerously-bypass-hook-trust`. `features.hooks = true` já está ligado no ambiente de teste. Fonte: https://learn.chatgpt.com/docs/hooks; `~/.codex/config.toml`.

**Inferência (recomendação).** Manter o modelo atual do adaptador: o corpo manda rodar `scripts/pipeline-cmd.sh …` primeiro e tratar a saída como dado. Hook só se o bootstrap precisar ser incondicional por sessão — custa trust manual por usuário, roda em toda sessão (não por skill) e o `additionalContext` compete com o orçamento do prompt.

## 6. Publicação e instalação

**Fato.** Marketplace = catálogo JSON. Locais lidos: `$REPO_ROOT/.agents/plugins/marketplace.json` (repo), `~/.agents/plugins/marketplace.json` (pessoal, descoberto implicitamente) e, no app desktop, `$REPO_ROOT/.claude-plugin/marketplace.json` ("legacy-compatible"). Entrada:

```json
{ "name": "groundfast",
  "interface": { "displayName": "Groundfast" },
  "plugins": [ { "name": "groundfast",
      "source": { "source": "local", "path": "./plugins/codex" },
      "policy": { "installation": "AVAILABLE", "authentication": "ON_INSTALL" },
      "category": "Developer Tools" } ] }
```

`source.source` ∈ `local` | `url` (raiz do repo git) | `git-subdir` (`url`+`path`+`ref|sha`) | `npm` (`package`, `version`, `registry`). `policy.installation` ∈ `AVAILABLE`|`INSTALLED_BY_DEFAULT`|`NOT_AVAILABLE`; `policy.authentication` ∈ `ON_INSTALL`|`ON_USE`. Fonte: Package your plugin §"Marketplace metadata" e §"How local marketplaces work"; `plugin-json-spec.md`; `~/.codex/.tmp/plugins/.agents/plugins/marketplace.json` (openai-curated) como exemplo real.

**Fato (CLI 0.153.4, `codex plugin --help`).**

```
codex plugin marketplace add <path | owner/repo[@ref] | https://… | ssh…> [--ref R] [--sparse PATH] [--json]
codex plugin marketplace list | upgrade [name] | remove <name>
codex plugin add <plugin>@<marketplace>   # ou --marketplace M ; --json
codex plugin list [--json] [--available] [-m M]
codex plugin remove <plugin>
/plugins   # browser interativo no TUI
```

Instalado em `~/.codex/plugins/cache/$MARKETPLACE/$PLUGIN/$VERSION/` (`local` para local); estado em `config.toml` como `[plugins."nome@marketplace"] enabled = true`, e o marketplace em `[marketplaces.<nome>] source/source_type`. Skills e tools só aparecem em **sessão nova**. Iteração local: bump `version` para `<base>+codex.<token>` e `codex plugin add` de novo (`plugin-creator/references/installing-and-updating.md`). Fonte: Package your plugin §"Add a marketplace from the CLI"; `~/.codex/config.toml`; `codex plugin marketplace list` no ambiente de teste.

**Inferência.** Fluxo para usuários do groundfast: `codex plugin marketplace add groundfast/groundfast` (ou `--sparse plugins/codex` para clone parcial) → `codex plugin add groundfast@groundfast` (o segundo `groundfast` é o `name` do `marketplace.json`). Não testado com remoto neste ticket.

**Fato.** Diretório público universal: submissão via https://developers.openai.com/plugins/deploy/submission; publicação em workspace ChatGPT exige admin. O IDE extension não suporta plugins. Fonte: Plugins §"Build your own plugin", Package your plugin §"Publish official public plugins".

## 7. Headless: `codex exec`

**Fato (`codex exec --help` + doc non-interactive).** Flags relevantes: `--json` (JSONL no stdout), `-o/--output-last-message <file>`, `--output-schema <file>`, `--ephemeral`, `--skip-git-repo-check`, `--ignore-user-config`, `--ignore-rules`, `-s read-only|workspace-write|danger-full-access` (default read-only), `-C <dir>`, `-c key=value`, `-m`, `--dangerously-bypass-hook-trust`, `--dangerously-bypass-approvals-and-sandbox`; prompt por argumento, `-` ou stdin (stdin piped vira bloco `<stdin>`). Eventos: `thread.started`, `turn.started`, `item.started|completed` (tipos `command_execution`, `agent_message`, `reasoning`, `file_change`, `mcp_tool_call`, `web_search`, plan), `turn.completed{usage}`, `turn.failed`, `error`. Progresso vai para stderr; só a mensagem final no stdout sem `--json`.

**Fato (smoke executado).** Skill de teste `hello-probe` em `<dir>/.agents/skills/` com script `scripts/probe.sh`:

```
codex exec --json --ephemeral --skip-git-repo-check --ignore-user-config -s read-only -C <dir> \
  'Use $hello-probe with the argument XYZ123'
```

exit 0; 8 linhas JSONL; `item.completed` `command_execution` com `command: "/usr/bin/bash -lc '<dir>/.agents/skills/hello-probe/scripts/probe.sh XYZ123'"` e `aggregated_output: "probe-ran arg=XYZ123 …"`; `agent_message` final `PROBE_OK probe-ran arg=XYZ123 cwd=…/hello-probe`. **Nenhum evento específico de skill** no stream. stderr: `Reading additional input from stdin...` — em script, fechar com `< /dev/null`.

**Inferência (critério de "skill disparou" para o smoke do repo).** Três provas, em ordem de custo: (1) `codex debug prompt-input '<prompt>'` lista a skill no catálogo `## Skills` (zero tokens de modelo); (2) no JSONL, um `command_execution` cujo `command` contém o path do script da skill (`scripts/pipeline-cmd.sh`); (3) a `agent_message` final traz a sentinela pedida no corpo. Reproduzir com `-o out.md` e `--output-schema` se o `ship` quiser campo estável.

## 8. Tools do host

**Pergunta ao usuário.** **Fato:** existe a tool/evento `request_user_input` (`RequestUserInputEvent{questions, isBlocking}`, strings do binário; o system prompt embutido diz que respostas dela "podem estabelecer autorização"). **Fato:** `codex features list` → `default_mode_request_user_input  under development  false`. **Inferência:** em modo padrão a tool não é oferecida (fica para modos de colaboração/plan); em `exec` não há quem responda — a doc de subagents diz que em fluxos não interativos "an action that needs new approval fails". **Não encontrado:** tool de múltipla escolha à la `AskUserQuestion` documentada para skills. Consequência para o adaptador: a confirmação "em uma interação" do `pipeline` é texto; no smoke headless, passar os parâmetros no prompt e usar `-a never`/sandbox explícito.

**Subagentes.** **Fato:** `features.multi_agent` estável e ligado; tools `spawn_agent`, `send_input`, `resume_agent`, `wait_agent`, `close_agent`; delegação quando o usuário pede ou quando `AGENTS.md`/skill pede; built-ins `default`, `worker`, `explorer`; agentes custom em `~/.codex/agents/*.toml` ou `<repo>/.codex/agents/*.toml` com `name`, `description`, `developer_instructions` (+ `model`, `model_reasoning_effort`, `sandbox_mode`, `mcp_servers`, `skills.config`); `[agents] enabled|max_concurrent_threads_per_session|default_subagent_model|…`; herdam sandbox/aprovação do pai; `/agent` no TUI. Fonte: https://learn.chatgpt.com/docs/agent-configuration/subagents; config-reference `agents.*`, `features.multi_agent`. O system prompt embutido proíbe delegar a **leitura** do `SKILL.md` a subagente (strings do binário).

**Restrição de tools por skill.** **Não encontrado.** `allowed-tools` não é aplicado (§4). O que existe: por agente custom (`sandbox_mode`, `mcp_servers`, `skills.config`), por MCP de plugin (`plugins.<p>.mcp_servers.<s>.enabled_tools|disabled_tools|default_tools_approval_mode`), execpolicy `.rules` (`--ignore-rules`), e `approval_policy.granular.skill_approval`.

## Implicações para o adaptador `plugins/codex`

1. Manifesto: manter mínimo para CLI; adicionar `author` + `interface` só se o app/diretório entrar no escopo. Decidir pasta `plugins/codex` vs `plugins/groundfast` antes do marketplace.
2. `SKILL.md`: remover `disable-model-invocation` e `argument-hint` (ruído); se quiser explícito-apenas, usar `agents/openai.yaml` com `allow_implicit_invocation: false`. `allowed-tools` não protege nada aqui — o trust boundary continua sendo o script + sandbox.
3. Marketplace: criar `.agents/plugins/marketplace.json` na raiz; smoke local = `codex plugin marketplace add <repo-root>` + `codex plugin add groundfast@groundfast` + `codex debug prompt-input` para ver a skill no catálogo.
4. Smoke headless: `codex exec --json --ephemeral -s read-only -C <fixture> '$pipeline …' < /dev/null` e asserir `command_execution` com `pipeline-cmd.sh` + sentinela na `agent_message`.
5. Bootstrap: sem `` !`cmd` ``; continuar com "rode o dispatcher primeiro". Hook só se virar requisito.

## Não encontrado (consolidado)

- Sintaxe formal de argumentos de skill (`$ARGUMENTS` ou similar) — só texto livre.
- Efeito runtime de `license` no frontmatter.
- Se `trust_level = "untrusted"` bloqueia `.agents/skills` do repo.
- Tool documentada de pergunta com opções (múltipla escolha) disponível a skills em modo padrão.
- Restrição de tools por skill (`allowed-tools` enforcement).
- Evento dedicado de "skill invocada" no JSONL do `codex exec`.
- Teste real de instalação remota (`codex plugin marketplace add owner/repo`) — só o help e a doc.
