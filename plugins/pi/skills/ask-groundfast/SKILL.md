---
name: ask-groundfast
description: Índice do kit Groundfast — recomenda o próximo slash e para.
metadata:
  invocation: user
disable-model-invocation: true
---

Argumentos da invocação: o texto entregue junto desta skill; vazio = nenhum.
Diretório da skill: o diretório deste `SKILL.md`; resolva scripts e referências a partir dele.
Perguntas: `ask_user`, em múltipla escolha; se indisponível, pare na decisão pendente. Esperas longas: `bg_run` (`isAgent: false`, `timeoutSeconds` 960); o turno acaba e a notificação retoma.
Execute nesta sessão. Só no Pi TUI, com MemAvailable ≥ 2000 MiB e a tool `subagent` presente, análise read-only pode usar até 3 subagentes in-process — revisão por lente, cobertura interna (`references/coverage.md`, uma lente por subagente), triagem de threads por arquivo, diagnóstico de CI vermelho, verificação de fix e as 3 camadas do `blueprint`; caso contrário, tudo em sequência nesta sessão. Subagente só lê: não edita e não abre outro. Nada de `bg_delegate` nem de outro terminal.
Comandos deste host: `/<skill>` (ex.: `/babysit`). Memória nativa: nenhuma; a retomada é `HANDOFF.md` + `.remember/remember.md`, injetado no `session_start`.


# Ask Groundfast

Você não precisa lembrar de cada skill. Pergunte.

Um **flow** é um caminho. A maior parte do trabalho segue o flow interativo; o **on-ramp AFK** e as skills de produto entram por outro lugar. Este arquivo **recomenda e para**. Não dispare skill nenhuma. Não rode script de irmã. O humano digita o próximo comando.

Toda skill Groundfast abaixo é citada pelo nome curto; ao recomendar, escreva o comando **no prefixo deste host** (o preâmbulo acima o nomeia). O kit funciona de forma autossuficiente; skills externas de discovery, TDD ou diagnóstico instaladas no host são opcionais e complementares.

## Flow interativo: ideia → PR → merge

1. Alinhamento, especificação e implementação (opcionalmente apoiado por skills externas de discovery/TDD instaladas no host).
2. **`pr`** — portão verde, trust boundary, **review interno** (3 lentes) e abertura do PR.
3. **`babysit <N>`** — acompanha CI e threads até o objetivo; nunca mergeia.
4. Merge é **`drain`**, disparado pelo mantenedor.
5. Fecha a sessão com **`wrap`**. Órfão? peça **`tidy`** — não dispare.

**Feito quando:** o usuário tem um único próximo comando, com o motivo em uma linha, e nenhuma skill irmã foi invocada.

## On-ramp AFK

Issues triadas com a label `ready-for-agent` → **`pipeline`**.

O pipeline reclama, implementa, abre PR e cuida **por dispatcher**. Não chama `pr` nem `babysit` diretamente e não mergeia. Sem a label no remote, a fila automática fica vazia: diga isso e oriente confirmar labels, branch default e permissões do `gh`.

## On-ramp bug

- PR aberto, CI vermelho ou thread de review → **`babysit <N>`**.
- Bug fora de PR (investigação de causa raiz antes de corrigir) → diagnóstico dedicado (ou skill externa de diagnóstico, se instalada no host).

## Produto

- Serviço/CLI/API novo → **`scaffolding-services`**.
- Entender um repo (seu ou de cliente) → **`blueprint`**.
- Proposta ou discovery de engajamento → **`scoping-engagement`**.
- Convite ou primeira reunião com prospect → **`pitch-page`**.
- Release → **`ship <alvo>`**.

## Colisões (não troque uma pela outra)

| Precisa | Use | Não é |
| :-- | :-- | :-- |
| Fechar a sessão neste repo (tríade + memória) | `wrap` | handoff avulso fora do repo |
| Review pré-PR (3 lentes) + abrir PR | `pr` | `babysit` (cuida de PR já aberto) |
| Issue `ready-for-agent` até PR | `pipeline` | `pr` (só abre PR do diff local) |
| Fila de PRs até merge | `drain` | `babysit` (cuida de um; não mergeia) |
| Entender o código de um repo | `blueprint` | `scoping-engagement` (escopo e proposta) |
| Convite para a primeira reunião | `pitch-page` | `scoping-engagement` (discovery, escopo e proposta do engajamento) |

## Invariante

Skill de invocação só-usuário só o humano dispara, inclusive a partir desta. `wrap` pede `tidy`. `pipeline` e `drain` reusam contrato por script. Esta skill só aponta.
