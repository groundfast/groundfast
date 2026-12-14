#!/usr/bin/env bash
# require-timeout.sh: sem `timeout` o bootstrap sai 3 com o motivo, com `timeout` segue.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
bash_bin=$(command -v bash)
probe() { "$bash_bin" -c '. "$1"; echo seguiu' _ "$here/require-timeout.sh"; }

mkdir "$tmp/vazio" "$tmp/gnu" "$tmp/brew"
rc=0; PATH="$tmp/vazio" probe >"$tmp/out" 2>&1 || rc=$?
[ "$rc" -eq 3 ] || fail "sem timeout: rc $rc, quer 3"
grep -Fq 'brew install coreutils' "$tmp/out" || fail "sem timeout, sem o motivo: $(cat "$tmp/out")"
! grep -q seguiu "$tmp/out" || fail "sem timeout, o bootstrap seguiu"
! grep -Fq 'gtimeout presente' "$tmp/out" || fail "sem gtimeout, mensagem do gtimeout"

printf '#!/bin/sh\n' >"$tmp/brew/gtimeout"; chmod +x "$tmp/brew/gtimeout"
rc=0; PATH="$tmp/brew" probe >"$tmp/out" 2>&1 || rc=$?
[ "$rc" -eq 3 ] && grep -Fq 'gtimeout presente' "$tmp/out" || fail "só gtimeout: rc $rc, $(cat "$tmp/out")"

printf '#!/bin/sh\n' >"$tmp/gnu/timeout"; chmod +x "$tmp/gnu/timeout"
PATH="$tmp/gnu" probe >"$tmp/out" 2>&1 || fail "com timeout falhou: $(cat "$tmp/out")"
grep -qx seguiu "$tmp/out" || fail "com timeout não seguiu"
# Os 4 bootstraps carregam o require-timeout antes de qualquer outra coisa, no
# corpo canônico e no layout gerado (plugins/<host>/scripts). PATH só com o
# que roda antes do source: sem timeout, cada um sai 3 com o motivo.
root=$(cd "$here/.." && pwd -P)
mkdir "$tmp/min"
for c in dirname; do ln -s "$(command -v "$c")" "$tmp/min/$c"; done
for base in skills plugins/claude/skills; do
  for b in drain/scripts/drain-queue.sh pipeline/scripts/issue-queue.sh pr/scripts/pre-pr-state.sh babysit/scripts/pr-state.sh; do
    rc=0; PATH="$tmp/min" "$bash_bin" "$root/$base/$b" 1 acme/demo >"$tmp/out" 2>&1 </dev/null || rc=$?
    [ "$rc" -eq 3 ] && grep -Fq 'brew install coreutils' "$tmp/out" \
      || fail "$base/$b sem timeout: rc $rc, $(head -c 300 "$tmp/out")"
  done
done
echo "require-timeout: ok"
