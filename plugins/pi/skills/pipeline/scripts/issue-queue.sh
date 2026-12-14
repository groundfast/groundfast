#!/usr/bin/env bash
# Lista issues OPEN elegíveis ao pipeline.
# Uso: issue-queue.sh [owner/name] [#issue ...]
# Sem #N, só issues com ready-for-agent entram. #N dispensa a label.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../../../scripts/require-timeout.sh" || exit 3
. "$here/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$here/repo-context.sh" || { echo "repo-context.sh ausente — abortando" >&2; exit 3; }

repo=
requested=()
repo_re='^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$'
while [ "$#" -gt 0 ]; do
  arg=$1; shift
  case "$arg" in
    --help|-h) echo "uso: issue-queue.sh [owner/name] [#issue ...]"; exit 0 ;;
    --repo) [ "$#" -gt 0 ] || { echo "--repo exige owner/name" >&2; exit 2; }; repo=$1; shift ;;
    --*) echo "opção desconhecida: $arg" >&2; exit 2 ;;
    \#*)
      n=${arg#\#}
      printf '%s' "$n" | grep -Eq '^[1-9][0-9]*$' || { echo "issue inválida: $arg" >&2; exit 2; }
      requested+=("$n") ;;
    *)
      if [ -z "$repo" ] && printf '%s' "$arg" | grep -Eq "$repo_re"; then repo=$arg
      else
        printf '%s' "$arg" | grep -Eq '^[1-9][0-9]*$' || { echo "argumento inválido: $arg" >&2; exit 2; }
        echo "issue explícita deve usar #N; número sem # é reservado para a quantidade" >&2
        exit 2
      fi ;;
  esac
done
resolve_repo_context "$repo" || exit $?

meta_q='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){
  defaultBranchRef{name}
  label(name:"ready-for-agent"){name}
}}'
meta=$(timeout 30 gh api graphql -f query="$meta_q" -F owner="$owner" -F name="$name" 2>/dev/null); meta_rc=$?
meta=$(printf '%s\n' "$meta" | strip_shim)
if [ "$meta_rc" -ne 0 ] || ! printf '%s' "$meta" | jq -e '.data.repository != null and ((.errors? // []) | length == 0)' >/dev/null 2>&1; then
  printf '%s\n' "$meta" | redact | sed -n '1,8p'
  echo "não consegui ler metadados do repositório" >&2
  exit 4
fi
repo_default=$(printf '%s' "$meta" | jq -r '.data.repository.defaultBranchRef.name // "main"')
label_exists=$(printf '%s' "$meta" | jq -r '.data.repository.label != null')
rows='[]'
missing=()
blocked_lines=()
notice_lines=()

if [ "${#requested[@]}" -gt 0 ]; then
  issue_q='query($owner:String!,$name:String!,$num:Int!){repository(owner:$owner,name:$name){
    issue(number:$num){number title url state author{login} assignees(first:100){nodes{login}} blockedBy(first:20){pageInfo{hasNextPage} nodes{number state repository{nameWithOwner}}}}
  }}'
  for n in "${requested[@]}"; do
    raw=$(timeout 30 gh api graphql -f query="$issue_q" -F owner="$owner" -F name="$name" -F num="$n" 2>/dev/null); rc=$?
    raw=$(printf '%s\n' "$raw" | strip_shim)
    # GraphQL devolve NOT_FOUND (rc=1) tanto para número inexistente quanto
    # para número que pertence a PR. Esse é o único erro convertido em ausência.
    if printf '%s' "$raw" | jq -e '.data.repository.issue == null and
      ((.errors? // []) | length > 0) and all(.errors[]; .type == "NOT_FOUND")' >/dev/null 2>&1; then
      missing+=("#$n")
      continue
    fi
    if [ "$rc" -ne 0 ] || ! printf '%s' "$raw" | jq -e '.data.repository != null and ((.errors? // []) | length == 0)' >/dev/null 2>&1; then
      printf '%s\n' "$raw" | redact | sed -n '1,6p'
      echo "não consegui ler a issue explícita #$n" >&2
      exit 4
    fi
    if printf '%s' "$raw" | jq -e '.data.repository.issue != null and .data.repository.issue.state == "OPEN"' >/dev/null 2>&1; then
      row=$(printf '%s' "$raw" | jq '.data.repository.issue') || exit 4
      rows=$(printf '%s' "$rows" | jq --argjson row "$row" '. + [$row]') || exit 4
    else
      missing+=("#$n")
    fi
  done
elif [ "$label_exists" = true ]; then
  # gh api --paginate segue Link até o fim; --slurp mantém páginas separadas.
  raw=$(timeout 60 gh api --paginate --slurp "repos/$repo/issues?state=open&labels=ready-for-agent&per_page=100" 2>/dev/null); rc=$?
  raw=$(printf '%s\n' "$raw" | strip_shim)
  if [ "$rc" -ne 0 ] || ! printf '%s' "$raw" | jq -e 'type == "array" and all(.[]; type == "array")' >/dev/null 2>&1; then
    printf '%s\n' "$raw" | redact | sed -n '1,8p'
    echo "não consegui paginar a fila ready-for-agent" >&2
    exit 4
  fi
  # Mesma issue em duas páginas (a lista mexe durante a paginação) entra uma vez, na ordem de chegada.
  rows=$(printf '%s' "$raw" | jq '[.[][] | select(.pull_request == null)]
    | reduce .[] as $i ({seen: {}, out: []};
        if .seen[($i.number | tostring)] then . else .seen[($i.number | tostring)] = true | .out += [$i] end)
    | .out | map({
      number, title, url: .html_url, state: (.state | ascii_upcase),
      author: {login: (.user.login // "?")},
      assignees: {nodes: [(.assignees // [])[] | {login: .login}]},
      blocked_by: (.issue_dependencies_summary.blocked_by // 0),
      no_summary: (.issue_dependencies_summary == null)
    })') || { echo "não consegui normalizar a fila" >&2; exit 4; }
  # Dependência nativa aberta tira a issue da fila. O resumo diz quantas; só a leitura por
  # issue diz quais. Falha nessa leitura (BLOQUEIO ILEGÍVEL) tira só aquela issue; leitura
  # válida sem bloqueador aberto (resumo defasado, lista vazia) deixa a issue na fila.
  blocked_rows=$(printf '%s' "$rows" | jq -r '.[] | select(.blocked_by > 0)
    | "\(.number)\t\(.title | gsub("[\\r\\n\\t]+"; " "))"') || exit 4
  freed='[]'
  if [ -n "$blocked_rows" ]; then
    tab=$(printf '\t')
    while IFS="$tab" read -r n title; do
      deps=$(timeout 30 gh api --paginate --slurp "repos/$repo/issues/$n/dependencies/blocked_by?per_page=100" </dev/null 2>/dev/null); rc=$?
      deps=$(printf '%s\n' "$deps" | strip_shim)
      if [ "$rc" -ne 0 ] || ! printf '%s' "$deps" | jq -e 'type == "array" and all(.[]; type == "array")' >/dev/null 2>&1; then
        blocked_lines+=("#$n BLOQUEIO ILEGÍVEL · $title")
        continue
      fi
      # Bloqueador de outro repositório sai como owner/name#N (repository_url).
      # Estado que não seja "closed" conta como aberto: forma inesperada bloqueia, não libera.
      nums=$(printf '%s' "$deps" | jq -r --arg repo "$repo" '[.[][] | select((.state // "" | ascii_downcase) != "closed")
        | ((.repository_url // "" | capture("/repos/(?<r>[^/]+/[^/]+)$").r?) // $repo) as $r
        | if ($r | ascii_downcase) == ($repo | ascii_downcase) then "#\(.number)" else "\($r)#\(.number)" end]
        | join(", ")') || { blocked_lines+=("#$n BLOQUEIO ILEGÍVEL · $title"); continue; }
      if [ -n "$nums" ]; then
        blocked_lines+=("#$n BLOQUEADA por $nums · $title")
      else
        freed=$(printf '%s' "$freed" | jq -c --argjson n "$n" '. + [$n]') || exit 4
        # Resumo e lista divergem (resumo defasado, ou bloqueador que este token não enxerga):
        # a issue entra, mas a divergência fica visível.
        notice_lines+=("AVISO: #$n resumo diz bloqueio aberto e a lista não trouxe nenhum — entra na fila")
      fi
    done <<EOF_BLOCKED
$blocked_rows
EOF_BLOCKED
  fi
  # Ordem de chegada preservada: a fila é um prefixo.
  rows=$(printf '%s' "$rows" | jq -c --argjson f "$freed" '[.[] | select(.blocked_by == 0 or (.number as $n | $f | index($n) != null))]') || exit 4
  # Sem o resumo (GHES ou API sem dependências), o bloqueio nativo não foi conferido: diga.
  nosum=$(printf '%s' "$rows" | jq -r '[.[] | select(.no_summary) | "#\(.number)"] | join(", ")') || exit 4
  [ -z "$nosum" ] || notice_lines+=("AVISO: a API não trouxe issue_dependencies_summary para $nosum — bloqueio nativo não conferido")
fi
count=$(printf '%s' "$rows" | jq 'length') || exit 4

printf '=== pipeline · %s ===\n' "$repo"
printf 'default: %s\n' "$repo_default"
if [ "${#requested[@]}" -gt 0 ]; then
  echo 'source: issues explícitas (somente OPEN; sem filtro de label)'
else
  echo 'source: label ready-for-agent'
  [ "$label_exists" = true ] || echo 'AVISO: label ready-for-agent não existe no repositório — a fila automática está vazia'
fi
printf 'pipelineáveis: %s\n' "$count"
if [ "$count" -gt 0 ]; then
  # Título inteiro para o redact: o corte de 200 vem depois da máscara.
  printf '%s' "$rows" | jq -r '.[] |
    "#\(.number) OPEN · \(.title | gsub("[\\r\\n]+"; " ")) · assignees: \([.assignees.nodes[].login] | if length == 0 then "(nenhum)" else join(", ") end) · \(.url)"' | redact
else
  echo '(nenhuma issue elegível)'
fi
if [ "${#blocked_lines[@]}" -gt 0 ]; then
  echo 'fora da fila por dependência nativa:'
  printf '%s\n' "${blocked_lines[@]}" | redact
fi
if [ "${#notice_lines[@]}" -gt 0 ]; then
  printf '%s\n' "${notice_lines[@]}"
fi
if [ "${#requested[@]}" -gt 0 ]; then
  printf '%s' "$rows" | jq -r --arg repo "$repo" '.[] | [(.blockedBy.nodes // [])[] | select(.state == "OPEN")] as $open
    | select(($open | length) > 0)
    | "AVISO: #\(.number) tem bloqueio aberto por \([$open[]
        | (.repository.nameWithOwner // $repo) as $r
        | if ($r | ascii_downcase) == ($repo | ascii_downcase) then "#\(.number)" else "\($r)#\(.number)" end] | join(", "))\(if .blockedBy.pageInfo.hasNextPage == true then " (+ mais)" else "" end)"' \
    || { echo "não consegui montar os avisos de bloqueio" >&2; exit 4; }
fi
if [ "${#missing[@]}" -gt 0 ]; then
  echo 'explícitas não encontradas como issue OPEN:'
  printf '%s\n' "${missing[@]}" | redact
fi
exit 0
