#!/usr/bin/env bash
# Testes do release.sh sem rede: origin é um repositório bare local, `gh` e `npm` são stubs no
# PATH que registram o argv. O que se afirma são as guardas, o dry-run e a ordem tag → release → npm.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

n=0
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "auth status" ] && exit "${GH_AUTH_EXIT:-0}"
printf 'gh %s\n' "$*" >>"$ARGV_LOG"
prev=
for a in "$@"; do
  [ "$prev" = --notes-file ] && cp "$a" "$NOTES_COPY"
  prev=$a
done
exit "${GH_EXIT:-0}"
STUB
cat >"$tmp/bin/npm" <<'STUB'
#!/usr/bin/env bash
printf 'npm %s\n' "$*" >>"$ARGV_LOG"
exit "${NPM_EXIT:-0}"
STUB
# git falso só no `remote get-url`: o origin é um bare local, e o origin-guard exige URL do GitHub.
cat >"$tmp/bin/git" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" remote get-url --push --all origin "*) printf '%s\n' "\${FAKE_PUSH_URL:-https://github.com/acme/demo.git}"; exit 0 ;;
  *" remote get-url origin "*) printf '%s\n' "\${FAKE_ORIGIN_URL:-https://github.com/acme/demo.git}"; exit 0 ;;
esac
exec $(command -v git) "\$@"
STUB
chmod +x "$tmp/bin/gh" "$tmp/bin/npm" "$tmp/bin/git"

g() { git -C "$tmp/work" -c user.name=t -c user.email=t@invalid "$@"; }

# fixture <versão-raiz> <versão-pi>: clone novo com origin bare e o release.sh deste checkout.
fixture() {
  rm -rf "$tmp/origin.git" "$tmp/work"
  git init -q --bare -b main "$tmp/origin.git"
  git init -q -b main "$tmp/work"
  mkdir -p "$tmp/work/tools" "$tmp/work/plugins/pi" "$tmp/work/scripts"
  cp "$here/release.sh" "$tmp/work/tools/release.sh"
  cp "$here/../scripts/origin-guard.sh" "$tmp/work/scripts/origin-guard.sh"
  printf '{"name":"root","version":"%s"}\n' "$1" >"$tmp/work/package.json"
  printf '{"name":"groundfast","version":"%s"}\n' "$2" >"$tmp/work/plugins/pi/package.json"
  cat >"$tmp/work/CHANGELOG.md" <<'MD'
# Changelog

## Unreleased

- nada

## 1.2.30 — 2026-01-02

- seção vizinha

## 1.2.3 — 2026-01-01

**Primeira.**

- item da 1.2.3

## 1.2.2 — 2025-12-31

- antiga
MD
  g add -A
  g commit -q -m init
  g remote add origin "$tmp/origin.git"
  g push -q origin main
}

# run <descrição> <exit-esperado> [args do release.sh...] — ambiente extra via variáveis exportadas.
run() {
  local what=$1 want=$2
  shift 2
  n=$((n + 1))
  : >"$tmp/argv.log"
  local rc=0
  env PATH="$tmp/bin:$PATH" GROUNDFAST_RELEASE_REPO=acme/demo ARGV_LOG="$tmp/argv.log" NOTES_COPY="$tmp/notes.copy" \
    bash "$tmp/work/tools/release.sh" "$@" </dev/null >"$tmp/out.txt" 2>"$tmp/err.txt" || rc=$?
  [ "$rc" = "$want" ] || {
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "$what: esperado exit $want, veio $rc"
  }
}
has() { grep -qF -- "$2" "$1" || { cat "$1" >&2; fail "esperado '$2' em $(basename "$1")"; }; }
no_calls() { [ ! -s "$tmp/argv.log" ] || { cat "$tmp/argv.log" >&2; fail "$1: gh/npm chamados"; }; }
no_tag() {
  [ -z "$(git -C "$tmp/work" tag)" ] || fail "$1: tag criada no clone"
  [ -z "$(git -C "$tmp/origin.git" tag)" ] || fail "$1: tag criada em origin"
}

# --- uso -------------------------------------------------------------------
fixture 1.2.3 1.2.3
run "argumento desconhecido" 2 --publish
run "dois argumentos" 2 --dry-run --dry-run

# --- dry-run verde não publica nada ------------------------------------------
run "dry-run verde" 0 --dry-run
has "$tmp/out.txt" "DRY-RUN OK: v1.2.3"
has "$tmp/out.txt" "release para acme/demo"
no_calls "dry-run"
no_tag "dry-run"

# --- guardas -----------------------------------------------------------------
fixture 1.2 1.2
run "version fora de X.Y.Z" 1 --dry-run
has "$tmp/err.txt" "fora de X.Y.Z"

fixture 1.2.3 1.2.2
run "Pi em outra versão" 1 --dry-run
has "$tmp/err.txt" "rode o gf-build"

fixture 1.2.3 1.2.3
printf 'x\n' >"$tmp/work/solto.txt"
run "arquivo não rastreado" 1 --dry-run
has "$tmp/err.txt" "working tree suja"

fixture 1.2.3 1.2.3
g commit -q --allow-empty -m local
run "HEAD à frente de origin/main" 1 --dry-run
has "$tmp/err.txt" "HEAD não é origin/main"

# origin/main local fica velho: sem o fetch, HEAD = origin/main passaria.
fixture 1.2.3 1.2.3
git clone -q "$tmp/origin.git" "$tmp/outro"
git -C "$tmp/outro" -c user.name=t -c user.email=t@invalid commit -q --allow-empty -m remoto
git -C "$tmp/outro" push -q origin main
rm -rf "$tmp/outro"
run "origin avançou sem o clone saber" 1 --dry-run
has "$tmp/err.txt" "HEAD não é origin/main"

# Origin ou pushurl de outro repo: recusa antes de tag, fetch ou gh.
fixture 1.2.3 1.2.3
export FAKE_ORIGIN_URL=https://github.com/mallory/fork.git
run "origin de outro repo" 1
unset FAKE_ORIGIN_URL
has "$tmp/err.txt" "não é acme/demo"
no_calls "origin de outro repo"
no_tag "origin de outro repo"

fixture 1.2.3 1.2.3
export FAKE_PUSH_URL=https://github.com/mallory/fork.git
run "pushurl de outro repo" 1
unset FAKE_PUSH_URL
has "$tmp/err.txt" "push do origin"
no_calls "pushurl de outro repo"
no_tag "pushurl de outro repo"

fixture 1.2.3 1.2.3
g tag v1.2.3
run "tag no clone" 1 --dry-run
has "$tmp/err.txt" "já existe no clone"

fixture 1.2.3 1.2.3
g tag v1.2.3
g push -q origin refs/tags/v1.2.3
g tag -d v1.2.3 >/dev/null
run "tag só em origin" 1 --dry-run
has "$tmp/err.txt" "já existe em origin"

# `## 1.2.30` existe, `## 1.2.4` não: o prefixo sem travessão casaria a vizinha.
fixture 1.2.4 1.2.4
run "CHANGELOG sem a seção" 1 --dry-run
has "$tmp/err.txt" "sem a seção ## 1.2.4"

# PATH só com o que o script usa, sem `gh`: a recusa vem antes de qualquer tag.
fixture 1.2.3 1.2.3
mkdir -p "$tmp/nogh"
for c in bash git jq grep awk mktemp tr rm dirname cat env; do ln -sf "$(command -v "$c")" "$tmp/nogh/$c"; done
ln -sf "$tmp/bin/npm" "$tmp/nogh/npm"
n=$((n + 1))
rc=0
env PATH="$tmp/nogh" ARGV_LOG="$tmp/argv.log" bash "$tmp/work/tools/release.sh" </dev/null >"$tmp/out.txt" 2>"$tmp/err.txt" || rc=$?
[ "$rc" = 1 ] || { cat "$tmp/err.txt" >&2; fail "gh ausente: esperado exit 1, veio $rc"; }
has "$tmp/err.txt" "gh ausente no PATH"
no_tag "gh ausente"

fixture 1.2.3 1.2.3
export GH_AUTH_EXIT=1
run "gh sem login" 1 --dry-run
unset GH_AUTH_EXIT
has "$tmp/err.txt" "gh sem login"

fixture 1.2.3 1.2.3
git -C "$tmp/work" remote set-url origin "$tmp/nao-existe.git"
run "origin ilegível" 4 --dry-run
has "$tmp/err.txt" "LEITURA FALHOU"

# --- release real, sem terminal: tag + release, npm pulado ---------------------
fixture 1.2.3 1.2.3
run "release sem TTY" 0
[ "$(git -C "$tmp/origin.git" tag)" = v1.2.3 ] || fail "tag v1.2.3 não chegou em origin"
has "$tmp/argv.log" "gh release create v1.2.3 --repo acme/demo --verify-tag --title v1.2.3 --notes-file"
grep -q '^npm' "$tmp/argv.log" && fail "npm publish sem confirmação"
has "$tmp/out.txt" "NPM PULADO"
has "$tmp/notes.copy" "item da 1.2.3"
grep -qF -e "seção vizinha" -e "antiga" "$tmp/notes.copy" && fail "notas vazaram para outra seção"

fixture 1.2.3 1.2.3
export GH_EXIT=1
run "gh release falha depois da tag" 5
unset GH_EXIT
has "$tmp/err.txt" "RELEASE PARCIAL: tag v1.2.3 em origin"

# --- modo --ci (GitHub Actions + OIDC, #253) ----------------------------------
fixture 1.2.3 1.2.3
unset GITHUB_ACTIONS
run "--ci fora do GitHub Actions" 1 --ci
has "$tmp/err.txt" "--ci só roda no GitHub Actions"
no_calls "--ci fora do GitHub Actions"
no_tag "--ci fora do GitHub Actions"

fixture 1.2.3 1.2.3
export GITHUB_ACTIONS=true
run "--ci no GitHub Actions" 0 --ci
unset GITHUB_ACTIONS
[ "$(git -C "$tmp/origin.git" tag)" = v1.2.3 ] || fail "--ci: tag v1.2.3 não chegou em origin"
has "$tmp/argv.log" "gh release create v1.2.3 --repo acme/demo --verify-tag --title v1.2.3 --notes-file"
has "$tmp/argv.log" "npm publish --access public --loglevel verbose"
grep -qF -- "--provenance" "$tmp/argv.log" && fail "--ci não deve duplicar --provenance (npm 11 OIDC já ativa em repo público)"
has "$tmp/out.txt" "npm: groundfast@1.2.3 publicado"

fixture 1.2.3 1.2.3
export GITHUB_ACTIONS=true NPM_EXIT=1
run "--ci npm falha vira RELEASE PARCIAL" 5 --ci
unset GITHUB_ACTIONS NPM_EXIT
has "$tmp/err.txt" "RELEASE PARCIAL: release v1.2.3 publicado, npm publish falhou"

echo "release.sh: $n casos OK"
