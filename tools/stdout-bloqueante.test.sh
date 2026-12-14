#!/usr/bin/env bash
# Pega: o test.sh reprovando uma suíte verde com EAGAIN porque o bun deixou o pipe do
# job não bloqueante (groundfast#290, 27/11/2026). Sem o stdout_bloqueante, o `cat`
# corta no primeiro pipe cheio (64 KiB) e sai 1.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

head -c 1000000 /dev/zero | tr '\0' x >"$tmp/grande.txt"

# O filho liga O_NONBLOCK no pipe, como o bun faz, e o leitor demora a começar a ler,
# então o pipe enche antes da primeira leitura.
liga_nonblock='import fcntl, os
f = fcntl.fcntl(1, fcntl.F_GETFL)
fcntl.fcntl(1, fcntl.F_SETFL, f | os.O_NONBLOCK)'

command -v python3 >/dev/null || { echo "FAIL: python3 ausente; stdout_bloqueante depende dele" >&2; exit 1; }

# Caminhos entram por argumento posicional, não colados na string do `bash -c`.
grande="$tmp/grande.txt"
funcao="$here/stdout-bloqueante.sh"

# Controle: sem a função, o cenário precisa falhar; senão o teste não prova nada.
# shellcheck disable=SC2016
bytes=$(bash -c 'python3 -c "$1" || exit 99; cat "$2"' _ "$liga_nonblock" "$grande" 2>/dev/null |
  { sleep 1; wc -c; }) || true
if [ "$(echo $bytes)" = 1000000 ]; then
  if [ -n "${GROUNDFAST_CI:-}" ]; then
    echo "FAIL: o controle não reproduziu o EAGAIN no CI; o teste não provaria nada" >&2
    exit 1
  fi
  echo "PULADO: este sistema não devolve EAGAIN no pipe não bloqueante"
  exit 0
fi

# shellcheck disable=SC2016
bytes=$(bash -c '. "$3"; python3 -c "$1" || exit 99; stdout_bloqueante; cat "$2"' _ "$liga_nonblock" "$grande" "$funcao" 2>/dev/null |
  { sleep 1; wc -c; }) || true
if [ "$(echo $bytes)" != 1000000 ]; then
  echo "FAIL: stdout_bloqueante não tirou o O_NONBLOCK: o cat entregou $bytes de 1000000 bytes" >&2
  exit 1
fi
echo "stdout-bloqueante: ok"
