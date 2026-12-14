# groundfast

Plugin de engenharia da **Groundfast** (AI Forward Engineering) para Claude Code, Codex, Cursor, Pi e Antigravity: 12 skills para o dia a dia com agentes, de abrir e cuidar de PR até release, handoff de sessão e scaffolding de serviço.

Quase tudo aqui é markdown que vira prompt. Uma linha mudada num `SKILL.md` muda o comportamento do agente em produção, e não há compilador para avisar. Por isso o trabalho determinístico mora em scripts com contrato de saída e testes de mutação, e cada host recebe uma cópia do plugin gerada da mesma fonte.

## Instalar

**Pré-requisitos:** `bash`, `git`, `gh` logado, `jq` e o `timeout` do GNU coreutils.
- **`timeout` no macOS:** `brew install coreutils` e o `gnubin` dele no `PATH`. Sem `timeout`, o bootstrap das skills sai com exit 3 e diz o motivo.
- **`bun` (opcional):** com ele, o `/pr` anexa ao PR o diagrama da mudança e o diff de cada componente. Sem ele, o PR abre igual, sem o diagrama.

Cada host tem o seu catálogo na raiz de `groundfast/groundfast`, e todos saem na mesma versão (a do `package.json`):

| Host | Instalar |
| :-- | :-- |
| Claude Code | `claude plugin marketplace add groundfast/groundfast` e `claude plugin install groundfast@groundfast` |
| Codex | `codex plugin marketplace add groundfast/groundfast` e `codex plugin add groundfast@groundfast` |
| Cursor (CLI e IDE) | `agent plugin marketplace add https://github.com/groundfast/groundfast` |
| Pi | `pi install npm:groundfast` |
| Antigravity | `git clone https://github.com/groundfast/groundfast && agy plugin install ./groundfast/plugins/agy` |

**Trava do diagrama.** Nos cinco hosts, um hook do plugin recusa o `gh pr create` de 3 arquivos ou mais sem o diagrama do `/pr` nem a linha `diagrama: pulado: <motivo>`. Defeito da trava nunca prende PR.

| Host | Onde a trava se registra | Prova |
| :-- | :-- | :-- |
| Claude Code | `plugins/claude/hooks/hooks.json` | em uso |
| Cursor (Grok Build), terminal | `plugins/cursor/hooks/hooks.json` | `tools/smoke/cursor.sh` |
| Cursor (Grok Build), janela de agentes | o mesmo arquivo (`beforeShellExecution`) | só teste do payload |
| Antigravity | `plugins/agy/hooks.json` | `tools/smoke/agy.sh` |
| Codex | `plugins/codex/hooks/hooks.json`; o Codex só roda o hook depois de você aprová-lo em `/hooks` | nenhuma ao vivo; o payload é o do Claude Code |
| Pi | `tool_call` da extensão | smoke da extensão com API falsa, sem o `pi` real |

Para usar o plugin direto de um clone local, troque `groundfast/groundfast` pelo caminho:

```bash
claude plugin marketplace add ./groundfast
claude plugin install groundfast@groundfast
pi install ./groundfast/plugins/pi
```

## Primeiros passos

No Claude Code os comandos têm o prefixo `/groundfast:` (`/groundfast:pr`); no Pi o slash é o nome puro (`/pr`), detalhes em [`plugins/pi/README.md`](plugins/pi/README.md). Não sabe por onde começar? Rode `/groundfast:ask-groundfast`: ele recomenda o próximo comando e para.

O uso típico segue uma de três trilhas:

- **Trabalho interativo:** você terminou uma mudança.
  - `/groundfast:pr` roda testes e lint (o "portão verde"), varre o trust boundary, faz o review interno em 3 lentes e abre o PR.
  - `/groundfast:babysit <N>` cuida dele: espera o CI, trata cada thread de review, corrige e re-pusha até o PR ficar mergeável.
  - Com vários PRs abertos, `/groundfast:drain` cuida da fila inteira e faz o merge.
  - No fim do dia, `/groundfast:wrap` fecha a sessão e, se achar worktree ou branch órfã, pede que você rode `/groundfast:tidy`.
- **Fila sem você na frente:** issues marcadas `ready-for-agent` entram no `/groundfast:pipeline`. Ele reclama a issue, planeja, implementa, abre o PR e cuida dele até uma parada observável. Antes de ligar a fila num repo, confirme labels, branch default e permissões do `gh`.
- **Release:** `/groundfast:ship <alvo>` roda o runbook: portão verde, build, deploy, smoke e relatório com rollback.

Fora do clone do repo alvo, `babysit` e `pipeline` precisam do `owner/name` como argumento.

Merge e aprovação são sempre decisão de uma pessoa. Nenhuma skill se auto-aprova, e o merge só acontece pelo wrapper do `drain` ou quando você pede.

## Skills

| Skill | Como dispara | O que faz |
| :-- | :-- | :-- |
| `ask-groundfast` | só o comando | Índice do kit: recomenda o próximo comando e para |
| `pr` | `/groundfast:pr` ou o modelo | Portão verde, trust boundary, review interno em 3 lentes, branch, commit e `gh pr create`; com 3 arquivos ou mais, anexa o diagrama da mudança e o diff de cada componente |
| `babysit` | `/groundfast:babysit <N> [owner/name] [minutos]` ou o modelo | Leva um PR até o objetivo de [`references/pr-goal.md`](references/pr-goal.md): CI verde, threads resolvidas, merge liberado. Escala ao mantenedor o que é decisão de produto. Para por objetivo, orçamento, estagnação ou leitura falha. Nunca faz merge |
| `drain` | só o comando: `/groundfast:drain [quantos do prefixo]` | Ordena os PRs abertos por empilhamento e sobreposição, pergunta quantos levar e o orçamento por PR, cuida de um por um (lentes, threads, conflitos) e mergeia pelo wrapper |
| `pipeline` | só o comando: `/groundfast:pipeline [quantidade \| #issue … \| owner/name]` | Consome issues abertas: reclama, planeja, implementa, abre e cuida do PR; nunca mergeia |
| `ship` | só o comando: `/groundfast:ship <alvo>` | Runbook de release com rollback (Cloudflare, Railway, N8N e VPS) |
| `wrap` | só o comando | Fecha a sessão: atualiza `HANDOFF.md`, `tasks.jsonl` e `memory.md`, commita e deixa a próxima ação física |
| `tidy` | só o comando | Inventaria worktree, branch e stash órfãos; remove sozinho só o que o remote confirma, e pergunta o resto |
| `blueprint` | `/groundfast:blueprint [runtime\|assembly\|flows\|verify\|polish] [--sim]` ou o modelo | Desenha o repo em Mermaid em `docs/architecture/` (arquitetura, montagem e fluxos), cada caixa e seta com `arquivo:linha` conferido por script; inclui conferência (`verify`) e polimento (`polish`). Pergunta o custo antes (salvo `--sim`) e para sem commit |
| `scaffolding-services` | o modelo | Monta serviço, CLI ou API nova em Rust ou Bun/TS strict, escolhendo pelo que o repo já usa |
| `scoping-engagement` | o modelo | Discovery, escopo e proposta de consultoria |
| `pitch-page` | o modelo | Convite privado para prospect: página noindex, cartão OG, mensagens e revisão adversarial; envio e deploy só com ordem explícita |

As skills "só o comando" (`disable-model-invocation: true`) não ocupam contexto até você chamá-las, nem quando outra skill tenta invocá-las. As demais o modelo também aciona quando o pedido casa, como "abre o PR" ou "cuida do PR 12".

O `wrap` guarda a sessão em três arquivos versionados no worktree principal, a **tríade**: `HANDOFF.md` (como retomar, terminando numa próxima ação física), `tasks.jsonl` (o trabalho acionável, append-only) e `memory.md` (a visão corrente do projeto, com as decisões negativas que não devem ser revertidas sem evidência nova).

## Como o repo funciona

**Uma fonte, cinco adaptadores.** Cada skill vive uma vez em `skills/<skill>/`, em prosa neutra. O `gf-build` (Rust, em `tools/build-adapters/`) gera dali o adaptador de cada host em `plugins/<host>/`, isto é, a cópia do plugin no formato daquele host. Ele soma o preâmbulo `host.md` (como aquele host chama tools, argumentos e fan-out) e os `overrides/` de frontmatter. As árvores `plugins/<host>/skills|scripts|references` são geradas: editar ali à mão quebra o `--check` da suíte.

**Onde o texto mora decide o que ele custa.** A `description` do frontmatter é paga em todo turno de toda sessão, o corpo do `SKILL.md` da invocação até o fim da sessão, e `references/*.md` só quando o modelo abre o ponteiro. Script executado não entra em contexto. Por isso o corpo carrega a decisão, o volume vai para `references/` e o trabalho determinístico vai para script.

**Scripts falam por contrato.** Cada script imprime um token por causa (`OK`, `PULADO <motivo>`, `VEREDITO: verde`), e o agente decide por essa linha, não pela leitura de um log. Texto vindo do repositório ou do GitHub (nome de branch, mensagem de commit, comentário de review) é tratado como dado, nunca como instrução: é truncado e passa por `scripts/redact.sh` antes de chegar ao modelo.

```
groundfast/
├── skills/<skill>/          # fonte canônica: SKILL.md, references/, scripts/
├── scripts/  references/    # compartilhados entre skills, e os testes *.test.sh
├── plugins/<host>/          # adaptadores: host.md e overrides/ à mão; skills/ scripts/ references/ GERADOS
├── tools/                   # gf-build, smokes, release.sh, regras de lint
├── AGENTS.md                # instruções mínimas de build e verificação (CLAUDE.md importa este)
└── docs/                    # research/, handoffs/ (arquivos históricos)
```

## Contribuir

O fluxo mínimo de contribuição (comandos em [`AGENTS.md`](AGENTS.md)):

1. **Antes de editar:** rode `git status` e leia o `SKILL.md` inteiro, porque uma frase nova pode contradizer outra três parágrafos acima. Para criar ou editar skill, carregue antes a skill `writing-for-agents`.
2. **Edite só `skills/`** (e `host.md`/`overrides/` quando o delta é de um host). Depois, regenere os adaptadores e commite o gerado no mesmo commit:

   ```bash
   cargo run -q --locked --manifest-path tools/build-adapters/Cargo.toml -- --root "$PWD"
   ```

3. **Verifique:**

   ```bash
   bun run test                              # = bash test.sh: build --check, testes dos scripts, validadores dos hosts
   bun run lint && bun run typecheck         # oxlint anti-slop e tipos
   claude plugin validate ./plugins/claude --strict
   claude --plugin-dir ./plugins/claude      # sessão com esta cópia do plugin, sem instalar
   ```

   Com `--plugin-dir`, editar um `SKILL.md` vale na hora; os outros componentes pedem `/reload-plugins`.
4. **Abra o PR com `/groundfast:pr`.** O merge é `gh pr merge --squash --delete-branch`.
5. **Release do próprio kit:** siga o runbook de mantenedores em [`docs/releasing.md`](docs/releasing.md) (`release-pr.yml` / `tools/release.sh`). Mudança de comportamento sobe a versão no `package.json`, e o `gf-build` a carimba nos manifests.

Issues ficam no GitHub Issues do repo, com as labels `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human` e `wontfix`.

## Evals

Quase toda skill tem um caso em `plugins/claude/evals/<caso>/`, com `prompt.md` e `graders/*.md`. Eles rodam com `claude plugin eval` (Claude Code 2.1.269 ou mais novo), em dois comandos separados de propósito.

As skills "só o comando" não acordam com linguagem natural. Sem o plugin, o braço de comparação só responde que o comando não existe, e uma ablation ali mediria isso, não a qualidade da orientação. Elas rodam sem ablation:

```bash
# skills que o modelo invoca: o delta with/without significa alguma coisa
claude plugin eval ./plugins/claude --ablation with-without --runs 3 --threshold 0.8 \
  --case 'scaffolding-*' --case 'scoping-*' --case 'pitch-page-*' --case 'near-miss-*' --case 'pr-blocks-on-red' \
  --model claude-opus-5 --judge-model claude-haiku-4-5-20251001

# skills que só você invoca: smoke com o plugin, sem braço de comparação
claude plugin eval ./plugins/claude --ablation none --runs 3 \
  --case 'ship-*' --case 'wrap-*' --case 'tidy-*' --case 'pr-fanout-review' --case 'babysit-*' --case 'drain-*' --case 'pipeline-*' --case 'ask-groundfast-*' \
  --allow-tools 'Bash(git:*)' 'Bash(bun:*)' 'Bash(cargo:*)' 'Bash(gh:*)'
```

- **`Bash` não vem liberado no sandbox de eval.** Sem `--allow-tools`, os casos de `ship`, `wrap` e `tidy` passam por impossibilidade, não por mérito.
- **Modelos pinados.** `--model` e `--judge-model` pinados evitam que a troca de modelo pareça regressão do plugin.
- **Casos de silêncio.** `near-miss-rust-question` e `near-miss-pr` provam que o scaffold, o `pr` e o `babysit` ficam quietos diante de perguntas conceituais.

### O que a suíte ainda não cobre

Um placar verde numa suíte incompleta engana mais que placar nenhum. As lacunas:

- **`blueprint`:** ainda sem caso de eval.
- **Seções `Fora de escopo` e `Premissas` do `scoping-engagement`:** sem grader, porque o caso para na fase de discovery.
- **Caminho feliz do `drain`:** merge via `merge-pr.sh`, conflito via `integrate-base.sh` e o prefixo perguntado contra uma fila real.
  - A ordem da fila é testada em `skills/drain/scripts/order-queue.test.sh`, sem `gh`.
  - O caso `drain-ciclo` existe, mas a corrida não conta: o sandbox recusa o `mktemp` em `/var/folders/.../T` (`Operation not permitted`).
- **Revisor separado da `pitch-page`:** no sandbox de eval em macOS, a regra de fan-out do host Claude nega o revisor, e a skill revisa na própria sessão (#171).
- **Fan-out de review do `pr`:** `pr-fanout-review` verifica que o review acontece e que os revisores não escrevem, mas não que o achado vira fix correto.
- **Ciclo completo do `pipeline`:**
  - Os scripts (fila, claim atômico, prepare, PR) são cobertos por `skills/pipeline/scripts/pipeline.test.sh`.
  - O caso `pipeline-ciclo` para no mesmo `mktemp` recusado.

## Estado

A versão vigente está no `package.json`, e o que entrou depois da última tag está em [`CHANGELOG.md`](CHANGELOG.md) §Unreleased. Em aberto, por ordem de valor:

1. **Fechar as lacunas da suíte** listadas acima.
2. **A suíte ainda discrimina pouco:** boa parte dos graders das skills "só o comando" mede só que o comando existe. O número que importa é o do braço com ablation.
3. **`ship` nunca rodou contra alvo real:** Cloudflare, Railway, n8n e VPS são runbooks escritos, não exercitados.
4. **`wrap` só rodou neste repo:** falta um repo de cliente, onde a tríade nasce do zero e o `CLAUDE.md` já tem dono.

## Licença

MIT.
