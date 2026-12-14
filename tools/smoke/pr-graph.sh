#!/usr/bin/env bash
# Smoke real do diagrama do /pr: `bun install` do registry e o render.ts de verdade sobre as fixtures
# de skills/pr/scripts/testdata/pr-graph/, cada uma com o token e o exit do contrato:
#   invalid, broken → INVALIDO (1) · nada → PULADO nada-a-desenhar (3)
#   arch-only → OK com 1 SVG · flow → OK com 2 SVGs, ambos com <svg e <animate e sem <script
#   diff (repo git temporário em $work, 2 commits) → blocos ```diff por faixa de linhas, nó removido na base,
#   `unchanged` com permalink cru, cerca mais longa que o conteúdo, `<script>` em cerca sem alarme, teto de
#   80 linhas por arquivo e 600 no total, linha cortada em 500 caracteres e 40000 caracteres de diff no md
#   (o excedente vira permalink cru); faixa só com contexto → permalink cru; parser com nome com espaço e com
#   aspas, rename com edição, arquivo sem newline final e binário; sha fora do repo → `SEMDIFF sha-ausente`; owner, name `..` e host
#   que não é github.com → `SEMCODIGO`; grafo sem `files` → sem linha de código
#   flow, arch-only e codigo → 2ª linha `CODIGO <md>`; o md traz os permalinks (flow: send-batch.ts no sha do head;
#   codigo: faixa `#L10-L20`, nó removido no sha da base, label escapado em <code> numa linha só, `revision: base`, path com %20; owner `..` sem CODIGO; teto de 40 links com `+N arquivos fora da lista`)
# Chama também o render.ts direto (com `bun --no-install`, como o pr-graph.sh): diretório de saída inexistente → FALHOU (4), entrada inexistente →
# `FALHOU leitura ENOENT`, e a lens sem fluxo avisa `AVISO lens-sem-svg` no stderr.
# Audit: procura em @coldtea e zod, no código instalado, os padrões de rede, processo e WebSocket
# listados em `pat` abaixo. É uma busca por padrões, não prova de ausência de comportamento.
# O cache do groundfast é limpo a cada rodada (diretório temporário); o cache global do bun pode
# servir os pacotes, então a rodada não prova download.
# Usa rede (registry de pacotes), por isso fica fora do test.sh.
# Exit 3 = pulado: sem bun, gh com --attach, timeout, redact, cache, hash ou rede. `install-falhou` é FALHA.
# Uso: tools/smoke/pr-graph.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
fx=$root/skills/pr/scripts/testdata/pr-graph
command -v bun >/dev/null 2>&1 || { echo "SMOKE PULADO: bun ausente"; exit 3; }

work=$(mktemp -d "${TMPDIR:-/tmp}/gf-smoke-pr-graph.XXXXXX") || { echo "SMOKE FALHOU: mktemp"; exit 1; }
svgdirs=()
cleanup() { rm -rf "$work" ${svgdirs[@]+"${svgdirs[@]}"}; }
trap cleanup EXIT
export XDG_CACHE_HOME=$work/cache

fail() { echo "SMOKE FALHOU: $1"; exit 1; }
# run_ <fixture | caminho do graph.json> [<repo>] → $out (stdout inteiro) e $rc
run_() {
  local g=$fx/$1.graph.json
  case "$1" in /*) g=$1 ;; esac
  out=$("$root/skills/pr/scripts/pr-graph.sh" "$g" ${2:+"$2"} 2>"$work/err"); rc=$?
  case "$(printf '%s\n' "$out" | head -n1)" in
    "PULADO sem-rede"|"PULADO sem-bun"|"PULADO sem-gh"|"PULADO gh-timeout"|"PULADO gh-sem-attach"|\
    "PULADO sem-timeout"|"PULADO sem-redact"|"PULADO sem-cache"|"PULADO sem-hash")
      echo "SMOKE PULADO: $out"; exit 3 ;;
  esac
}
# expect_ <fixture> <exit> <primeira linha>
expect_() {
  run_ "$1"
  [ "$rc" -eq "$2" ] || fail "$1: exit $rc, esperava $2 ($(head -n1 <<<"$out"); $(head -n2 "$work/err" | tr '\n' ' '))"
  [ "$(printf '%s\n' "$out" | head -n1)" = "$3" ] || fail "$1: primeira linha '$(head -n1 <<<"$out")', esperava '$3'"
}

expect_ invalid 1 INVALIDO
grep -q '^nodes\[0\]\.kind: ' <<<"$out" || fail "invalid: sem a linha de issue de nodes[0].kind"
expect_ broken 1 INVALIDO
grep -q '^json: ' <<<"$out" || fail "broken: sem a linha json:"
expect_ nada 3 "PULADO nada-a-desenhar"

# check_svgs <fixture> <quantidade>
check_svgs() {
  local first svgs n=0 svg
  run_ "$1"
  [ "$rc" -eq 0 ] || fail "$1: exit $rc: $(head -n1 <<<"$out") $(head -n2 "$work/err" | tr '\n' ' ')"
  first=$(printf '%s\n' "$out" | head -n1)
  case "$first" in OK\ *) ;; *) fail "$1: esperava OK, veio '$first'" ;; esac
  svgs=${first#OK }
  svgdirs+=("$(dirname "${svgs%% *}")")
  for svg in $svgs; do
    n=$((n + 1))
    [ -f "$svg" ] || fail "$1: SVG ausente: $svg"
    grep -q '<svg' "$svg" || fail "$1: sem <svg: $svg"
    grep -q '<animate' "$svg" || fail "$1: sem <animate: $svg"
    ! grep -q '<script' "$svg" || fail "$1: <script no SVG: $svg"
  done
  [ "$n" -eq "$2" ] || fail "$1: esperava $2 SVG(s), vieram $n"
}
check_svgs arch-only 1
check_svgs flow 2

# check_codigo <fixture> [<repo>] — a 2ª linha do OK é `CODIGO <md>`; o md fica no mesmo diretório dos SVGs. Deixa o conteúdo em $md.
check_codigo() {
  local line
  run_ "$1" "${2:-}"
  line=$(printf '%s\n' "$out" | sed -n 2p)
  case "$line" in CODIGO\ /*) ;; *) fail "$1: esperava a linha CODIGO, veio '$line'" ;; esac
  md_path=${line#CODIGO }
  svgdirs+=("$(dirname "$md_path")")
  [ -f "$md_path" ] || fail "$1: codigo.md ausente: $md_path"
  md=$(cat "$md_path")
}
# has_ <fixture> <trecho literal> — o md contém o trecho
has_() { grep -qF -- "$2" <<<"$md" || fail "$1: codigo.md sem '$2'"; }
check_codigo flow
has_ flow '### Código por componente'
has_ flow 'https://github.com/exemplo/app/blob/2222222/src/worker/send-batch.ts'
check_codigo arch-only
has_ arch-only 'https://github.com/exemplo/app/blob/2222222/src/worker/send-batch.ts'
check_codigo codigo
has_ codigo 'https://github.com/exemplo/app/blob/2222222/src/worker/send-batch.ts#L10-L20'
has_ codigo 'https://github.com/exemplo/app/blob/1111111/src/legacy/sender.ts#L3'
has_ codigo 'https://github.com/exemplo/app/blob/1111111/src/worker/old-send.ts'
has_ codigo '<summary><code>&lt;b&gt;&amp;</code> · added</summary>'
has_ codigo '<summary><code>@a/b ![x](https://e.x/p.png) # h</code> · added</summary>'
! grep -q '^# h' <<<"$md" || fail "codigo: label quebrou o bloco (linha começando em '# h')"
has_ codigo 'https://github.com/exemplo/app/blob/2222222/src/meu%20modulo/relatorio%20final.ts'
has_ codigo 'https://github.com/exemplo/app/blob/2222222/src/c%23/qual%3F.ts'
has_ codigo 'https://github.com/exemplo/app/blob/2222222/src/um.ts#L7'
! grep -qF '#L7-L7' <<<"$md" || fail "codigo: startLine == endLine virou #L7-L7"

# Variantes geradas a partir da fixture: sem permalink válido (owner, name, host) é SEMCODIGO; grafo sem
# `files` fica calado; 47 files cortam em 40 links.
bun -e '
const [src, dir] = process.argv.slice(1);
const doc = JSON.parse(await Bun.file(src).text());
const dono = structuredClone(doc);
dono.provenance.repo.owner = "..";
await Bun.write(`${dir}/dono.graph.json`, JSON.stringify(dono));
const nome = structuredClone(doc);
nome.provenance.repo.name = "..";
await Bun.write(`${dir}/nome.graph.json`, JSON.stringify(nome));
const ghe = structuredClone(doc);
ghe.provenance.repo.host = "ghe.example.com";
await Bun.write(`${dir}/ghe.graph.json`, JSON.stringify(ghe));
const sem = structuredClone(doc);
for (const n of sem.nodes) delete n.files;
await Bun.write(`${dir}/sem-files.graph.json`, JSON.stringify(sem));
sem.provenance.repo.host = "ghe.example.com";
await Bun.write(`${dir}/ghe-sem-files.graph.json`, JSON.stringify(sem));
const teto = structuredClone(doc);
const nos = [["a", 30], ["b", 15], ["c", 2]];
teto.nodes = nos.map(([id, n]) => ({ id, label: id, kind: "other", delta: "added", lane: "app", badges: [],
  files: Array.from({ length: n }, (_, i) => ({ path: `src/${id}${i}.ts` })) }));
await Bun.write(`${dir}/teto.graph.json`, JSON.stringify(teto));
' "$fx/codigo.graph.json" "$work" || fail "gerar variantes de codigo"
# sem_codigo_ <variante> <linha esperada> — OK com os SVGs, sem CODIGO, e a 2ª linha é o aviso (ou não há 2ª)
sem_codigo_() {
  run_ "$work/$1.graph.json"
  case "$out" in OK*) ;; *) fail "$1: esperava OK, veio '$(head -n1 <<<"$out")'" ;; esac
  svgdirs+=("$(dirname "$(sed -n 1p <<<"$out" | cut -d' ' -f2)")")
  ! grep -q '^CODIGO' <<<"$out" || fail "$1: CODIGO sem permalink válido"
  [ "$(sed -n 2p <<<"$out")" = "$2" ] || fail "$1: 2ª linha '$(sed -n 2p <<<"$out")', esperava '$2'"
}
sem_codigo_ dono 'SEMCODIGO repo-invalido'
sem_codigo_ nome 'SEMCODIGO repo-invalido'
sem_codigo_ ghe 'SEMCODIGO host-nao-github'
sem_codigo_ sem-files ''
sem_codigo_ ghe-sem-files ''
check_codigo "$work/teto.graph.json"
[ "$(grep -c '^https://' <<<"$md")" -eq 40 ] || fail "teto: esperava 40 permalinks, vieram $(grep -c '^https://' <<<"$md")"
[ "$(tail -n1 <<<"$md")" = '+7 arquivos fora da lista' ] || fail "teto: última linha '$(tail -n1 <<<"$md")', esperava '+7 arquivos fora da lista'"
! grep -q 'src/c0.ts' <<<"$md" || fail "teto: nó sem espaço apareceu"
run_ nada
! grep -q '^CODIGO' <<<"$out" || fail "nada: CODIGO sem render"

# Diff real: repo git temporário em $work, 2 commits, e o render de verdade sobre base..head.
repo=$work/repo
g_() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$repo" -c user.name=t -c user.email=t@t "$@"; }
mkdir -p "$repo/src" && g_ init -q -b main || fail "git init do repo temporário"
seq 1 40 | sed 's/^/l/' > "$repo/src/calc.ts"
seq 1 3 | sed 's/^/s/' > "$repo/src/same.ts"
seq 1 3 | sed 's/^/g/' > "$repo/src/gone.ts"
echo a > "$repo/src/fence.md"
echo '<p>x</p>' > "$repo/src/page.html"
for i in 1 2 3 4 5 6 7 8 9; do seq 1 100 | sed 's/^/b/' > "$repo/src/big$i.ts"; done
# Casos do parser: nome com espaço, nome com aspas, rename com edição, sem newline final, binário.
printf 'one\n' > "$repo/sp ace.txt"
printf 'one\n' > "$repo/we\"ird.txt"
mkdir -p "$repo/ren" && seq 1 10 | sed 's/^/r/' > "$repo/ren/old.ts"
printf x > "$repo/nonl.txt"
printf '\0\1\2' > "$repo/bin.dat"
# Linhas largas: uma de 5000 caracteres, e arquivos de 60 linhas de 300 (o corpo do PR tem teto de 65536).
echo a > "$repo/longa.txt"
for i in 1 2 3 4 5 6; do echo a > "$repo/wide$i.txt"; done
g_ add -A && g_ commit -q -m base || fail "commit base"
base=$(g_ rev-parse HEAD)
awk 'NR == 5 { print "L5X"; next } { print } NR == 35 { print "ADDED35" }' "$repo/src/calc.ts" > "$repo/calc.new" && mv "$repo/calc.new" "$repo/src/calc.ts"
g_ rm -q src/gone.ts
printf 'a\n```sh\n````\n' > "$repo/src/fence.md"
printf '<p>x</p>\n<script>alert(1)</script>\n' > "$repo/src/page.html"
for i in 1 2 3 4 5 6 7 8 9; do seq 1 100 | sed 's/^/c/' > "$repo/src/big$i.ts"; done
printf 'one\ntwo\n' > "$repo/sp ace.txt"
printf 'one\ntwo\n' > "$repo/we\"ird.txt"
g_ mv ren/old.ts ren/new.ts && sed -i.bak '5s/.*/R5X/' "$repo/ren/new.ts" && rm "$repo/ren/new.ts.bak"
printf y > "$repo/nonl.txt"
printf '\0\3\4\5' > "$repo/bin.dat"
head -c 5000 /dev/zero | tr '\0' L > "$repo/longa.txt"; echo >> "$repo/longa.txt"
for i in 1 2 3 4 5 6; do awk 'BEGIN { s = ""; for (j = 0; j < 300; j++) s = s "w"; for (i = 0; i < 60; i++) print s }' > "$repo/wide$i.txt"; done
g_ add -A && g_ commit -q -m head || fail "commit head"
head=$(g_ rev-parse HEAD)
bun -e '
const [dir, base, head] = process.argv.slice(1);
const f = (path, startLine, endLine) => ({ path, ...(startLine ? { startLine, endLine } : {}) });
const no = (id, delta, files) => ({ id, label: id, kind: "other", delta, lane: "app", badges: [], files });
const doc = {
  schemaVersion: "0.2.0", kind: "graph", title: "Diff real", summary: "Diff por componente.", lenses: ["architecture"],
  provenance: { repo: { owner: "exemplo", name: "app", host: "github.com" }, base: { sha: base }, head: { sha: head } },
  lanes: [{ id: "app", label: "App", order: 0 }],
  nodes: [
    no("faixa1", "modified", [f("src/calc.ts", 3, 8)]),
    no("faixa2", "modified", [f("src/calc.ts", 34, 36)]),
    no("contexto", "modified", [f("src/calc.ts", 7, 8)]),
    no("tudo", "modified", [f("src/calc.ts")]),
    no("removido", "removed", [f("src/gone.ts", 2, 2)]),
    no("igual", "unchanged", [f("src/same.ts", 1, 2)]),
    no("cerca", "modified", [f("src/fence.md")]),
    no("pagina", "modified", [f("src/page.html")]),
    no("grandes", "modified", Array.from({ length: 9 }, (_, i) => f(`src/big${i + 1}.ts`))),
  ],
  edges: [], flows: [], views: [],
};
await Bun.write(`${dir}/diff.graph.json`, JSON.stringify(doc));
const outro = (nodes) => ({ ...structuredClone(doc), nodes });
await Bun.write(`${dir}/parser.graph.json`, JSON.stringify(outro([
  no("espaco", "modified", [f("sp ace.txt")]),
  no("aspas", "modified", [f("we\"ird.txt")]),
  no("renomeado", "modified", [f("ren/new.ts")]),
  no("renomeado-base", "modified", [{ path: "ren/old.ts", revision: "base" }]),
  no("semnl", "modified", [f("nonl.txt")]),
  no("binario", "modified", [f("bin.dat")]),
])));
await Bun.write(`${dir}/largos.graph.json`, JSON.stringify(outro([
  no("longa", "modified", [f("longa.txt")]),
  ...[1, 2, 3, 4, 5, 6].map((i) => no(`wide${i}`, "modified", [f(`wide${i}.txt`)])),
])));
const ausente = structuredClone(doc);
ausente.provenance.base.sha = "0000001";
ausente.provenance.head.sha = "0000002";
await Bun.write(`${dir}/diff-ausente.graph.json`, JSON.stringify(ausente));
' "$work" "$base" "$head" || fail "gerar grafo do diff"
check_codigo "$work/diff.graph.json" "$repo"
[ "$(sed -n 3p <<<"$out")" = "" ] || fail "diff: SEMDIFF inesperado: $(sed -n 3p <<<"$out")"
# block_ <label> — o bloco <details> do componente
block_() { awk -v l="<summary><code>$1</code>" 'index($0, l) { on = 1 } on { print } on && /^<\/details>/ { exit }' <<<"$md"; }
in_() { grep -qF -- "$2" <<<"$(block_ "$1")" || fail "diff $1: sem '$2'"; }
not_in_() { ! grep -qF -- "$2" <<<"$(block_ "$1")" || fail "diff $1: tem '$2'"; }
base_url=https://github.com/exemplo/app/blob
in_ faixa1 "[src/calc.ts\\#L3-L8]($base_url/$head/src/calc.ts#L3-L8)"
in_ faixa1 '```diff'
in_ faixa1 '-l5'
in_ faixa1 '+L5X'
not_in_ faixa1 'ADDED35'
in_ faixa2 '+ADDED35'
not_in_ faixa2 'L5X'
# Faixa só com contexto (2 linhas fora da mudança): a decisão é pelas linhas alteradas, não pelo cabeçalho do hunk.
in_ contexto "$base_url/$head/src/calc.ts#L7-L8"
not_in_ contexto '```'
in_ tudo '+L5X'
in_ tudo '+ADDED35'
in_ removido "($base_url/$base/src/gone.ts#L2)"
in_ removido '-g2'
in_ igual "$base_url/$head/src/same.ts#L1-L2"
not_in_ igual '```'
in_ cerca '`````diff'
in_ cerca '+```sh'
[ "$(block_ cerca | grep -c '^`````$')" -eq 1 ] || fail "diff cerca: a cerca de 5 crases (o conteúdo tem 4) não fecha uma vez"
in_ pagina '+<script>alert(1)</script>'
# Teto: 80 linhas por arquivo e 600 no total, somando todos os componentes; sem orçamento, volta o permalink cru.
in_ grandes '… 121 linhas cortadas'
n=$(awk '/^`+diff$/ { on = 1; next } /^`+$/ { on = 0 } on && !/^… / { c++ } END { print c + 0 }' <<<"$md")
[ "$n" -eq 600 ] || fail "diff: esperava 600 linhas de diff no total, vieram $n"
[ "$(block_ grandes | grep -c '^… ')" -eq 7 ] || fail "diff grandes: esperava 7 arquivos cortados"
in_ grandes '… 126 linhas cortadas'
in_ grandes "$base_url/$head/src/big8.ts"
in_ grandes "$base_url/$head/src/big9.ts"
not_in_ grandes "[src/big8.ts]"
# Parser: nome com espaço e com aspas, rename com edição (lados head e base), sem newline final, binário.
check_codigo "$work/parser.graph.json" "$repo"
in_ espaco '[sp ace.txt]('
in_ espaco "$base_url/$head/sp%20ace.txt)"
in_ espaco '+two'
in_ aspas '[we\"ird.txt]('
in_ aspas "$base_url/$head/we%22ird.txt)"
in_ aspas '+two'
in_ renomeado '-r5'
in_ renomeado '+R5X'
in_ renomeado-base '```diff'
in_ renomeado-base '+R5X'
in_ semnl '-x'
in_ semnl '+y'
not_in_ semnl 'No newline'
in_ binario "$base_url/$head/bin.dat"
not_in_ binario '```'
# Largura: linha de 5000 caracteres cortada em 500; o orçamento de 40000 caracteres manda o excedente para permalink cru.
check_codigo "$work/largos.graph.json" "$repo"
m=$(block_ longa | LC_ALL=C awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')
{ [ "$m" -gt 100 ] && [ "$m" -le 503 ]; } || fail "largos: maior linha de longa tem $m bytes, esperava entre 101 e 503 (500 caracteres e o …)"
in_ longa '…'
in_ wide1 '```diff'
in_ wide2 '```diff'
in_ wide3 "$base_url/$head/wide3.txt"
not_in_ wide3 '```'
in_ wide6 "$base_url/$head/wide6.txt"
bytes=$(wc -c < "$md_path")
[ "$bytes" -lt 45000 ] || fail "largos: codigo.md com $bytes bytes, esperava menos de 45000"
run_ "$work/diff-ausente.graph.json" "$repo"
[ "$rc" -eq 0 ] && [ "$(sed -n 2p <<<"$out" | cut -c1-6)" = CODIGO ] && [ "$(sed -n 3p <<<"$out")" = 'SEMDIFF sha-ausente' ] || fail "sha ausente: saída '$out'"
svgdirs+=("$(dirname "$(sed -n 1p <<<"$out" | cut -d' ' -f2)")")

# O render.ts direto, no cache que o pr-graph.sh acabou de montar.
render=$(find "$XDG_CACHE_HOME/groundfast/pr-graph" -maxdepth 2 -name render.ts | head -n1)
[ -n "$render" ] || fail "render.ts não encontrado no cache"
cachedir=$(dirname "$render")
res=$(cd "$cachedir" && bun --no-install render.ts "$fx/flow.graph.json" "$work/diretorio-inexistente" 2>"$work/ferr"); rrc=$?
case "$rrc:$res" in 4:FALHOU\ *) ;; *) fail "FALHOU real: exit $rrc, saída '$res'" ;; esac
grep -q 'ENOENT' "$work/ferr" || fail "FALHOU real: o stderr não traz o stack do erro (ENOENT)"
res=$(cd "$cachedir" && bun render.ts "$work/nao-existe.json" "$work" 2>/dev/null); rrc=$?
[ "$rrc" -eq 4 ] && [ "$res" = "FALHOU leitura ENOENT" ] || fail "leitura direta: exit $rrc, saída '$res'"
res=$(cd "$cachedir" && bun render.ts "$fx/nada.graph.json" "$work" 2>"$work/rerr"); rrc=$?
[ "$rrc" -eq 3 ] && [ "$res" = NADA ] || fail "nada direto: exit $rrc, saída '$res'"
grep -q '^AVISO lens-sem-svg data-flow$' "$work/rerr" || fail "nada direto: sem AVISO lens-sem-svg no stderr"

# Audit do código instalado: sem rede, processo ou WebSocket.
pat='fetch\(|node:(net|http|https|child_process|dgram)|XMLHttpRequest|WebSocket|Bun\.(spawn|connect|listen)|require\(["'\''](child_process|net|http|https|dgram)|import\(["'\''](net|http|https|child_process)'
for dep in "$cachedir/node_modules/@coldtea" "$cachedir/node_modules/zod"; do
  [ -d "$dep" ] || fail "audit: $dep não encontrado no cache"
  hits=$(grep -rlE "$pat" "$dep"); grc=$?
  case "$grc" in
    1) ;;
    0) fail "audit: padrão de rede/processo em: $hits" ;;
    *) fail "audit: grep saiu $grc em $dep" ;;
  esac
done

echo "SMOKE OK: 6 fixtures com o contrato do render, FALHOU e AVISO reais, SVGs animados e sem script, codigo.md com permalinks e blocos diff de um repo git real, audit de @coldtea e zod limpo"
