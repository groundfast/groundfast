# Classifica prosa do CodeRabbit num julgamento tipado.
# Sourced ou executável. Entrada: corpo do comentário/description na stdin.
#
# Seta:
#   CR_ACK        performed | refused | unknown | none
#   CR_REASON     rate_limit | other | none
#   CR_WINDOW_MIN inteiro de minutos, ou vazio
#   CR_WINDOW_SRC lida | estimada | none
#   CR_JUDGE      heuristic | typesafe
#
# Heurística é o padrão (offline, sem chave). Com TYPESAFE_API_KEY e
# GROUNDFAST_CR_JUDGE=auto|typesafe (overlay opcional), um Choice+Noul do Jev
# pode substituir ack/reason quando a confiança do Choice ≥ 0,6. A janela continua sendo um
# número copiado do texto (pré-parse), nunca inventada pelo modelo.
# GROUNDFAST_CR_JUDGE=heuristic força a heurística (os testes fazem isso).
#
# stdout do executável: uma linha JSON. Nada de segredo.
cr_comment_reset() {
  CR_ACK=none
  CR_REASON=none
  CR_WINDOW_MIN=
  CR_WINDOW_SRC=none
  CR_JUDGE=heuristic
}

cr_comment_apply_json() {
  local json="$1"
  CR_ACK=$(printf '%s' "$json" | jq -r '.ack // "none"')
  CR_REASON=$(printf '%s' "$json" | jq -r '.reason // "none"')
  CR_WINDOW_MIN=$(printf '%s' "$json" | jq -r '.window_min // empty')
  CR_WINDOW_SRC=$(printf '%s' "$json" | jq -r '.window_src // "none"')
  case "$CR_ACK" in performed|refused|unknown|none) ;; *) CR_ACK=unknown ;; esac
  case "$CR_REASON" in rate_limit|other|none) ;; *) CR_REASON=none ;; esac
  case "$CR_WINDOW_SRC" in lida|estimada|none) ;; *) CR_WINDOW_SRC=none ;; esac
  # Entra no $(( )) do wait-review: a string inteira, dígitos ASCII, teto de 6.
  if [ -n "$CR_WINDOW_MIN" ] && ! [[ $CR_WINDOW_MIN =~ ^[0123456789]{1,6}$ ]]; then
    CR_WINDOW_MIN=
    CR_WINDOW_SRC=none
  fi
}

# Números de janela: só o contrato "available in N minute(s)|hour(s)".
# Outro "N min" no walkthrough não conta como lida.
cr_comment_heuristic() {
  local body="$1" json
  json=$(jq -nc --arg b "$body" '
    ($b | ascii_downcase) as $t
    | (if ($b | test("^\\s*$")) then "none"
       elif ($t | test("(^|\\n)[[:space:]]*action not completed")
            or test("(^|\\n)[[:space:]]*review rate limited")
            or test("(^|\\n)[[:space:]]*action not performed")) then "refused"
       elif ($t | test("action performed")
            or test("review triggered")
            or test("command accepted")) then "performed"
       else "unknown" end) as $ack
    | ($t | test("rate limit") or test("quota")) as $rl
    | ($b | capture("available in (?<n>[0-9]+) (?<u>minute|minutes|hour|hours)"; "i") // null) as $w
    | (if $w == null then null
       elif ($w.u | test("hour")) then ($w.n | tonumber) * 60
       else ($w.n | tonumber) end) as $mins
    | {
        ack: $ack,
        reason: (if $ack == "refused" and $rl then "rate_limit"
                 elif $ack == "refused" then "other"
                 else "none" end),
        window_min: (if $ack == "refused" and $mins == null then 60 else $mins end),
        window_src: (if $ack != "refused" then "none"
                     elif $mins == null then "estimada"
                     else "lida" end)
      }
  ') || json='{"ack":"unknown","reason":"none","window_min":null,"window_src":"none"}'
  cr_comment_apply_json "$json"
  CR_JUDGE=heuristic
}

# POST /v1/systemone. Falha = caller fica com a heurística. Sem dump de body/key.
cr_comment_typesafe() {
  local body="$1" payload tmp code json ack conf noul
  [ -n "${TYPESAFE_API_KEY:-}" ] || return 1
  command -v curl >/dev/null 2>&1 || return 1
  payload=$(jq -nc --arg b "$body" '{
    state: { body: $b, role: "coderabbit_message" },
    model: "jev-latest",
    questions: {
      ack: {
        type: "choice",
        instructions: "What did this CodeRabbit message do in response to a review command?",
        criteria: {
          performed: "The bot accepted or started the requested review.",
          refused: "The bot refused the command, including quota or rate limit.",
          unknown: "Not an acknowledgement of a review command."
        }
      },
      rate_limit: {
        type: "noul",
        instructions: "Is this a refusal caused by review quota or rate limiting?",
        criteria: {
          true: "Quota exhausted or rate limited.",
          false: "Not a quota refusal, or not a refusal."
        }
      }
    }
  }') || return 1
  # Quebra de linha na chave viraria um header a mais no arquivo abaixo.
  case "$TYPESAFE_API_KEY" in *$'\n'*|*$'\r'*) return 1 ;; esac
  tmp=$(mktemp) || return 1
  # Chave por arquivo (mktemp = 0600, printf é builtin): no argv do curl ela
  # ficaria em /proc/<pid>/cmdline para qualquer processo do mesmo usuário.
  # Subshell: o trap apaga o arquivo em toda saída, sinal inclusive, sem
  # mexer nos traps de quem fez source deste arquivo.
  code=$(
    hdr=$(mktemp) || exit 1
    trap 'rm -f "$hdr"' EXIT
    trap 'exit 1' INT TERM HUP
    printf 'Authorization: Bearer %s\n' "$TYPESAFE_API_KEY" >"$hdr" || exit 1
    curl -sS --max-time 8 -o "$tmp" -w '%{http_code}' \
      -H @"$hdr" \
      -H "Content-Type: application/json" \
      -X POST "${TYPESAFE_BASE_URL:-https://api.typesafe.ai}/v1/systemone" \
      -d "$payload" 2>/dev/null
  ) || { rm -f "$tmp"; return 1; }
  json=$(cat "$tmp")
  rm -f "$tmp"
  [ "$code" = 200 ] || return 1
  ack=$(printf '%s' "$json" | jq -r '.answers.ack.choice // empty') || return 1
  conf=$(printf '%s' "$json" | jq -r '.answers.ack.confidence // 0') || return 1
  noul=$(printf '%s' "$json" | jq -r '.answers.rate_limit.noul // 0') || return 1
  case "$ack" in performed|refused|unknown) ;; *) return 1 ;; esac
  awk -v c="$conf" 'BEGIN { exit !(c+0 >= 0.6) }' || return 1
  CR_ACK=$ack
  if [ "$ack" = refused ]; then
    awk -v n="$noul" 'BEGIN { exit !(n+0 >= 0.5) }' && CR_REASON=rate_limit || CR_REASON=other
    if [ -z "$CR_WINDOW_MIN" ]; then CR_WINDOW_MIN=60; CR_WINDOW_SRC=estimada; fi
  else
    CR_REASON=none
  fi
  CR_JUDGE=typesafe
}

cr_comment_classify() {
  local body
  # Argumento, não pipe: `f | classify` rodaria num subshell e perderia CR_*.
  if [ "$#" -gt 0 ]; then body=$1; else body=$(cat); fi
  cr_comment_reset
  cr_comment_heuristic "$body"
  case "${GROUNDFAST_CR_JUDGE:-auto}" in
    heuristic) return 0 ;;
    typesafe|auto)
      if [ "${GROUNDFAST_CR_JUDGE:-auto}" = typesafe ] || [ -n "${TYPESAFE_API_KEY:-}" ]; then
        cr_comment_typesafe "$body" || true
      fi
      ;;
  esac
  return 0
}

cr_comment_json() {
  jq -nc \
    --arg ack "$CR_ACK" \
    --arg reason "$CR_REASON" \
    --arg src "$CR_WINDOW_SRC" \
    --arg judge "$CR_JUDGE" \
    --arg min "${CR_WINDOW_MIN:-}" \
    '{ack:$ack, reason:$reason, window_src:$src, judge:$judge,
      window_min: (if $min == "" then null else ($min | tonumber) end)}'
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  cr_comment_classify "$(cat)"
  cr_comment_json
fi
