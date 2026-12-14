#!/usr/bin/env bash
# ask-gate.sh (hook Stop): pergunta escrita no fim da resposta recusa; o resto passa. Cada caso nomeia
# a fuga que pegaria: pergunta solta, pergunta com opções numeradas no texto (a falha de 2026-10-30),
# pergunta em negrito, e o laço de hook que prenderia a sessão.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
gate=$here/ask-gate.sh
fail() { echo "FAIL: $*" >&2; exit 1; }

export CLAUDE_CODE_ENTRYPOINT=cli
run() { # $1 = mensagem, $2 = stop_hook_active
  jq -n --arg m "$1" --argjson a "${2:-false}" '{last_assistant_message: $m, stop_hook_active: $a}' | bash "$gate"
}
blocks() { out=$(run "$@"); printf '%s' "$out" | jq -e '.decision == "block" and (.reason | test("AskUserQuestion"))' >/dev/null || fail "devia recusar: $1"; }
# Passar é sair calado nos dois canais: erro de awk ou jq noutra plataforma não some no stderr.
passes() { out=$(run "$@" 2>&1); [ -z "$out" ] || fail "devia passar calado: $1 → $out"; }

blocks 'Pronto, o build passou. Quer que eu abra o PR?'
blocks $'Achados:\n- a\n\nQuer que eu comece esse corte agora?\n1. Sim, até o PR.\n2. Só o corte.\n3. Não.\n'
blocks $'Resumo.\n\n**Sigo com a opção A?**\n\n- A: rápido\n- B: seguro'
blocks $'Fim.\nPosso commitar?  \n\n'
blocks $'Pendências:\n- testes verdes\n- Abro o PR?'
blocks $'Quer abrir?\na) sim\nb) não'
blocks $'Quer abrir?\n* sim\n+ não'
blocks 'Pronto! (Quer que eu abra o PR?)'
blocks 'Dúvida rápida: "Posso pushar?"'
blocks 'Dúvida: “**Posso pushar?**”'
blocks $'Quer abrir o PR?\n1. Sim, abrir agora\n   com todos os arquivos\n2. Não'
blocks $'Quer abrir o PR?\n1. Sim\n2. Não, deixar na branch\n   sem criar nada no GitHub'
passes 'Feito. Build verde.'
passes $'Por que falhou? O cache estava velho.\nCorrigido.'
passes '> O erro dizia: o que aconteceu?'
passes 'Veja o link: https://example.com/search?'
passes 'Veja [busca](https://example.com/search?)'
passes 'Veja `https://example.com/search?`'
passes $'Changed:\n- a.sh — x\n- b.sh — y'
passes $'Saída:\n```\nok?\n```'
passes 'Quer que eu abra o PR?' true
passes ''
# Sem tela (`claude -p`, Agent SDK) não há AskUserQuestion; sem a variável, a trava vale.
CLAUDE_CODE_ENTRYPOINT=sdk-cli passes 'Quer que eu abra o PR?'
CLAUDE_CODE_ENTRYPOINT=sdk-ts passes 'Quer que eu abra o PR?'
(unset CLAUDE_CODE_ENTRYPOINT; blocks 'Quer que eu abra o PR?')
out=$(printf '%s' 'não é json' | bash "$gate" 2>&1) || fail "entrada inválida devia sair 0"
[ -z "$out" ] || fail "entrada inválida devia passar calada: $out"
# Sem jq no PATH a trava passa, e diz isso no stderr em vez de sumir calada.
nojq=$(mktemp -d); trap 'rm -rf "$nojq"' EXIT
for b in bash cat awk sed; do ln -s "$(command -v "$b")" "$nojq/$b"; done
err=$(printf '%s' '{"last_assistant_message":"Abro?"}' | PATH=$nojq bash "$gate" 2>&1 >/dev/null) || fail "sem jq devia sair 0"
[ "$err" = "ask-gate: jq ausente, trava inativa" ] || fail "sem jq devia avisar no stderr: $err"

echo "ask-gate: ok"
