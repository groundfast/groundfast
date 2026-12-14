#!/usr/bin/env bash
# Diff do PR contra a base, nomes lidos do GitHub. Uso: review-diff.sh <número> [owner/name]
#
# O review-fanout do `pr` pede `git diff HEAD` porque roda antes do commit.
# No drain a tree já está na head e limpa: HEAD contra HEAD é vazio.
set -uo pipefail
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
num=${1:-}; repo=${2:-}
printf '%s' "$num" | grep -Eq '^[0-9]+$' || { echo "uso: review-diff.sh <número> [owner/name]" >&2; exit 2; }
if [ -z "$repo" ]; then repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim); fi
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' \
  || { echo "não consegui determinar o repositório — passe owner/name" >&2; exit 2; }
assert_origin_is "$repo" || exit 3

meta=$(timeout 30 gh pr view "$num" --repo "$repo" --json baseRefName,headRefName,headRefOid \
  -q '"\(.baseRefName)\t\(.headRefName)\t\(.headRefOid)"' 2>&1) \
  || { echo "gh pr view falhou: $meta" >&2; exit 4; }
meta=$(printf '%s\n' "$meta" | strip_shim)
base=$(printf '%s' "$meta" | cut -f1)
head=$(printf '%s' "$meta" | cut -f2)
oid=$(printf '%s' "$meta" | cut -f3)
[ -n "$base" ] && [ -n "$head" ] || { echo "base/head vazios" >&2; exit 4; }

current=$(git branch --show-current 2>/dev/null)
[ "$current" = "$head" ] || { echo "branch atual ($current) não é $head — abortando" >&2; exit 3; }
local_oid=$(git rev-parse HEAD)
[ "$local_oid" = "$oid" ] || { echo "HEAD $local_oid ≠ headRefOid $oid — abortando" >&2; exit 3; }

git fetch origin -- "$base" >/dev/null 2>&1 \
  || { echo "git fetch da base falhou" >&2; exit 4; }

echo "=== diff origin/$base...HEAD ($head @ ${local_oid:0:7}) ==="
diff=$(git diff "origin/$base"...HEAD --)
if [ -z "$diff" ]; then
  echo "(diff vazio — siga ao 2c)"
  exit 0
fi
# As lentes revisam só esta saída: a linha até 4000 colunas (o teto do redact,
# que corta sem marca acima dele), não o corte de 200 do prompt.
printf '%s\n' "$diff" | REDACT_MAXCOL=4000 redact
untracked=$(git status --porcelain -uall | awk '/^\?\?/ {print substr($0,4)}')
if [ -n "$untracked" ]; then
  echo
  echo "=== untracked ==="
  printf '%s\n' "$untracked" | redact
fi
