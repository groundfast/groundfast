#!/usr/bin/env bash
# Testes do observe.sh sem rede: `curl` é um stub no PATH e TYPESAFE_BASE_URL
# nunca é resolvido. O que se afirma aqui são os guards e o que vai para o argv.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

n=0
fail() { echo "FAIL: $*" >&2; exit 1; }

key=KEY-abc123XYZ
mkdir -p "$tmp/bin"
# Modo octal de um caminho: tenta o GNU (`stat -c`); no BSD ele sai com erro e cai no
# `stat -f %Lp`. A ordem importa: no GNU, `-f` é status do filesystem.
cat >"$tmp/bin/mode" <<'MODE'
#!/bin/sh
stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"
MODE
chmod +x "$tmp/bin/mode"
mode() { "$tmp/bin/mode" "$@"; }
# Stub: registra o argv, escreve o corpo no arquivo de -o e imprime o código.
cat >"$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$ARGV_LOG"
prev=
out=
for a in "$@"; do
  [ "$prev" = -o ] && out=$a
  # O diretório da chave morre no trap EXIT do observe.sh: o modo precisa ser
  # medido agora, enquanto a requisição corre.
  case $a in
    @*) h=${a#@}; [ -f "$h" ] && printf 'HDRMODE %s %s\n' "$("$(dirname "$0")/mode" "$(dirname "$h")")" "$("$(dirname "$0")/mode" "$h")" >>"$ARGV_LOG" ;;
  esac
  prev=$a
done
[ "${STUB_EXIT:-0}" = 0 ] || exit "$STUB_EXIT"
[ -z "$out" ] || printf '%s' "${STUB_BODY?corpo do stub}" >"$out"
printf '%s' "${STUB_CODE:-200}"
STUB
chmod +x "$tmp/bin/curl"

# req <dir> <ids...>: diretório de payloads com um .json por id.
req() {
  local d=$1
  shift
  mkdir -p "$d"
  local id
  for id in "$@"; do printf '{"model":"jev-latest"}' >"$d/$id.json"; done
}

# run <descrição> <esperado-exit> <dir-requests> <dir-saída> [env=valor...] — os
# argumentos depois do diretório de saída viram ambiente do observe.sh.
run() {
  local what=$1 want=$2 req=$3 out=$4
  shift 4
  n=$((n + 1))
  local rc=0
  : >"$tmp/argv.log"
  set +e
  env PATH="$tmp/bin:$PATH" ARGV_LOG="$tmp/argv.log" TYPESAFE_BASE_URL=http://127.0.0.1:1 \
    "$@" bash "$here/observe.sh" --authorize-network "$req" "$out" \
    >"$tmp/out.txt" 2>"$tmp/err.txt"
  rc=$?
  set -e
  [ "$rc" = "$want" ] || {
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "$what: esperado exit $want, veio $rc"
  }
}

req "$tmp/req" a b

# --- guards que recusam antes de qualquer envio ----------------------------

n=$((n + 1))
rc=0
env PATH="$tmp/bin:$PATH" TYPESAFE_BASE_URL=http://127.0.0.1:1 TYPESAFE_API_KEY=$key bash "$here/observe.sh" "$tmp/req" "$tmp/o0" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "sem --authorize-network deveria sair 2, veio $rc"
[ -d "$tmp/o0" ] && fail "recusa criou o diretório de saída"

run "chave ausente" 2 "$tmp/req" "$tmp/o1" env -u TYPESAFE_API_KEY
run "chave com caractere fora da forma" 2 "$tmp/req" "$tmp/o2" env "TYPESAFE_API_KEY=$key com espaço"
run "chave com quebra de linha" 2 "$tmp/req" "$tmp/o3" env "TYPESAFE_API_KEY=$(printf 'a\nb')"

run "requests ausente" 2 "$tmp/ausente" "$tmp/o4" env "TYPESAFE_API_KEY=$key"

mkdir -p "$tmp/o5"
run "responses existente é recusado" 2 "$tmp/req" "$tmp/o5" env "TYPESAFE_API_KEY=$key"

mkdir -p "$tmp/vazio"
run "requests sem .json" 2 "$tmp/vazio" "$tmp/o6" env "TYPESAFE_API_KEY=$key"

# --- caminho feliz ---------------------------------------------------------

run "rodada completa" 0 "$tmp/req" "$tmp/ok" env "TYPESAFE_API_KEY=$key" STUB_BODY='{"ok":true}'
n=$((n + 1))
grep -q 'observe ok=2 fail=0 total=2' "$tmp/out.txt" || { cat "$tmp/out.txt" >&2; fail "contagem da rodada"; }
n=$((n + 1))
[ -s "$tmp/ok/a.json" ] && [ -s "$tmp/ok/b.json" ] || fail "resposta não foi gravada"
n=$((n + 1))
[ "$(mode "$tmp/ok/a.json")" = 600 ] || fail "resposta não ficou privada"
n=$((n + 1))
[ "$(mode "$tmp/ok")" = 700 ] || fail "diretório da rodada não ficou privado"
# O achado que motivou o `-H @arquivo`: `ps` mostra o argv de outro processo do
# mesmo usuário enquanto a requisição corre.
n=$((n + 1))
grep -q "$key" "$tmp/argv.log" && { fail "a chave apareceu no argv do curl"; }
# E nenhum processo auxiliar do observe.sh pode recebê-la por argumento: foi
# assim que a máscara do corpo de erro quase desfez o `-H @arquivo`.
n=$((n + 1))
grep -rn -- "s/$key/" "$here/observe.sh" && { fail "a chave entraria no argv de um processo auxiliar"; }
n=$((n + 1))
grep -q -- '-H @' "$tmp/argv.log" || fail "o cabeçalho deveria vir de arquivo"
n=$((n + 1))
grep -oE -- '-H @[^ ]+' "$tmp/argv.log" | grep -q "^-H @$tmp/ok/" && { fail "o arquivo da chave ficou no diretório da rodada"; }

# A chave em repouso não pode depender de uma camada só: diretório 700 e
# arquivo 600, medidos enquanto a requisição corre.
n=$((n + 1))
grep -q '^HDRMODE 700 600$' "$tmp/argv.log" || { grep '^HDRMODE' "$tmp/argv.log" >&2; fail "o arquivo da chave não ficou privado"; }

# --- falhas que não podem passar por resposta ------------------------------

run "200 com corpo vazio é falha" 1 "$tmp/req" "$tmp/f1" env "TYPESAFE_API_KEY=$key" STUB_BODY=
n=$((n + 1))
grep -q 'a empty_body' "$tmp/out.txt" || { cat "$tmp/out.txt" >&2; fail "corpo vazio deveria ser empty_body"; }
n=$((n + 1))
[ -e "$tmp/f1/a.json" ] && fail "corpo vazio não pode virar resposta gravada"

run "HTTP de erro é falha" 1 "$tmp/req" "$tmp/f2" env "TYPESAFE_API_KEY=$key" STUB_CODE=400 STUB_BODY='{"error":"campo x"}'
n=$((n + 1))
grep -q 'a HTTP_400' "$tmp/out.txt" || { cat "$tmp/out.txt" >&2; fail "erro HTTP deveria aparecer com o código"; }
# Sem o corpo no stderr, 64 casos saem como HTTP_400 sem dizer qual campo.
n=$((n + 1))
grep -q 'campo x' "$tmp/err.txt" || { cat "$tmp/err.txt" >&2; fail "o corpo do erro deveria ir para o stderr"; }

# Gateway que ecoa a requisição devolve o Authorization dentro do corpo, e o
# corpo de erro agora é impresso: a chave não pode sair junto.
run "chave ecoada no corpo de erro é mascarada" 1 "$tmp/req" "$tmp/f2b" env "TYPESAFE_API_KEY=$key" STUB_CODE=400 \
  STUB_BODY="{\"echo\":\"Authorization: Bearer $key\"}"
n=$((n + 1))
grep -q '\[REDACTED\]' "$tmp/err.txt" || { cat "$tmp/err.txt" >&2; fail "a chave ecoada deveria sair mascarada"; }
n=$((n + 1))
grep -q "$key" "$tmp/err.txt" "$tmp/out.txt" && { fail "a chave apareceu na saída do observe.sh"; }

# Truncar antes de mascarar parte a chave ao meio, e o pedaço que sobra não casa
# mais o padrão: o corpo precisa ser mascarado inteiro e só então cortado.
run "chave na fronteira da truncagem é mascarada" 1 "$tmp/req" "$tmp/f2c" env "TYPESAFE_API_KEY=$key" STUB_CODE=400 \
  STUB_BODY="$(printf 'F%.0s' $(seq 395))$key"
n=$((n + 1))
grep -q "$(printf '%s' "$key" | cut -c1-5)" "$tmp/err.txt" && { fail "um prefixo da chave escapou da máscara"; }

run "curl que falha é falha" 1 "$tmp/req" "$tmp/f3" env "TYPESAFE_API_KEY=$key" STUB_BODY= STUB_EXIT=7
n=$((n + 1))
grep -q 'a curl_exit_7' "$tmp/out.txt" || { cat "$tmp/out.txt" >&2; fail "saída do curl deveria aparecer"; }

# Entrada não-regular conta como falha: sumir em silêncio deixaria o caso
# ausente virar `review` no replay, como se fosse incerteza do modelo.
mkdir -p "$tmp/req/zz.json"
run "entrada não-regular é falha" 1 "$tmp/req" "$tmp/f4" env "TYPESAFE_API_KEY=$key" STUB_BODY='{"ok":true}'
n=$((n + 1))
grep -q 'zz skipped_not_regular_file' "$tmp/out.txt" || { cat "$tmp/out.txt" >&2; fail "diretório no lugar de payload"; }
rmdir "$tmp/req/zz.json"

# Link simbólico é recusado antes do `-f`, que o seguiria: sem isso o
# `--data-binary @` mandaria o alvo do link pela rede, e o motivo impresso
# mandaria procurar payload corrompido em vez do link.
printf 'segredo do alvo\n' >"$tmp/alvo.txt"
ln -s "$tmp/alvo.txt" "$tmp/req/ln.json"
run "link simbólico é recusado" 1 "$tmp/req" "$tmp/f5" env "TYPESAFE_API_KEY=$key" STUB_BODY='{"ok":true}'
n=$((n + 1))
grep -q 'ln skipped_symlink' "$tmp/out.txt" || { cat "$tmp/out.txt" >&2; fail "link simbólico deveria ser recusado com motivo próprio"; }
n=$((n + 1))
grep -q 'alvo.txt' "$tmp/argv.log" && { cat "$tmp/argv.log" >&2; fail "o alvo do link não pode chegar ao curl"; }
rm -f "$tmp/req/ln.json"

echo "observe.sh: $n checks OK"
