#!/usr/bin/env bash
# Todo link markdown relativo em `*.md` do catálogo canônico (skills/, references/,
# plugins/claude/evals/) e de cada adaptador gerado (plugins/<host>/skills) resolve
# para um arquivo existente.
#
# Formato coberto: `](caminho.md)` e `](caminho.md#âncora)`. Título entre aspas,
# `<…>` e reference-style ficam de fora de propósito — não existem no repo.
# Auto-teste: antes do repo real, uma fixture com um link válido e um quebrado
# tem que produzir exatamente um FAIL — protege o regex de regressão silenciosa.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# `pwd -P` preserva a caixa do argumento; `realpath` devolve a caixa do volume,
# a mesma do destino na comparação abaixo.
root=$(realpath "$root")

# check_tree <plugin-root> <dir>... — imprime FAIL por link quebrado ou que sai de
# <plugin-root> (a cópia instalada e o tarball do Pi só carregam o plugin, então
# um link para fora dele resolve na árvore e morre em produção); devolve 1 se houve algum.
check_tree() {
  local plugin_root dir file target path fail=0 files links
  # `pwd -P` resolve o symlink (/var → /private/var no macOS) e preserva a caixa
  # do argumento. `realpath` alinha essa caixa com a do destino, que já passa
  # por `realpath` — senão a comparação acusa saída da raiz.
  plugin_root=$(cd "$1" && pwd -P)
  plugin_root=$(realpath "$plugin_root")
  shift
  for dir in "$@"; do
    [ -e "$dir" ] || { echo "FAIL: raiz '$dir' não existe" >&2; return 1; }
  done
  files=()
  while IFS= read -r file || [ -n "$file" ]; do files+=("$file"); done < <(
    find "$@" -path '*/node_modules' -prune -o -path '*/.build' -prune -o \
      -type f -name '*.md' -print)
  [ "${#files[@]}" -gt 0 ] || { echo "FAIL: nenhum .md em $*" >&2; return 1; }
  for file in "${files[@]}"; do
    dir=$(dirname "$file")
    # grep sai 1 sem match (ok) e 2 em erro de leitura (não é ok).
    links=$(grep -oE '\]\([^)]+\.md(#[^)]*)?\)' "$file" || [ $? -eq 1 ])
    while IFS= read -r target; do
      [ -z "$target" ] && continue
      target=${target#](}; target=${target%)}
      case "$target" in http://*|https://*|'#'*) continue ;; esac
      path=${target%%#*}
      if [ ! -f "$dir/$path" ]; then
        echo "FAIL: $file -> $target não existe" >&2
        fail=1
      # O arquivo existe (ramo acima), então `realpath` sem `-m`, que o BSD não tem,
      # resolve inclusive um .md que é symlink para fora da raiz.
      elif [[ "$(realpath "$dir/$path")" != "$plugin_root"/* ]]; then
        echo "FAIL: $file -> $target sai da raiz do plugin" >&2
        fail=1
      fi
    done <<<"$links"
  done
  return "$fail"
}

# 1. Fixture: um válido, um quebrado, um diretório, um que sai da raiz e um symlink
# para fora dela → exatamente quatro FAIL.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/plugin/skills/x/references" "$tmp/plugin/skills/x/dir.md"
# Um `:` por arquivo: `: > a b` cria só `a`, e o link para fora cairia em "não existe".
: > "$tmp/plugin/skills/x/references/ok.md"
: > "$tmp/outside.md"
ln -s "$tmp/outside.md" "$tmp/plugin/skills/x/references/link.md"
printf '[a](references/ok.md) [b](references/missing.md#s) [c](https://x/y.md) [d](../../../outside.md) [e](dir.md) [f](references/link.md)\n' \
  > "$tmp/plugin/skills/x/SKILL.md"
n=$(check_tree "$tmp/plugin" "$tmp/plugin/skills" 2>&1 | grep -c '^FAIL: ' || true)
[ "$n" -eq 4 ] || { echo "FAIL: auto-teste esperava 4 FAIL na fixture, viu $n" >&2; exit 1; }

# 1b. Outra grafia da raiz. No volume case-insensitive, `check_tree` com a caixa
#     trocada tem que dar zero "sai da raiz" — o link continua dentro do plugin.
#     No volume case-sensitive a outra grafia não existe: pulo explícito, e o
#     runner Linux segue.
mkdir -p "$tmp/CiProbe/plugin/skills/x"
: > "$tmp/CiProbe/plugin/skills/x/ok.md"
printf '[a](ok.md)\n' > "$tmp/CiProbe/plugin/skills/x/SKILL.md"
if [ -d "$tmp/ciprobe/plugin" ]; then
  n=$(check_tree "$tmp/ciprobe/plugin" "$tmp/ciprobe/plugin/skills" 2>&1 | grep -c 'sai da raiz do plugin' || true)
  [ "$n" -eq 0 ] || { echo "FAIL: outra grafia da raiz disparou sai da raiz ($n)" >&2; exit 1; }
else
  echo "PULADO: volume case-sensitive — outra grafia da raiz não se aplica"
fi

# 2. Canônico + README.md: a raiz é o repo (skills/ aponta para ../../references).
check_tree "$root" "$root/skills" "$root/references" "$root/plugins/claude/evals" "$root/README.md"
# 3. Cada adaptador gerado: a raiz é o próprio plugin — é o que a cópia instalada carrega.
for host in claude pi codex cursor agy; do
  check_tree "$root/plugins/$host" "$root/plugins/$host/skills"
done
echo "PASS: links relativos .md resolvem no canônico e nos 5 adaptadores gerados"
