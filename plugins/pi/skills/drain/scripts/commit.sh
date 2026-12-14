#!/usr/bin/env bash
# Commit do index. Mensagem na entrada padrão.
# Recusa merge/rebase em andamento — isso é do conflict-finish.sh.
set -uo pipefail
[ $# -eq 0 ] || { echo "commit.sh lê a mensagem da stdin, não de argv" >&2; exit 2; }
merge_head=$(git rev-parse --git-path MERGE_HEAD 2>/dev/null || true)
rebase_m=$(git rev-parse --git-path rebase-merge 2>/dev/null || true)
rebase_a=$(git rev-parse --git-path rebase-apply 2>/dev/null || true)
if [ -f "$merge_head" ] || [ -d "$rebase_m" ] || [ -d "$rebase_a" ]; then
  echo "merge/rebase em andamento — use conflict-finish.sh" >&2
  exit 3
fi
msg=$(cat)
[ -n "$msg" ] || { echo "mensagem vazia — o assunto vem da entrada padrão" >&2; exit 2; }
printf '%s\n' "$msg" | git commit -F - || exit $?
git log -1 --oneline
