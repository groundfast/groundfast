# Remove o ruído que o gh deixa na saída capturada com `2>&1`.
# Sourced por skills/*/scripts/*.sh — não é executável.
#
# 1. Banner do shim (mise). Em ambientes com gh via mise, ele prefixa
#    `mise ~/.config/mise/config.toml tools: gh@…` no stdout. `cut`/`jq` leem a primeira
#    linha e o state deixa de ser OPEN / o JSON vira inválido. Verificado em checkout-pr.sh
#    contra PR #257. Só o banner sai: `mise ERROR …` fica, porque é o motivo que o chamador reporta.
# 2. Dica do gh para agentes (gh ≥ 2.106, cli/cli#15077). Com uma variável de agente no
#    ambiente (`internal/agents/detect.go`: AI_AGENT, CLAUDECODE, CODEX_*, CURSOR_*, PATH do Pi…),
#    `gh pr` e `gh api` escrevem no stderr o bloco `hint: if you need to wait for this …`,
#    uma linha `    gh event listen …` e itens `  - …` de texto fixo. Sem opção para desligar;
#    capturado com `2>&1`, o state do checkout-pr.sh vinha `hint: … OPEN` (observado em
#    27/11/2026). Sai só esse bloco: o `hint:` do git fica (é o motivo de um push recusado), e a
#    frase citada no meio de um dado (corpo de comentário no JSON) também. Item fora da lista
#    encerra o bloco: se o gh mudar o texto, a dica sobra na saída em vez de comer saída real.
#    Resposta crua do `gh api` sem `\n` final cola a dica depois do `}`/`]` final: o JSON fica.
# LC_ALL=C: o awk/sed do BSD recusa byte fora de UTF-8 ("illegal byte sequence") e o stderr some.
strip_shim() {
  LC_ALL=C awk '
    /^mise [^ ]+ tools: / { next }
    /^hint: if you need to wait for this / { dica = 1; next }
    match($0, /[]}]hint: if you need to wait for this /) { print substr($0, 1, RSTART); dica = 1; next }
    dica && /^    gh event listen / { next }
    dica && /^  - (It prints the first event|Add `--timeout`|Events carry no details|It misses changes|See `gh event listen|Event subscriptions are in preview)/ { next }
    { dica = 0; print }
  '
}
