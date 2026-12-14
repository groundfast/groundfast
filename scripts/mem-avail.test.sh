#!/usr/bin/env bash
# mem-avail.sh: MiB disponíveis por /proc/meminfo (Linux) ou vm_stat (Darwin);
# sem fonte, `indisponível` e exit 2. MEM_AVAIL_PROC troca o arquivo lido; o vm_stat falso vai
# num diretório à frente no PATH.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

bash_bin=$(command -v bash)
# PATH mínimo: só o awk que o script usa, sem o vm_stat real do macOS.
mkdir "$tmp/min"; ln -s "$(command -v awk)" "$tmp/min/awk"
# mem <PATH> <arquivo MEM_AVAIL_PROC>: stdout em $out, stderr em $err, exit em $rc.
mem() {
  rc=0; out=$(PATH="$1" MEM_AVAIL_PROC="$2" "$bash_bin" "$here/mem-avail.sh" 2>"$tmp/err") || rc=$?
  err=$(cat "$tmp/err")
}
# stub_vm <nome> <exit> <linha>...: vm_stat falso (só printf, o PATH não tem cat) em $tmp/<nome>.
stub_vm() {
  local dir="$tmp/$1" code=$2; shift 2
  mkdir -p "$dir"
  { printf '#!/bin/sh\n'; [ "$#" -gt 0 ] && printf 'printf "%%s\\n"'; for l in "$@"; do printf ' "%s"' "$l"; done
    printf '\nexit %s\n' "$code"; } >"$dir/vm_stat"
  chmod +x "$dir/vm_stat"
}
expect_unavailable() { # <rótulo> <causa no stderr>
  [ "$rc" -eq 2 ] && [ "$out" = "indisponível" ] || fail "$1: rc $rc, stdout '$out'"
  [ "$err" = "mem-avail: $2" ] || fail "$1: stderr '$err', quer 'mem-avail: $2'"
}

# Linux: MemAvailable em kB → MiB inteiros (3 GiB + 512 kB sobrando é truncado).
printf 'MemTotal:       16000000 kB\nMemFree:          100000 kB\nMemAvailable:    3146240 kB\n' >"$tmp/meminfo"
mem "$tmp/min" "$tmp/meminfo"
[ "$rc" -eq 0 ] && [ "$out" = "3072" ] || fail "linux: rc $rc, saída '$out', quer 3072"

# Darwin: (free + inactive + speculative) × page size. 1000+2000+500 páginas.
stub_vm d16 0 "Mach Virtual Memory Statistics: (page size of 16384 bytes)" "Pages free: 1000." "Pages active: 99999." "Pages inactive: 2000." "Pages speculative: 500." "Pages wired down: 88888."
mem "$tmp/d16:$tmp/min" "$tmp/nao-existe"
[ "$rc" -eq 0 ] && [ "$out" = "54" ] || fail "darwin 16K: rc $rc, saída '$out', quer 54 (3500 × 16384 / 1 MiB)"
stub_vm d4 0 "Mach Virtual Memory Statistics: (page size of 4096 bytes)" "Pages free: 1000." "Pages inactive: 2000." "Pages speculative: 500."
mem "$tmp/d4:$tmp/min" "$tmp/nao-existe"
[ "$rc" -eq 0 ] && [ "$out" = "13" ] || fail "darwin 4K: rc $rc, saída '$out', quer 13 (3500 × 4096 / 1 MiB)"

# Sem awk no PATH: indisponível com a causa, nunca um número errado.
mkdir "$tmp/sem-awk"
mem "$tmp/sem-awk" "$tmp/meminfo"; expect_unavailable "sem awk" sem-awk

# Sem fonte: um token no stdout, a causa no stderr, exit 2.
mem "$tmp/min" "$tmp/nao-existe"; expect_unavailable "sem fonte" sem-fonte

# Fonte ilegível nunca vira 0: meminfo sem MemAvailable, vazio ou não numérico…
printf 'MemTotal: 1 kB\n' >"$tmp/semlinha"
mem "$tmp/min" "$tmp/semlinha"; expect_unavailable "meminfo sem MemAvailable" sem-MemAvailable
printf 'MemAvailable:\n' >"$tmp/vazio"
mem "$tmp/min" "$tmp/vazio"; expect_unavailable "MemAvailable vazio" sem-MemAvailable
printf 'MemAvailable: abc kB\n' >"$tmp/abc"
mem "$tmp/min" "$tmp/abc"; expect_unavailable "MemAvailable abc" sem-MemAvailable
# … e vm_stat com lixo, sem tamanho de página, sem `Pages free:` ou que sai 1.
stub_vm lixo 0 lixo
mem "$tmp/lixo:$tmp/min" "$tmp/nao-existe"; expect_unavailable "vm_stat sem páginas" vm_stat-ilegível
stub_vm semsize 0 "Pages free: 1000." "Pages inactive: 2000."
mem "$tmp/semsize:$tmp/min" "$tmp/nao-existe"; expect_unavailable "vm_stat sem page size" vm_stat-ilegível
stub_vm semfree 0 "Mach Virtual Memory Statistics: (page size of 4096 bytes)" "Pages inactive: 2000."
mem "$tmp/semfree:$tmp/min" "$tmp/nao-existe"; expect_unavailable "vm_stat sem Pages free" vm_stat-ilegível
stub_vm falha 1 "Pages free: 1000."
mem "$tmp/falha:$tmp/min" "$tmp/nao-existe"; expect_unavailable "vm_stat exit 1" vm_stat-falhou

# Nenhum corpo, referência ou host.md manda rodar o comando que o macOS não tem.
root=$(cd "$here/.." && pwd -P)
old='free -''m'
hits=$(grep -rlF "$old" "$root/skills" "$root/references" "$root"/plugins/*/host.md 2>/dev/null \
  | grep -vE '/(portability\.test|mem-avail(\.test)?)\.sh$' || true)
[ -z "$hits" ] || fail "ainda manda rodar $old: $hits"
echo "mem-avail: ok"
