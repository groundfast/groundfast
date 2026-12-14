#!/usr/bin/env bash
# Prepara o PR de release automático (#253, fatia 2):
# - Se `## Unreleased` no CHANGELOG.md está ausente/vazio → `SKIP sem-unreleased` (exit 0).
# - Calcula a próxima versão desde a última tag (`feat` → minor, senão → patch).
# - Atualiza package.json, promove `## Unreleased` → `## X.Y.Z — YYYY-MM-DD`, e roda gf-build.
# Uso: prepare-release.sh [--dry-run] [--date YYYY-MM-DD] [--root <dir>]
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
dry=0
rel_date=$(date -u +%Y-%m-%d)

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1; shift ;;
    --date) rel_date=${2:?}; shift 2 ;;
    --root) root=${2:?}; shift 2 ;;
    *) echo "uso: prepare-release.sh [--dry-run] [--date YYYY-MM-DD] [--root <dir>]" >&2; exit 2 ;;
  esac
done

changelog="$root/CHANGELOG.md"
pkg="$root/package.json"
[ -f "$changelog" ] || { echo "CHANGELOG.md ausente em $root" >&2; exit 1; }
[ -f "$pkg" ] || { echo "package.json ausente em $root" >&2; exit 1; }

unrel=$(awk '
  /^## Unreleased[[:space:]]*$/ { on = 1; next }
  on && /^## / { exit }
  on && /[^[:space:]]/ { print }
' "$changelog")

if [ -z "$unrel" ]; then
  echo "SKIP sem-unreleased"
  exit 0
fi

cur=$(jq -r '.version // empty' "$pkg")
printf '%s' "$cur" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "version inválida em package.json: $cur" >&2; exit 1; }
IFS='.' read -r major minor patch <<<"$cur"

last_tag=
if git -C "$root" rev-parse -q --verify "refs/tags/v$cur" >/dev/null 2>&1; then
  last_tag="v$cur"
else
  last_tag=$(git -C "$root" describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)
fi

if [ -n "$last_tag" ]; then
  subjects=$(git -C "$root" log --format=%s "${last_tag}..HEAD")
else
  subjects=$(git -C "$root" log --format=%s HEAD)
fi

if printf '%s\n' "$subjects" | tr '[:upper:]' '[:lower:]' | grep -Eq '^feat(\([^)]+\))?!?:'; then
  next="${major}.$((minor + 1)).0"
else
  next="${major}.${minor}.$((patch + 1))"
fi

if [ "$dry" -eq 1 ]; then
  echo "DRY-RUN $next"
  exit 0
fi

tmp_pkg=$(mktemp)
tmp_cl=$(mktemp)
trap 'rm -f "$tmp_pkg" "$tmp_cl"' EXIT

jq --arg v "$next" '.version = $v' "$pkg" >"$tmp_pkg"
mv "$tmp_pkg" "$pkg"

awk -v hdr="## $next — $rel_date" '
  !done && /^## Unreleased[[:space:]]*$/ { print hdr; done = 1; next }
  { print }
' "$changelog" >"$tmp_cl"
mv "$tmp_cl" "$changelog"

cargo run -q --locked --manifest-path "$root/tools/build-adapters/Cargo.toml" -- --root "$root"
echo "OK $next"
