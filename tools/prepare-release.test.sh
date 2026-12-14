#!/usr/bin/env bash
# Testes determinísticos do tools/prepare-release.sh (#253, fatia 2).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
script="$here/prepare-release.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

n=0
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$tmp/bin"
cat >"$tmp/bin/cargo" <<'SH'
#!/usr/bin/env bash
printf 'cargo %s\n' "$*" >>"$CARGO_LOG"
SH
chmod +x "$tmp/bin/cargo"

mkrepo() {
  local dir=$1
  rm -rf "$dir"
  mkdir -p "$dir/tools/build-adapters"
  git -C "$dir" init -q -b main
  printf '{\n  "name": "groundfast",\n  "version": "0.9.6"\n}\n' >"$dir/package.json"
  cat >"$dir/CHANGELOG.md" <<'MD'
# Changelog

## 0.9.6 — 2026-12-12

- release anterior
MD
  git -C "$dir" add -A
  git -C "$dir" -c user.name=t -c user.email=t@t commit -qm 'release: v0.9.6'
  git -C "$dir" tag v0.9.6
}

# 1. Sem ## Unreleased → SKIP sem-unreleased
r="$tmp/r1"; mkrepo "$r"; : >"$tmp/cargo.log"
n=$((n + 1))
out=$(PATH="$tmp/bin:$PATH" CARGO_LOG="$tmp/cargo.log" bash "$script" --root "$r" --date 2026-12-15)
[ "$out" = "SKIP sem-unreleased" ] || fail "sem unreleased: esperado SKIP, veio $out"
[ ! -s "$tmp/cargo.log" ] || fail "sem unreleased chamou cargo"

# 2. ## Unreleased só com linhas em branco → SKIP sem-unreleased
cat >"$r/CHANGELOG.md" <<'MD'
# Changelog

## Unreleased

   

## 0.9.6 — 2026-12-12

- release anterior
MD
n=$((n + 1))
out=$(PATH="$tmp/bin:$PATH" CARGO_LOG="$tmp/cargo.log" bash "$script" --root "$r" --date 2026-12-15)
[ "$out" = "SKIP sem-unreleased" ] || fail "unreleased vazio: esperado SKIP, veio $out"

# 3. Só fix desde v0.9.6 → bump patch (0.9.7); --dry-run não altera nada
cat >"$r/CHANGELOG.md" <<'MD'
# Changelog

## Unreleased

- **Corrige bug X.**

## 0.9.6 — 2026-12-12

- release anterior
MD
git -C "$r" add CHANGELOG.md
git -C "$r" -c user.name=t -c user.email=t@t commit -qm 'fix(pr): corrige bug X'
n=$((n + 1))
out=$(PATH="$tmp/bin:$PATH" CARGO_LOG="$tmp/cargo.log" bash "$script" --dry-run --root "$r" --date 2026-12-15)
[ "$out" = "DRY-RUN 0.9.7" ] || fail "dry-run patch: esperado DRY-RUN 0.9.7, veio $out"
[ "$(jq -r .version "$r/package.json")" = "0.9.6" ] || fail "dry-run alterou package.json"

n=$((n + 1))
out=$(PATH="$tmp/bin:$PATH" CARGO_LOG="$tmp/cargo.log" bash "$script" --root "$r" --date 2026-12-15)
[ "$out" = "OK 0.9.7" ] || fail "patch: esperado OK 0.9.7, veio $out"
[ "$(jq -r .version "$r/package.json")" = "0.9.7" ] || fail "package.json não subiu para 0.9.7"
grep -qxF '## 0.9.7 — 2026-12-15' "$r/CHANGELOG.md" || fail "CHANGELOG não promoveu para 0.9.7"
! grep -qxF '## Unreleased' "$r/CHANGELOG.md" || fail "CHANGELOG manteve ## Unreleased"
grep -Fq -- "--root $r" "$tmp/cargo.log" || fail "gf-build não foi chamado com --root $r"

# 4. Commit feat desde v0.9.6 → bump minor (0.10.0)
r2="$tmp/r2"; mkrepo "$r2"; : >"$tmp/cargo.log"
cat >"$r2/CHANGELOG.md" <<'MD'
# Changelog

## Unreleased

- **Nova feature Y.**

## 0.9.6 — 2026-12-12

- release anterior
MD
git -C "$r2" add CHANGELOG.md
git -C "$r2" -c user.name=t -c user.email=t@t commit -qm 'feat(tidy): nova feature Y'
n=$((n + 1))
out=$(PATH="$tmp/bin:$PATH" CARGO_LOG="$tmp/cargo.log" bash "$script" --root "$r2" --date 2026-12-15)
[ "$out" = "OK 0.10.0" ] || fail "minor: esperado OK 0.10.0, veio $out"
[ "$(jq -r .version "$r2/package.json")" = "0.10.0" ] || fail "package.json não subiu para 0.10.0"
grep -qxF '## 0.10.0 — 2026-12-15' "$r2/CHANGELOG.md" || fail "CHANGELOG não promoveu para 0.10.0"

echo "prepare-release.test.sh: $n casos OK"
