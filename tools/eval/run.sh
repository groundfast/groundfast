#!/usr/bin/env bash
# Corrida online do bench: stage → claude plugin eval → score → limpeza dos
# temps mantidos. Com o fetch-arms.sh, é o único ponto que fala com rede e
# gasta dinheiro; o gf-eval em si nunca chama rede nem claude.
# macOS é recusado antes de qualquer gasto: pontuar exige Linux com bwrap.
#
# Uso: run.sh --authorize-network --max-cost-usd <usd> [--runs N] [-j N]
#             [--case ID]... [--arm NOME]... [--out DIR] [--manter-temps]
#
# GF_EVAL_ARMS_DIR troca evals/arms (o run.test.sh usa um braço local).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
bench_dir=$root/evals/bench
arms_dir=${GF_EVAL_ARMS_DIR:-$root/evals/arms}

auth=0
usd=
runs=1
j=1
out=
manter=0
filtros=()
while [ $# -gt 0 ]; do
  case $1 in
    --authorize-network) auth=1 ;;
    --manter-temps) manter=1 ;;
    --max-cost-usd | --runs | -j | --case | --arm | --out)
      [ $# -ge 2 ] || { echo "ARG-SEM-VALOR $1" >&2; exit 2; }
      case $1 in
        --max-cost-usd) usd=$2 ;;
        --runs) runs=$2 ;;
        -j) j=$2 ;;
        --out) out=$2 ;;
        *) filtros+=("$1" "$2") ;;
      esac
      shift
      ;;
    *) echo "ARG-DESCONHECIDO $1" >&2; exit 2 ;;
  esac
  shift
done

# Recusas antes de qualquer efeito: nada é compilado, encenado ou gasto.
[ "$auth" = 1 ] || { echo "SEM-AUTORIZACAO-DE-REDE" >&2; exit 2; }
[ -n "$usd" ] || { echo "SEM-TETO-DE-CUSTO" >&2; exit 2; }
if ! [[ $usd =~ ^[0-9]+([.][0-9]+)?$ ]] || ! awk -v v="$usd" 'BEGIN { exit !(v > 0) }'; then
  echo "TETO-INVALIDO $usd" >&2
  exit 2
fi
[[ $runs =~ ^[1-9][0-9]*$ ]] || { echo "RUNS-INVALIDO $runs" >&2; exit 2; }
[[ $j =~ ^[1-8]$ ]] || { echo "CONCORRENCIA-INVALIDA $j" >&2; exit 2; }
command -v claude >/dev/null || { echo "SEM-CLAUDE" >&2; exit 2; }
command -v cargo >/dev/null || { echo "SEM-CARGO" >&2; exit 2; }
command -v bun >/dev/null || { echo "SEM-BUN" >&2; exit 2; }
# Sem isolamento seguro para pontuar no macOS: recusa antes de gerar custo.
if [ "$(uname -s)" = Darwin ]; then
  echo "SANDBOX-MACOS-NAO-SUPORTADO" >&2
  exit 2
fi

R=${out:-$root/evals/results/$(date -u +%Y%m%dT%H%M%SZ)}

target_dir=${CARGO_TARGET_DIR:-$here/target}
cargo build --locked --release -q --manifest-path "$here/Cargo.toml" --target-dir "$target_dir"
bin=$target_dir/release/gf-eval

"$bin" stage --bench "$bench_dir" --arms "$arms_dir" --out "$R" ${filtros[@]+"${filtros[@]}"}
R=$(cd "$R" && pwd -P)

# O kept guarda o home temporário da sessão avaliada: sai assim que o score
# terminou de ler, e só a raiz que o join do score confirma. Com `provas=1`
# (score falhou, eval quebrou, interrupção ou --manter-temps) nada sai: os
# kept são a prova do que aconteceu.
limpar() {
  if [ "$1" = 1 ]; then "$bin" limpar --run "$R" --manter; else "$bin" limpar --run "$R"; fi
}
trap 'limpar 1 || true; exit 130' INT
trap 'limpar 1 || true; exit 143' TERM

# `--allow-tools` vem por último: é variádico e engoliria qualquer flag
# depois dele. `Bash` inteiro é aceitável aqui porque todo comando de shell
# da run roda sob o sandbox de SO do eval, que confina a escrita ao
# workspace, corta a rede e deixa o home e a config ilegíveis (doc do plugin
# eval, §Grant tools); e o grant é idêntico para todo braço, baseline
# inclusive, então não pesa na comparação.
# Produtor e validador usam a mesma raiz fixa; TMPDIR do operador não concede
# autorização para o score mudar permissões nem para limpar outros diretórios.
eval_tmp=$(cd /tmp && pwd -P)
set +e
TMPDIR=$eval_tmp claude plugin eval "$R/suite" --ablation none --scaffold --keep-temp --trust-plugin --no-publish \
  --threshold 0 --output-dir "$R/eval" --model claude-sonnet-5-5 --judge-model claude-opus-5-5 \
  --max-cost-usd "$usd" --runs "$runs" -j "$j" --allow-tools Write Edit Bash 2>&1 | tee "$R/eval.log"
rc=${PIPESTATUS[0]}
set -e

final=0
parcial=()
case $rc in
  0 | 1) ;;
  2) echo "EVAL-PARCIAL" >&2; parcial=(--eval-parcial) ;;
  *) echo "EVAL-FALHOU $rc" >&2; final=$rc ;;
esac
if [ "$final" = 0 ]; then
  "$bin" score --run "$R" ${parcial[@]+"${parcial[@]}"} || final=$?
fi
trap - INT TERM
provas=$manter
[ "$final" = 0 ] || provas=1
# Com o score falho o exit é o dele; a limpeza só piora um exit 0.
limpar "$provas" || { [ "$final" != 0 ] || final=1; }
[ "$final" != 0 ] || echo "rodada: $R"
exit "$final"
