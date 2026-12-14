#!/usr/bin/env bash
# O título e o domínio do cartão vêm do briefing e do nome do prospect. Este
# teste protege o escape: sem ele, um título com `<script>` vira HTML ativo no
# render do cartão.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

out=$(bash "$here/og-card.sh" '<script>alert(1)</script> & "aspas"' 'exemplo.dev' 'GF')
case "$out" in *'<script>'*) printf 'FAIL: título com <script> saiu sem escape\n' >&2; fail=1 ;; esac
printf '%s' "$out" | grep -qF '&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;aspas&quot;' ||
  { printf 'FAIL: título escapado não apareceu no HTML\n' >&2; fail=1; }
printf '%s' "$out" | grep -qF '<p class="mono">GF</p>' || { printf 'FAIL: monograma ausente\n' >&2; fail=1; }
printf '%s' "$out" | grep -qF 'data-social-format="post-1-1"' || { printf 'FAIL: formato social 1:1 ausente\n' >&2; fail=1; }

# Domínio e monograma também vêm de fora, e o apóstrofo também escapa.
out=$(bash "$here/og-card.sh" "O'Brien" '<img src=x onerror=1>.dev' '<b>')
printf '%s' "$out" | grep -qF '<p class="domain">&lt;img src=x onerror=1&gt;.dev</p>' || { printf 'FAIL: domínio sem escape\n' >&2; fail=1; }
printf '%s' "$out" | grep -qF '<p class="mono">&lt;b&gt;</p>' || { printf 'FAIL: monograma sem escape\n' >&2; fail=1; }
printf '%s' "$out" | grep -qF 'O&#39;Brien' || { printf 'FAIL: apóstrofo sem escape\n' >&2; fail=1; }

# Com caminho de saída: escreve o arquivo e não imprime nada.
got=$(bash "$here/og-card.sh" 'título' 'exemplo.dev' 'GF' "$tmp/og.html")
[ -z "$got" ] || { printf 'FAIL: com saída em arquivo, stdout deveria ficar vazia\n' >&2; fail=1; }
grep -qF '<p class="domain">exemplo.dev</p>' "$tmp/og.html" || { printf 'FAIL: arquivo de saída sem o domínio\n' >&2; fail=1; }

# Uso errado sai 2: argumento faltando ou só espaço.
rc=0; bash "$here/og-card.sh" 'só título' 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || { printf 'FAIL: argumento faltando deveria sair 2, saiu %s\n' "$rc" >&2; fail=1; }
rc=0; bash "$here/og-card.sh" '  ' 'exemplo.dev' 'GF' 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || { printf 'FAIL: título vazio deveria sair 2, saiu %s\n' "$rc" >&2; fail=1; }
rc=0; bash "$here/og-card.sh" 't' '  ' 'GF' 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || { printf 'FAIL: domínio vazio deveria sair 2, saiu %s\n' "$rc" >&2; fail=1; }
rc=0; bash "$here/og-card.sh" 't' 'exemplo.dev' '' 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || { printf 'FAIL: monograma vazio deveria sair 2, saiu %s\n' "$rc" >&2; fail=1; }
rc=0; bash "$here/og-card.sh" 't' 'd' 'GF' "$tmp/x.html" extra 2>/dev/null || rc=$?
[ "$rc" -eq 2 ] || { printf 'FAIL: 5 argumentos deveria sair 2, saiu %s\n' "$rc" >&2; fail=1; }

[ "$fail" -eq 0 ] && echo "pitch-page og-card: ok"
exit "$fail"
