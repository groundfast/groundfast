#!/usr/bin/env bash
# Reivindica uma issue por criação atômica da branch remota determinística.
# Uso: claim-issue.sh <issue> [owner/name]
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$here/repo-context.sh" || { echo "repo-context.sh ausente — abortando" >&2; exit 3; }

num=${1:-}
printf '%s' "$num" | grep -Eq '^[1-9][0-9]*$' || { echo "uso: claim-issue.sh <issue> [owner/name]" >&2; exit 2; }
resolve_repo_context "${2:-}" || exit $?

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "fora de um worktree git" >&2
  exit 3
fi
status=$(git status --porcelain --untracked-files=all 2>/dev/null) \
  || { echo "git status falhou — não reclamo a issue" >&2; exit 3; }
[ -z "$status" ] || { echo "working tree suja — não reclamo a issue" >&2; printf '%s\n' "$status" | redact; exit 3; }

me=$(timeout 20 gh api user -q .login 2>&1); me_rc=$?
me=$(printf '%s\n' "$me" | strip_shim)
[ "$me_rc" -eq 0 ] && printf '%s' "$me" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9-]*$' \
  || { printf '%s\n' "$me" | redact | sed -n '1,5p'; exit 4; }

q='query($owner:String!,$name:String!,$num:Int!){
  repository(owner:$owner,name:$name){
    defaultBranchRef{name}
    issue(number:$num){state assignees(first:100){nodes{login}}}
  }
}'
read_issue() {
  local out rc
  out=$(timeout 30 gh api graphql -f query="$q" -F owner="$owner" -F name="$name" -F num="$num" 2>/dev/null); rc=$?
  out=$(printf '%s\n' "$out" | strip_shim)
  if printf '%s' "$out" | jq -e '.data.repository != null and .data.repository.issue == null and
    ((.errors? // []) | length > 0) and all(.errors[]; .type == "NOT_FOUND")' >/dev/null 2>&1; then
    return 5
  fi
  [ "$rc" -eq 0 ] && printf '%s' "$out" | jq -e '.data.repository.issue != null and ((.errors? // []) | length == 0)' >/dev/null 2>&1 || return 1
  printf '%s' "$out"
}

issue=$(read_issue); read_rc=$?
if [ "$read_rc" -eq 5 ]; then
  echo "#${num} PULADO — issue inexistente ou convertida em PR"
  exit 0
fi
[ "$read_rc" -eq 0 ] || { echo "não consegui ler #$num antes do claim" >&2; exit 4; }
state=$(printf '%s' "$issue" | jq -r '.data.repository.issue.state')
[ "$state" = OPEN ] || { echo "#${num} PULADO — issue está $state"; exit 0; }
assignees=$(printf '%s' "$issue" | jq -r '[.data.repository.issue.assignees.nodes[].login]')
if [ "$(printf '%s' "$assignees" | jq 'length')" -gt 0 ]; then
  people=$(printf '%s' "$assignees" | jq -r 'join(", ")')
  echo "#${num} PULADO — assignees existentes: $people" | redact
  exit 0
fi

default=$(printf '%s' "$issue" | jq -r '.data.repository.defaultBranchRef.name // empty')
[ -n "$default" ] || { echo "default branch indeterminada — abortando claim" >&2; exit 4; }
branch="agent/issue-$num"
if git show-ref --verify --quiet "refs/heads/$branch"; then
  echo "#${num} BLOQUEADO — branch local já existe: $branch" >&2
  exit 3
fi
git fetch origin -- "$default" >/dev/null 2>&1 || { echo "git fetch da default $default falhou" >&2; exit 4; }
base_oid=$(git rev-parse --verify "refs/remotes/origin/$default" 2>/dev/null) \
  || { echo "origin/$default não resolvida após fetch" >&2; exit 4; }

# POST cria somente uma ref ausente, inclusive quando as sessões usam o mesmo SHA.
# O stderr do gh fica fora da resposta: status e corpo saem só do stdout.
ref="refs/heads/$branch"
create_err=$(mktemp) || { echo "mktemp falhou — abortando claim" >&2; exit 4; }
trap 'rm -f "$create_err"' EXIT
create_out=$(timeout 30 gh api "repos/$repo/git/refs" --method POST --include \
  -f ref="$ref" -f sha="$base_oid" 2>"$create_err"); create_rc=$?
create_out=$(printf '%s\n' "$create_out" | strip_shim | sed 's/\r$//')
http_status=$(printf '%s\n' "$create_out" | sed -nE '1s|^HTTP/[0-9.]* ([0-9]{3})( .*)?$|\1|p')
create_body=$(printf '%s\n' "$create_out" | sed '1,/^$/d')
if [ "$create_rc" -ne 0 ] || [ "$http_status" != 201 ] || ! printf '%s' "$create_body" \
  | jq -se --arg ref "$ref" --arg sha "$base_oid" \
    'length == 1 and (.[0] | .ref == $ref and .object.type == "commit" and .object.sha == $sha)' >/dev/null 2>&1; then
  # Só um conflito HTTP concluído permite procurar o claim concorrente.
  # Timeout, transporte e resposta de criação inválida ficam indeterminados.
  if [ "$create_rc" -eq 1 ] && { [ "$http_status" = 409 ] || [ "$http_status" = 422 ]; }; then
    remote=$(timeout 20 gh api "repos/$repo/git/ref/heads/$branch" 2>/dev/null); remote_rc=$?
    remote=$(printf '%s\n' "$remote" | strip_shim)
    if ! { [ "$remote_rc" -eq 0 ] && printf '%s' "$remote" | jq -se --arg ref "$ref" \
      'length == 1 and (.[0] | .ref == $ref and .object.type == "commit" and
        (.object.sha | type == "string" and test("^[0-9a-f]{40}$")))' >/dev/null 2>&1; }; then
      echo "#${num} CONFLITO INCONCLUSIVO — HTTP $http_status sem $branch confirmada" >&2
      exit 4
    fi
    # A ref existe; só um assignee prova que a vencedora seguiu. Ref sem dono
    # é claim órfão (execução morta entre criar e atribuir) ou corrida em curso.
    settle=${GROUNDFAST_CLAIM_SETTLE:-10}
    printf '%s' "$settle" | grep -Eq '^[0-9]+$' || { echo "GROUNDFAST_CLAIM_SETTLE inválido ($settle) — usando 10" >&2; settle=10; }
    waited=0
    while :; do
      issue=$(read_issue) || { echo "#${num} CONFLITO INCONCLUSIVO — $branch existe, mas a leitura dos assignees falhou" >&2; exit 4; }
      people=$(printf '%s' "$issue" | jq -r '[.data.repository.issue.assignees.nodes[].login] | join(", ")')
      if [ -n "$people" ]; then
        echo "#${num} PULADO — outra execução criou $branch; assignees: $people" | redact
        exit 0
      fi
      [ "$waited" -lt "$settle" ] || break
      sleep 2; waited=$((waited + 2))
    done
    echo "#${num} BLOQUEADO — ref de claim sem assignee após ${settle}s: $branch (órfã ou corrida em curso)" >&2
    exit 3
  fi
  { [ -n "$http_status" ] && printf '%s\n' "$create_body" || printf '%s\n' "$create_out"; } | redact | sed -n '1,5p'
  redact <"$create_err" | sed -n '1,3p'
  if [ "$create_rc" -eq 1 ] && [ -n "$http_status" ] && [ "${http_status#2}" = "$http_status" ]; then
    echo "#${num} CLAIM RECUSADO — HTTP $http_status; $branch não foi criada" >&2
  elif [ "$create_rc" -eq 124 ]; then
    echo "#${num} CLAIM INCERTO — timeout na criação; $branch pode existir no remote" >&2
  elif [ -z "$http_status" ] && [ "$create_rc" -ne 0 ]; then
    echo "#${num} CLAIM INCERTO — falha de transporte (gh saiu $create_rc); $branch pode existir no remote" >&2
  else
    echo "#${num} CLAIM INCERTO — resposta de criação inválida (HTTP ${http_status:-ausente}, gh saiu $create_rc); $branch pode existir no remote" >&2
  fi
  exit 4
fi

edit_out=$(timeout 30 gh issue edit "$num" --repo "$repo" --add-assignee @me 2>&1); edit_rc=$?
if [ "$edit_rc" -ne 0 ]; then
  printf '%s\n' "$edit_out" | strip_shim | redact | sed -n '1,5p'
  echo "#${num} BLOQUEADO — branch de claim criada, mas atribuição falhou: $branch" >&2
  exit 3
fi
issue=$(read_issue) || { echo "#${num} BLOQUEADO — claim criado, mas verificação da atribuição falhou" >&2; exit 3; }
assignees=$(printf '%s' "$issue" | jq -r '[.data.repository.issue.assignees.nodes[].login]')
if printf '%s' "$assignees" | jq -e --arg me "$me" 'length == 1 and .[0] == $me' >/dev/null 2>&1; then
  echo "#${num} CLAIMED — @$me · branch remota $branch"
  exit 0
fi
people=$(printf '%s' "$assignees" | jq -r 'if length == 0 then "(nenhum)" else join(", ") end')
echo "#${num} BLOQUEADO — assignees após claim: $people" | redact
exit 3
