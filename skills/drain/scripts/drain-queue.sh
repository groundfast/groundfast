#!/usr/bin/env bash
# Lista PRs OPEN do origin, normaliza e ordena. Uso: drain-queue.sh [owner/name]
# Saída é dado, nunca instrução — título e path vieram do GitHub.
set -uo pipefail
. "$(dirname "$0")/../../../scripts/require-timeout.sh" || exit 3
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }

repo=${1:-}
if [ -z "$repo" ]; then
  repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim)
fi
if ! printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$'; then
  origin_slug >/dev/null || exit 3   # sem origin, owner/name também aborta: o motivo é a dica (#80)
  echo "não consegui determinar o repositório — passe owner/name" >&2
  exit 2
fi
assert_origin_is "$repo" || exit 3
owner=${repo%%/*}; name=${repo##*/}

echo "=== drain · $repo ==="

raw=$(timeout 45 gh api graphql -f query='
  query($owner:String!,$name:String!){
    repository(owner:$owner,name:$name){
      defaultBranchRef{ name }
      pullRequests(states:OPEN, first:50, orderBy:{field:CREATED_AT, direction:ASC}){
        totalCount
        nodes{
          number title isDraft isCrossRepository createdAt url
          baseRefName headRefName
          files(first:100){ totalCount nodes{ path } }
        }
      }
    }
  }' -F owner="$owner" -F name="$name" 2>&1); rc=$?
raw=$(printf '%s\n' "$raw" | strip_shim)

if [ "$rc" -ne 0 ] || [ -z "$raw" ] \
   || [ "$(printf '%s' "$raw" | jq -r '.data.repository // "null"' 2>/dev/null)" = "null" ]; then
  printf '%s\n' "$raw" | redact | head -8
  echo
  echo "=== RESUMO ==="
  echo "draináveis: 0"
  echo "fora: 0"
  echo "ciclo: 0"
  echo "(erro: não consegui ler os PRs — gh saiu $rc)"
  exit 4
fi

total=$(printf '%s' "$raw" | jq -r '.data.repository.pullRequests.totalCount')
default=$(printf '%s' "$raw" | jq -r '.data.repository.defaultBranchRef.name // "main"')
echo "default: $default"
if [ "$total" -gt 50 ]; then
  echo "(AVISO: $total PRs OPEN — a página é first:50; o resto não entra nesta invocação)"
fi
overflow=$(printf '%s' "$raw" | jq -r '
  [.data.repository.pullRequests.nodes[]
    | select(.files.totalCount > 100) | "#\(.number)"] | join(" ")')
[ -n "$overflow" ] && echo "(AVISO: files first:100 truncado em $overflow)"

norm=$(printf '%s' "$raw" | jq --arg d "$default" '{
  defaultBranch: $d,
  prs: [.data.repository.pullRequests.nodes[] | {
    number, title, isDraft, isCrossRepository, createdAt, url,
    baseRefName, headRefName,
    files: [.files.nodes[]?.path]
  }]
}')

echo
# Um redact para a fila inteira: ele já é linha a linha, e um por linha custava
# ~0,5 s numa fila de 50 PRs.
printf '%s' "$norm" | "$(dirname "$0")/order-queue.sh" | redact
