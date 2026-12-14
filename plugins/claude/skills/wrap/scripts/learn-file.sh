#!/usr/bin/env bash
# Qual arquivo de instruções do repo recebe as seções Learned.
#
# Uso: learn-file.sh [worktree-principal]
#   Linha 1: AGENTS.md ou CLAUDE.md. Linha 2: o motivo, texto fixo (nada do repo).
#   Sai 2 se o diretório não existe ou se CLAUDE.md/AGENTS.md existe sem ser
#   arquivo regular legível — aí não há regra a aplicar.
# Ou:  . learn-file.sh  — só define as funções, para o verify.sh e o repo-state.sh
#   decidirem pela mesma regra. Sourced não executa nada nem mexe em `set`.
#
# Claude Code lê só CLAUDE.md; Pi lê um arquivo por diretório, AGENTS.md antes
# de CLAUDE.md; Codex lê só AGENTS.md. Convenção padrão: AGENTS.md canônico e
# CLAUDE.md = `@AGENTS.md`. Regra, nesta ordem:
#   CLAUDE.md ausente ou importando @AGENTS.md  → AGENTS.md
#   CLAUDE.md dono com seção Learned            → CLAUDE.md
#   CLAUDE.md dono, Learned só no AGENTS.md     → AGENTS.md
#   CLAUDE.md dono, nenhum com Learned          → CLAUDE.md
# Import inline conta (`Leia @AGENTS.md`); dentro de código não conta — o Claude
# Code tokeniza o arquivo com marked e pula os tokens code e codespan antes de
# procurar `@path` (visto no binário 2.1.261). O path vai até o espaço:
# `@AGENTS.md.` ou `(@AGENTS.md)` não é este arquivo.
#
# Os greps leem até o fim (sem -q): quem chama tem pipefail, e um grep que sai
# no primeiro match mata o pipeline a montante com SIGPIPE quando o arquivo é
# longo o bastante para estourar o buffer de stdout — a função devolvia falso.

# Fence (CommonMark): até 3 espaços de indentação; fecha só com o mesmo
# caractere, comprimento >= o de abertura e nada além de espaço depois. `~~~`
# dentro de um bloco ``` é conteúdo, ```text não fecha nada, e ``` com 4
# espaços é código dentro do bloco.
unfenced() { # [arquivo] — sem argumento, lê a stdin
  awk '
    match($0, /^ {0,3}(```+|~~~+)/) {
      m = substr($0, RSTART, RLENGTH); sub(/^ +/, "", m)
      rest = substr($0, RSTART + RLENGTH)
      if (!f) { f = 1; fc = substr(m, 1, 1); fl = length(m); next }
      if (substr(m, 1, 1) == fc && length(m) >= fl && rest ~ /^[[:space:]]*$/) { f = 0; next }
    }
    !f' "$@"
}
# Heading canônico: os dois nomes do passo 8, exatos — `## Learned Workspace
# Facts Archive` não é seção Learned. verify.sh usa o mesmo padrão.
LEARNED_HEADING='^## Learned (User Preferences|Workspace Facts)[[:space:]]*$'
learned() { # <arquivo>
  [ -f "$1" ] && unfenced "$1" | grep -E "$LEARNED_HEADING" >/dev/null
}
# Code span (CommonMark, e o marked): um run de N backticks fecha no próximo
# run de exatamente N — na mesma linha ou nas seguintes do mesmo parágrafo.
# Sem par até linha em branco, heading ou fim, o run é literal e o conteúdo
# volta. Um sed com backreference perde ``@x `y``: `[^`]*` não atravessa o
# backtick interno, cai no par de um e deixa o conteúdo à mostra.
unspanned() { # stdin → stdout sem os code spans
  awk '
    function fecha(   pos) { # corta s logo após o fechamento de tamanho n
      for (pos = 1; match(substr(s, pos), /`+/); pos += RSTART + RLENGTH - 1)
        if (RLENGTH == n) { s = substr(s, pos + RSTART + RLENGTH - 1); return 1 }
      return 0
    }
    {
      s = $0; out = ""; h = (s ~ /^ {0,3}#{1,6}([[:space:]]|$)/)
      if (n && (h || s ~ /^[[:space:]]*$/)) { print pend; n = 0 }
      if (n) { if (fecha()) n = 0; else { pend = pend "\n" s; next } }
      while (match(s, /`+/)) {
        out = out substr(s, 1, RSTART - 1)
        n = RLENGTH; run = substr(s, RSTART, n); s = substr(s, RSTART + n)
        if (fecha()) { n = 0; continue }
        pend = run s; s = ""; break
      }
      if (n && h) { out = out pend; n = 0 } # heading é bloco de uma linha
      print out s
    }
    END { if (n) print pend }'
}
imports() {
  [ -f "$1" ] && unfenced "$1" | unspanned \
    | grep -E '(^|[[:space:]])@(\./)?AGENTS\.md([[:space:]]|$)' >/dev/null
}
learn_unreadable() { # <root> → nome do arquivo que existe sem ser regular e legível; exit 1 se nenhum
  local f
  for f in CLAUDE.md AGENTS.md; do
    if [ -e "$1/$f" ] && ! { [ -f "$1/$f" ] && [ -r "$1/$f" ]; }; then echo "$f"; return 0; fi
  done
  return 1
}

# O alvo e o motivo saem do mesmo julgamento: quem decide é esta função, e as
# duas abaixo só traduzem o estado. Assim as duas não podem discordar.
learn_case() { # <root> → um nome de estado da regra
  local c="$1/CLAUDE.md" a="$1/AGENTS.md"
  if [ ! -f "$c" ]; then
    [ -f "$a" ] && echo only-agents || echo none
  elif imports "$c"; then
    learned "$c" && echo import-owner || echo import
  elif learned "$c"; then
    learned "$a" && echo drift-owner || echo owner-learned
  elif learned "$a"; then
    echo agents-learned
  else
    echo owner
  fi
}

learn_target() { # <root> → AGENTS.md | CLAUDE.md
  case "$(learn_case "$1")" in
    owner|owner-learned|drift-owner) echo CLAUDE.md ;;
    *)                               echo AGENTS.md ;;
  esac
}

learn_reason() { # <root> → uma linha, texto fixo
  case "$(learn_case "$1")" in
    none)           echo "nenhum dos dois existe — crie AGENTS.md e um CLAUDE.md de uma linha, @AGENTS.md" ;;
    only-agents)    echo "CLAUDE.md não existe — crie-o com uma linha, @AGENTS.md, para o Claude Code ler o mesmo" ;;
    import)         echo "CLAUDE.md importa @AGENTS.md" ;;
    import-owner)   echo "CLAUDE.md importa @AGENTS.md — as seções Learned que ainda estão no CLAUDE.md vêm para cá" ;;
    owner-learned)  echo "CLAUDE.md é o dono e já tem as seções Learned" ;;
    drift-owner)    echo "CLAUDE.md é o dono e já tem as seções Learned — as do AGENTS.md vêm para cá" ;;
    agents-learned) echo "CLAUDE.md é o dono, mas as seções Learned já vivem no AGENTS.md" ;;
    owner)          echo "CLAUDE.md é o dono (sem @AGENTS.md)" ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  root=${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
  [ -d "$root" ] || { echo "learn-file.sh: '$root' não é um diretório" >&2; exit 2; }
  if bad=$(learn_unreadable "$root"); then
    echo "learn-file.sh: $bad existe em $root mas não é arquivo regular legível" >&2
    exit 2
  fi
  learn_target "$root"
  learn_reason "$root"
  exit 0
fi
