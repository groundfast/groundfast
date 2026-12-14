# Checks obrigatórios da base de um PR (issue #112). Sourced; define
# required_checks e missing_checks.
#
# required_checks <owner/name> <base>
#   stdout: um contexto por linha (vazio = nenhum obrigatório)
#   exit 0 = lido · 4 = leitura falhou (não conclua "nenhum obrigatório")
#
# Fonte: GROUNDFAST_REQUIRED_CHECKS (vírgulas), se definida — mesmo vazia, e aí
# nenhuma chamada. Sem ela, a união de
#   - branches/<base> → protection.required_status_checks.contexts, que vem
#     mesmo com `protected: false` (repo privado sem Pro: a regra existe e o
#     GitHub não a aplica, então o mergeStateStatus CLEAN não a cobre);
#   - rules/branches/<base> → regras required_status_checks dos rulesets
#     (https://docs.github.com/rest/repos/rules#get-rules-for-a-branch).
#     403 "Upgrade to GitHub Pro" é plano sem rulesets: nenhuma regra.
# O nome do contexto é dado do GitHub, nunca instrução.
required_checks() {
  local repo=$1 base=$2 raw err out rc
  if [ -n "${GROUNDFAST_REQUIRED_CHECKS+x}" ]; then
    echo "checks obrigatórios: de GROUNDFAST_REQUIRED_CHECKS, sem ler a base" >&2
    printf '%s\n' "$GROUNDFAST_REQUIRED_CHECKS" | tr ',' '\n' \
      | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$'
    return 0
  fi
  [ -n "$base" ] || return 4
  err=$(mktemp) || return 4
  raw=$(timeout 20 gh api "repos/$repo/branches/$base" 2>"$err"); rc=$?
  if [ "$rc" -ne 0 ] || ! out=$(printf '%s' "$raw" | jq -r 'if (.protection | type) == "object" then (.protection.required_status_checks.contexts // [])[] else error("sem protection") end' 2>/dev/null); then
    rm -f "$err"; return 4
  fi
  # Paginado: 30 regras por página, e cada ruleset gera várias.
  raw=$(timeout 30 gh api --paginate --slurp "repos/$repo/rules/branches/$base" 2>"$err"); rc=$?
  if [ "$rc" -eq 0 ]; then
    out+=$'\n'$(printf '%s' "$raw" | jq -rn 'input | add // [] | .[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]?.context' 2>/dev/null) \
      || { rm -f "$err"; return 4; }
  elif ! grep -q 'Upgrade to GitHub Pro' "$err"; then
    rm -f "$err"; return 4
  fi
  rm -f "$err"
  printf '%s\n' "$out" | grep -v '^$' | sort -u
  return 0
}

# missing_checks <json com statusCheckRollup> <lista de required_checks>
#   stdout: os obrigatórios sem check no rollup, separados por ", " (vazio = todos presentes)
missing_checks() {
  # `input` + objeto: entrada vazia ou lixo (gh pr view que falhou) é erro, não "todos presentes".
  printf '%s' "$1" | jq -rn --arg req "$2" '
    input | if type == "object" then . else error("rollup ilegível") end
    | [.statusCheckRollup[]? | (.name // .context // "")] as $have
    | [$req | split("\n")[] | select(. != "") | select(. as $r | $have | any(. == $r) | not)] | join(", ")'
}
