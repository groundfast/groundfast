#!/usr/bin/env bash
# O Claude Code troca ${CLAUDE_SKILL_DIR} por texto antes de entregar a linha
# `!` ao shell. Num perfil do Orca o caminho passa por "Application Support", e
# a linha sem aspas virava dois argumentos: "no such file or directory:
# .../Library/Application". Este teste repete essa troca com um diretório que
# tem espaço e roda cada linha `!` gerada para o Claude contra um stub.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

shells=(bash)
command -v zsh >/dev/null 2>&1 && shells+=(zsh)

fail=0
linhas=0
declarados=0
for skill_md in "$here"/plugins/claude/skills/*/SKILL.md; do
  skill=$(basename "$(dirname "$skill_md")")
  script=$(sed -n 's/^  bootstrap: *//p' "$skill_md" | head -n 1)
  [ -n "$script" ] || continue
  declarados=$((declarados + 1))

  dir="$tmp/perfil com espaço/skills/$skill"
  mkdir -p "$dir/scripts"
  printf '#!/usr/bin/env bash\necho "BOOT:%s"\n' "$skill" >"$dir/scripts/$script"
  chmod +x "$dir/scripts/$script"

  achou=0
  while IFS= read -r linha; do
    achou=1
    linhas=$((linhas + 1))
    cmd=${linha#'!`'}
    cmd=${cmd%'`'}
    if [[ "$cmd" == *'|'* ]]; then
      echo "FAIL $skill: linha !\` contém pipeline (|), negado no sandbox do Claude: $linha" >&2
      fail=1
      continue
    fi
    cmd=${cmd//'${CLAUDE_SKILL_DIR}'/$dir}
    for sh in "${shells[@]}"; do
      saida=$("$sh" -c "$cmd" 2>&1) || true
      if [ "$saida" != "BOOT:$skill" ]; then
        echo "FAIL $skill ($sh): a linha $linha não roda com espaço no caminho: $saida" >&2
        fail=1
      fi
    done
  done < <(grep '^!`' "$skill_md" || true)
  if [ "$achou" -eq 0 ]; then
    echo "FAIL $skill: declara bootstrap: $script e o SKILL.md do Claude não tem linha !\`" >&2
    fail=1
  fi
done

if [ "$declarados" -eq 0 ]; then
  echo "FAIL nenhuma skill do Claude declara bootstrap: o teste não exercitou nada" >&2
  exit 1
fi
[ "$fail" -eq 0 ] || exit 1
echo "bootstrap com espaço no caminho: ok ($linhas linha(s), ${shells[*]})"
