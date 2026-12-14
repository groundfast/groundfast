#!/usr/bin/env bash
# Mergeia origin/<base> na head do PR. Nomes vêm do GitHub, nunca do modelo.
# Uso: integrate-base.sh <número> [owner/name]
set -uo pipefail
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
num=${1:-}; repo=${2:-}
printf '%s' "$num" | grep -Eq '^[0-9]+$' || { echo "uso: integrate-base.sh <número> [owner/name]" >&2; exit 2; }
if [ -z "$repo" ]; then repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim); fi
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' \
  || { echo "não consegui determinar o repositório — passe owner/name" >&2; exit 2; }
assert_origin_is "$repo" || exit 3

meta=$(timeout 30 gh pr view "$num" --repo "$repo" --json state,isCrossRepository,headRefName,baseRefName \
  -q '"\(.state)\t\(.isCrossRepository)\t\(.headRefName)\t\(.baseRefName)"' 2>&1) \
  || { echo "gh pr view falhou: $meta" >&2; exit 4; }
meta=$(printf '%s\n' "$meta" | strip_shim)

state=$(printf '%s' "$meta" | cut -f1)
fork=$(printf '%s' "$meta" | cut -f2)
head=$(printf '%s' "$meta" | cut -f3)
base=$(printf '%s' "$meta" | cut -f4)

[ "$state" = "OPEN" ] || { echo "PR #$num está $state" >&2; exit 3; }
[ "$fork" = "false" ] || { echo "PR de fork — pulado" >&2; exit 3; }
[ -n "$head" ] && [ -n "$base" ] || { echo "base/head vazios" >&2; exit 4; }

current=$(git branch --show-current 2>/dev/null)
[ "$current" = "$head" ] || { echo "branch atual ($current) não é $head — abortando" >&2; exit 3; }

git fetch origin -- "$base" "$head" >/dev/null 2>&1 \
  || { echo "git fetch de $base/$head falhou" >&2; exit 4; }

# Merge alheio em andamento (índice igual ao HEAD deixa o status vazio): o git
# recusaria o nosso, e o MERGE_HEAD dele passaria pela guarda de baixo.
git rev-parse -q --verify MERGE_HEAD >/dev/null \
  && { echo "merge já em andamento antes do integrate-base (MERGE_HEAD existe) — conclua ou desfaça-o; nada feito" >&2; exit 4; }
# Árvore limpa antes do merge decide se dá para desfazê-lo sem perder nada:
# `git merge --abort` pode não reconstruir mudança que já estava lá.
if st=$(git status --porcelain 2>/dev/null); then
  [ -z "$st" ] && pre=limpa || pre=suja
else
  pre=ilegivel
fi
if git merge --no-edit -- "origin/$base"; then
  echo "MERGE_OK origin/$base → $head"
  exit 0
fi

# Sem MERGE_HEAD o git recusou antes de mergear (working tree suja, identidade):
# não há path a resolver, e o conflict-finish.sh recusaria.
git rev-parse -q --verify MERGE_HEAD >/dev/null \
  || { echo "merge de origin/$base não começou — o git recusou antes (mensagem acima); nada a resolver" >&2; exit 4; }
# Com MERGE_HEAD e sem path em conflito o merge parou por outro motivo (hook,
# assinatura, rerere.autoupdate que resolveu tudo): também não há o que editar.
# O merge é deste script: com a árvore limpa antes, desfaz, para o próximo PR
# não herdar MERGE_HEAD e índice staged.
conflicts=$(git diff --name-only --diff-filter=U)
if [ -z "$conflicts" ]; then
  why="merge de origin/$base parou sem conflito (hook, assinatura ou rerere.autoupdate)"
  case "$pre" in
    suja)     echo "$why — MERGE_HEAD mantido: a árvore já tinha mudança antes do merge" >&2 ;;
    ilegivel) echo "$why — MERGE_HEAD mantido: git status falhou antes do merge, sem saber se a árvore estava limpa" >&2 ;;
    limpa) if git merge --abort >/dev/null 2>&1; then echo "$why — merge desfeito, árvore como antes" >&2
           else echo "$why — git merge --abort falhou — MERGE_HEAD mantido" >&2; fi ;;
  esac
  exit 4
fi
echo "CONFLITO origin/$base → $head"
echo "paths:"
printf '%s\n' "$conflicts"
exit 5
