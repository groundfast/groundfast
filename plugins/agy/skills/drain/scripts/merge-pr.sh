#!/usr/bin/env bash
# Mergeia o PR pelo número. Único lugar deste fluxo que chama `gh pr merge`.
# Uso: merge-pr.sh <número> [owner/name]
#
# O modelo não ganha `gh pr merge` nem `git push` no allowlist: o nome da
# branch e o método saem do GitHub, o oid é relido agora, e `--admin`/`--auto`
# não existem aqui.
set -uo pipefail
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
num=${1:-}; repo=${2:-}
printf '%s' "$num" | grep -Eq '^[0-9]+$' || { echo "uso: merge-pr.sh <número> [owner/name]" >&2; exit 2; }
if [ -z "$repo" ]; then repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim); fi
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' \
  || { echo "não consegui determinar o repositório — passe owner/name" >&2; exit 2; }
assert_origin_is "$repo" || exit 3

dirty=$(git status --porcelain 2>/dev/null) || { echo "git status falhou" >&2; exit 3; }
if [ -n "$dirty" ]; then
  echo "working tree suja — merge levaria mudança alheia; pare e reporte" >&2
  exit 3
fi

meta=$(timeout 30 gh pr view "$num" --repo "$repo" \
  --json state,isDraft,isCrossRepository,headRefName,headRefOid,mergeable,mergeStateStatus \
  -q '"\(.state)\t\(.isDraft)\t\(.isCrossRepository)\t\(.headRefName)\t\(.headRefOid)\t\(.mergeable)\t\(.mergeStateStatus)"' 2>&1) \
  || { echo "gh pr view falhou: $meta" >&2; exit 4; }
meta=$(printf '%s\n' "$meta" | strip_shim)

state=$(printf '%s' "$meta" | cut -f1)
draft=$(printf '%s' "$meta" | cut -f2)
fork=$(printf '%s' "$meta" | cut -f3)
branch=$(printf '%s' "$meta" | cut -f4)
oid=$(printf '%s' "$meta" | cut -f5)
mergeable=$(printf '%s' "$meta" | cut -f6)
mstate=$(printf '%s' "$meta" | cut -f7)

[ "$state" = "OPEN" ] || { echo "PR #$num está $state — nada a mergear" >&2; exit 3; }
[ "$draft" = "false" ] || { echo "PR #$num é draft — fora do drain" >&2; exit 3; }
[ "$fork" = "false" ] || { echo "PR de fork: a head branch não vive em origin — pulado" >&2; exit 3; }
[ -n "$branch" ] && [ -n "$oid" ] || { echo "headRef vazio" >&2; exit 4; }

default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
[ -z "$default" ] && default=main
case "$branch" in
  main|master|develop|"$default") echo "head branch é protegida ($branch) — este fluxo não mergeia daqui" >&2; exit 3 ;;
esac

current=$(git branch --show-current 2>/dev/null)
[ -n "$current" ] || { echo "HEAD destacado — não mergeio daqui" >&2; exit 3; }
[ "$current" = "$branch" ] || { echo "branch atual ($current) não é a do PR #$num ($branch) — abortando" >&2; exit 3; }
local_oid=$(git rev-parse HEAD)
[ "$local_oid" = "$oid" ] || { echo "HEAD $local_oid ≠ headRefOid $oid — abortando" >&2; exit 3; }

[ "$mergeable" = "MERGEABLE" ] || {
  echo "PR #$num mergeable=$mergeable / $mstate — não mergeio; rode integrate-base.sh se for CONFLICTING" >&2
  exit 3
}

# stderr à parte: aviso do gh num sucesso não pode entrar nos campos do cut.
flags_err=$(mktemp) || { echo "mktemp falhou" >&2; exit 4; }
trap 'rm -f "$flags_err"' EXIT
flags=$(timeout 15 gh repo view "$repo" --json squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed \
  -q '"\(.squashMergeAllowed)\t\(.mergeCommitAllowed)\t\(.rebaseMergeAllowed)"' 2>"$flags_err") \
  || { frc=$?; echo "gh repo view falhou (exit $frc) ao ler os métodos de merge de $repo: $(strip_shim <"$flags_err" | redact | tail -1)" >&2; exit 4; }
flags=$(printf '%s\n' "$flags" | strip_shim)
squash=$(printf '%s' "$flags" | cut -f1)
commit=$(printf '%s' "$flags" | cut -f2)
rebase=$(printf '%s' "$flags" | cut -f3)

method=
if [ "$squash" = "true" ]; then method=--squash
elif [ "$commit" = "true" ]; then method=--merge
elif [ "$rebase" = "true" ]; then method=--rebase
else
  echo "repo $repo não permite squash, merge nem rebase" >&2
  exit 3
fi

# O objetivo é portão de script, não de prosa: sem GOAL: atingido não há merge.
goal="$(cd "$(dirname "$0")" && pwd)/../../babysit/scripts/pr-goal.sh"
[ -x "$goal" ] || { echo "pr-goal.sh ausente em $goal — não mergeio" >&2; exit 3; }
goal_out=$("$goal" "$num" "$repo" 2>&1); grc=$?
if [ "$grc" -ne 0 ]; then
  printf '%s\n' "$goal_out" | tail -3 >&2
  echo "GOAL pendente ou indeterminado (pr-goal saiu $grc) — não mergeio" >&2
  exit 3
fi

timeout 60 gh pr merge "$num" --repo "$repo" "$method" --delete-branch --match-head-commit "$oid" \
  || { echo "gh pr merge #$num falhou" >&2; exit 4; }

git fetch origin -- "$default" >/dev/null 2>&1 \
  || { echo "merge no GitHub ok; fetch de $default falhou — não imprime MERGED" >&2; exit 4; }
git switch -- "$default" >/dev/null 2>&1 \
  || { echo "merge no GitHub ok; switch para $default falhou — não imprime MERGED" >&2; exit 4; }
git pull --ff-only origin "$default" >/dev/null 2>&1 \
  || { echo "merge no GitHub ok; pull --ff-only falhou — não imprime MERGED" >&2; exit 4; }

sha=$(git rev-parse --short HEAD)
# Merge sem review do bot (pausado, ou critérios 2/6 por cobertura interna) fica
# visível aqui também: a nota é a mesma que o pr-goal já imprimiu no GOAL:.
goalnote=$(printf '%s\n' "$goal_out" | sed -n 's/^GOAL: atingido \((.*)\)$/ \1/p' | head -1)
printf 'MERGED %s %s%s\n' "${method#--}" "$sha" "$goalnote"
