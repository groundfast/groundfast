#!/usr/bin/env bash
# Guarda contra GNU-ismos que já quebraram a suíte ou um script no macOS (BSD).
# A suíte só rodava em Linux; estes cinco padrões foram achados ao rodar no Mac:
#   sed-bre     `\?`/`\+` em regex básica de sed (extensão GNU; no BSD não casa, e o
#               claim do /pipeline virava "CLAIM INCERTO"). Use `sed -E`.
#   stat-c      `stat -c` é GNU; o BSD usa `stat -f`. Só passa com os dois na mesma linha.
#   realpath-m  `realpath -m` não existe no BSD. Resolva com `cd … && pwd -P`.
#   tmpdir-fake TMPDIR inexistente para simular falha do mktemp: o BSD ignora e cai no
#               padrão. Use um `mktemp` que sai 1 na frente do PATH.
#   wc-string   `wc -l` comparado como string: o BSD devolve espaços à esquerda.
#               Use `-eq` ou `| tr -d ' '`.
#   mapfile     `mapfile`/`readarray` é bash 4; o /bin/bash 3.2 do macOS não tem.
#               Use `while IFS= read -r l || [ -n "$l" ]; do a+=("$l"); done`.
#   case-mod    `${v,,}` `${v^^}` `${v,}` `${v^}` é bash 4. Use `tr '[:upper:]' '[:lower:]'`.
#   assoc-array `declare -A` / `local -A` / `typeset -A` é bash 4: no 3.2 o script morre
#               em `declare: -A: invalid option`. Use arrays indexados ou `jq`/`awk`.
#   free-m      `free -m` não existe no macOS. Use `scripts/mem-avail.sh`.
# Varre `*.sh` de skills/, scripts/, tools/ e plugins/claude/hooks/ (os `plugins/<host>/` são gerados a partir
# daqui). Linha de comentário não conta. Auto-teste primeiro: uma fixture com uma linha
# ruim por padrão tem que dar um FAIL por padrão, e as linhas boas, nenhum.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
self=portability.test.sh

# check <nome> <regex ruim> <regex que isenta a linha, ou vazio> <dir>...
# Imprime `FAIL: arquivo:linha — nome` por ocorrência; devolve 1 se houve alguma.
check() {
  local name=$1 bad=$2 ok=$3 hits
  shift 3
  hits=$(find "$@" \( -name node_modules -o -name target \) -prune -o \
      -type f -name '*.sh' ! -name "$self" -exec grep -HnE -e "$bad" {} + \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
  if [ -n "$ok" ]; then
    hits=$(printf '%s\n' "$hits" | grep -vE -e "$ok" || true)
  fi
  [ -z "$hits" ] && return 0
  printf '%s\n' "$hits" | sed -E "s/^([^:]+:[0-9]+):.*/FAIL: \1 — $name/" >&2
  return 1
}

scan() {
  local fail=0
  check sed-bre '(^|[^[:alnum:]_-])sed[[:space:]].*\\[?+]' \
    '(^|[^[:alnum:]_-])sed[[:space:]]+(-[A-Za-z]*[Er][A-Za-z]*|--regexp-extended)([[:space:]]|$)' "$@" || fail=1
  check stat-c 'stat[[:space:]]+-c[[:space:]]' 'stat[[:space:]]+-f[[:space:]]' "$@" || fail=1
  check realpath-m 'realpath[[:space:]]+-m([[:space:]]|$)' '' "$@" || fail=1
  check tmpdir-fake 'TMPDIR="?[^[:space:]]*(nao-existe|nonexistent|inexistente)' '' "$@" || fail=1
  check wc-string 'wc -l[^)]*\)"[[:space:]]+!?=[[:space:]]' 'tr -d' "$@" || fail=1
  check mapfile '(^|[^[:alnum:]_-])(mapfile|readarray)([[:space:]<;]|$)' '' "$@" || fail=1
  check case-mod '\$\{!?([A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?|[0-9]+|[@*])(,,?|\^\^?)[^}]*\}' '' "$@" || fail=1
  check assoc-array '(^|[^[:alnum:]_-])(declare|local|typeset)[[:space:]]+-[A-Za-z]*A' '' "$@" || fail=1
  check free-m '(^|[^[:alnum:]_-])free[[:space:]]+-[A-Za-z]*m' '' "$@" || fail=1
  return "$fail"
}

# 1. Auto-teste: cada linha ruim pega o FAIL do seu padrão; cada linha boa passa calada.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bad" "$tmp/good"
cat >"$tmp/bad/a.sh" <<'EOF'
x=$(sed -n '1s|^HTTP/[0-9.]* \([0-9][0-9][0-9]\)\( .*\)\?$|\1|p')
m=$(stat -c %a "$f")
r=$(realpath -m "$d/$p")
TMPDIR="$here/nao-existe" "$ord" </dev/null
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ]
mapfile -t paths
readarray -t rows < <(ls)
repo_lc=${repo,,}
up=${name^^}
mapfile<"$f"
first=${1,,}
all=${arr[@],,}
ref=${!ref^^}
low=${v,}
cap=${v^}
declare -A created base head
  local -A seen
typeset -gA idx=()
out=$(free -m | awk 'NR==2')
EOF
cat >"$tmp/good/a.sh" <<'EOF'
x=$(sed -nE '1s|^HTTP/[0-9.]* ([0-9]{3})( .*)?$|\1|p')
x=$(sed -En 's/(a)?b/c/')
m=$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")
r=$(cd "$d" && pwd -P)
PATH="$nomktemp:$PATH" "$ord" </dev/null
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ]
[ "$(wc -l <"$f")" -eq 1 ]
repo_lc=$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')
paths=(); while IFS= read -r l || [ -n "$l" ]; do paths+=("$l"); done
x=${v:-a}; y=${v#,}; z=${v%^}
mapfile_x -t rows
n=${#v}; s=${v//,/}
declare -a nums=(); local -r x=1; declare -i n=0; declare_A=1
freebsd=1; x="free memory"; y=free_m
# sed 's/a\?b/c/' e stat -c %a f e realpath -m x são comentário; declare -A x também
EOF
got=$(scan "$tmp/bad" 2>&1 || true)
for name in sed-bre stat-c realpath-m tmpdir-fake wc-string free-m; do
  [ "$(printf '%s\n' "$got" | grep -c " — $name\$")" -eq 1 ] \
    || { echo "FAIL: auto-teste — fixture ruim não deu exatamente um FAIL de $name" >&2; printf '%s\n' "$got" >&2; exit 1; }
done
[ "$(printf '%s\n' "$got" | grep -c ' — mapfile$')" -eq 3 ] \
  || { echo "FAIL: auto-teste — fixture ruim não deu exatamente 3 FAIL de mapfile" >&2; printf '%s\n' "$got" >&2; exit 1; }
[ "$(printf '%s\n' "$got" | grep -c ' — case-mod$')" -eq 7 ] \
  || { echo "FAIL: auto-teste — fixture ruim não deu exatamente 7 FAIL de case-mod" >&2; printf '%s\n' "$got" >&2; exit 1; }
[ "$(printf '%s\n' "$got" | grep -c ' — assoc-array$')" -eq 3 ] \
  || { echo "FAIL: auto-teste — fixture ruim não deu exatamente 3 FAIL de assoc-array" >&2; printf '%s\n' "$got" >&2; exit 1; }
[ "$(printf '%s\n' "$got" | grep -c '^FAIL: ')" -eq 19 ] \
  || { echo "FAIL: auto-teste — esperava 19 FAIL na fixture ruim" >&2; printf '%s\n' "$got" >&2; exit 1; }
good=$(scan "$tmp/good" 2>&1 || true)
[ -z "$good" ] || { echo "FAIL: auto-teste — fixture boa não ficou calada" >&2; printf '%s\n' "$good" >&2; exit 1; }

# 2. O repo real.
scan "$root/skills" "$root/scripts" "$root/tools" "$root/plugins/claude/hooks"
echo "PASS: nenhum GNU-ismo conhecido em skills/, scripts/, tools/ e plugins/claude/hooks/"
