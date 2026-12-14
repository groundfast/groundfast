#!/usr/bin/env bash
# Testes determinísticos do tools/check-changelog.sh (#253, fatia 1).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
script="$here/check-changelog.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

n=0
fail() { echo "FAIL: $*" >&2; exit 1; }

mkrepo() {
  local dir=$1
  rm -rf "$dir"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  cat >"$dir/CHANGELOG.md" <<'MD'
# Changelog

## 0.9.6 — 2026-12-12

- release anterior
MD
  git -C "$dir" add CHANGELOG.md
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm init
  git -C "$dir" rev-parse HEAD
}

expect_rc() { # <desc> <want_rc> <dir> <base> <title> [author]
  local desc=$1 want=$2 dir=$3 base=$4 title=$5 author=${6:-dev} rc=0 out
  n=$((n + 1))
  out=$(BASE_SHA="$base" PR_TITLE="$title" PR_AUTHOR="$author" ROOT="$dir" bash "$script" 2>&1) || rc=$?
  [ "$rc" -eq "$want" ] || fail "$desc: esperado rc $want, veio $rc ($out)"
}

# 1. feat sem tocar CHANGELOG → reprova (exit 1)
r="$tmp/r1"; base=$(mkrepo "$r")
printf 'x\n' >"$r/a.txt"; git -C "$r" add a.txt; git -C "$r" -c user.name=t -c user.email=t@t commit -qm 'feat: algo'
expect_rc "feat sem changelog" 1 "$r" "$base" "feat: algo"
expect_rc "fix com escopo sem changelog" 1 "$r" "$base" "fix(pr): corrige algo"
expect_rc "feat breaking sem changelog" 1 "$r" "$base" "feat!: quebra algo"

# 2. Títulos isentos e bots passam sem tocar CHANGELOG
for t in "chore: limpeza" "docs: readme" "release: v0.9.7" "refactor: interno" "test: cobertura" "ci: workflow"; do
  expect_rc "isento ($t)" 0 "$r" "$base" "$t"
done
expect_rc "dependabot isento" 0 "$r" "$base" "fix(deps): bump foo" "dependabot[bot]"
expect_rc "renovate isento" 0 "$r" "$base" "fix(deps): update rust crate" "renovate[bot]"

# 3. Editar só seção antiga (sem ## Unreleased) → reprova
r="$tmp/r2"; base=$(mkrepo "$r")
printf '\n- editado na antiga\n' >>"$r/CHANGELOG.md"
git -C "$r" add CHANGELOG.md; git -C "$r" -c user.name=t -c user.email=t@t commit -qm 'feat: muda antiga'
expect_rc "feat editando seção antiga" 1 "$r" "$base" "feat: muda antiga"

# 4. ## Unreleased vazio (só cabeçalho) → reprova
r="$tmp/r3"; base=$(mkrepo "$r")
cat >"$r/CHANGELOG.md" <<'MD'
# Changelog

## Unreleased

## 0.9.6 — 2026-12-12

- release anterior
MD
git -C "$r" add CHANGELOG.md; git -C "$r" -c user.name=t -c user.email=t@t commit -qm 'feat: cabecalho vazio'
expect_rc "feat com Unreleased vazio" 1 "$r" "$base" "feat: cabecalho vazio"

# 5. ## Unreleased já existente na base, mas PR não adicionou nada nele → reprova
base3=$(git -C "$r" rev-parse HEAD)
cat >"$r/CHANGELOG.md" <<'MD'
# Changelog

## Unreleased

- item pré-existente

## 0.9.6 — 2026-12-12

- release anterior
MD
git -C "$r" add CHANGELOG.md; git -C "$r" -c user.name=t -c user.email=t@t commit -qm 'feat: adiciona item'
expect_rc "feat adicionando item em Unreleased" 0 "$r" "$base3" "feat: adiciona item"
expect_rc "fix adicionando item em Unreleased" 0 "$r" "$base3" "fix(tidy): melhora motivo"

base4=$(git -C "$r" rev-parse HEAD)
printf 'y\n' >"$r/b.txt"; git -C "$r" add b.txt; git -C "$r" -c user.name=t -c user.email=t@t commit -qm 'fix: sem editar unrel'
expect_rc "fix sem alterar Unreleased pré-existente" 1 "$r" "$base4" "fix: sem editar unrel"

# 6. Ref base inválida/ausente falha fechado (nunca fail-open mesmo com Unreleased pré-existente)
expect_rc "ref base inexistente falha fechado" 1 "$r" "0000000000000000000000000000000000000000" "fix: base ausente"

# 7. Base sem CHANGELOG.md (repo novo) passa quando HEAD cria ## Unreleased com conteúdo
r4="$tmp/r4"; mkdir -p "$r4"; git -C "$r4" init -q -b main
printf 'a\n' >"$r4/a.txt"; git -C "$r4" add a.txt; git -C "$r4" -c user.name=t -c user.email=t@t commit -qm init
base_nocl=$(git -C "$r4" rev-parse HEAD)
printf '# Changelog\n\n## Unreleased\n\n- primeira nota\n' >"$r4/CHANGELOG.md"
git -C "$r4" add CHANGELOG.md; git -C "$r4" -c user.name=t -c user.email=t@t commit -qm 'feat: cria changelog'
expect_rc "base sem CHANGELOG.md passa com Unreleased novo" 0 "$r4" "$base_nocl" "feat: cria changelog"

echo "check-changelog.test.sh: $n casos OK"
