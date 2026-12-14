# Classifica o CodeRabbit no head exclusivamente pelo statusCheckRollup GraphQL
# autenticado por ator/app (StatusContext.creator.login ou CheckRun.checkSuite.app.slug
# = coderabbitai / coderabbitai[bot]). `gh pr checks` não expõe autor nem app e,
# portanto, não entra na classificação (evita forja em qualquer classe, T92).
# Sourced — não é executável. Seta CR_CLASS CR_DETAIL CR_HEAD CR_BOT.
#
# CR_CLASS: paused | rate_limited | skipped | success | pending | attention | absent | error
# paused é o default: só GROUNDFAST_CODERABBIT=on liga o bot (references/pr-goal.md
# §Pausa) e a pausa sai antes de qualquer leitura: `cr_paused` é a única definição.
# No rollup vale a entrada autêntica do bot mais recente (createdAt/completedAt/startedAt).
# Precedência: rate_limited (a description/title/summary diz "Review rate limited" —
# o state vem SUCCESS, mas o head NÃO foi revisado) → skipped (a primeira linha não
# vazia começa com "Review skipped", como no PR de bot sem vaga de review do #166:
# state SUCCESS, head NÃO revisado) → success → pending → attention → absent (nenhuma
# entrada autêntica do bot) → error (graphql morto ou jq que não parseou: falta de
# evidência não é evidência de ausência).
# shellcheck source=strip-shim.sh
. "$(dirname "${BASH_SOURCE[0]}")/strip-shim.sh" || return 3
# shellcheck source=cr-comment.sh
. "$(dirname "${BASH_SOURCE[0]}")/cr-comment.sh" || return 3

# Pausa do CodeRabbit: pausado por padrão. Só o valor exato `on` liga o bot; `off`
# e a variável ausente pausam. Outro valor não vazio é provavelmente um typo
# (ON, 1, true) — avisa e segue pausado (fail-closed: o bot desligado é o default).
cr_paused() {
  case "${GROUNDFAST_CODERABBIT:-}" in
    on)     return 1 ;;
    off|"") return 0 ;;
    *)      echo "GROUNDFAST_CODERABBIT='${GROUNDFAST_CODERABBIT}' não é reconhecido (só 'on' liga) — CodeRabbit segue pausado" >&2; return 0 ;;
  esac
}

# A description do bot começa com "Review skipped" (ex.: "Review skipped: bot
# user not eligible for review"). Só o começo da primeira linha não vazia: a
# frase no meio de outro texto não é o status do bot.
cr_desc_skipped() {
  tr '\r' '\n' <<< "$1" | awk '!seen && /[^[:space:]]/ { seen = 1; ok = (tolower($0) ~ /^[[:space:]]*review skipped/) } END { exit (ok ? 0 : 1) }'
}

cr_status() {
  local owner="$1" name="$2" num="$3" repo="$4"
  local fr frc line rollup rollup_desc_all rollup_desc truncated
  CR_CLASS=error
  CR_DETAIL=
  CR_HEAD=
  CR_BOT=
  export CR_CLASS CR_DETAIL CR_HEAD CR_BOT
  if cr_paused; then
    CR_CLASS=paused; CR_DETAIL="CodeRabbit pausado (GROUNDFAST_CODERABBIT não é on)"
    return 0
  fi

  frc=0
  fr=$(timeout 30 gh api graphql -f query='
    query($owner:String!,$name:String!,$num:Int!){
      repository(owner:$owner,name:$name){ pullRequest(number:$num){
        commits(last:1){ nodes{ commit{ oid committedDate
          statusCheckRollup{ contexts(last:100){ pageInfo{ hasPreviousPage } nodes{
            __typename
            ... on StatusContext{ context state description createdAt creator{ login } }
            ... on CheckRun{ name conclusion status title summary completedAt startedAt checkSuite{ app{ slug } } } } } } } } } } } }' \
    -F owner="$owner" -F name="$name" -F num="$num" 2>&1) || frc=$?
  fr=$(printf '%s\n' "$fr" | strip_shim)

  rollup=error
  if [ "$frc" -eq 0 ] && [ -n "$fr" ] \
     && [ "$(printf '%s' "$fr" | jq -r '.data.repository.pullRequest // "null"' 2>/dev/null)" != "null" ]; then
    CR_HEAD=$(printf '%s' "$fr" | jq -r '
      .data.repository.pullRequest.commits.nodes[0].commit
      | "head:       \(.oid[0:7]) em \(.committedDate)"')
    line=$(printf '%s' "$fr" | jq -r '
      .data.repository.pullRequest.commits.nodes[0].commit as $c
      | [ $c.statusCheckRollup.contexts.nodes[]?
          | (if .__typename == "StatusContext" then (.creator.login // "")
             elif .__typename == "CheckRun" then (.checkSuite.app.slug // "")
             else "" end) as $actor
          | { n: (.context // .name // ""), s: (.state // .conclusion // .status // ""),
              t: (.createdAt // .completedAt // .startedAt // ""), a: $actor }
          | select((.a | ascii_downcase | test("^coderabbitai(\\[bot\\])?$"))
                   and (.n | test("coderabbit"; "i"))) ]
      | sort_by(.t) | reverse | .[0]
      | if . == null then "absent\t"
        elif (.s | ascii_downcase) == "success" then "success\t\(.n) \(.s)"
        elif (.s | ascii_downcase | test("pending|in_progress|queued")) then "pending\t\(.n) \(.s)"
        else "attention\t\(.n) \(.s)"
        end' 2>/dev/null) || line="error	jq não parseou o rollup"
    rollup=${line%%	*}
    [ -z "$rollup" ] && { rollup=error; line="error	rollup vazio"; }
    if [ "$rollup" = "absent" ]; then
      truncated=$(printf '%s' "$fr" | jq -r '
        .data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.hasPreviousPage // false' 2>/dev/null) || truncated=false
      if [ "$truncated" = "true" ]; then
        rollup=error
        line="error	rollup truncado (>100 contexts)"
      fi
    fi
    # Description/title/summary são texto do bot: junta todos os campos não-vazios
    # (preservando quebras de linha) para classificação, e usa o primeiro não-vazio
    # em linha única ao compor CR_BOT/CR_DETAIL. O corte fica com quem imprime,
    # depois do redact — cortar antes parte o segredo ao meio.
    rollup_desc_all=$(printf '%s' "$fr" | jq -r '
      .data.repository.pullRequest.commits.nodes[0].commit as $c
      | [ $c.statusCheckRollup.contexts.nodes[]?
          | (if .__typename == "StatusContext" then (.creator.login // "")
             elif .__typename == "CheckRun" then (.checkSuite.app.slug // "")
             else "" end) as $actor
          | { n: (.context // .name // ""),
              d: ([.description, .title, .summary] | map(select(type == "string" and length > 0)) | join("\n")),
              t: (.createdAt // .completedAt // .startedAt // ""), a: $actor }
          | select((.a | ascii_downcase | test("^coderabbitai(\\[bot\\])?$"))
                   and (.n | test("coderabbit"; "i"))) ]
      | sort_by(.t) | reverse | .[0] | if . == null then empty else .d end' 2>/dev/null) || rollup_desc_all=
    rollup_desc=$(printf '%s' "$fr" | jq -r '
      .data.repository.pullRequest.commits.nodes[0].commit as $c
      | [ $c.statusCheckRollup.contexts.nodes[]?
          | (if .__typename == "StatusContext" then (.creator.login // "")
             elif .__typename == "CheckRun" then (.checkSuite.app.slug // "")
             else "" end) as $actor
          | { n: (.context // .name // ""),
              d: ([.description, .title, .summary] | map(select(type == "string" and length > 0)) | .[0] // "" | gsub("[\r\n]"; " ")),
              t: (.createdAt // .completedAt // .startedAt // ""), a: $actor }
          | select((.a | ascii_downcase | test("^coderabbitai(\\[bot\\])?$"))
                   and (.n | test("coderabbit"; "i"))) ]
      | sort_by(.t) | reverse | .[0] | if . == null then empty else .d end' 2>/dev/null) || rollup_desc=
    if [ -n "$rollup_desc_all" ] && [ "$rollup" != error ] && [ "$rollup" != absent ]; then
      cr_comment_classify "$rollup_desc_all"
      if [ "$CR_REASON" = rate_limit ]; then
        rollup=rate_limited
        line="rate_limited	${line#*	} — ${rollup_desc}"
      elif cr_desc_skipped "$rollup_desc_all"; then
        rollup=skipped
        line="skipped	${line#*	} — ${rollup_desc}"
      fi
    fi
    CR_BOT="coderabbit: ${line#*	}"
    [ "$rollup" = "absent" ] && CR_BOT="coderabbit: (ausente do rollup do head)"
    [ "$rollup" = "error" ] && CR_DETAIL="${line#*	}"
  else
    CR_DETAIL="graphql exit $frc: $fr"   # inteiro: quem imprime redige e só então corta
  fi

  case "$rollup" in
    rate_limited)
      CR_CLASS=rate_limited; CR_DETAIL="rate limited — o bot não revisou o head (rollup: ${CR_BOT#coderabbit: })" ;;
    skipped)
      CR_CLASS=skipped; CR_DETAIL="review skipped — o bot pulou a review deste head (rollup: ${CR_BOT#coderabbit: })" ;;
    success)
      CR_CLASS=success; CR_DETAIL="rollup success" ;;
    pending)
      CR_CLASS=pending; CR_DETAIL="rollup pending" ;;
    attention)
      CR_CLASS=attention; CR_DETAIL="${CR_BOT#coderabbit: }" ;;
    absent)
      CR_CLASS=absent; CR_DETAIL="ausente do rollup" ;;
    *)
      CR_CLASS=error; CR_DETAIL="(rollup error) ${CR_DETAIL:-leitura do rollup falhou}" ;;   # estado antes do texto de terceiro: o corte leva só o fim
  esac
  # Nome de check vem do YAML da head: sem quebra de linha, para não forjar
  # uma linha de decisão (GOAL:/VEREDITO:) em coluna 0.
  CR_DETAIL=$(printf '%s' "$CR_DETAIL" | tr -d '\n\r')
  CR_BOT=$(printf '%s' "$CR_BOT" | tr -d '\n\r')
}
