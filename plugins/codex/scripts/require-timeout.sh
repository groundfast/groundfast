# Exige o `timeout` do GNU coreutils, de que os scripts das skills dependem.
# Sourced pelos bootstraps (drain-queue, issue-queue, pre-pr-state, pr-state):
# falhar aqui, com o motivo, é melhor que um `command not found` no meio de um
# wait-ci. Pré-requisito declarado no README; não há fallback.
# Sai 3 (encerrando o script que o carregou) quando `timeout` não está no PATH.
if ! command -v timeout >/dev/null 2>&1; then
  if command -v gtimeout >/dev/null 2>&1; then
    echo "timeout ausente no PATH, gtimeout presente — ponha o gnubin do coreutils no PATH (brew --prefix coreutils)/libexec/gnubin" >&2
  else
    echo "timeout ausente no PATH — instale o GNU coreutils (macOS: brew install coreutils, e o gnubin no PATH)" >&2
  fi
  exit 3
fi
