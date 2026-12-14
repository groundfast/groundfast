#!/usr/bin/env bash
# Remove o stash cujo commit é <sha>, e só ele. Uso: drop-stash.sh <sha completo>
#
# `git stash drop stash@{N}` é posicional: a pilha é compartilhada entre
# worktrees e sessões, e um `push` ou `drop` alheio entre a listagem e o drop
# desloca os índices — o drop cairia num stash que ninguém marcou. Aqui a pilha
# é relida na hora, o índice sai do sha, e o sha que o git diz ter removido é
# conferido: a janela entre a releitura e o drop é curta, não nula.
# Exit: 0 removido · 2 uso · 3 nenhum stash com esse sha · 4 leitura ou drop falhou
#       · 5 a pilha mudou no meio e outro stash saiu (o comando de volta vai no stderr)
set -uo pipefail
[ $# -eq 1 ] || { echo "uso: drop-stash.sh <sha completo do stash>" >&2; exit 2; }
want=$1
printf '%s' "$want" | grep -Eqx '[0-9a-f]{40}|[0-9a-f]{64}' \
  || { echo "sha inválido: esperado o hash completo, como o recuperar: do orphans.sh" >&2; exit 2; }

list=$(git stash list --format='%gd %H') || { echo "git stash list falhou" >&2; exit 4; }
ref=$(printf '%s\n' "$list" | awk -v w="$want" '$2 == w { print $1; exit }')
[ -n "$ref" ] || { echo "nenhum stash com o sha $want — já removido ou nunca existiu" >&2; exit 3; }
out=$(LC_ALL=C git stash drop "$ref") || { echo "git stash drop $ref falhou" >&2; exit 4; }
got=$(printf '%s\n' "$out" | sed -n 's/^Dropped .* (\([0-9a-f]*\))$/\1/p')
if [ "$got" != "$want" ]; then
  echo "a pilha mudou entre a leitura e o drop: saiu ${got:-?} em vez de $want — devolva com: git stash store -m restaurado $got" >&2
  exit 5
fi
echo "removido: $ref @${want:0:7} — recuperar: git stash apply $want"
