#!/usr/bin/env bash
# As lentes do drain revisam só a stdout do review-diff.sh. Este teste protege
# que ela traga a linha do diff até o teto de 4000 colunas do redact: linha de
# markdown com mais de 200 colunas é o normal neste repo, e cortá-la em 200 tira
# o fim da mudança da review. A redação de segredo continua valendo.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

g() { git -C "$tmp/repo" -c user.name=t -c user.email=t@t "$@"; }
git init -q --bare -b main "$tmp/remote.git"
git init -q -b main "$tmp/repo"
g remote add origin "$tmp/remote.git"
g commit -q --allow-empty -m init
g push -q origin main
g switch -q -c feat
long="Parágrafo$(printf ' palavra%.0s' {1..40}) fim-da-linha."
printf '%s\n' "$long" "token: ghp_$(printf 'a%.0s' {1..36})" >"$tmp/repo/doc.md"
g add doc.md
g commit -q -m doc
head_oid=$(g rev-parse HEAD)

# origin-guard lê `git remote get-url origin`: o git falso responde a URL do
# GitHub só nessa chamada e deixa o fetch real ir ao bare local.
real_git=$(command -v git)
mkdir "$tmp/bin"
cat >"$tmp/bin/git" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = remote ] && [ "\${2:-}" = get-url ] && [ "\${3:-}" = origin ]; then
  echo https://github.com/acme/demo.git; exit 0
fi
exec "$real_git" "\$@"
EOF
cat >"$tmp/bin/gh" <<EOF
#!/usr/bin/env bash
[ "\$1 \$2" = "pr view" ] || exit 9
printf 'main\tfeat\t%s\n' "$head_oid"
EOF
chmod +x "$tmp/bin/git" "$tmp/bin/gh"

(cd "$tmp/repo" && PATH="$tmp/bin:$PATH" bash "$here/review-diff.sh" 7 acme/demo) >"$tmp/out" 2>&1 \
  || { echo "FAIL: review-diff.sh saiu $?" >&2; sed 's/^/  | /' "$tmp/out" >&2; exit 1; }

fail=0
grep -Fqx "+$long" "$tmp/out" || { echo "FAIL: linha longa do diff chegou cortada: $(grep -m1 '^+Parágrafo' "$tmp/out" | tail -c 40)" >&2; fail=1; }
grep -Fq 'ghp_[REDACTED]' "$tmp/out" || { echo "FAIL: token no diff não foi redigido" >&2; fail=1; }
! grep -Fq "ghp_aaaa" "$tmp/out" || { echo "FAIL: token cru na saída" >&2; fail=1; }
[ "$fail" -eq 0 ] || exit 1
echo "review-diff.test.sh: PASS"
