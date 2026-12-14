#!/usr/bin/env bash
# Publica a branch atual e cria um PR usando título na primeira linha da stdin
# e corpo nas linhas seguintes. Uso: create-pr.sh <issue> [owner/name] [--attach '<svg>#<alt>']...
# Cada --attach é um SVG que o pr-graph.sh imprimiu em OK (diretório pr-graph.XXXXXX dele); nenhum
# outro arquivo deve ser passado pelo chamador. A guarda verifica caminho e arquivo regular,
# não atesta sua geração (contrato em pr-graph.md). Mudança de 3+ arquivos sem `## Diagrama` + SVG nem a linha
# `diagrama: pulado: <motivo>` de motivo aceito é recusada (exit 2) pela mesma regra do hook do Claude
# (scripts/pr-diagram.sh); a linha DIAGRAMA da regra sai antes da URL. Com anexo, o corpo publicado
# é conferido: imagem que ficou com caminho local troca a seção `## Diagrama` pela linha
# `diagrama: pulado: upload-parcial` neste PR (linha `DIAGRAMA pulado upload-parcial`).
# Exit 3: nada foi criado (guarda ou ambiente); exit 4: o `gh pr create` falhou, e o corpo não é mexido.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$here/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$here/repo-context.sh" || { echo "repo-context.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=SCRIPTDIR/../../../scripts/pr-diagram.sh
. "$here/../../../scripts/pr-diagram.sh" || { echo "pr-diagram.sh ausente — abortando" >&2; exit 3; }

usage="uso: create-pr.sh <issue> [owner/name] [--attach '<svg>#<alt>']..."
num=${1:-}
printf '%s' "$num" | grep -Eq '^[1-9][0-9]*$' || { echo "$usage" >&2; exit 2; }
shift
repo_arg=
if [ "$#" -gt 0 ]; then case $1 in --*) ;; *) repo_arg=$1; shift ;; esac; fi  # repo vazio = o do clone
attach=()
while [ "$#" -gt 0 ]; do
  [ "$1" = --attach ] && [ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }
  svg=${2%%#*}
  # O SVG mora direto no diretório `pr-graph.XXXXXX` do mktemp do pr-graph.sh, resolvido sem `..` nem link.
  case /$svg/ in */../*) svg_dir= ;; *) svg_dir=$(cd -- "$(dirname -- "$svg")" 2>/dev/null && pwd -P) ;; esac
  case ${svg_dir##*/}/${svg##*/} in pr-graph.??????/*.svg) ;; *) echo "--attach só leva SVG do pr-graph.sh: $svg" >&2; exit 2 ;; esac
  [ -f "$svg" ] && [ ! -L "$svg" ] || { echo "--attach: $svg não é arquivo regular" >&2; exit 2; }
  attach+=(--attach "$2")
  shift 2
done
resolve_repo_context "$repo_arg" || exit $?

branch=$(git branch --show-current 2>/dev/null)
[ "$branch" = "agent/issue-$num" ] \
  || { echo "branch atual (${branch:-(detached)}) não é agent/issue-$num — não crio PR" >&2; exit 3; }
local_oid=$(git rev-parse --verify HEAD 2>/dev/null)
remote_oid=$(git rev-parse --verify "refs/remotes/origin/$branch" 2>/dev/null)
[ -n "$local_oid" ] && [ "$local_oid" = "$remote_oid" ] \
  || { echo "$branch não está publicada exatamente no commit local — não crio PR" >&2; exit 3; }

IFS= read -r title || true
[ -n "$title" ] || { echo "título vazio — primeira linha da stdin" >&2; exit 2; }
safe_title=$(printf '%s' "$title" | redact)
[ -n "$safe_title" ] || { echo "título vazio após redação" >&2; exit 2; }

tmp=$(mktemp "${TMPDIR:-/tmp}/groundfast-pipeline-pr.XXXXXX") || { echo "mktemp falhou" >&2; exit 3; }
fixed=$(mktemp "${TMPDIR:-/tmp}/groundfast-pipeline-pr.XXXXXX") || { rm -f "$tmp"; echo "mktemp falhou" >&2; exit 3; }
trap 'rm -f "$tmp" "$fixed"' EXIT
# Corpo publicado: mesma largura do gh-thread.sh; o corte de 200 do redact é para prompt.
cat | REDACT_MAXCOL=4000 redact >"$tmp"
[ -s "$tmp" ] || { echo "corpo vazio — descreva o que, por quê e verificação" >&2; exit 2; }
grep -Eqi '^##[[:space:]]+O que[[:space:]]*$' "$tmp" \
  && grep -Eqi '^##[[:space:]]+Por qu(ê|e)[[:space:]]*$' "$tmp" \
  && grep -Eqi '^##[[:space:]]+Verifica(ç|c)(ã|a)o[[:space:]]*$' "$tmp" \
  && grep -Eq "^Closes #$num[[:space:]]*$" "$tmp" \
  || { echo "corpo exige seções ## O que, ## Por quê, ## Verificação e Closes #$num" >&2; exit 2; }
base=$(git config --get "branch.$branch.gh-merge-base"); brc=$?
[ "$brc" -le 1 ] || { echo "configuração da base ilegível" >&2; exit 3; }
if [ -z "$base" ]; then
  base=$(timeout 30 gh repo view "$repo" --json defaultBranchRef --jq '.defaultBranchRef.name' | strip_shim) \
    || { echo "base remota ilegível" >&2; exit 3; }
fi
[ -n "$base" ] || { echo "base do PR indeterminada" >&2; exit 3; }
base_ref=refs/remotes/origin/$base
GIT_TERMINAL_PROMPT=0 timeout 30 git fetch origin "+refs/heads/$base:$base_ref" >/dev/null 2>&1 \
  || { echo "base remota indisponível" >&2; exit 3; }
paths=
for ((i = 1; i < ${#attach[@]}; i += 2)); do paths+=${attach[i]}$'\n'; done
diagram=$(pr_diagram "$PWD" "$base_ref" "" "$tmp" "$((${#attach[@]} / 2))" "$safe_title" "$paths")
drc=$?
if [ "$drc" -ne 0 ] && [ "$drc" -ne 1 ]; then
  echo "$diagram: não crio PR sem conferir o diagrama" >&2; exit 3
fi
if [ "$drc" -eq 1 ]; then
  case $diagram in
    'DIAGRAMA release-sem-titulo') hint="o motivo \`release\` só vale no PR de título \`release: <versão>\`" ;;
    'DIAGRAMA motivo-desconhecido '*) hint="use na linha \`diagrama: pulado: <motivo>\` um motivo que o pr-graph.md dá" ;;
    *) hint="gere o diagrama (passo Diagrama do issue-loop.md) e passe cada SVG em --attach com \`## Diagrama\` no corpo, ou escreva a linha \`diagrama: pulado: <motivo>\` com o motivo que o pr-graph.md dá" ;;
  esac
  echo "$diagram: $hint" >&2
  exit 2
fi
echo "$diagram"
# Mesmo portão do skill pr: assinatura de ferramenta no título, no corpo ou nos commits barra o PR.
gate=$("$here/../../pr/scripts/trace-gate.sh" --body-file "$tmp" --title "$safe_title" --base "$base_ref" 2>&1); grc=$?
if [ "$grc" -ne 0 ]; then
  printf '%s\n' "$gate" | sed -n '1,8p' >&2
  if [ "$grc" -eq 1 ]; then
    has_commit=0; has_text=0
    if grep -Eq '^TRACO commit ' <<< "$gate"; then has_commit=1; fi
    if grep -Eq '^TRACO (titulo|corpo):' <<< "$gate"; then has_text=1; fi
    if [ "$has_commit" -eq 1 ] && [ "$has_text" -eq 1 ]; then
      echo "rastro de ferramenta em commit e no título/corpo do PR — emende o commit (e publique a branch de novo) e reescreva o texto antes de abrir" >&2
    elif [ "$has_commit" -eq 1 ]; then
      echo "rastro de ferramenta em commit — emende o commit e publique a branch de novo antes de abrir" >&2
    else
      echo "rastro de ferramenta no PR — reescreva o texto (título/corpo) antes de abrir" >&2
    fi
    exit 2
  fi
  echo "portão de rastro não rodou (rc $grc) — não crio PR" >&2; exit 3
fi
result=$(timeout 60 gh pr create --repo "$repo" --base "$base" --title "$safe_title" --body-file "$tmp" ${attach[@]+"${attach[@]}"} 2>&1); rc=$?
# Só o PR que este gh acabou de criar (exit 0), no repo do clone, é editado: com exit não-zero a URL
# pode ser de um PR que já existia.
url=$(printf '%s\n' "$result" | grep -Eio "https://github\.com/$repo/pull/[0-9]+" | head -n 1)
if [ "$rc" -eq 0 ] && [ "${#attach[@]}" -gt 0 ]; then
  if [ -z "$url" ]; then
    echo "DIAGRAMA sem-url"
  elif ! live=$(timeout 30 gh pr view "$url" --repo "$repo" --json body -q .body 2>/dev/null); then
    echo "DIAGRAMA corpo-nao-conferido"
  # Fora dos blocos de código: o diff do `codigo.md` pode citar um caminho desses.
  elif pr_diagram_text <(printf '%s\n' "$live") | grep -E '!\[[^]]*\]\(([^:/)]*/)*pr-graph\.[^)/]+/[^)]+\.svg\)' >/dev/null; then
    # A seção vai do `## Diagrama` até a linha literal (inclusive), o próximo `## ` ou o `Closes #`,
    # tudo fora dos blocos de código, como no pr_diagram.
    if pr_diagram_text "$tmp" drop >"$fixed" &&
      timeout 30 gh pr edit "$url" --repo "$repo" --body-file "$fixed" >/dev/null 2>&1; then
      echo "DIAGRAMA pulado upload-parcial"
    else
      echo "DIAGRAMA imagem-quebrada"
    fi
  fi
fi
if [ "$rc" -ne 0 ]; then
  printf '%s\n' "$result" | strip_shim | redact | sed -n '1,8p'
  exit 4
fi
printf '%s\n' "$result" | strip_shim | redact
exit 0
