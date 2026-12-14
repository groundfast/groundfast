#!/usr/bin/env bash
# A saída do detect-stack.sh decide se a skill escolhe uma stack nova: com
# "diretório limpo" ela escolhe Rust ou Bun. Este teste protege que só um
# diretório sem arquivo visível diga isso — projeto Go ou Python tem manifest
# fora da lista fechada e não é diretório limpo — e que inexistente não saia
# como falta de permissão. Nome de arquivo desconhecido nunca vai para a saída.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
fail=0

expect() { # <nome> <dir> <saída exata>
  local got
  got=$(bash "$here/detect-stack.sh" "$2")
  [ "$got" = "$3" ] || { printf 'FAIL: %s\n  quer: %s\n  veio: %s\n' "$1" "$3" "$got" >&2; fail=1; }
}

mkdir "$tmp/vazio" "$tmp/bun" "$tmp/go"
: >"$tmp/vazio/.gitignore"
: >"$tmp/bun/package.json"; : >"$tmp/bun/bun.lock"; : >"$tmp/bun/index.ts"
: >"$tmp/go/go.mod"; : >"$tmp/go/'; echo injetado #"

expect vazio "$tmp/vazio" '(nenhum — diretório limpo)'
expect bun "$tmp/bun" "$(printf 'bun.lock\npackage.json')"
expect go "$tmp/go" '(nenhum manifest conhecido, mas o diretório tem 2 arquivo(s) — não é diretório limpo; confira a stack antes de escolher)'
expect inexistente "$tmp/nada" "(diretório inexistente: $tmp/nada)"
expect arquivo "$tmp/go/go.mod" "(não é diretório: $tmp/go/go.mod)"
# Nome com quebra de linha: o fim dele não é um Cargo.toml na raiz.
mkdir "$tmp/quebra"; : >"$tmp/quebra/"$'x\nCargo.toml'
expect quebra "$tmp/quebra" '(nenhum manifest conhecido, mas o diretório tem 1 arquivo(s) — não é diretório limpo; confira a stack antes de escolher)'
if [ "$(id -u)" -ne 0 ]; then
  mkdir "$tmp/fechado"; chmod 000 "$tmp/fechado"
  expect fechado "$tmp/fechado" "(sem permissão de leitura em $tmp/fechado — não consegui olhar)"
fi

# Paridade: todo manifest conhecido no detect-stack.sh aparece na tabela do SKILL.md.
skill_md="$here/../SKILL.md"
for manifest in Cargo.toml Cargo.lock bun.lock bun.lockb package.json package-lock.json pnpm-lock.yaml yarn.lock deno.json turbo.json nx.json; do
  if ! grep -Fq -- "\`$manifest\`" "$skill_md"; then
    printf 'FAIL: manifest %s de detect-stack.sh ausente em %s\n' "$manifest" "$skill_md" >&2
    fail=1
  fi
done

[ "$fail" -eq 0 ] && echo "detect-stack.test.sh: PASS"
exit "$fail"
