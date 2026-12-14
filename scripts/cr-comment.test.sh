#!/usr/bin/env bash
# Classificador de prosa do CodeRabbit — sem rede.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=./cr-comment.sh
. "$here/cr-comment.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }

unset TYPESAFE_API_KEY
export GROUNDFAST_CR_JUDGE=heuristic

classify() { cr_comment_classify "$1"; }

classify $'Action performed — review started'
[ "$CR_ACK" = performed ] && [ "$CR_REASON" = none ] || fail "performed: $CR_ACK $CR_REASON"

# #9: recusas nasceram assim, antes da edição para Action not completed.
classify $'Review triggered'
[ "$CR_ACK" = performed ] || fail "review triggered deveria ser performed: $CR_ACK"

classify $'Action not completed\nReview rate limited\nYour next included review will be available in 15 minutes'
[ "$CR_ACK" = refused ] || fail "rl ack: $CR_ACK"
[ "$CR_REASON" = rate_limit ] || fail "rl reason: $CR_REASON"
[ "$CR_WINDOW_MIN" = 15 ] || fail "rl window: $CR_WINDOW_MIN"
[ "$CR_WINDOW_SRC" = lida ] || fail "rl src: $CR_WINDOW_SRC"

classify $'Action not completed\nReview rate limited\nYour next included review will be available in 2 hours'
[ "$CR_WINDOW_MIN" = 120 ] || fail "hours: $CR_WINDOW_MIN"

classify $'Action not completed\nsomething else'
[ "$CR_ACK" = refused ] || fail "refused sem rl: $CR_ACK"
[ "$CR_REASON" = other ] || fail "reason other: $CR_REASON"
[ "$CR_WINDOW_MIN" = 60 ] || fail "estimada: $CR_WINDOW_MIN"
[ "$CR_WINDOW_SRC" = estimada ] || fail "src estimada: $CR_WINDOW_SRC"

# Walkthrough com "rate limited" no meio não é recusa de comando.
classify $'Walkthrough\nThe diff mentions a rate limited cache in src/foo.ts:12.'
[ "$CR_ACK" = unknown ] || fail "walkthrough: $CR_ACK"
[ "$CR_REASON" = none ] || fail "walkthrough reason: $CR_REASON"

# Walkthrough citando a frase de recusa também não é ack.
classify $'Walkthrough\nTreat Action not completed as a refusal.'
[ "$CR_ACK" = unknown ] || fail "walkthrough action not completed: $CR_ACK"
classify $'Walkthrough\nMentions Action not performed in the diff.'
[ "$CR_ACK" = unknown ] || fail "walkthrough action not performed: $CR_ACK"

# Description do check (sem Action not completed).
classify $'Review rate limited — quota exceeded'
[ "$CR_ACK" = refused ] && [ "$CR_REASON" = rate_limit ] || fail "check desc: $CR_ACK $CR_REASON"

classify ''
[ "$CR_ACK" = none ] || fail "vazio: $CR_ACK"

# TypeSafe: curl falso, chave presente, confiança alta substitui ack.
fake=$(mktemp -d)
trap 'rm -rf "$fake"' EXIT
cat >"$fake/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
out=""
printf '%s\n' "$@" >"${0%/*}/argv"
while [ $# -gt 0 ]; do
  case "$1" in
    -H) case "$2" in @*) cat "${2#@}" >>"${0%/*}/hdr" ;; esac; shift 2 ;;
    -o) out=$2; shift 2 ;;
    -w) shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$out" ] || exit 1
[ "${FAKE_CURL_EXIT:-0}" = 0 ] || exit "$FAKE_CURL_EXIT"
printf '%s' '{"answers":{"ack":{"type":"choice","choice":"refused","confidence":0.91},"rate_limit":{"type":"noul","noul":0.88}}}' >"$out"
echo 200
SH
chmod +x "$fake/curl"

classify $'Action performed — review started'
[ "$CR_ACK" = performed ] || fail "heuristic ainda performed"
PATH="$fake:$PATH" GROUNDFAST_CR_JUDGE=typesafe TYPESAFE_API_KEY=sk-segredo-argv \
  classify $'Action performed — review started'
[ "$CR_ACK" = refused ] || fail "typesafe ack: $CR_ACK"
[ "$CR_REASON" = rate_limit ] || fail "typesafe reason: $CR_REASON"
[ "$CR_JUDGE" = typesafe ] || fail "judge: $CR_JUDGE"
# Segredo nunca em argv: a chave chega ao curl só pelo arquivo do -H @.
! grep -q sk-segredo-argv "$fake/argv" || fail "chave no argv do curl"
grep -qx 'Authorization: Bearer sk-segredo-argv' "$fake/hdr" || fail "header de auth não chegou por arquivo"
# Janela não veio do modelo: recusa sem "available in" estima 60.
[ "$CR_WINDOW_MIN" = 60 ] || fail "typesafe window: $CR_WINDOW_MIN"
# O arquivo com a chave some depois do curl, com sucesso ou falha.
mkdir "$fake/t"
TMPDIR="$fake/t" PATH="$fake:$PATH" GROUNDFAST_CR_JUDGE=typesafe TYPESAFE_API_KEY=sk-segredo-argv \
  classify $'Action performed — review started'
[ -z "$(ls -A "$fake/t")" ] || fail "arquivo temporário sobrou após curl ok: $(ls -A "$fake/t")"
TMPDIR="$fake/t" FAKE_CURL_EXIT=7 PATH="$fake:$PATH" GROUNDFAST_CR_JUDGE=typesafe TYPESAFE_API_KEY=sk-segredo-argv \
  classify $'Action performed — review started'
[ -z "$(ls -A "$fake/t")" ] || fail "arquivo temporário sobrou após curl falho: $(ls -A "$fake/t")"
[ "$CR_JUDGE" != typesafe ] || fail "curl falho não caiu na heurística"
# Chave com quebra de linha injetaria header: recusada, sem chamar o curl.
: >"$fake/argv"
PATH="$fake:$PATH" GROUNDFAST_CR_JUDGE=typesafe TYPESAFE_API_KEY=$'k\nX-Injetado: 1' \
  classify $'Action performed — review started'
[ ! -s "$fake/argv" ] || fail "chave com quebra de linha chegou ao curl"
[ "$CR_JUDGE" != typesafe ] || fail "chave com quebra de linha usada"

# A janela entra no $(( )) do wait-review: validar só uma linha deixaria
# `a[$(cmd)]` passar junto de um número na linha seguinte. Em en_US.UTF-8,
# `[0-9]` casa `²`.
# `²` só discrimina num locale em que `[0-9]` o casa; sem ele, fica pulado.
bad=($'a[$(touch x)]\n5' 1234567)
if LC_ALL=en_US.UTF-8 bash -c '[[ ² =~ ^[0-9]$ ]]' 2>/dev/null; then bad+=('²'); else echo "pulado: janela '²' (sem en_US.UTF-8 em que [0-9] casa ²)"; fi
lc_prev=${LC_ALL-}; LC_ALL=en_US.UTF-8
for w in "${bad[@]}"; do
  cr_comment_apply_json "$(jq -nc --arg w "$w" '{ack:"refused",reason:"rate_limit",window_min:$w,window_src:"lida"}')"
  [ -z "$CR_WINDOW_MIN" ] && [ "$CR_WINDOW_SRC" = none ] || fail "janela inválida aceita: $(printf '%q' "$CR_WINDOW_MIN")"
done
LC_ALL=$lc_prev
cr_comment_apply_json '{"ack":"refused","reason":"rate_limit","window_min":15,"window_src":"lida"}'
[ "$CR_WINDOW_MIN" = 15 ] || fail "janela válida recusada: $CR_WINDOW_MIN"

echo "ok cr-comment"
