#!/usr/bin/env bash
# Prepara localmente a branch remota criada pelo claim atômico.
# Uso: prepare-issue.sh <issue> [owner/name]
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$here/repo-context.sh" || { echo "repo-context.sh ausente — abortando" >&2; exit 3; }

num=${1:-}
printf '%s' "$num" | grep -Eq '^[1-9][0-9]*$' || { echo "uso: prepare-issue.sh <issue> [owner/name]" >&2; exit 2; }
resolve_repo_context "${2:-}" || exit $?
assert_push_is "$repo" || exit 3   # o fast-forward do claim faz `git push origin`

me=$(timeout 20 gh api user -q .login 2>&1); me_rc=$?
me=$(printf '%s\n' "$me" | strip_shim)
[ "$me_rc" -eq 0 ] && printf '%s' "$me" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9-]*$' \
  || { printf '%s\n' "$me" | redact | sed -n '1,5p'; exit 4; }
q='query($owner:String!,$name:String!,$num:Int!){repository(owner:$owner,name:$name){
  defaultBranchRef{name}
  issue(number:$num){state assignees(first:100){nodes{login}}}
}}'
meta=$(timeout 30 gh api graphql -f query="$q" -F owner="$owner" -F name="$name" -F num="$num" 2>/dev/null); rc=$?
meta=$(printf '%s\n' "$meta" | strip_shim)
if [ "$rc" -ne 0 ] || ! printf '%s' "$meta" | jq -e '.data.repository.issue != null and ((.errors? // []) | length == 0)' >/dev/null 2>&1; then
  printf '%s\n' "$meta" | redact | sed -n '1,6p'
  echo "não consegui validar #$num" >&2
  exit 4
fi
state=$(printf '%s' "$meta" | jq -r '.data.repository.issue.state')
[ "$state" = OPEN ] || { echo "#$num está $state — abortando" >&2; exit 3; }
assignees=$(printf '%s' "$meta" | jq -r '[.data.repository.issue.assignees.nodes[].login]')
printf '%s' "$assignees" | jq -e --arg me "$me" 'length == 1 and .[0] == $me' >/dev/null 2>&1 \
  || { echo "#$num não tem claim exclusivo de @$me — abortando" >&2; exit 3; }

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "fora de um worktree git" >&2
  exit 3
fi
status=$(git status --porcelain --untracked-files=all 2>/dev/null) || { echo "git status falhou" >&2; exit 3; }
if [ -n "$status" ]; then
  echo "working tree suja — preserve a mudança antes de trocar de issue" >&2
  printf '%s\n' "$status" | redact
  exit 3
fi

default=$(printf '%s' "$meta" | jq -r '.data.repository.defaultBranchRef.name // empty')
[ -n "$default" ] || { echo "default branch indeterminada" >&2; exit 4; }
branch="agent/issue-$num"
if git show-ref --verify --quiet "refs/heads/$branch"; then
  echo "branch local já existe: $branch — decisão do usuário" >&2
  exit 3
fi

git fetch origin -- "$default" "$branch" >/dev/null 2>&1 \
  || { echo "git fetch da default/claim falhou" >&2; exit 4; }
git show-ref --verify --quiet "refs/remotes/origin/$branch" \
  || { echo "branch de claim remota ausente: $branch" >&2; exit 3; }
claim_oid=$(git rev-parse --verify "refs/remotes/origin/$branch" 2>/dev/null)
default_oid=$(git rev-parse --verify "refs/remotes/origin/$default" 2>/dev/null)
[ -n "$claim_oid" ] && [ -n "$default_oid" ] \
  || { echo "não resolvi $branch ou origin/$default após fetch" >&2; exit 4; }
if [ "$claim_oid" != "$default_oid" ]; then
  if git merge-base --is-ancestor "$claim_oid" "$default_oid"; then
    # A saída do push mostra o motivo (hook pre-push, rede, permissão): vai ao stderr, redigida.
    ff_out=$(git push origin "$default_oid:refs/heads/$branch" 2>&1) || {
      echo "não consegui fast-forward $branch até origin/$default" >&2
      printf '%s\n' "$ff_out" | redact | tail -n 5 >&2
      exit 4
    }
    git fetch origin -- "$branch" >/dev/null 2>&1 \
      || { echo "git fetch do claim após fast-forward falhou" >&2; exit 4; }
    claim_oid=$(git rev-parse --verify "refs/remotes/origin/$branch" 2>/dev/null)
    [ "$claim_oid" = "$default_oid" ] \
      || { echo "$branch não acompanhou origin/$default após fast-forward" >&2; exit 4; }
  else
    echo "$branch divergiu de origin/$default — não rebaseio o claim" >&2
    exit 3
  fi
fi

git switch -- "$default" >/dev/null 2>&1 || { echo "não consegui trocar para $default" >&2; exit 3; }
git merge --ff-only "origin/$default" >/dev/null 2>&1 || {
  echo "$default local divergiu ou está à frente de origin — não sobrescrevi nada" >&2
  exit 3
}
git switch -c "$branch" --track "origin/$branch" >/dev/null 2>&1 \
  || { echo "não consegui materializar $branch" >&2; exit 4; }
printf 'prepared: issue #%s · base %s · branch %s\n' "$num" "$default" "$branch"
exit 0
