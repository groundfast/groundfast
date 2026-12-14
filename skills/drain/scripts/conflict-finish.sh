#!/usr/bin/env bash
# Stage dos caminhos do heredoc e conclui o merge em andamento.
# Uso:  conflict-finish.sh <<'--PATHS--'
#       caminho/um.ts
#       --PATHS--
#
# Só merge: este fluxo não inicia rebase. Mesma classe do stage.sh.
set -uo pipefail
# Laço em vez de mapfile (bash 3.2 do macOS); a última linha sem \n entra igual.
paths=()
while IFS= read -r line || [ -n "$line" ]; do paths+=("$line"); done
[ "${#paths[@]}" -gt 0 ] || { echo "nenhum caminho na entrada padrão" >&2; exit 2; }

clean=()
for p in "${paths[@]}"; do
  [ -n "$p" ] || continue
  case "$p" in
    -*) echo "caminho começando com '-' recusado: $p" >&2; exit 2 ;;
    *) clean+=("$p") ;;
  esac
done
[ "${#clean[@]}" -gt 0 ] || { echo "nenhum caminho utilizável" >&2; exit 2; }

merge_head=$(git rev-parse --git-path MERGE_HEAD 2>/dev/null || true)
rebase_m=$(git rev-parse --git-path rebase-merge 2>/dev/null || true)
rebase_a=$(git rev-parse --git-path rebase-apply 2>/dev/null || true)
if [ -d "$rebase_m" ] || [ -d "$rebase_a" ]; then
  echo "rebase em andamento — recusado; este fluxo só conclui merge" >&2
  exit 3
fi
if [ ! -f "$merge_head" ]; then
  echo "não há merge em andamento — recusado" >&2
  exit 3
fi

# Literal, como no stage.sh: `*` ou `:(glob)**` levariam arquivo alheio ao merge.
git --literal-pathspecs add -- "${clean[@]}" || exit $?
git commit --no-edit || exit $?
echo "merge commit ok"
