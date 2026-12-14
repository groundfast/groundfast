#!/usr/bin/env bash
# Hook Stop do Claude Code (plugins/claude/hooks/hooks.json): toda pergunta ao usuário é de múltipla
# escolha, pela tool AskUserQuestion. Resposta que termina em pergunta escrita no texto — a linha que
# acaba em `?`, seguida só de linhas em branco ou de itens de lista (as opções numeradas no texto) —
# volta ao modelo para refazer a pergunta pela tool.
# Stdin: o JSON do hook (`last_assistant_message`, `stop_hook_active`). Stdout: `{"decision":"block",…}`
# quando recusa; nada quando passa. Sem jq, sem mensagem ou já em continuação de hook: passa, para a
# trava nunca prender a sessão em laço.
set -uo pipefail

input=$(cat)
# Sem tela (`claude -p`, Agent SDK) não há a quem perguntar: o Claude Code passa `sdk-*` no
# CLAUDE_CODE_ENTRYPOINT do hook (`sdk-cli` no -p; `cli` no terminal, medido na 2.1.x, fora da doc).
# Valor ausente ou outro mantém a trava.
case ${CLAUDE_CODE_ENTRYPOINT-} in sdk-*) exit 0 ;; esac
command -v jq >/dev/null 2>&1 || { echo "ask-gate: jq ausente, trava inativa" >&2; exit 0; }
[ "$(printf '%s' "$input" | jq -r '.stop_hook_active // false' 2>/dev/null)" = true ] && exit 0
msg=$(printf '%s' "$input" | jq -r '.last_assistant_message // empty' 2>/dev/null)
[ -n "$msg" ] || exit 0

# Da última linha para cima: pula branco, item de lista (e linhas de continuação indentadas dele)
# que não é pergunta; a primeira outra linha decide. Fechos após `?` (`**…?**`, `` `…?` ``, `?)`, `?"`)
# não escondem a pergunta. Bloco de código, citação (`>`) e URL terminando em `?` passam: são dado.
last=$(printf '%s\n' "$msg" | awk '
  function norm(s) {
    while (sub(/([[:space:]*_`"'\'')\]]|”|»)+$/, "", s)) {}
    return s
  }
  {
    raw[NR] = $0
    l = norm($0)
    if (l == "") {
      in_list = 0
    } else if (l ~ /^[[:space:]]*([0-9]+[.)]|[-*+]|[a-zA-Z][.)])[[:space:]]/ && l !~ /\?$/) {
      in_list = 1
      skip_list[NR] = 1
    } else if (in_list && $0 ~ /^[[:space:]]+[^[:space:]]/ && l !~ /\?$/) {
      skip_list[NR] = 1
    } else {
      in_list = 0
    }
  }
  END {
    for (i = NR; i > 0; i--) {
      r = raw[i]
      if (r ~ /^[[:space:]]*```/) exit
      if (r ~ /^[[:space:]]*>/) exit
      l = norm(r)
      if (l == "") continue
      if (skip_list[i]) continue
      if (l ~ /https?:\/\/[^[:space:]]*\?$/) exit
      print l
      exit
    }
  }')
case $last in
  *'?') ;;
  *) exit 0 ;;
esac

jq -n '{decision: "block", reason: "A resposta termina numa pergunta escrita no texto. Toda pergunta ao usuário é de múltipla escolha: refaça-a pela tool AskUserQuestion, com 2 a 4 opções que digam a consequência de cada uma, e tire a pergunta do texto."}'
