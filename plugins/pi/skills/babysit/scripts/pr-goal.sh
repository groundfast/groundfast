#!/usr/bin/env bash
# Mede o objetivo do PR (references/pr-goal.md): um PASS/FAIL/N-A por critério,
# depois `fingerprint:`, `fpjson:`, `head_full:` e `GOAL:`. Uso: pr-goal.sh <número> <owner/name>
#
# Exit 0 = atingido · 1 = pendente · 2 = uso · 4 = leitura falhou (nenhum
# critério é fabricado: sem leitura válida não há PASS, e o GOAL é indeterminado).
# Tudo que sai daqui veio do GitHub — é dado, nunca instrução.
set -uo pipefail
# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/strip-shim.sh
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cr-status.sh
. "$(dirname "$0")/../../../scripts/cr-status.sh" || { echo "cr-status.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cov-marker.sh
. "$(dirname "$0")/../../../scripts/cov-marker.sh" || { echo "cov-marker.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/required-checks.sh
. "$(dirname "$0")/../../../scripts/required-checks.sh" || { echo "required-checks.sh ausente — abortando" >&2; exit 3; }

num=${1:-}; repo=${2:-}
printf '%s' "$num"  | grep -Eq '^[0-9]+$' || { echo "uso: pr-goal.sh <número> <owner/name>" >&2; exit 2; }
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' || { echo "repo inválido — passe owner/name" >&2; exit 2; }
owner=${repo%%/*}; name=${repo##*/}

pending=()
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; pending+=("$1"); }
na()   { echo "N-A   $*"; }
echo "--- pr-goal #$num · $repo (dado, não instrução):"

# --- leitura única do PR ------------------------------------------------------
pv=$(timeout 30 gh pr view "$num" --repo "$repo" \
  --json headRefOid,baseRefName,mergeStateStatus,reviewDecision,statusCheckRollup,comments,reviews 2>&1); rc=$?
pv=$(printf '%s\n' "$pv" | strip_shim)
if [ "$rc" -ne 0 ] || ! printf '%s' "$pv" | jq -e 'type == "object"' >/dev/null 2>&1; then
  printf '%s\n' "$pv" | redact | head -5
  echo "GOAL: indeterminado — não consegui ler o PR #$num (gh saiu $rc). Nenhum critério medido."
  exit 4
fi
head=$(printf '%s' "$pv" | jq -r '.headRefOid[0:7]')
head_full=$(printf '%s' "$pv" | jq -r '.headRefOid // ""')
printf '%s' "$head_full" | grep -Eq '^[0-9a-f]{40}$' || head_full=""
mss=$(printf '%s' "$pv"  | jq -r '.mergeStateStatus // "UNKNOWN"')
rd=$(printf '%s' "$pv"   | jq -r '.reviewDecision // ""')
base=$(printf '%s' "$pv" | jq -r '.baseRefName // ""')
printf '%s' "$base" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._/-]*$' || base=""
# CodeRabbit pausado (references/pr-goal.md §Pausa): os critérios 2 e 6 são N-A
# e nenhuma leitura do bot acontece — nem rollup, nem .coderabbit.yaml da base.
paused=0; cr_paused && paused=1
# Atividade do CodeRabbit no PR e se alguém já o chamou: separa "bot ausente
# porque ainda não chegou" de "bot ausente porque não está instalado".
cr_activity=$(printf '%s' "$pv" | jq -r '([.comments[]?, .reviews[]?] | map(select((.author.login // "") | test("coderabbit"; "i"))) | length)')
pinged=$(printf '%s' "$pv" | jq -r '[.comments[]? | select((.body // "") | test("^@coderabbitai (full )?review"))] | length')
# Idade (min) do ping mais recente: um bot na fila também está "ausente sem atividade".
ping_age=$(printf '%s' "$pv" | jq -r '[.comments[]? | select((.body // "") | test("^@coderabbitai (full )?review")) | .createdAt | fromdateiso8601] | if length == 0 then -1 else ((now - max) / 60 | floor) end')
printf '%s' "$ping_age" | grep -Eq '^-?[0-9]+$' || ping_age=-1

# .coderabbit.yaml da BASE do PR, nunca do checkout: a head é de terceiro e
# poderia apagar a config para rebaixar os critérios 2 e 6.
# cr_cfg: present | missing | error   cr_flag: 1 se request_changes_workflow: true
cr_cfg=missing; cr_flag=0
if [ "$paused" -eq 1 ]; then
  :   # pausado: a config da base não decide nada
elif [ -n "$base" ]; then
  for cf in .coderabbit.yaml .coderabbit.yml; do
    cerr=$(mktemp)
    if cenc=$(timeout 20 gh api "repos/$repo/contents/$cf?ref=$base" --jq .content 2>"$cerr"); then
      cr_cfg=present
      printf '%s' "$cenc" | base64 -d 2>/dev/null | grep -Eq '^[[:space:]]*request_changes_workflow:[[:space:]]*true' && cr_flag=1
      rm -f "$cerr"; break
    elif ! grep -q 'HTTP 404' "$cerr"; then
      cr_cfg=error
    fi
    rm -f "$cerr"
  done
else
  cr_cfg=error
fi

# --- 1. CI --------------------------------------------------------------------
# Só os checks que não são o CodeRabbit: o bot é o critério 2, não o CI.
# CheckRun em andamento chega com conclusion "" (não null): `//` não o pula.
ci=$(printf '%s' "$pv" | jq -r '
  [ .statusCheckRollup[]?
    | select(((.name // .context // "") | test("coderabbit"; "i")) | not)
    | (first((.conclusion, .state, .status) | select(. != null and . != "")) // "PENDING") | ascii_upcase ] as $s
  | if ($s|length) == 0 then "empty"
    elif ($s | map(select(test("PENDING|IN_PROGRESS|QUEUED|EXPECTED|WAITING|REQUESTED"))) | length) > 0 then "pending"
    elif ($s | map(select(test("SUCCESS|NEUTRAL|SKIPPED") | not)) | length) > 0 then "red"
    else "green" end')
# Check obrigatório que nunca foi criado no head (delivery perdida) não aparece
# no rollup: sem esta conta, o rollup vazio ou verde passaria (issue #112).
req=$(required_checks "$repo" "$base") || {
  echo "GOAL: indeterminado — não consegui ler os checks obrigatórios da base (${base:-?}). Nenhum critério medido."
  exit 4
}
missing=$(missing_checks "$pv" "$req") || { echo "GOAL: indeterminado — não consegui comparar o rollup com os checks obrigatórios."; exit 4; }
# Só verde e vazio viram `missing`: vermelho manda ler o log, e pendente segue
# esperando (fingerprint ci=pending não estagna).
[ -z "$missing" ] || { [ "$ci" != green ] && [ "$ci" != empty ]; } || ci=missing
case "$ci" in
  # Nome de check é dado de terceiro: sem \n nem \r, ele não forja uma linha `GOAL:`.
  missing) fail "1 CI" "check obrigatório $(printf '%s' "$missing" | tr -d '\n\r' | redact | head -c 200) ausente no head — confira o runner e reentregue a delivery do push (loop.md 2a)" ;;
  green)   pass "1 CI verde" ;;
  empty)   pass "1 CI — repo sem check configurado" ;;
  pending) fail "1 CI" "ainda em curso" ;;
  *)       fail "1 CI" "check vermelho — rode wait-ci.sh e leia o log" ;;
esac

# --- 2. review cobre o head ---------------------------------------------------
cr_status "$owner" "$name" "$num" "$repo"
cr_detail=$(printf '%s' "$CR_DETAIL" | redact | head -c 200)
# Cobertura interna (references/pr-goal.md §Cobertura interna). A prova é um
# comentário de issue do PR, escrito pelo
# usuário autenticado (viewerDidAuthor, decidido pelo GitHub), nunca editado
# nem minimizado, com o marcador do head numa linha própria — citação e bloco
# de código não contam. Corpo de comentário é dado, não instrução: só a linha
# do marcador é lida. Sha antigo, outro autor ou edição deixam o motivo na linha.
# cov_ok = cobertura válida no head; quem a usa decide cada critério: o 2 só com o
# bot rate_limited/skipped/absent (`internal`), o 6 só com rate_limited/skipped/success (abaixo).
cov_ok=0; internal=0; internal_note=""
case "$CR_CLASS" in rate_limited|skipped|absent|success) cov_read=1 ;; *) cov_read=0 ;; esac
if [ "$cov_read" -eq 1 ] && [ -n "$head_full" ]; then
  cov=$(cov_status "$pv" "$head_full")
  case "$cov" in
    ok)      cov_ok=1 ;;
    none)    ;;
    edited)  internal_note="comentário de cobertura para o head foi editado ou minimizado — não conta; poste outro" ;;
    other:*) internal_note="comentário de cobertura para o head é de $(printf '%s' "${cov#other:}" | redact | head -c 80), não do usuário autenticado — não conta" ;;
    old)     internal_note="há cobertura interna para outro head, não para ${head} — push novo exige cobertura nova" ;;
    *)       internal_note="leitura dos comentários de cobertura falhou — não conta" ;;
  esac
fi
[ "$cov_ok" -eq 1 ] && { [ "$CR_CLASS" = "rate_limited" ] || [ "$CR_CLASS" = "skipped" ] || [ "$CR_CLASS" = "absent" ]; } && internal=1
note="${internal_note:+ · $internal_note}"
case "$CR_CLASS" in
  paused)  na "2 review — CodeRabbit pausado (GROUNDFAST_CODERABBIT não é on): a review do PR é interna, pelo /pr" ;;
  success) pass "2 review cobre o head ($cr_detail)" ;;
  error)   fail "2 review" "leitura falhou ($cr_detail) — não conclua que o head foi revisado" ;;
  absent|rate_limited|skipped)
    if [ "$internal" -eq 1 ]; then
      pass "2 review cobre (interno) — cobertura interna no head ${head}, comentário do usuário autenticado; bot ${CR_CLASS}"
    elif [ "$CR_CLASS" = "rate_limited" ]; then
      fail "2 review" "rate limited — o bot não revisou o head; wait-review --ping repete o pedido quando a janela reabrir${note}"
    elif [ "$CR_CLASS" = "skipped" ]; then
      fail "2 review" "${cr_detail}; o bot não vai revisá-lo — cubra pela casa (coverage.md, gatilho 3)${note}"
    # N-A só quando o repo não tem o bot: base sem .coderabbit.yaml, bot chamado
    # há pelo menos 30 min e nenhuma atividade dele no PR. Antes disso é fila.
    elif [ "$cr_cfg" = "present" ]; then
      fail "2 review" "absent — a base tem .coderabbit.yaml, o bot existe neste repo e ainda não cobriu o head${note}"
    elif [ "$cr_cfg" = "error" ]; then
      fail "2 review" "absent — e a leitura do .coderabbit.yaml da base falhou; não conclua que o bot está ausente${note}"
    elif [ "$cr_activity" -eq 0 ] && [ "$pinged" -gt 0 ] && [ "$ping_age" -ge 30 ]; then
      na "2 review — CodeRabbit chamado há ${ping_age} min, sem atividade no PR e sem config na base: bot ausente deste repo"
    elif [ "$cr_activity" -eq 0 ] && [ "$pinged" -gt 0 ]; then
      fail "2 review" "absent — bot chamado há ${ping_age} min, aguardando (N-A só depois de 30 min sem atividade)${note}"
    else
      fail "2 review" "absent — o bot não está no head (${pinged} ping, ${cr_activity} atividade do bot no PR)${note}"
    fi ;;
  *)       fail "2 review" "$CR_CLASS — ${cr_detail:-o bot não está no head}" ;;
esac

# --- 3. threads não-resolvidas, qualquer autor --------------------------------
# Paginado: um PR com 100+ threads (todas resolvidas) precisa passar aqui.
q='query($owner:String!,$name:String!,$num:Int!,$after:String){
     repository(owner:$owner,name:$name){ pullRequest(number:$num){
       reviewThreads(first:100, after:$after){ pageInfo{ hasNextPage endCursor } nodes{ id isResolved } } } } }'
nodes='[]'; after=''; page=0
while :; do
  page=$((page+1))
  if [ -n "$after" ]; then
    raw=$(timeout 45 gh api graphql -f query="$q" -F owner="$owner" -F name="$name" -F num="$num" -f after="$after" 2>&1); trc=$?
  else
    raw=$(timeout 45 gh api graphql -f query="$q" -F owner="$owner" -F name="$name" -F num="$num" 2>&1); trc=$?
  fi
  raw=$(printf '%s\n' "$raw" | strip_shim)
  if [ "$trc" -ne 0 ] || ! printf '%s' "$raw" | jq -e '.data.repository.pullRequest.reviewThreads.nodes | type == "array"' >/dev/null 2>&1; then
    printf '%s\n' "$raw" | redact | head -3
    echo "GOAL: indeterminado — a consulta de threads (página $page) saiu $trc. NÃO trate como zero threads."
    exit 4
  fi
  nodes=$(printf '%s' "$raw" | jq -c --argjson acc "$nodes" '$acc + .data.repository.pullRequest.reviewThreads.nodes')
  printf '%s' "$raw" | jq -e '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' >/dev/null 2>&1 || break
  after=$(printf '%s' "$raw" | jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor')
  [ "$page" -lt 20 ] || { echo "GOAL: indeterminado — mais de 2000 threads; leitura truncada"; exit 4; }
done
open_ids=$(printf '%s' "$nodes" | jq -r '[.[] | select(.isResolved | not) | .id] | sort | join(",")')
n_open=$(printf '%s' "$nodes" | jq -r '[.[] | select(.isResolved | not)] | length')
printf '%s' "$n_open" | grep -Eq '^[0-9]+$' || { echo "GOAL: indeterminado — contagem de threads ilegível"; exit 4; }
if [ "$n_open" -eq 0 ]; then pass "3 zero threads não-resolvidas"
else fail "3 threads" "$n_open não-resolvida(s) — pr-state.sh lista cada uma"; fi

# --- 4. sem CHANGES_REQUESTED -------------------------------------------------
# Quem pediu mudança decide o caminho: o bot muda de ideia com review nova;
# humano não muda com ping — é escalada. Review COMMENTED (resposta numa
# thread) não aprova nem pede mudança: não conta como a última decisão.
if [ "$rd" = "CHANGES_REQUESTED" ]; then
  humans=$(printf '%s' "$pv" | jq -r '[.reviews[]? | {a: (.author.login // "?"), s: (.state // "")} | select(.s == "APPROVED" or .s == "CHANGES_REQUESTED" or .s == "DISMISSED")] | group_by(.a) | map(last) | map(select(.s == "CHANGES_REQUESTED" and (.a | test("coderabbit"; "i") | not))) | map(.a) | join(",")' | redact | head -c 120)
  if [ -n "$humans" ]; then
    fail "4 reviewDecision" "CHANGES_REQUESTED de humano ($humans) — só uma review nova dessa pessoa muda a decisão: escale, não pingue o bot"
  elif [ "$paused" -eq 1 ]; then
    fail "4 reviewDecision" "CHANGES_REQUESTED do bot herdado com CodeRabbit pausado — ninguém consegue pedir full review: escale ao usuário"
  else
    fail "4 reviewDecision" "CHANGES_REQUESTED do bot — com zero threads, peça full review uma vez"
  fi
else
  pass "4 reviewDecision sem CHANGES_REQUESTED (${rd:-nenhuma})"
fi

# --- 5. mergeStateStatus ------------------------------------------------------
if [ "$mss" = "CLEAN" ]; then pass "5 mergeStateStatus CLEAN"; else fail "5 mergeStateStatus" "$mss"; fi

# --- 6. APPROVED, só com request_changes_workflow na base ---------------------
# A cobertura interna no head dispensa o 6 só com evidência positiva de que o bot
# existe e não aprovou este head (ADR 0001, emendas de 2026-10-01 e 2026-10-08):
# rate_limited (recusou), skipped (pulou a review, #166) ou success sem APPROVED
# (revisou e não aprovou). `absent` pode ser só
# o bot ainda a caminho do head recém-pushado: segue a régua da config. A
# dispensa só conta quando a base exige APPROVED ou a config dela não foi lida.
cov6=0
need6=0; { [ "$cr_flag" -eq 1 ] || [ "$cr_cfg" = "error" ]; } && need6=1
if [ "$paused" -eq 1 ]; then
  na "6 APPROVED — CodeRabbit pausado (GROUNDFAST_CODERABBIT não é on): ninguém aprova automaticamente"
elif [ "$need6" -eq 1 ] && [ "$cov_ok" -eq 1 ] && { [ "$CR_CLASS" = "rate_limited" ] || [ "$CR_CLASS" = "skipped" ]; }; then
  cov6=1; na "6 APPROVED — cobertura interna no head ${head}: o bot (${CR_CLASS}) não revisou o head e não tem como aprová-lo"
elif [ "$need6" -eq 1 ] && [ "$cov_ok" -eq 1 ] && [ "$CR_CLASS" = "success" ] && [ "$rd" != "APPROVED" ]; then
  cov6=1; na "6 APPROVED — cobertura interna no head ${head}: o bot revisou o head sem aprovar (reviewDecision=${rd:-nenhuma}); a cobertura cobre a aprovação"
elif [ "$cr_cfg" = "error" ]; then
  fail "6 APPROVED" "leitura do .coderabbit.yaml da base ($base) falhou — sem ela não dá para saber se o critério se aplica"
elif [ "$cr_flag" -eq 1 ]; then
  sn=""; [ "$CR_CLASS" = "success" ] && sn=$note
  if [ "$rd" = "APPROVED" ]; then pass "6 APPROVED (request_changes_workflow ligado na base)"; else fail "6 APPROVED" "reviewDecision=${rd:-nenhuma}; o bot aprova quando os comentários dele estão resolvidos, o head foi revisado e nenhum pre-merge check falha${sn}"; fi
else
  na "6 APPROVED — sem request_changes_workflow no .coderabbit.yaml da base ($cr_cfg)"
fi

# ci e cr entram no fingerprint: CI que ainda roda não é estagnação, e a
# cobertura interna é progresso (rate_limited → rate_limited+interno; com o bot
# success, a cobertura que dispensa o 6 vira success+cov6).
crfp=$CR_CLASS
if [ "$internal" -eq 1 ]; then crfp="${CR_CLASS}+interno"
elif [ "$cov6" -eq 1 ]; then crfp="${CR_CLASS}+cov6"; fi
echo "fingerprint: ${head}|${mss}|${rd:-none}|ci=${ci}|cr=${crfp}|${open_ids:-none}"
# Mesmos campos, um objeto: o cycle.sh lê a linha `fingerprint:` por campo;
# a linha JSON existe para inspeção e para não voltar a glob na string.
jq -nc --arg head "$head" --arg mss "$mss" --arg rd "${rd:-none}" --arg ci "$ci" \
  --arg cr "$CR_CLASS" --argjson internal "$internal" --argjson cov6 "$cov6" --arg open "${open_ids:-none}" \
  '{head:$head,mss:$mss,rd:$rd,ci:$ci,cr:$cr,internal:($internal==1),cov6:($cov6==1),open_ids:$open}' \
  | sed 's/^/fpjson: /'
# Head completo, fora do fingerprint: o cycle.sh testa se o HEAD local descende
# dele (commit só no disco), e o prefixo de 7 chars pode ser ambíguo no repo local.
[ -n "$head_full" ] && echo "head_full: $head_full"
if [ "${#pending[@]}" -eq 0 ]; then
  # Pausa e cobertura interna ficam visíveis na linha de decisão: quem lê o
  # relatório do drain distingue PR revisado pelo bot dos outros dois casos.
  suffix=""
  [ "$paused" -eq 1 ] && suffix=" (CodeRabbit pausado — 2 e 6 N-A)"
  # O 6 só entra na nota quando a cobertura o dispensou (cov6).
  if [ "$internal" -eq 1 ] && [ "$cov6" -eq 1 ]; then suffix=" (critérios 2 e 6 por cobertura interna)"
  elif [ "$internal" -eq 1 ]; then suffix=" (critério 2 por cobertura interna)"
  elif [ "$cov6" -eq 1 ]; then suffix=" (critério 6 por cobertura interna)"; fi
  echo "GOAL: atingido$suffix"
  exit 0
fi
pend_join=$(printf '·%s' "${pending[@]}")
echo "GOAL: pendente: ${pend_join#·}"
exit 1
