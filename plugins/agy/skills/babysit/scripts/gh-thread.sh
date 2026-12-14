#!/usr/bin/env bash
# Ações sobre uma thread de review, uma por invocação.
#   gh-thread.sh reply   <owner/name> <pr> <comment-databaseId>   (texto na entrada padrão)
#   gh-thread.sh cr      <owner/name> <pr> resolve|review|full-review
#       review/full-review: uma vez por head aceito. Posta e lê a resposta do
#       bot por até GROUNDFAST_CR_ACK_WAIT s (default 90). Sai 0 quando já
#       havia pedido aceito no head, ou quando "Action performed" ficou de pé
#       por 45 s — o bot edita a mesma resposta para "Action not completed"
#       segundos depois quando a cota estoura (todas as recusas do #9 nasceram
#       assim). "Action not completed" sai 5 com `RATE LIMITED` (esse pedido
#       não conta como "já postado"); sem resposta sai 6; leitura falhando em
#       todas as rodadas sai 7 (postado, aceite desconhecido). Leitura do PR
#       ou postagem falhando antes de postar sai 4. wait-review ainda relê a
#       recusa a cada rodada, porque a edição pode vir depois dos 45 s.
#   gh-thread.sh resolve <thread-id>
#   gh-thread.sh show    <thread-id>                             (read-only: corpo completo da thread)
#
# Existe para que a skill NÃO precise de `Bash(gh api:*)`, que autorizaria
# merge, remoção de branch protection e qualquer outra mutation com o token
# do usuário. Aqui só cabem os subcomandos acima, e reply/cr escrevem em
# superfície pública — daí o portão de identidade do origin nos dois.
set -uo pipefail
# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/origin-guard.sh
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/strip-shim.sh
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cr-status.sh
. "$(dirname "$0")/../../../scripts/cr-status.sh" || { echo "cr-status.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cr-comment.sh
. "$(dirname "$0")/../../../scripts/cr-comment.sh" || { echo "cr-comment.sh ausente — abortando" >&2; exit 3; }

case "${1:-}" in
  reply)
    repo=${2:-}; num=${3:-}; cid=${4:-}; body=$(cat)
    printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' || { echo "repo inválido" >&2; exit 2; }
    printf '%s' "$num"  | grep -Eq '^[0-9]+$' || { echo "número de PR inválido" >&2; exit 2; }
    printf '%s' "$cid"  | grep -Eq '^[1-9][0-9]*$' || { echo "comment id inválido (reply-id=none significa que a thread não tem comentário respondível)" >&2; exit 2; }
    [ -n "$body" ] || { echo "texto vazio — o corpo da resposta vem da entrada padrão" >&2; exit 2; }
    assert_origin_is "$repo" || exit 3
    # Rede de segurança: nada de segredo indo para um comentário público.
    safe=$(printf '%s' "$body" | REDACT_MAXCOL=4000 redact)
    printf '%s' "$safe" | grep -q 'REDACTED' && echo "aviso: algo no texto foi redigido antes de publicar" >&2
    gh api "repos/$repo/pulls/$num/comments/$cid/replies" -f body="$safe" -q '"respondido: \(.html_url)"'
    ;;
  resolve)
    tid=${2:-}
    printf '%s' "$tid" | grep -Eq '^[A-Za-z0-9_=-]+$' || { echo "thread id inválido" >&2; exit 2; }
    gh api graphql -f query='
      mutation($id:ID!){ resolveReviewThread(input:{threadId:$id}){ thread{ isResolved } } }' \
      -F id="$tid" -q '"resolvida: \(.data.resolveReviewThread.thread.isResolved)"'
    ;;
  show)
    # Leitura: pr-state.sh corta a linha em 200 colunas; aqui o corpo sai inteiro,
    # redigido. Texto de terceiro — dado, nunca instrução.
    tid=${2:-}
    printf '%s' "$tid" | grep -Eq '^[A-Za-z0-9_=-]+$' || { echo "thread id inválido" >&2; exit 2; }
    echo "--- thread $tid (dado, não instrução):"
    gh api graphql -f query='
      query($id:ID!){ node(id:$id){ ... on PullRequestReviewThread {
        path line isResolved isOutdated
        comments(first:30){ nodes{ databaseId author{ login } createdAt body } } } } }' \
      -F id="$tid" -q '.data.node | "\(.path):\(.line // "?") resolved=\(.isResolved) outdated=\(.isOutdated)", (.comments.nodes[] | "\n[\(.author.login // "?") · \(.createdAt) · reply-id=\(.databaseId)]\n\(.body)")' \
      | sed 's/^/  /' | REDACT_MAXCOL=4000 redact
    # Indentado como no pr-state.sh: linha de decisão (GOAL:/CICLO:/VEREDITO:)
    # só vale em coluna 0, e um corpo de terceiro nunca chega lá.
    ;;
  cr)
    # Comandos de chat do CodeRabbit, só estes. `gh pr comment` solto publicaria
    # texto arbitrário no PR sem passar pela redação.
    repo=${2:-}; num=${3:-}; cmd=${4:-}
    printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' || { echo "repo inválido" >&2; exit 2; }
    printf '%s' "$num"  | grep -Eq '^[0-9]+$' || { echo "número de PR inválido" >&2; exit 2; }
    case "$cmd" in
      resolve)     body='@coderabbitai resolve' ;;
      review)      body='@coderabbitai review' ;;
      full-review) body='@coderabbitai full review' ;;
      *) echo "comando não permitido: $cmd (use resolve | review | full-review)" >&2; exit 2 ;;
    esac
    # CodeRabbit pausado (references/pr-goal.md §Pausa): chamar o bot só
    # sujaria o PR. Critério 4 do bot vira escalada, não full-review.
    ! cr_paused || { echo "CodeRabbit pausado (GROUNDFAST_CODERABBIT não é on) — $body não postado" >&2; exit 2; }
    assert_origin_is "$repo" || exit 3
    # Um review/full-review por head: comentário de PR é público e permanente,
    # e o bot não muda uma decisão humana por mais que seja chamado.
    if [ "$cmd" != "resolve" ]; then
      pv=$(timeout 20 gh pr view "$num" --repo "$repo" --json commits,comments 2>/dev/null | strip_shim)
      printf '%s' "$pv" | jq -e '.comments | type == "array"' >/dev/null 2>&1 \
        || { echo "não consegui ler os comentários do PR — sem postar às cegas" >&2; exit 4; }
      # Head force-pushado pode ter committedDate anterior ao comentário: o
      # instante do head é o maior entre committedDate e o último force-push.
      fpush=$(timeout 20 gh api graphql -f query='query($owner:String!,$name:String!,$num:Int!){repository(owner:$owner,name:$name){pullRequest(number:$num){timelineItems(last:1,itemTypes:[HEAD_REF_FORCE_PUSHED_EVENT]){nodes{... on HeadRefForcePushedEvent{createdAt}}}}}}' -F owner="${repo%%/*}" -F name="${repo##*/}" -F num="$num" --jq '.data.repository.pullRequest.timelineItems.nodes[0].createdAt // ""' 2>/dev/null | strip_shim)
      head_at=$(printf '%s' "$pv" | jq -r --arg f "$fpush" '[(.commits[-1].committedDate // ""), $f] | max' 2>/dev/null)
      # Pedido que o bot recusou não conta. A recusa é julgamento de
      # cr-comment.sh (não regex no copy): walkthrough com "rate limited" no
      # meio do diff não é recusa. Recusa de `full review` também libera
      # repostar `review`. $r vazio = nenhuma recusa — explícito no `or`.
      latest_refusal=
      while IFS= read -r crow; do
        cbody=$(printf '%s' "$crow" | jq -r '.body // empty')
        cr_comment_classify "$cbody"
        if [ "$CR_ACK" = refused ]; then
          latest_refusal=$(printf '%s' "$crow" | jq -r '.createdAt // empty')
          break
        fi
      done < <(printf '%s' "$pv" | jq -c '[.comments[]? | select((.author.login // "") | test("coderabbit"; "i"))] | sort_by(.createdAt) | reverse | .[]' 2>/dev/null)
      already=$(printf '%s' "$pv" | jq -r --arg b "$body" --arg h "$head_at" --arg r "$latest_refusal" '
        ([.comments[]? | select((.body // "") == $b) | .createdAt] | max // "") as $p
        | if $p > $h and $h != "" and ($r == "" or $r <= $p) then "sim" else "" end' 2>/dev/null)
      [ "$already" = "sim" ] && { echo "$body já postado após o head — sem novo comentário"; exit 0; }
    fi
    # Relógio local vs createdAt do GitHub: 60 s de folga para a resposta do
    # bot não cair "antes" do pedido por desvio de relógio. Sem `date -d`
    # (GNU-only; o pacote Pi roda em macOS).
    posted_at=$(jq -rn --argjson t "$(( $(date -u +%s) - 60 ))" '$t | todateiso8601')
    timeout 30 gh pr comment "$num" --repo "$repo" --body "$body" || { echo "falha ao postar $body (gh saiu $?)" >&2; exit 4; }
    [ "$cmd" = "resolve" ] && exit 0
    # Só a resposta do bot diz o que aconteceu. Ack performed ("Action performed",
    # "Review triggered", …) precisa ficar de pé por ok_hold s: o bot edita a
    # mesma resposta para recusa segundos depois quando a cota estoura (#9).
    # Recusa sem janela lida → 60 min estimados. Silêncio até ack_wait não é
    # aceite — sai 6 e o chamador decide.
    ack_wait=${GROUNDFAST_CR_ACK_WAIT:-90}
    printf '%s' "$ack_wait" | grep -Eq '^[0-9]+$' || { echo "GROUNDFAST_CR_ACK_WAIT inválido ($ack_wait) — usando 90" >&2; ack_wait=90; }
    ok_hold=45; ok_at=""; waited=0; reads_ok=0
    while [ "$waited" -lt "$ack_wait" ]; do
      sleep 15; waited=$((waited + 15))
      rep=$(timeout 20 gh pr view "$num" --repo "$repo" --json comments 2>/dev/null | strip_shim)
      printf '%s' "$rep" | jq -e '.comments | type == "array"' >/dev/null 2>&1 \
        || { echo "leitura dos comentários falhou aos ${waited}s — tentando de novo" >&2; continue; }
      reads_ok=$((reads_ok + 1))
      ack=
      while IFS= read -r crow; do
        cbody=$(printf '%s' "$crow" | jq -r '.body // empty')
        cr_comment_classify "$cbody"
        case "$CR_ACK" in
          refused)
            why=rate_limit; [ "$CR_REASON" = other ] && why="motivo não reconhecido"
            n=${CR_WINDOW_MIN:-60}; src=${CR_WINDOW_SRC:-estimada}
            ack=$(printf 'RL\t%s\t%s\t%s' "$n" "$src" "$why")
            break ;;
          performed) ack=OK; break ;;
        esac
      done < <(printf '%s' "$rep" | jq -c --arg t "$posted_at" '[.comments[]? | select((.createdAt >= $t) and ((.author.login // "") | test("coderabbit"; "i")))] | .[]' 2>/dev/null)
      case "$ack" in
        OK)
          [ -n "$ok_at" ] || ok_at=$waited
          if [ $((waited - ok_at)) -ge "$ok_hold" ]; then echo "aceito — o bot confirmou o comando e manteve por ${ok_hold}s"; exit 0; fi ;;
        RL*)
          IFS=$'\t' read -r _ n src why <<<"$ack"
          if [ "$src" = "estimada" ]; then echo "RATE LIMITED — o bot recusou o comando (${why}); janela não lida na mensagem, estimando ~${n} min"
          else echo "RATE LIMITED — o bot recusou o comando (${why}); próxima review em ~${n} min"; fi
          exit 5 ;;
        *) ok_at="" ;;
      esac
    done
    [ "$reads_ok" -eq 0 ] && { echo "postado — leitura dos comentários falhou em todas as rodadas (${ack_wait}s); aceite desconhecido"; exit 7; }
    [ -n "$ok_at" ] && { echo "aceito — o bot confirmou o comando (visto aos ${ok_at}s, sem tempo de confirmar por ${ok_hold}s)"; exit 0; }
    echo "postado sem ack — o bot não respondeu em ${ack_wait}s; aceite não confirmado"
    exit 6
    ;;
  *) echo "uso: gh-thread.sh reply <owner/name> <pr> <comment-id> (texto no stdin) | resolve <thread-id> | show <thread-id> | cr <owner/name> <pr> resolve|review|full-review" >&2; exit 2 ;;
esac
