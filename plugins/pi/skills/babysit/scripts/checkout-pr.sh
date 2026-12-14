#!/usr/bin/env bash
# Coloca a working tree na branch do PR, com todos os portões do passo 1.
# Uso: checkout-pr.sh <número> [owner/name]
#
# Existe para que o nome da branch NUNCA passe pelo shell montado pelo modelo:
# `git check-ref-format` aceita aspa simples num nome de branch, então
# `git switch '<headRefName>'` com um head branch chamado `fix';id;#` executa
# `id`. Aqui o nome é lido do GitHub e usado só como variável entre aspas.
set -uo pipefail
num=${1:-}; repo=${2:-}
printf '%s' "$num" | grep -Eq '^[0-9]+$' || { echo "uso: checkout-pr.sh <número> [owner/name]" >&2; exit 2; }
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
if [ -z "$repo" ]; then repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim); fi
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' \
  || { echo "não consegui determinar o repositório — passe owner/name" >&2; exit 2; }
assert_origin_is "$repo" || exit 3

meta=$(timeout 30 gh pr view "$num" --repo "$repo" --json state,isCrossRepository,headRefName \
  -q '"\(.state)\t\(.isCrossRepository)\t\(.headRefName)"' 2>&1) || { echo "gh pr view falhou: $meta" >&2; exit 4; }
meta=$(printf '%s\n' "$meta" | strip_shim)
state=$(printf '%s' "$meta" | cut -f1)
fork=$(printf  '%s' "$meta" | cut -f2)
branch=$(printf '%s' "$meta" | cut -f3)

[ "$state" = "OPEN" ] || { echo "PR #$num está $state — nada a cuidar" >&2; exit 3; }
[ "$fork" = "false" ] || { echo "PR de fork: a head branch não vive em origin — pare e reporte" >&2; exit 3; }
[ -n "$branch" ] || { echo "headRefName vazio" >&2; exit 4; }

default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
[ -z "$default" ] && default=main
case "$branch" in
  main|master|develop|"$default") echo "head branch é protegida ($branch) — este fluxo não escreve aqui" >&2; exit 3 ;;
esac

dirty=$(git status --porcelain 2>/dev/null) || { echo "git status falhou" >&2; exit 3; }
if [ -n "$dirty" ]; then
  echo "working tree suja — git switch levaria a mudança alheia junto; pergunte ao usuário" >&2; exit 3
fi

git fetch origin -- "$branch" >/dev/null 2>&1 || { echo "git fetch de $branch falhou" >&2; exit 4; }
git switch -- "$branch" >/dev/null 2>&1 || git switch -c "$branch" --track "origin/$branch" >/dev/null 2>&1 \
  || { echo "não consegui trocar para $branch" >&2; exit 4; }
git merge --ff-only "origin/$branch" >/dev/null 2>&1 \
  || { echo "$branch divergiu de origin — não deu fast-forward; decisão do usuário" >&2; exit 3; }

printf 'na branch do PR #%s: %s\n' "$num" "$(git branch --show-current)"
