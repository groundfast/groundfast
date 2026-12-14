# Tira o O_NONBLOCK do stdout e do stderr. Sourced pelo test.sh — não é executável.
# O bun deixa a flag ligada no pipe que herdou. Ela vale para a descrição de arquivo
# aberta, então o pipe do job inteiro fica não bloqueante. Com o pipe cheio, a escrita
# seguinte sai com EAGAIN no meio de uma linha (`cat: …/saida.log: Resource temporarily
# unavailable`), e o `set -e` reprova uma suíte verde (groundfast#290, 27/11/2026).
# Tirar a flag num processo filho também a tira deste shell, porque a descrição é a mesma.
# python3 e não perl: a imagem do runner garante python3 (.github/workflows/test.yml).
# Falha alto: um reset que não pegou vira EAGAIN confuso adiante, longe da causa.
stdout_bloqueante() {
  command -v python3 >/dev/null || {
    echo "stdout_bloqueante: python3 ausente; o test.sh precisa dele para tirar o O_NONBLOCK do pipe" >&2
    return 1
  }
  python3 -c '
import fcntl, os, sys
falhou = False
for fd in (1, 2):
    try:
        f = fcntl.fcntl(fd, fcntl.F_GETFL)
        if f & os.O_NONBLOCK:
            fcntl.fcntl(fd, fcntl.F_SETFL, f & ~os.O_NONBLOCK)
    except OSError as e:
        print("stdout_bloqueante: fd %d: %s" % (fd, e), file=sys.stderr)
        falhou = True
sys.exit(1 if falhou else 0)
'
}
