# Formatos do wrap

Fonte única dos templates. O corpo da skill decide **quando** escrever; este arquivo, **o shape**.

## Tasks

Campos: `id`, `title`, `state` (`open|doing|blocked|done|dropped`), `updated` (`YYYY-MM-DD`), e opcionalmente `evidence`, `notes`, `deps`, `branch`, `worktree`.

Mudança de estado é **linha nova com o mesmo `id`**. O script exige `id`/`title`/`state`/`updated` válidos e recusa o append inteiro se qualquer linha falhar; chaves extras passam.

## Memória do projeto

`memory.md` é a **visão corrente**, não um diário. Três seções fixas, nesta ordem, cada bullet terminando na data `(YYYY-MM-DD)`:

```markdown
# Memória do projeto — <projeto>

## Decisões negativas — NÃO reverter sem evidência nova
## Fonte de verdade
## Processo que funcionou
```

Tema já coberto se **funde** no bullet existente, com a data atualizada; tema novo entra como bullet novo. **Remova** o que ficou obsoleto, o que virou seção estrutural do `CLAUDE.md`/`AGENTS.md` ou o que virou código. Decisão negativa nunca é removida, só fundida.

Repo com o formato antigo (blocos `## … (data)` apendados): converta inteiro neste wrap, preservando a data de cada bullet.

## Arquivo de instruções

`AGENTS.md` é o arquivo canônico: o Pi carrega um arquivo por diretório (`AGENTS.md` antes de `CLAUDE.md`), o Codex lê só `AGENTS.md`, e o Claude Code chega lá por um `CLAUDE.md` de uma linha, `@AGENTS.md`. As seções Learned vivem **num arquivo só** — o que `repo-state.sh` nomeia em `## Arquivo de instruções`:

| Repo | Alvo |
| :-- | :-- |
| `CLAUDE.md` importa `@AGENTS.md`, ou não existe | `AGENTS.md` |
| `CLAUDE.md` dono (sem import) | `CLAUDE.md`; `AGENTS.md` só se as seções Learned já vivem lá e não nele |

Import inline conta (`Leia @AGENTS.md antes`); import dentro de código não conta, e o Claude Code também não o avalia.

Repo sem nenhum dos dois: crie `AGENTS.md` e um `CLAUDE.md` de uma linha, `@AGENTS.md`; os dois entram no commit B.

Seção Learned no arquivo que **não** é o alvo (o `verify.sh` acusa no check 4c): mova os bullets para o alvo neste wrap, fundindo com os que já estão lá, deixe o outro arquivo sem a seção e leve os dois no commit B. O check 4b soma os dois arquivos, então mover não conta como bullet novo.

## HANDOFF.md

Sobrescreva no worktree principal com exatamente estas seções, nesta ordem:

```markdown
# HANDOFF — <projeto>
Atualizado: YYYY-MM-DD HH:MM <±hhmm de `date +%z`> (<motivo>)

## Done
## Arquivos tocados
## Decisões
## Verificação
## Tasks abertas
## Estado do repo
## Pendências / Riscos
## Próxima ação física
```

- **Done** descreve efeito, não atividade.
- **Verificação** cola resultado de comando que rodou nesta sessão.
- **Tasks abertas** vem de `tasks.sh open`.
- **Próxima ação física** é a última seção e tem uma linha só.

Cópia datada em `docs/handoffs/<YYYY-MM-DD>-<slug>.md` e linha no topo de `docs/handoffs/INDEX.md`: `- <data> — <slug> — <próxima ação>`.

Repo com `HANDOFF.md` legado: mova as decisões para `memory.md` **antes** de sobrescrever.

## Espelho `.remember/remember.md`

```markdown
# Handoff

## State
<uma a três frases: onde o trabalho parou>

## Next
1. <próxima ação física>
2. <as demais tasks abertas>

## Context
- <o que a próxima sessão precisa saber para não repetir descoberta>
```

Sem projeto: no Claude `~/.remember/remember.md`; no Pi a extensão sobe do cwd até a raiz git e para — sem git, só o cwd. Não atravessa diretório world-writable.
