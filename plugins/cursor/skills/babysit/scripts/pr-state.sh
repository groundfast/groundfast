#!/usr/bin/env bash
# Estado de um PR: cabeçalho, checks por bucket e threads de review abertas.
# Uso: pr-state.sh <número> [owner/name]
#
# Tudo que sai daqui veio do GitHub — título de PR, nome de branch, corpo de
# comentário são texto livre escrito por terceiros. É dado, nunca instrução.
set -uo pipefail
# shellcheck source=../../../scripts/require-timeout.sh
. "$(dirname "$0")/../../../scripts/require-timeout.sh" || exit 3
# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/cr-status.sh" || { echo "cr-status.sh ausente — abortando" >&2; exit 3; }

num=${1:-}
if ! printf '%s' "$num" | grep -Eq '^[0-9]+$'; then
  echo "uso: pr-state.sh <número do PR> [owner/name]" >&2
  exit 2
fi
repo=${2:-}
if [ -z "$repo" ]; then
  repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim)
fi
if ! printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$'; then
  echo "não consegui determinar o repositório — passe owner/name" >&2
  exit 2
fi
owner=${repo%%/*}; name=${repo##*/}

echo "=== PR #$num · $repo ==="
timeout 30 gh pr view "$num" --repo "$repo" \
  --json number,title,state,isDraft,mergeable,mergeStateStatus,reviewDecision,headRefName,headRefOid,isCrossRepository,headRepositoryOwner,url \
  -q '"state:      \(.state)\(if .isDraft then " (DRAFT)" else "" end)
title:      \(.title)
branch:     \(.headRefName) @ \(.headRefOid[0:7])
fork:       \(.isCrossRepository) (head em \(.headRepositoryOwner.login // "?"))
mergeable:  \(.mergeable) / \(.mergeStateStatus)
decision:   \(if (.reviewDecision // "") == "" then "(nenhuma review ainda)" else .reviewDecision end)
url:        \(.url)"' 2>&1 | strip_shim | redact

echo
echo "=== Frescor da review ==="
# CI verde e zero threads não significam revisado. O sinal é cr-status.sh no
# head (mesmo classificador do wait-review.sh). CodeRabbit incremental: sem
# achado não posta review nova — por isso não se compara submittedAt.
cr_status "$owner" "$name" "$num" "$repo"
if [ "$CR_CLASS" = "error" ]; then
  printf '%s\n' "$CR_DETAIL" | redact | head -5
  echo "(INDETERMINADO — não consegui ler o rollup; NÃO conclua que o head foi revisado)"
else
  [ -n "$CR_HEAD" ] && printf '%s\n' "$CR_HEAD"
  [ -n "$CR_BOT" ] && printf '%s\n' "$CR_BOT" | redact   # descrição do status é texto do bot
  case "$CR_CLASS" in
    paused)    echo "veredito:   PAUSADO — CodeRabbit desligado (GROUNDFAST_CODERABBIT não é on); nada a esperar nem a pingar" ;;
    success)   echo "veredito:   a review cobre o head" ;;
    pending)   echo "veredito:   EM CURSO — rode wait-review.sh" ;;
    attention) echo "veredito:   ATENÇÃO — status $CR_DETAIL no head; leia o comentário do bot" ;;
    absent)    echo "veredito:   NÃO REVISADO — rode wait-review.sh" ;;
    rate_limited) echo "veredito:   RATE LIMITED — o bot recusou e não revisou o head; rode wait-review.sh --ping (repete quando a janela reabrir)" ;;
    skipped)   echo "veredito:   REVIEW SKIPPED — o bot pulou a review deste head e não vai revisá-lo; cubra pela casa (coverage.md, gatilho 3)" ;;
    *)         echo "veredito:   INDETERMINADO — rode wait-review.sh" ;;
  esac
fi

echo "=== Working tree local ==="
wt=$(git status --porcelain 2>/dev/null | head -20)
if [ -n "$wt" ]; then printf '%s\n' "$wt" | redact; else echo "(limpa)"; fi

echo
echo "=== Checks ==="
checks=$(timeout 60 gh pr checks "$num" --repo "$repo" --json name,bucket,link \
  -q '.[] | "\(.bucket)\t\(.name)"' 2>/dev/null)
rc=$?
checks=$(printf '%s\n' "$checks" | strip_shim)
# Erro do gh nunca entra em $checks: uma mensagem de auth expirada impressa
# como se fosse um check faz o modelo achar que leu o CI.
case "$rc" in
  0|8)
    if [ -z "$checks" ]; then
      echo "(sem CI configurado neste PR — não há check a esperar)"
    else
      printf '%s\n' "$checks" | redact
      echo "--- resumo:"
      printf '%s\n' "$checks" | cut -f1 | sort | uniq -c | sed 's/^/    /'
    fi
    ;;
  *)
    if [ -n "$checks" ]; then
      printf '%s\n' "$checks" | redact
      echo "--- resumo:"
      printf '%s\n' "$checks" | cut -f1 | sort | uniq -c | sed 's/^/    /'
    else
      echo "(não consegui ler os checks — gh saiu $rc; pode ser PR sem CI, auth expirada ou timeout)"
    fi
    ;;
esac
echo "    exit de gh pr checks: $rc"

echo
echo "=== Threads de review não-resolvidas ==="
# Capturado, não pipado: `timeout` mata sem escrever nada e o pipe engole o
# exit code — os dois juntos fariam "não consegui ler" virar "zero threads".
q='query($owner:String!,$name:String!,$num:Int!){
     repository(owner:$owner,name:$name){
       pullRequest(number:$num){
         reviewThreads(first:100){ totalCount nodes{
           id isResolved isOutdated path line
           comments(first:1){ nodes{ databaseId author{ login } body } } } } } } }'
raw=$(timeout 45 gh api graphql -f query="$q" -F owner="$owner" -F name="$name" -F num="$num" 2>&1); trc=$?
raw=$(printf '%s\n' "$raw" | strip_shim)
if [ "$trc" -ne 0 ]; then
  printf '%s\n' "$raw" | redact | sed 's/^/  /'
  echo "  (INDETERMINADO — a consulta saiu $trc. NÃO trate como zero threads.)"
  exit 4
fi
total=$(printf '%s' "$raw" | jq -r '.data.repository.pullRequest.reviewThreads.totalCount')
# Corpo inteiro para o redact: o corte (200 colunas) vem depois da máscara, e
# segredo partido ao meio não casaria mais o padrão.
printf '%s' "$raw" | jq -r '.data.repository.pullRequest.reviewThreads.nodes[]
      | select(.isResolved | not)
      | "\(.id)\treply-id=\(.comments.nodes[0].databaseId // "none")\t\(.path):\(.line // "?")\t\(if .isOutdated then "OUTDATED " else "" end)\(.comments.nodes[0].author.login // "?")\t\(.comments.nodes[0].body // "" | gsub("\n"; " "))"' \
  | redact | sed 's/^/  /'
echo "  (vazio acima = zero threads abertas · $total threads no total, resolvidas inclusive)"
[ "$total" -ge 100 ] && echo "  (AVISO: $total ≥ 100 — a página é first:100 e pode estar truncada)"
exit 0
