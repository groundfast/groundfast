#!/usr/bin/env bash
# Dispatcher seguro do pipeline: aceita apenas scripts conhecidos do toolkit.
# Uso: pipeline-cmd.sh <comando> [args...]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
cmd=${1:-}
shift || true
case "$cmd" in
  issue-queue|issue-context|claim-issue|prepare-issue|issue-note|create-pr)
    target="$here/${cmd}.sh" ;;
  pre-pr-state|push-branch|trace-gate|pr-graph)
    target="$here/../../pr/scripts/${cmd}.sh" ;;
  pr-state|checkout-pr|wait-ci|wait-review|gh-thread|stage|pr-goal|push-pr|cycle|cov-comment|ci-cause)
    target="$here/../../babysit/scripts/${cmd}.sh" ;;
  commit)
    target="$here/../../drain/scripts/commit.sh" ;;
  *)
    echo "uso: pipeline-cmd.sh issue-queue|issue-context|claim-issue|prepare-issue|issue-note|create-pr|pre-pr-state|push-branch|trace-gate|pr-graph|pr-state|checkout-pr|wait-ci|wait-review|gh-thread|stage|pr-goal|push-pr|cycle|cov-comment|ci-cause|commit [args...]" >&2
    exit 2 ;;
esac
[ -f "$target" ] || { echo "script ausente: $target" >&2; exit 3; }
case "$cmd" in
  wait-ci|wait-review)
    export GROUNDFAST_WAIT_BG=1
    wait_num=${1:-}; wait_repo=${2:-}
    if [ "$cmd" = wait-review ] && [ "${1:-}" = --ping ]; then
      wait_num=${2:-}; wait_repo=${3:-}
    fi
    left=$("$here/../../babysit/scripts/cycle.sh" remaining "$wait_num" "$wait_repo" 2>&1); left_rc=$?
    if [ "$left_rc" -ne 0 ]; then
      printf '%s\n' "$left" | strip_shim
      [ "$left_rc" -eq 5 ] && echo "ORÇAMENTO ESTOURADO — espera não iniciada"
      exit "$left_rc"
    fi
    wait_budget=$left
    [ "$wait_budget" -gt 900 ] && wait_budget=900
    if [ "$cmd" = wait-review ] && [ "${1:-}" = --ping ]; then
      "$target" --ping "$wait_num" "$wait_repo" "$wait_budget" 2>&1 | strip_shim
    else
      "$target" "$wait_num" "$wait_repo" "$wait_budget" 2>&1 | strip_shim
    fi
    rc=${PIPESTATUS[0]}
    # As esperas convertem o próprio timeout em VEREDITO e saem 0: o deadline
    # da issue se lê no relógio. Passou durante a espera — cortada por ele ou
    # terminando colada nele — é parada, com o VEREDITO acima como contexto.
    # Recusa (2/3) mantém o código dela. Releitura que falha (estado apagado
    # durante a espera) sai com o erro dela, não como "não estourou".
    if [ "$rc" -eq 0 ]; then
      post=$("$here/../../babysit/scripts/cycle.sh" remaining "$wait_num" "$wait_repo" 2>&1); post_rc=$?
      if [ "$post_rc" -eq 5 ]; then
        echo "ORÇAMENTO ESTOURADO — deadline da issue passou durante a espera"
        exit 5
      fi
      [ "$post_rc" -eq 0 ] || { printf '%s\n' "$post" | strip_shim; exit "$post_rc"; }
    fi
    exit "$rc" ;;
  pr-graph)
    # O stdout é só o token (OK, PULADO …) que o passo Diagrama lê; o diagnóstico vai ao stderr.
    "$target" "$@" | strip_shim
    exit "${PIPESTATUS[0]}" ;;
esac
"$target" "$@" 2>&1 | strip_shim
exit "${PIPESTATUS[0]}"
