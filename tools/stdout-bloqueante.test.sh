#!/usr/bin/env bash
# O Bun pode deixar O_NONBLOCK nos pipes herdados pelo restante do job.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)

# Sem leitor concorrente, o controle independe da capacidade do pipe, do tempo
# de escalonamento e de como cada versão de cat reage a EAGAIN.
python3 - "$here/stdout-bloqueante.sh" <<'PY'
import os
import signal
import subprocess
import sys
import tempfile

# Inclui as leituras dos pipes no prazo, mesmo se o produtor travar.
signal.alarm(20)
out, err = os.pipe(), os.pipe()
for name, (reader, writer) in (("stdout", out), ("stderr", err)):
    os.set_blocking(writer, False)
    size = 0
    while True:
        try:
            size += os.write(writer, b"x" * 4096)
        except BlockingIOError:
            break
    if not size:
        sys.exit(f"FAIL: {name} não recebeu dados antes de EAGAIN")
    while size:
        size -= len(os.read(reader, min(size, 65536)))

# O shell filho deve restaurar as duas descrições abertas, também no pai.
subprocess.run(["bash", "-ec", '. "$1"; stdout_bloqueante', "_", sys.argv[1]],
               stdout=out[1], stderr=err[1], check=True, timeout=10)
for name, (_, writer) in (("stdout", out), ("stderr", err)):
    if not os.get_blocking(writer):
        sys.exit(f"FAIL: {name} continuou com O_NONBLOCK")

# Exercita a cópia real por um dos pipes restaurados e confere cada byte.
os.close(err[0])
os.close(err[1])
with tempfile.TemporaryFile() as source, os.fdopen(out[0], "rb") as reader:
    expected = b"x" * 1_000_000
    source.write(expected)
    source.seek(0)
    with subprocess.Popen(["cat"], stdin=source, stdout=out[1]) as cat:
        os.close(out[1])
        received = reader.read()
        cat.wait(timeout=10)
        if cat.returncode or received != expected:
            sys.exit(f"FAIL: cat saiu {cat.returncode} e entregou {len(received)} bytes")
PY
echo "stdout-bloqueante: ok"
