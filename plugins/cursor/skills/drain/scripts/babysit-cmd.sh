#!/usr/bin/env bash
# Despacha um script allowlisted do babysit. Uso:
#   babysit-cmd.sh pr-state|checkout-pr|wait-ci|wait-review|gh-thread|push-pr|stage|pr-goal|cycle|cov-comment [args...]
#
# Existe para o allowlist do drain não precisar de `..` nem de `gh`/`git push`
# soltos: só estes nomes saem daqui.
set -uo pipefail
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
cmd=${1:-}
shift || true
case "$cmd" in
  pr-state|checkout-pr|wait-ci|wait-review|gh-thread|push-pr|stage|pr-goal|cycle|cov-comment)
    target="$(cd "$(dirname "$0")" && pwd)/../../babysit/scripts/${cmd}.sh"
    [ -f "$target" ] || { echo "script ausente: $target" >&2; exit 3; }
    case "$cmd" in wait-ci|wait-review) export GROUNDFAST_WAIT_BG=1 ;; esac
    "$target" "$@" 2>&1 | strip_shim
    exit "${PIPESTATUS[0]}"
    ;;
  *)
    echo "uso: babysit-cmd.sh pr-state|checkout-pr|wait-ci|wait-review|gh-thread|push-pr|stage|pr-goal|cycle|cov-comment [args...]" >&2
    exit 2
    ;;
esac
