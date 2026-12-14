#!/usr/bin/env bash
# Inventário do estado do repositório para o fechamento de sessão.
#
# Garantias: nunca imprime conteúdo de arquivo — só caminho, nome de branch,
# assunto de commit, contagem e texto fixo deste script. Nome de branch e
# assunto de commit são texto livre escrito por humano e podem carregar segredo,
# então passam por redação best-effort. Toda linha é truncada: a saída daqui
# entra direto no prompt.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
# Redação é garantia, não conveniência: sem o redact.sh (ou com um que não
# carrega) o script para, em vez de imprimir branch e commit crus no prompt.
redact_file="$here/../../../scripts/redact.sh"
# shellcheck source=../../../scripts/redact.sh
{ [ -f "$redact_file" ] && [ -r "$redact_file" ] && . "$redact_file"; } \
  || { echo "(redact.sh ausente ou inválido em $here/../../../scripts — sem redação; abortando)"; exit 2; }

# Corpo de seção: a garantia do cabeçalho — nada cru no prompt — mora aqui, e
# não em sete cópias que uma edição distraída deixa sem `| redact`.
body() { # <texto quando não há nada> — conteúdo já truncado na stdin
  local b
  b=$(cat)
  [ -n "$b" ] && printf '%s\n' "$b" | redact || echo "$1"
}

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "(fora de um repositório git — sem tríade; grave só memória nativa)"
  exit 0
fi

main=$(git worktree list --porcelain 2>/dev/null | head -1)
main=${main#worktree }
top=$(git rev-parse --show-toplevel 2>/dev/null)

echo "## Worktree principal"
printf '%s\n' "${main:-(desconhecido)}" | redact
[ -n "$main" ] && [ "$main" != "$top" ] && echo "ATENÇÃO: cwd está em worktree secundário — a tríade vai no principal"

echo
echo "## Branch"
branch=$(git branch --show-current 2>/dev/null)
if [ -n "$branch" ]; then
  printf '%s\n' "$branch" | redact
else
  echo "(detached HEAD @ $(git rev-parse --short HEAD 2>/dev/null || echo 'sem commits'))"
fi

echo
echo "## Operação em curso"
inflight=
for p in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
  [ -e "$(git rev-parse --git-path "$p" 2>/dev/null)" ] && inflight="$inflight $p"
done
[ -n "$inflight" ] && echo "EM CURSO:$inflight — não commite" || echo "(nenhuma)"

echo
echo "## Working tree"
all=$(git status --porcelain 2>/dev/null)
printf '%s' "$all" | head -40 | body "(limpo)"
# O corte é dito: o passo 2 separa as mudanças desta sessão das alheias por aqui.
extra=$(( $(printf '%s\n' "$all" | wc -l) - 40 ))
[ "$extra" -gt 0 ] && echo "(+$extra linha(s) fora do corte — git status --porcelain mostra todas)"

echo
echo "## Diff vs HEAD (linhas por arquivo)"
git diff --stat HEAD 2>/dev/null | tail -30 | body "(sem diff)"

echo
echo "## Commits das últimas 24h"
git log --since="24 hours ago" --format='%h %s' --no-decorate 2>/dev/null | head -20 | body "(nenhum)"

echo
echo "## Branches locais (upstream e ahead/behind)"
git for-each-ref --format='%(refname:short) -> %(upstream:short) %(upstream:track)' refs/heads 2>/dev/null | head -30 | body "(nenhuma)"

echo
echo "## Worktrees"
git worktree list 2>/dev/null | head -20 | body "(só o principal)"

echo
echo "## Stash"
git stash list --format='%gd %ci %gs' 2>/dev/null | head -20 | body "(vazio)"

echo
echo "## Tríade"
for f in HANDOFF.md tasks.jsonl memory.md; do
  if [ -f "$main/$f" ]; then
    echo "$f: existe ($(wc -l <"$main/$f" | tr -d ' ') linhas)"
  else
    echo "$f: ausente"
  fi
done

echo
echo "## Arquivo de instruções"
# Mesma função que o verify.sh usa no 4c; o motivo é texto fixo do script, e
# passa pela redação só para manter a garantia do cabeçalho em toda linha.
learn_root=${main:-$top}
# shellcheck source=./learn-file.sh
if [ -f "$here/learn-file.sh" ] && [ -r "$here/learn-file.sh" ] && . "$here/learn-file.sh"; then
  if bad=$(learn_unreadable "$learn_root"); then
    echo "($bad existe mas não é arquivo regular legível — sem alvo; o verify.sh vai acusar)"
  else
    printf '%s — %s\n' "$(learn_target "$learn_root")" "$(learn_reason "$learn_root")" | redact
  fi
else
  echo "(learn-file.sh ausente em $here — sem regra; o verify.sh vai acusar)"
fi

echo
echo "## Plan files da sessão (7 dias)"
find "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plans" -maxdepth 1 -name '*.md' -mtime -7 2>/dev/null | head -10 | body "(nenhum)"
exit 0
