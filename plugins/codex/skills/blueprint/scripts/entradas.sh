#!/usr/bin/env bash
# Pontos de entrada da camada lógica (flows), sem LLM: lê os `entradas` de
# <raiz>/docs/architecture/inventory.json, mede o churn de cada um e marca os candidatos que o agente
# da lógica traça. Só lê. Uso: entradas.sh <raiz> [--nomeado <ponto>] [--inventario <arquivo>]
# `--nomeado <ponto>` (o `flows <ponto>` da skill): o único candidato é esse ponto; com um flows.md
# escrito, a folha-índice dele precisa se ler e ainda descrever o inventário, porque o render.sh a refaz
# preservando os outros fluxos. `--inventario` é do render.sh (o inventário com os achados do agente).
# Stdout, um token por causa:
#   {"entradas": [<entrada do inventário> + {nivel, churn, ordem, candidato}], "fora": <n>}   exit 0
#   USO … | fluxo-invalido | fluxo-inexistente | indice-ilegivel docs/architecture/flows.md |
#       indice-desatualizado docs/architecture/flows.md                                     exit 2
#   PULADO sem-jq | jq-quebrado | leitura-falhou docs/architecture/inventory.json |
#          leitura-falhou docs/architecture/flows.md | inventario-sem-entradas | git-falhou | erro-interno   exit 3
# Nível, churn e candidatos: references/contrato.md §Camada flows. A janela do churn conta da data do
# commit do HEAD, não do relógio: o mesmo commit dá o mesmo desenho. Repo sem commit = churn 0; ref ou
# objeto quebrado = git-falhou, nunca churn 0.
set -Eeuo pipefail

usage() { echo "USO entradas.sh <raiz> [--nomeado <ponto>] [--inventario <arquivo>]"; exit 2; }
[ $# -ge 1 ] && [ -n "$1" ] || usage
raiz_arg=$1; shift
nomeado=""; tem_nomeado=0; invarg=""
while [ $# -gt 0 ]; do
  case "$1" in
    --nomeado) [ $# -ge 2 ] || usage; nomeado=$2; tem_nomeado=1; shift 2 ;;
    --inventario) [ $# -ge 2 ] && [ -n "$2" ] || usage; invarg=$2; shift 2 ;;
    *) usage ;;
  esac
done
set -- "$raiz_arg"
[ -d "$1" ] || { echo "USO raiz-invalida"; exit 2; }
# O ponto vem dos argumentos do usuário: só a forma de id passa, e ele nunca volta ecoado.
[ "$tem_nomeado" -eq 0 ] || [[ "$nomeado" =~ ^pe_[A-Za-z0-9_]+$ ]] || { echo "USO fluxo-invalido"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "PULADO sem-jq"; exit 3; }
jq -n 1 >/dev/null 2>&1 || { echo "PULADO jq-quebrado"; exit 3; }
exec 9>&1
trap '[ "$BASH_SUBSHELL" -eq 0 ] || exit 3; echo "PULADO erro-interno" >&9; exit 3' ERR

raiz=$(cd "$1" && pwd -P)
git -C "$raiz" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "USO nao-e-repo-git"; exit 2; }
invf=${invarg:-$raiz/docs/architecture/inventory.json}
{ [ -f "$invf" ] && [ ! -L "$invf" ] && [ -r "$invf" ] && jq -e 'type == "object"' "$invf" >/dev/null 2>&1; } \
  || { echo "PULADO leitura-falhou docs/architecture/inventory.json"; exit 3; }
jq -e '.entradas | type == "array"' "$invf" >/dev/null || { echo "PULADO inventario-sem-entradas"; exit 3; }
if [ "$tem_nomeado" -eq 1 ]; then
  jq -e --arg n "$nomeado" 'any(.entradas[]; .id == $n)' "$invf" >/dev/null || { echo "USO fluxo-inexistente"; exit 2; }
  fmd=$raiz/docs/architecture/flows.md
  if [ -e "$fmd" ] || [ -L "$fmd" ]; then
    { [ -f "$fmd" ] && [ ! -L "$fmd" ] && [ -r "$fmd" ]; } || { echo "PULADO leitura-falhou docs/architecture/flows.md"; exit 3; }
    d=$(cd "$(dirname "$0")" && pwd -P)
    # jq -e: 1 = o índice não se lê ou não bate com o inventário; outro código = falha do jq.
    rc=0; jq -e -R -s -L "$d" 'include "lib"; indice_flows != null' "$fmd" >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) ;; 1) echo "USO indice-ilegivel docs/architecture/flows.md"; exit 2 ;; *) echo "PULADO erro-interno"; exit 3 ;; esac
    rc=0; jq -e -R -s -L "$d" --slurpfile inv "$invf" 'include "lib"; indice_flows | indice_atual($inv[0])' "$fmd" >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) ;; 1) echo "USO indice-desatualizado docs/architecture/flows.md"; exit 2 ;; *) echo "PULADO erro-interno"; exit 3 ;; esac
  fi
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-entradas.XXXXXX") || { echo "PULADO erro-interno"; exit 3; }
trap 'rm -rf "$work"' EXIT

# HEAD não nascido: o HEAD não resolve, mas a ref simbólica dele se lê. Qualquer outra falha é git-falhou.
: > "$work/log.txt"
if git -C "$raiz" rev-parse -q --verify HEAD >/dev/null 2>&1; then
  ct=$(git -C "$raiz" log -1 --format=%ct 2>/dev/null) || { echo "PULADO git-falhou"; exit 3; }
  # Um git log só: cada commit abre com uma linha só com TAB (o git cita todo nome com TAB, então
  # nenhum nome imita o separador), seguida dos arquivos que tocou, relativos à raiz dada.
  git -C "$raiz" -c core.quotepath=off log --since="@$((ct - 7776000))" --relative --format=tformat:%x09 --name-only \
    > "$work/log.txt" 2>/dev/null || { echo "PULADO git-falhou"; exit 3; }
else
  git -C "$raiz" symbolic-ref -q HEAD >/dev/null 2>&1 || { echo "PULADO git-falhou"; exit 3; }
fi
LC_ALL=C awk '$0 == "\t" { delete seen; next } $0 != "" && !($0 in seen) { seen[$0] = 1; n[$0]++ }
  END { for (f in n) print f "\t" n[f] }' "$work/log.txt" > "$work/churn.tsv"
jq -R -s 'split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: (.[1] | tonumber)}) | from_entries' \
  "$work/churn.tsv" > "$work/churn.json"

jq -S --slurpfile churn "$work/churn.json" --arg nomeado "$nomeado" '
  def nivel: if (.tipo | IN("dockerfile", "compose", "procfile", "bin"))
               or (.tipo == "script" and (.arquivo | test("(^|/)pyproject\\.toml$"))) then 1 else 2 end;
  (.entradas | to_entries | map(.value + {ordem: .key, nivel: (.value | nivel), churn: ($churn[0][.value.arquivo] // 0)})) as $e
  | ($e | map(select(.apoio | not)) | sort_by(.nivel, -.churn, .ordem)) as $prod
  | ($e | map(select(.apoio)) | sort_by(.nivel, -.churn, .ordem)) as $apoio
  | (if $nomeado != "" then [$e[] | select(.id == $nomeado) | .ordem]
     else ((if ($prod | length) >= 3 then $prod else $prod + $apoio end)[0:6] | map(.ordem)) end) as $cand
  | {entradas: ($e | map(. + {candidato: (.ordem | IN($cand[]))})), fora: (.entradas_fora // 0)}' "$invf"
