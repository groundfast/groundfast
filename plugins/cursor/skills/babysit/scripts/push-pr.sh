#!/usr/bin/env bash
# Push da branch do PR, e só isso. Uso: push-pr.sh <número> [owner/name]
#
# Recebe o número, não o nome: `Bash(git push:*)` cobriria `--force` e
# `HEAD:main`, e um nome de branch interpolado pelo modelo executa comando
# (`git check-ref-format` aceita aspa simples). Aqui o refspec é fixo e o
# nome vem do GitHub, conferido contra a branch atual a cada ciclo.
set -uo pipefail
num=${1:-}; repo=${2:-}
printf '%s' "$num" | grep -Eq '^[0-9]+$' || { echo "uso: push-pr.sh <número> [owner/name]" >&2; exit 2; }
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
if [ -z "$repo" ]; then repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim); fi
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' \
  || { echo "não consegui determinar o repositório — passe owner/name" >&2; exit 2; }
assert_origin_is "$repo" || exit 3
assert_push_is "$repo" || exit 3   # o push usa remote.origin.pushurl, se houver

expected=$(timeout 30 gh pr view "$num" --repo "$repo" --json headRefName -q .headRefName 2>/dev/null | strip_shim)
[ -n "$expected" ] || { echo "não consegui ler a head branch do PR #$num" >&2; exit 4; }

current=$(git branch --show-current 2>/dev/null)
[ -n "$current" ] || { echo "HEAD destacado — não pusho daqui" >&2; exit 3; }
[ "$current" = "$expected" ] || { echo "branch atual ($current) não é a do PR #$num ($expected) — abortando" >&2; exit 3; }

default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
[ -z "$default" ] && default=main
case "$current" in
  main|master|develop|"$default") echo "branch protegida ($current) — este fluxo não escreve aqui" >&2; exit 3 ;;
esac

before=$(git rev-parse -q --verify "refs/remotes/origin/$current" 2>/dev/null || true)
git push origin "refs/heads/$current:refs/heads/$current"; rc=$?
# Marca o push no ciclo do babysit só quando o ref remoto mudou: um push
# "Everything up-to-date" não é progresso, e marcá-lo desligaria o detector
# de estagnação do cycle.sh.
after=$(git rev-parse -q --verify "refs/remotes/origin/$current" 2>/dev/null || true)
if [ "$rc" -eq 0 ] && [ "$after" != "$before" ]; then
  "$(dirname "$0")/cycle.sh" pushed "$num" "$repo" >/dev/null 2>&1 \
    || echo "aviso: push feito, mas não marcado no ciclo (cycle.sh saiu $?)" >&2
elif [ "$rc" -eq 0 ]; then
  echo "nada a pushar — ref remoto já era $after" >&2
fi
exit "$rc"
