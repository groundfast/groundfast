#!/usr/bin/env bash
# Smoke real do /blueprint polish: Chrome do sistema + Ferroprint publicado, sobre a fixture app de
# scripts/testdata/blueprint/gen.sh (em $TMPDIR) com duas folhas escritas pelo render.sh: a
# runtime.md da lista de testdata e uma cópia com dois blocos mermaid (3 folhas no total).
# Quatro corridas: PDF com --out e --logo PNG; PDF sem --out (saída padrão no TMPDIR, fora do
# repo); --format svg com --logo; --format png. Passa quando o PDF sai `OK <pdf> folhas=3`, começa
# em %PDF-, tem 3 páginas (pdfinfo; sem ele, SMOKE AVISO e sem contagem), o texto das Evidências e
# o carimbo saem selecionáveis (pdftotext; sem ele, só a presença de /ToUnicode, com AVISO); o
# avulso sai `OK <dir> folhas=3` com 3 arquivos, cada um com a assinatura (`<svg`, PNG magic) e
# tamanho > 0, e o SVG traz o logo no title block (<image href=data URL>); o app devolve o carimbo
# no JSON que reexporta de cada folha (canal GROUNDFAST_POLISH_DEBUG: projeto, revisão, data,
# autor, o título da folha e, com --logo, meta.logo e o data URL do arquivo) e a fixture fica
# intacta (conteúdo, status e HEAD). O temporário tem `#` no caminho: a URL file:// da página
# impressa precisa sair codificada. Uma quinta corrida (#206), numa cópia da fixture com uma máquina de
# estados: o flows.md do render.sh com a folha-índice e um fluxo de cada tipo (sequence, state e
# flowchart) sai `OK <dir> folhas=4` em --format svg, com 4 SVGs assinados: o app publicado abre os três.
# Usa rede (o app vem do GitHub Pages), por isso fica fora do test.sh; rode após mudar o polish.
# Imprime o SHA do main do Ferroprint (gh) para registrar no PR.
# Exit 3 = pulado: sem bun, jq ou git, ou o polish disse PULADO (chrome-ausente, sem-bun, sem-rede).
# Uso: tools/smoke/blueprint-polish.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
sk=$root/skills/blueprint/scripts
for c in bun jq git; do command -v "$c" >/dev/null 2>&1 || { echo "SMOKE PULADO: $c ausente"; exit 3; }; done

work=$(mktemp -d "${TMPDIR:-/tmp}/gf-smoke-blueprint-polish#.XXXXXX") || { echo "SMOKE FALHOU: mktemp"; exit 1; }
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
fail() { echo "SMOKE FALHOU: $1"; exit 1; }

# Fixture isolada do git do usuário, como no blueprint.test.sh.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
bash "$root/scripts/testdata/blueprint/gen.sh" "$work/fx" >/dev/null || fail "gen.sh"
app=$work/fx/app
mkdir -p "$app/notes"
printf '%s\n' 'if (a || b) { return `x`; }' > "$app/notes/edge.txt"
git -C "$app" add -A && git -C "$app" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m edge || fail "commit da fixture"
r=$(bash "$sk/render.sh" "$app" "$sk/testdata/lista-app.json") || fail "render.sh: $r"
arq=$app/docs/architecture
# Segunda folha.md com dois blocos: cada bloco é uma folha.
cat "$arq/runtime.md" "$arq/runtime.md" > "$arq/z-duas.md"
sha=$(git -C "$app" rev-parse --short HEAD)

snap() { (cd "$1" && find . -path ./.git -prune -o -type f -exec cksum {} + | sort | cksum); }
s0=$(snap "$app"); st0=$(git -C "$app" status --porcelain); h0=$(git -C "$app" rev-parse HEAD)

to=(); command -v timeout >/dev/null 2>&1 && to=(timeout 300)
mkdir "$work/out" "$work/out-svg" "$work/out-png" "$work/tmp" "$work/debug"
# Logo PNG de verdade (1x1), para o app aceitar e desenhar no title block.
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==' \
  | base64 -d > "$work/logo.png" 2>/dev/null || fail "base64 do logo"
logo_url="data:image/png;base64,$(base64 < "$work/logo.png" | tr -d '\n')"
# polish_ [args…] → $out (stdout) e $rc; PULADO do ambiente pula o smoke.
polish_() {
  rm -f "$work/debug"/*
  out=$(TMPDIR=$work/tmp GROUNDFAST_POLISH_DEBUG=$work/debug ${to[@]+"${to[@]}"} bash "$sk/polish.sh" "$app" "$@" 2>"$work/err"); rc=$?
  case "$out" in
    "PULADO chrome-ausente"|"PULADO sem-bun"|"PULADO sem-rede") echo "SMOKE PULADO: $out"; exit 3 ;;
  esac
  [ "$rc" -eq 0 ] || fail "polish $*: exit $rc: $out $(head -c 400 "$work/err" | tr '\n' ' ')"
}

# check_carimbo <data URL do logo, ou vazio>: o carimbo que o app aceitou, folha a folha, é o que
# está no title block da imagem.
check_carimbo() {
  local i
  for i in 1 2 3; do
    jq -e --arg sha "$sha" --arg d "$(date +%Y-%m-%d)" --arg url "$1" \
      '.meta == ({project: "app", rev: $sha, date: $d, drawnBy: "groundfast blueprint"} + (if $url == "" then {} else {logo: "logo"} end))
       and .logo == (if $url == "" then null else $url end)
       and (.sheets[0] | startswith("Arquitetura: Pedidos"))' "$work/debug/carimbo-$i.json" >/dev/null 2>&1 \
      || fail "folha $i: o app não devolveu o carimbo ($(head -c 300 "$work/debug/carimbo-$i.json" 2>/dev/null || echo ausente))"
  done
}

# check_avulso <diretório esperado> <svg|png> <data URL do logo, ou vazio>: token, 3 arquivos
# assinados e não vazios, e o logo dentro de cada SVG.
check_avulso() {
  local f n=0
  [ "$out" = "OK $1 folhas=3" ] || fail "token inesperado: '$out' (esperava OK $1 folhas=3)"
  for f in "$1"/*; do
    n=$((n + 1))
    [ -s "$f" ] || fail "arquivo vazio: $f"
    case "$2:${f##*.}" in
      svg:svg) [ "$(head -c 4 "$f")" = "<svg" ] || fail "sem <svg: $f"
               [ -z "$3" ] || grep -qF "href=\"$3\"" "$f" || fail "logo ausente no SVG: $f" ;;
      png:png) [ "$(od -An -tx1 -N8 "$f" | tr -d ' \n')" = 89504e470d0a1a0a ] || fail "sem PNG magic: $f" ;;
      *) fail "arquivo inesperado: $f" ;;
    esac
  done
  [ "$n" = 3 ] || fail "esperava 3 arquivos em $1, vieram $n"
  check_carimbo "$3"
}

# check_pdf <caminho esperado do diretório> <data URL do logo, ou vazio>: confere o token em $out e
# o PDF; deixa o caminho em $pdf.
pdf=""
check_pdf() {
  local pages txt
  case "$out" in "OK $1/"*" folhas=3") ;; *) fail "token inesperado: '$out' (esperava OK $1/… folhas=3)" ;; esac
  pdf=${out#OK }; pdf=${pdf% folhas=3}
  [ -s "$pdf" ] || fail "PDF ausente ou vazio: $pdf"
  [ "$(head -c 5 "$pdf")" = "%PDF-" ] || fail "sem %PDF-: $pdf"
  if command -v pdfinfo >/dev/null 2>&1; then
    pages=$(pdfinfo "$pdf" | awk '/^Pages:/ {print $2}')
    [ "$pages" = 3 ] || fail "esperava 3 páginas (uma por folha), vieram $pages"
  else
    echo "SMOKE AVISO: sem pdfinfo; páginas não contadas"
  fi
  if command -v pdftotext >/dev/null 2>&1; then
    txt=$(pdftotext "$pdf" -) || fail "pdftotext falhou"
    for t in "Evidências" "packages/api/src/server.ts:15" "app.listen(3000);" "a || b) { return \`x\`; }" \
             "Revisão $sha" "Autor groundfast blueprint" "Projeto app" "(2/2)"; do
      grep -qF -- "$t" <<<"$txt" || fail "texto ausente no PDF: $t"
    done
  else
    LC_ALL=C grep -a -q '/ToUnicode' "$pdf" || fail "PDF sem /ToUnicode (texto não selecionável)"
    echo "SMOKE AVISO: sem pdftotext; texto selecionável conferido só por /ToUnicode"
  fi
  check_carimbo "$2"
}

polish_ --out "$work/out" --logo "$work/logo.png"
check_pdf "$work/out" "$logo_url"
[ "$(find "$work/out" -mindepth 1 | wc -l | tr -d ' ')" = 1 ] || fail "--out com sobra além do PDF"
polish_
check_pdf "$work/tmp/blueprint-polish-out."* ""
case "$pdf" in "$app"/*) fail "saída padrão dentro do repo: $pdf" ;; esac
polish_ --format svg --logo "$work/logo.png" --out "$work/out-svg"
check_avulso "$work/out-svg/app-blueprint-$sha-svg" svg "$logo_url"
polish_ --format png --out "$work/out-png"
check_avulso "$work/out-png/app-blueprint-$sha-png" png ""
[ "$(find "$work/out-svg" "$work/out-png" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = 2 ] || fail "--out com sobra além do diretório"

# #206: os tipos novos do flows.md abrem no app publicado.
fl=$work/fx/fl
cp -R "$app" "$fl" && rm -rf "$fl/docs"
printf 'class Pedido:\n    RECEBIDO = "recebido"\n    PAGO = "pago"\n\n    def pagar(self):\n        self.estado = self.PAGO\n' > "$fl/worker/estados.py"
git -C "$fl" add -A && git -C "$fl" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m estados || fail "commit da cópia com estados"
r=$(bash "$sk/collect.sh" "$fl") || fail "collect.sh: $r"
jq '.fluxos |= map(if .entrada == "pe_worker" then
      .nos = [{id: "recebido", rotulo: "Recebido", fronteira: "estado", status: "observado", evidencias: [{arquivo: "worker/estados.py", linha: 2, trecho: "RECEBIDO = \"recebido\""}]},
              {id: "pago", rotulo: "Pago; 100% #1", fronteira: "estado", status: "observado", evidencias: [{arquivo: "worker/estados.py", linha: 3, trecho: "PAGO = \"pago\""}]}]
      | .setas = [{id: "pagar", de: "recebido", para: "pago", rotulo: "pagar", status: "observado", evidencias: [{arquivo: "worker/estados.py", linha: 6, trecho: "self.estado = self.PAGO"}]}]
    else . end)' "$sk/testdata/lista-flows-app.json" > "$work/l-tipos.json" || fail "lista dos tipos"
r=$(bash "$sk/render.sh" "$fl" "$work/l-tipos.json") || fail "render.sh flows: $r"
for t in sequenceDiagram stateDiagram-v2 'flowchart LR'; do grep -qx "$t" "$fl/docs/architecture/flows.md" || fail "flows.md sem $t"; done
app=$fl
polish_ --format svg --out "$work/out-svg"
fsha=$(git -C "$fl" rev-parse --short HEAD)
[ "$out" = "OK $work/out-svg/fl-blueprint-$fsha-svg folhas=4" ] || fail "tipos novos: token inesperado: '$out'"
n=0; for f in "$work/out-svg/fl-blueprint-$fsha-svg"/*.svg; do [ "$(head -c 4 "$f")" = "<svg" ] || fail "tipos novos: sem <svg: $f"; n=$((n + 1)); done
[ "$n" = 4 ] || fail "tipos novos: esperava 4 SVGs, vieram $n"
app=$work/fx/app

[ "$(snap "$app")" = "$s0" ] || fail "fixture: conteúdo mudou"
[ "$(git -C "$app" status --porcelain)" = "$st0" ] || fail "fixture: status mudou"
[ "$(git -C "$app" rev-parse HEAD)" = "$h0" ] || fail "fixture: HEAD mudou"

fp=$( { command -v gh >/dev/null 2>&1 && gh api repos/bjarneo/ferroprint/commits/main -q .sha 2>/dev/null; } || true)
grep -h '^AVISO bloqueado' "$work/err" 2>/dev/null | sort -u | sed 's/^/SMOKE /'
echo "SMOKE PASSOU: 3 folhas carimbadas em PDF (com e sem logo), SVG com logo e PNG; flows.md com sequence, state e flowchart em 4 SVGs; Ferroprint main ${fp:-desconhecido}"
