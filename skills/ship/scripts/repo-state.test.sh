#!/usr/bin/env bash
# O ship manda listar o working tree sujo e perguntar ao usuário o que entra no
# release. Este teste protege que o corte de 20 linhas do repo-state.sh seja
# dito, com quantas faltam — sem o aviso, a pergunta sai sobre uma parte.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

git -C "$tmp" init -q -b feat/x repo
git -C "$tmp/repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m init

# Acima do teto: 20 linhas e o aviso com as 5 que faltam.
for i in $(seq 1 25); do : >"$tmp/repo/f$i"; done
got=$(cd "$tmp/repo" && bash "$here/repo-state.sh" | sed -n '/^Working tree:/,/^Último commit:/p' | sed '1d;$d')
[ "$(printf '%s\n' "$got" | grep -c '^?? f')" -eq 20 ] ||
  { printf 'FAIL: working tree grande deveria listar 20 linhas\n' >&2; fail=1; }
printf '%s\n' "$got" | tail -1 | grep -qx '(+5 linha(s) fora do corte — git status --porcelain mostra todas)' ||
  { printf 'FAIL: working tree grande sem o aviso de corte\n  veio: %s\n' "$(printf '%s\n' "$got" | tail -1)" >&2; fail=1; }
rm -f "$tmp"/repo/f*

# Exatamente no teto: nenhum aviso.
for i in $(seq 1 20); do : >"$tmp/repo/f$i"; done
got=$(cd "$tmp/repo" && bash "$here/repo-state.sh")
case "$got" in *'fora do corte'*) printf 'FAIL: working tree com 20 linhas não deveria avisar corte\n' >&2; fail=1 ;; esac

# Paridade: alvos em argument-hint do SKILL.md batem exatamente com references/*.md.
hint_targets=$(sed -nE 's/^  argument-hint: *"?\[[^:]+:[[:space:]]*([^]]+)\]"?$/\1/p' "$here/../SKILL.md" | tr '|' '\n' | sed -E 's/^[[:space:]]+|[[:space:]]+$//g' | sort)
ref_targets=$(find "$here/../references" -maxdepth 1 -type f -name '*.md' -exec basename {} .md \; | sort)
if [ -z "$hint_targets" ] || [ "$hint_targets" != "$ref_targets" ]; then
  printf 'FAIL: alvos do ship/SKILL.md divergem de references/*.md\n  hint: %s\n  refs: %s\n' "$hint_targets" "$ref_targets" >&2
  fail=1
fi

[ "$fail" -eq 0 ] && echo "ship repo-state: ok"
exit "$fail"
