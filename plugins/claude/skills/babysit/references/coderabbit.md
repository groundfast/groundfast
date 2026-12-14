# CodeRabbit e threads de review pelo `gh`

A integração com CodeRabbit é **opcional** e vem **pausada por padrão** (`pr-goal.md` §Pausa); comandos do bot só valem com `GROUNDFAST_CODERABBIT=on` no ambiente do usuário. Ler, responder e resolver threads vale sempre.

## Ler, responder, resolver — só pelos scripts

Use `pr-state.sh` (lista threads abertas redigidas) e `gh-thread.sh show|reply|resolve` — nunca `gh api` solto.

- `isResolved: true` já foi tratada — ignore.
- `isOutdated: true` aponta para código alterado depois do comentário — confira se o achado ainda se aplica antes de gastar um ciclo.

## Comandos de chat do bot

Apenas via `gh-thread.sh cr <owner/name> <N> resolve|review|full-review` (o wrapper bloqueia `@coderabbitai approve`).

| Comando | Quando usar |
| :-- | :-- |
| `@coderabbitai review` | re-review incremental dos commits novos |
| `@coderabbitai full review` | review completo do zero — **use após force-push**, vários commits ou `CHANGES_REQUESTED` travado do bot |
| `@coderabbitai resolve` | resolve **todas** as threads do bot de uma vez |

## Regras de julgamento

- **Rate limit e review skipped não são review:** os scripts (`cr-status.sh`, `wait-review.sh`, `pr-goal.sh`) já classificam `rate_limited`/`skipped` e disparam a cobertura interna ([`../../../references/coverage.md`](../../../references/coverage.md)) sem esperar à toa.
- **`CHANGES_REQUESTED` do bot não sai sozinho:** corrigir código e resolver threads mantém a decisão anterior até o bot postar nova review; dispare `@coderabbitai full review` e aguarde.
- **`@coderabbitai resolve` é sempre o último passo**, somente depois de todo achado ter sido tratado de verdade — resolver em massa para limpar o placar fabrica um verde.
