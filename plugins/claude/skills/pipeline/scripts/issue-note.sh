#!/usr/bin/env bash
# Publica uma nota curta e redigida na issue. O corpo vem da stdin.
# Uso: issue-note.sh <issue> [owner/name]
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$here/repo-context.sh" || { echo "repo-context.sh ausente — abortando" >&2; exit 3; }

num=${1:-}
printf '%s' "$num" | grep -Eq '^[1-9][0-9]*$' || { echo "uso: issue-note.sh <issue> [owner/name]" >&2; exit 2; }
resolve_repo_context "${2:-}" || exit $?

tmp=$(mktemp "${TMPDIR:-/tmp}/groundfast-pipeline-note.XXXXXX") || { echo "mktemp falhou" >&2; exit 4; }
trap 'rm -f "$tmp"' EXIT
body=$(cat)
[ -n "$(printf '%s' "$body" | tr -d '[:space:]')" ] || { echo "nota vazia" >&2; exit 2; }
{
  printf '[pipeline] Atualização automatizada da issue #%s.\n\n' "$num"
  printf '%s\n' "$body"
} | REDACT_MAXCOL=4000 redact >"$tmp"   # nota publicada: largura do corpo do PR, não o corte de 200 do prompt
result=$(timeout 30 gh issue comment "$num" --repo "$repo" --body-file "$tmp" 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then
  printf '%s\n' "$result" | strip_shim | redact | sed -n '1,6p'
  exit 4
fi
printf 'nota publicada em issue #%s\n' "$num"
exit 0
