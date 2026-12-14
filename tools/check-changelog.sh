#!/usr/bin/env bash
# Cobra entrada em `## Unreleased` no CHANGELOG.md para PRs `feat`/`fix` (#253, fatia 1).
# Isenta chore, docs, release, refactor, test, ci, build, style, perf e bots de dependência.
# Uso: check-changelog.sh [--base <ref>] [--title <título>] [--author <login>] [--root <dir>]
# Também aceita BASE_SHA, PR_TITLE, PR_AUTHOR, ROOT via ambiente (para GitHub Actions sem interpolar no shell).
set -euo pipefail

root=${ROOT:-$(cd "$(dirname "$0")/.." && pwd -P)}
base=${BASE_SHA:-origin/main}
title=${PR_TITLE:-}
author=${PR_AUTHOR:-}

while [ $# -gt 0 ]; do
  case "$1" in
    --base) base=${2:?}; shift 2 ;;
    --title) title=${2-}; shift 2 ;;
    --author) author=${2-}; shift 2 ;;
    --root) root=${2:?}; shift 2 ;;
    *) echo "uso: check-changelog.sh [--base <ref>] [--title <título>] [--author <login>] [--root <dir>]" >&2; exit 2 ;;
  esac
done

case "$author" in
  'dependabot[bot]'|'renovate[bot]')
    echo "SKIP bot ($author)"
    exit 0
    ;;
esac

title_lc=$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]')
if ! printf '%s\n' "$title_lc" | grep -Eq '^(feat|fix)(\([^)]+\))?!?:'; then
  echo "SKIP título isento"
  exit 0
fi

extract_unreleased() {
  awk '
    /^## Unreleased[[:space:]]*$/ { on = 1; next }
    on && /^## / { exit }
    on && /[^[:space:]]/ { print }
  '
}

changelog="$root/CHANGELOG.md"
if [ ! -f "$changelog" ]; then
  echo "FAIL: CHANGELOG.md ausente — PR feat/fix precisa adicionar uma linha em ## Unreleased" >&2
  exit 1
fi

head_unrel=$(extract_unreleased <"$changelog")
if [ -z "$head_unrel" ]; then
  echo "FAIL: PR feat/fix precisa adicionar uma linha em ## Unreleased no CHANGELOG.md" >&2
  exit 1
fi

git -C "$root" rev-parse -q --verify "${base}^{commit}" >/dev/null 2>&1 || {
  echo "FAIL: ref base inválida ou ausente no clone: $base" >&2
  exit 1
}

if git -C "$root" cat-file -e "${base}:CHANGELOG.md" 2>/dev/null; then
  base_cl=$(git -C "$root" show "${base}:CHANGELOG.md")
  base_unrel=$(printf '%s\n' "$base_cl" | extract_unreleased)
else
  base_unrel=
fi

if [ "$head_unrel" = "$base_unrel" ]; then
  echo "FAIL: PR feat/fix não alterou ## Unreleased no CHANGELOG.md" >&2
  exit 1
fi

echo "PASS: CHANGELOG.md ## Unreleased atualizado"
