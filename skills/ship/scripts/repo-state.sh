#!/usr/bin/env bash
# Estado do repositório para o cabeçalho do runbook de release.
# Trunca e redige: nome de branch e mensagem de commit são texto livre que
# qualquer pessoa com commit no repo escreveu, e vão direto para o prompt.
set -uo pipefail
# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "(fora de um repositório git)"
  exit 0
fi

branch=$(git branch --show-current 2>/dev/null)
if [ -n "$branch" ]; then
  printf 'Branch: %s\n' "$(printf '%s' "$branch" | redact)"
else
  printf 'Branch: (detached HEAD @ %s)\n' "$(git rev-parse --short HEAD 2>/dev/null || echo 'sem commits')"
fi

all=$(git status --porcelain 2>/dev/null)
status=$(printf '%s' "$all" | head -20)
if [ -n "$status" ]; then
  echo "Working tree:"; printf '%s\n' "$status" | redact
  # O corte é dito: perguntar o que entra no release a partir de um pedaço erra.
  extra=$(( $(printf '%s\n' "$all" | wc -l) - 20 ))
  [ "$extra" -gt 0 ] && echo "(+$extra linha(s) fora do corte — git status --porcelain mostra todas)"
else
  echo "Working tree: (limpo)"
fi

last=$(git log -1 --format='%h %s' 2>/dev/null)
[ -n "$last" ] && printf 'Último commit: %s\n' "$(printf '%s' "$last" | redact)" || echo "Último commit: (sem commits)"
exit 0
