#!/usr/bin/env bash
# trace-gate.sh barra o PR cujo título, corpo ou commit da branch leva assinatura
# de ferramenta de IA (#256). Fixtures: o rodapé que o pr-graph.md mandava escrever
# e vazou em 4 PRs de cliente (tem de barrar), o link de sessão do harness num
# commit (tem de barrar), corpo limpo (passa) e o falso positivo real do
# `session_state` do Streamlit (passa).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
gate=$here/trace-gate.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

check() { # nome, esperado, obtido
  if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FALHOU - $1 (esperado $2, veio $3)"; fail=1; fi
}
run() { (cd "$tmp/repo" && bash "$gate" "$@" >"$tmp/out"; echo $?); }

git -C "$tmp" init -q -b main repo
g() { git -C "$tmp/repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
g commit -q --allow-empty -m init
g branch base
g switch -q -c feat/x
g commit -q --allow-empty -m "fix: escapa o texto"
printf 'Ver https://claude.ai/code/session_x\n' >"$tmp/sessao.md"
check "repo sem a marca passa com link de sessão" 0 "$(run --body-file "$tmp/sessao.md" --base base)"
check "repo sem a marca imprime PULADO" "PULADO sem-marca" "$(cat "$tmp/out")"
g config groundfast.trace-gate off
check "marca desligada passa" 0 "$(run --body-file "$tmp/sessao.md" --base base)"
check "marca desligada imprime PULADO" "PULADO sem-marca" "$(cat "$tmp/out")"
g config groundfast.trace-gate quase
check "marca inválida não libera o PR" 2 "$(run --body-file "$tmp/sessao.md" --base base)"
check "marca inválida tem erro próprio" "USO marca-invalida" "$(cat "$tmp/out")"
g config groundfast.trace-gate on

printf 'Escapa o texto do mapa.\n\nComo verificar: bun test\n' >"$tmp/limpo.md"
printf '## Diagrama\n\nDiagrama gerado pelo agente que escreveu a mudança: mapa para ler o diff, não substituto do review.\n' >"$tmp/rodape.md"
printf 'O save grava o session_state inteiro do Streamlit.\n' >"$tmp/streamlit.md"
printf 'Resumo.\n\n🤖 Generated with tooling\n' >"$tmp/robo.md"

check "corpo limpo passa" 0 "$(run --body-file "$tmp/limpo.md" --base base)"
check "corpo limpo imprime OK" OK "$(cat "$tmp/out")"
check "rodapé do diagrama barra" 1 "$(run --body-file "$tmp/rodape.md" --base base)"
check "achado aponta fonte e linha" 1 "$(grep -c '^TRACO corpo:3: Diagrama gerado pelo agente' "$tmp/out")"
check "session_state do Streamlit passa" 0 "$(run --body-file "$tmp/streamlit.md" --base base)"
body() { printf '%s\n' "$1" >"$tmp/b.md"; run --body-file "$tmp/b.md" --base base; }
check "co-autor de IA no corpo barra" 1 "$(body 'Co-Authored-By: Copilot <x@users.noreply.github.com>')"
check "e-mail noreply da Anthropic em outro trailer barra" 1 "$(body 'Signed-off-by: x <noreply@anthropic.com>')"
check "link de sessão claude.ai no corpo barra" 1 "$(body 'Ver https://claude.ai/code/session_x')"
check "link de conversa do ChatGPT barra" 1 "$(body 'Ver https://chatgpt.com/share/abc')"
check "frase de autoria no feminino plural barra" 1 "$(body 'Notas escritas pelas IA da equipe.')"
check "modelo de IA barra" 1 "$(body 'Resumo gerado pelo modelo de IA.')"
check "modelo Claude nomeado barra" 1 "$(body 'Texto escrito pelo modelo Claude.')"
check "modelo de migração passa" 0 "$(body 'Arquivo gerado pelo modelo de migração.')"
# shellcheck disable=SC2016 # crase literal: a cerca de markdown
printf 'Muda o portão.\n\n```diff\n+Claude-Session\n```\n\nClaude-Session: x\n' >"$tmp/cerca.md"
check "linha fora da cerca ainda barra" 1 "$(run --body-file "$tmp/cerca.md" --base base)"
check "diff colado na cerca não conta, a contagem de linhas segue" 1 "$(grep -c '^TRACO corpo:7: Claude-Session' "$tmp/out")"
check "só a linha fora da cerca vira achado" 1 "$(grep -c '^TRACO' "$tmp/out")"
printf 'Muda o portão.\n\n~~~\nClaude-Session: x\n~~~\n' >"$tmp/cerca2.md"
check "cerca de til não conta" 0 "$(run --body-file "$tmp/cerca2.md" --base base)"
printf '%s\n' '```diff' '> Claude-Session: exemplo' '```' >"$tmp/codigo-quote.md"
check "maior que literal dentro de código não abre citação" 0 "$(run --body-file "$tmp/codigo-quote.md" --base base)"
printf '%s\n' '> ```diff' '> > Claude-Session: exemplo' '> ```' >"$tmp/codigo-quote.md"
check "maior que extra dentro de código citado é literal" 0 "$(run --body-file "$tmp/codigo-quote.md" --base base)"
printf '%s\n' '> ```diff' '> Claude-Session: exemplo' '> ```' >"$tmp/citacao.md"
check "cerca dentro de citação não conta" 0 "$(run --body-file "$tmp/citacao.md" --base base)"
printf '%s\n' '> > ~~~' '> > Claude-Session: exemplo' '> > ~~~' 'Claude-Session: fora' >"$tmp/citacao.md"
check "citação aninhada preserva rastro externo" 1 "$(run --body-file "$tmp/citacao.md" --base base)"
check "citação aninhada só acusa linha externa" 1 "$(grep -c '^TRACO' "$tmp/out")"
printf '%s\n' '> ```' '> exemplo' 'Claude-Session: fora' >"$tmp/citacao.md"
check "fim de citação encerra código e preserva prosa" 1 "$(run --body-file "$tmp/citacao.md" --base base)"
printf '%s\n' '- Exemplo' '    ```diff' '    Claude-Session: exemplo' '    ```' >"$tmp/lista.md"
check "cerca dentro de lista não conta" 0 "$(run --body-file "$tmp/lista.md" --base base)"
printf '\nClaude-Session: fora\n' >>"$tmp/lista.md"
check "rastro depois da lista ainda barra" 1 "$(run --body-file "$tmp/lista.md" --base base)"
check "rastro depois da lista mantém a linha" 1 "$(grep -c '^TRACO corpo:6: Claude-Session: fora' "$tmp/out")"
printf '%s\n' '1. Exemplo' '   - Interno' '       ~~~' '       Claude-Session: exemplo' '       ~~~' >"$tmp/lista-aninhada.md"
check "cerca em lista aninhada não conta" 0 "$(run --body-file "$tmp/lista-aninhada.md" --base base)"
printf '%s\n' '- ```' '  Claude-Session: exemplo' '  ```' >"$tmp/lista-direta.md"
check "cerca junto do marcador da lista não conta" 0 "$(run --body-file "$tmp/lista-direta.md" --base base)"
printf '%s\n' '- Exemplo' '    ```' '    texto' 'Claude-Session: fora' '    ```' >"$tmp/lista-aberta.md"
check "fim da lista encerra cerca antes da prosa externa" 1 "$(run --body-file "$tmp/lista-aberta.md" --base base)"
check "prosa externa à lista mantém a linha" 1 "$(grep -c '^TRACO corpo:4: Claude-Session: fora' "$tmp/out")"
# shellcheck disable=SC2016 # crase literal: código inline de markdown
printf '```a``` texto\nClaude-Session: x\n```\nfim\n' >"$tmp/inline.md"
check "código inline no começo da linha não abre bloco" 1 "$(run --body-file "$tmp/inline.md" --base base)"
# shellcheck disable=SC2016 # crase literal: a cerca de markdown
printf 'Muda.\n\n```\nok\n\nClaude-Session: x\n' >"$tmp/aberta.md"
check "cerca sem fechamento não esconde o resto" 1 "$(run --body-file "$tmp/aberta.md" --base base)"
# shellcheck disable=SC2016 # crase literal: a cerca de markdown
printf 'Muda.\n\n````\n~~~\nClaude-Session: x\n```\n````\n\nClaude-Session: y\n' >"$tmp/mista.md"
check "til e cerca curta dentro de cerca longa não fecham o bloco" 1 "$(run --body-file "$tmp/mista.md" --base base)"
check "só a linha depois do bloco longo vira achado" 1 "$(grep -c '^TRACO corpo:9: Claude-Session: y' "$tmp/out")"
check "a linha dentro do bloco longo não vira achado" 0 "$(grep -c '^TRACO corpo:5' "$tmp/out")"
check "co-autor humano passa" 0 "$(body 'Co-Authored-By: Ana <ana@x.com>')"
check "emoji de robô barra" 1 "$(run --body-file "$tmp/robo.md" --base base)"
check "título com Generated by AI barra" 1 \
  "$(run --body-file "$tmp/limpo.md" --title "feat: x (Generated by AI)" --base base)"
check "generated by the main script passa (AI dentro de main)" 0 \
  "$(run --body-file "$tmp/limpo.md" --title "chore: file generated by the main script" --base base)"

g commit -q --allow-empty -m $'fix: b\n\nClaude-Session: https://claude.ai/code/session_x'
check "link de sessão num commit da branch barra" 1 "$(run --body-file "$tmp/limpo.md" --base base)"
check "achado do commit aponta o sha" 1 "$(grep -c '^TRACO commit [0-9a-f]*:3: Claude-Session' "$tmp/out")"
g commit -q --allow-empty -m $'fix: c\n\nClaude-Session: 0f3a'
check "trailer de sessão sem URL barra" 1 "$(run --body-file "$tmp/limpo.md" --base HEAD~1)"
g reset -q --soft HEAD~1
check "commit já na base não conta" 0 "$(run --body-file "$tmp/limpo.md" --base HEAD)"

check "sem --body-file é USO" 2 "$(run --base base)"
check "corpo inexistente é USO" 2 "$(run --body-file "$tmp/nao-existe" --base base)"
check "base inválida é USO, não OK" 2 "$(run --body-file "$tmp/limpo.md" --base nao-existe)"
check "base inválida diz o motivo" "USO base-invalida" "$(cat "$tmp/out")"

# Clone que só acompanha a feature ainda precisa buscar a default em uma ref utilizável.
git init -q --bare -b trunk "$tmp/remote.git"
git init -q -b trunk "$tmp/seed"
git -C "$tmp/seed" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m base
git -C "$tmp/seed" remote add origin "$tmp/remote.git"
git -C "$tmp/seed" push -q origin trunk
git -C "$tmp/seed" switch -q -c feat
git -C "$tmp/seed" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m filha
git -C "$tmp/seed" push -q origin feat
git clone -q --single-branch --branch feat "$tmp/remote.git" "$tmp/restrito"
git -C "$tmp/restrito" config groundfast.trace-gate true
rc=0
(cd "$tmp/restrito" && bash "$gate" --body-file "$tmp/limpo.md") >"$tmp/out" || rc=$?
check "clone restrito busca default fora do refspec" 0 "$rc"
check "clone restrito confere o range" OK "$(cat "$tmp/out")"
git -C "$tmp/seed" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m 'Claude-Session: base configurada'
git -C "$tmp/seed" branch stack-base HEAD
git -C "$tmp/seed" push -q origin stack-base
git -C "$tmp/seed" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m 'filha limpa'
git -C "$tmp/seed" push -q origin feat
git -C "$tmp/restrito" fetch -q origin feat
git -C "$tmp/restrito" reset -q --hard FETCH_HEAD
git -C "$tmp/restrito" config branch.feat.gh-merge-base stack-base
rc=0
(cd "$tmp/restrito" && bash "$gate" --body-file "$tmp/limpo.md") >"$tmp/out" || rc=$?
check "portão sem argumento respeita a base configurada" 0 "$rc"
check "base configurada exclui rastro herdado" OK "$(cat "$tmp/out")"

exit "$fail"
