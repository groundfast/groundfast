#!/usr/bin/env bash
# scripts/testdata/blueprint/gen.sh gera as fixtures app e lib do blueprint e o gabarito, sem
# commitar nada no repo. Este teste protege: o gabarito traz as peças que o #202 exige e setas
# que só ligam peças declaradas; todo arquivo citado está no commit da fixture, e o conteúdo dele
# sustenta as setas do fluxo principal; duas gerações dão o mesmo HEAD (identidade e datas fixas),
# mesmo com ignore global do git; `--scaffold` dá o mesmo HEAD do modo normal, sem stdout e sem
# gabarito; app tem 3 a 5 setas e lib nenhuma, sem Dockerfile/compose/workflow; a app traz a migration da
# folha ER (#209: duas tabelas e a chave estrangeira entre elas, no gabarito `er`) e a lib nenhum schema; o
# gabarito `fluxo` (#205) parte do CMD da API e tem as 3 setas do fluxo principal, e (#206) cruza 4 peças
# do Compose, então sai `sequence` (3 ou mais); nenhum conteúdo
# de fixture está rastreado no repo fora de scripts/testdata/; saída não vazia, cwd não vazio no
# --scaffold, argumento vazio e flag desconhecida saem com USO (exit 2); GIT_DIR herdado de um
# hook não desvia o commit; (#207) o caminho determinístico do `/blueprint --sim` sobre a app (coleta,
# candidatos e o render das 3 camadas com as listas de skills/blueprint/scripts/testdata/) escreve as 3
# camadas, os tokens dão inferidos e parciais=0 e os blocos mermaid dão as folhas.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)
gen=$here/testdata/blueprint/gen.sh
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
fail=0

if ! command -v jq >/dev/null 2>&1; then
  # Na CI o jq é requisito: pular lá deixaria o passo verde sem conferir nada.
  [ "${GROUNDFAST_CI:-}" = 1 ] && { echo "FAIL: jq ausente na CI"; exit 1; }
  echo "PULADO: sem jq"
  exit 0
fi

ok()  { echo "ok: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

out1=$(bash "$gen" "$tmp/a")
bash "$gen" "$tmp/b" >/dev/null
[ "$out1" = "$tmp/a" ] && ok "imprime a saída" || bad "stdout esperado $tmp/a, veio '$out1'"
gab=$tmp/a/gabarito.json

# 1. o gabarito tem as peças exigidas, e as setas só ligam peças declaradas
ids_app=$(jq -r '[.app.pecas[].id] | sort | join(",")' "$gab")
ids_lib=$(jq -r '[.lib.pecas[].id] | sort | join(",")' "$gab")
[ "$ids_app" = "api,banco,build,deploy,fila,shared,worker" ] && ok "app: peças exigidas" || bad "app: peças '$ids_app'"
[ "$ids_lib" = "fonte,pacote,teste" ] && ok "lib: peças exigidas" || bad "lib: peças '$ids_lib'"
orfas=$(jq -r '.[] | [.pecas[].id] as $ids | .setas[] | select((.de | IN($ids[]) | not) or (.para | IN($ids[]) | not)) | "\(.de)->\(.para)"' "$gab")
[ -z "$orfas" ] && ok "setas só ligam peças declaradas" || bad "seta com ponta órfã: $orfas"

# 2. arquivos do gabarito estão no commit da fixture (não só no disco)
for fx in app lib; do
  files=$(jq -r --arg k "$fx" '.[$k] | (.pecas[].arquivo, .setas[].arquivo_de, .setas[].arquivo_para)' "$gab")
  [ -n "$files" ] || bad "$fx: gabarito sem arquivos"
  missing=0
  while IFS= read -r f; do
    git -C "$tmp/a/$fx" cat-file -e "HEAD:$f" 2>/dev/null || { bad "$fx: gabarito cita '$f' fora do commit"; missing=1; }
  done <<<"$files"
  [ "$missing" -eq 0 ] && ok "$fx: arquivos do gabarito no commit"
done

# 2b. o gabarito da montagem (#204): 2 pacotes do workspace, o worker do Compose, Dockerfile e o job
# do CI; setas só entre peças dele; arquivos no commit.
mids=$(jq -r '[.app.montagem.pecas[].id] | sort | join(",")' "$gab")
[ "$mids" = "api,deploy,dockerfile,shared,worker" ] && ok "app: peças da montagem" || bad "app: peças da montagem '$mids'"
morf=$(jq -r '.app.montagem | [.pecas[].id] as $ids | .setas[] | select((.de | IN($ids[]) | not) or (.para | IN($ids[]) | not)) | "\(.de)->\(.para)"' "$gab")
[ -z "$morf" ] && ok "montagem: setas só ligam peças declaradas" || bad "montagem: seta com ponta órfã: $morf"
mmiss=0
while IFS= read -r f; do
  git -C "$tmp/a/app" cat-file -e "HEAD:$f" 2>/dev/null || { bad "montagem: gabarito cita '$f' fora do commit"; mmiss=1; }
done <<<"$(jq -r '.app.montagem | (.pecas[].arquivo, .setas[].arquivo_de, .setas[].arquivo_para)' "$gab")"
[ "$mmiss" -eq 0 ] && ok "montagem: arquivos do gabarito no commit"

# 2c. o gabarito da folha ER (#209): as duas tabelas da migration; o SQL sustenta cada tabela e a
# referência. A lib não tem schema, então não tem folha ER.
eids=$(jq -r '[.app.er.pecas[].id] | sort | join(",")' "$gab")
[ "$eids" = "order_items,orders" ] && ok "app: tabelas do ER" || bad "app: tabelas do ER '$eids'"
sql=$tmp/a/app/db/migrations/001_init.sql
{ grep -qF 'CREATE TABLE orders (' "$sql" && grep -qF 'CREATE TABLE order_items (' "$sql" && grep -qF 'REFERENCES orders (id)' "$sql"; } \
  && ok "er: o SQL sustenta as tabelas e a referência" || bad "er: o SQL não sustenta o gabarito"
[ "$(jq '.lib | has("er")' "$gab")" = false ] && ok "lib: gabarito sem ER" || bad "lib: gabarito tem ER"

# 2d. o gabarito da camada lógica (#205): o fluxo principal parte do CMD do Dockerfile da API e
# passa por fila, worker e banco; arquivos no commit e a linha do ponto de entrada é o CMD.
eq_fl=$(jq -r '.app.fluxo | [.setas[] | "\(.de)>\(.para)"] | join(",")' "$gab")
[ "$eq_fl" = "api>fila,fila>worker,worker>banco" ] && ok "fluxo: HTTP → fila → worker → banco" || bad "fluxo: setas '$eq_fl'"
fmiss=0
while IFS= read -r f; do
  git -C "$tmp/a/app" cat-file -e "HEAD:$f" 2>/dev/null || { bad "fluxo: gabarito cita '$f' fora do commit"; fmiss=1; }
done <<<"$(jq -r '.app.fluxo | (.entrada.arquivo, .setas[].arquivo_de, .setas[].arquivo_para)' "$gab")"
[ "$fmiss" -eq 0 ] && ok "fluxo: arquivos do gabarito no commit"
fl_ln=$(jq -r '.app.fluxo.entrada.linha' "$gab")
[ "$(sed -n "${fl_ln}p" "$tmp/a/app/Dockerfile")" = 'CMD ["bun", "packages/api/src/server.ts"]' ] \
  && ok "fluxo: o ponto de entrada é o CMD da API" || bad "fluxo: linha $fl_ln do Dockerfile não é o CMD"

# 2e. #206: cada peça do fluxo principal é um serviço do Compose da fixture, e com 3 ou mais o tipo do
# gabarito é `sequence`.
fpmiss=0
for p in $(jq -r '.app.fluxo.pecas[]' "$gab"); do
  grep -qx "  $p:" "$tmp/a/app/docker-compose.yml" || { bad "fluxo: peça $p não é serviço do Compose"; fpmiss=1; }
done
[ "$fpmiss" -eq 0 ] && ok "fluxo: cada peça é um serviço do Compose"
[ "$(jq -r '.app.fluxo.tipo' "$gab")" = sequence ] && [ "$(jq '.app.fluxo.pecas | length' "$gab")" -ge 3 ] \
  && ok "fluxo: 3 ou mais peças dão sequence" || bad "fluxo: tipo '$(jq -r '.app.fluxo.tipo' "$gab")'"

# 3. o conteúdo sustenta as setas do fluxo HTTP → fila → worker → banco
app=$tmp/a/app
flow_ok=1
has() { grep -qF -- "$2" "$app/$1" || { bad "app: '$2' ausente em $1"; flow_ok=0; }; }
has packages/shared/src/index.ts '"orders-queue"'
has worker/main.py '"orders-queue"'
has packages/api/src/server.ts 'app.post("/orders"'
has packages/api/src/server.ts 'lpush(ORDERS_QUEUE'
has worker/main.py 'brpop(ORDERS_QUEUE)'
has worker/main.py 'INSERT INTO orders'
has docker-compose.yml 'image: redis'
has docker-compose.yml 'image: postgres'
[ "$flow_ok" -eq 1 ] && ok "app: conteúdo sustenta o fluxo principal"

# 4. determinismo, inclusive com ignore global do git do usuário
mkdir -p "$tmp/xdg/git" && printf 'Dockerfile\n*.example\n' > "$tmp/xdg/git/ignore"
XDG_CONFIG_HOME=$tmp/xdg bash "$gen" "$tmp/x" >/dev/null
for fx in app lib; do
  h1=$(git -C "$tmp/a/$fx" rev-parse HEAD)
  h2=$(git -C "$tmp/b/$fx" rev-parse HEAD)
  hx=$(git -C "$tmp/x/$fx" rev-parse HEAD)
  [ "$h1" = "$h2" ] && ok "$fx: HEAD igual em duas gerações" || bad "$fx: HEAD difere ($h1 × $h2)"
  [ "$h1" = "$hx" ] && ok "$fx: ignore global não muda o HEAD" || bad "$fx: HEAD com ignore global difere ($h1 × $hx)"
done

# 5. --scaffold
for fx in app lib; do
  mkdir "$tmp/s-$fx"
  s_out=$(cd "$tmp/s-$fx" && bash "$gen" --scaffold "$fx")
  hs=$(git -C "$tmp/s-$fx" rev-parse HEAD)
  [ -z "$s_out" ] && ok "$fx: scaffold sem stdout" || bad "$fx: scaffold imprimiu '$s_out'"
  [ ! -e "$tmp/s-$fx/gabarito.json" ] || bad "$fx: scaffold gravou gabarito"
  [ "$hs" = "$(git -C "$tmp/a/$fx" rev-parse HEAD)" ] && ok "$fx: scaffold com o mesmo HEAD" || bad "$fx: scaffold com HEAD diferente"
done

# 6. setas e lib pura
n_app=$(jq '.app.setas | length' "$gab")
n_lib=$(jq '.lib.setas | length' "$gab")
{ [ "$n_app" -ge 3 ] && [ "$n_app" -le 5 ]; } && ok "app: $n_app setas" || bad "app: $n_app setas (esperado 3 a 5)"
[ "$n_lib" -eq 0 ] && ok "lib: 0 setas" || bad "lib: $n_lib setas"
lib_files=$(git -C "$tmp/a/lib" ls-files)
[ -n "$lib_files" ] || bad "lib: ls-files vazio"
extra=$(printf '%s\n' "$lib_files" | grep -Ei '(^|/)(Dockerfile[^/]*|docker-compose[^/]*|[^/]*\.ya?ml)$|^\.github/' || true)
[ -z "$extra" ] && ok "lib: sem Dockerfile/compose/workflow" || bad "lib: tem $extra"

# 7. nada de fixture rastreado no repo fora de scripts/testdata/ (compara blobs, não nomes)
blobs=$tmp/blobs
for fx in app lib; do
  git -C "$tmp/a/$fx" ls-files | while IFS= read -r f; do git -C "$tmp/a/$fx" rev-parse "HEAD:$f"; done
done | sort -u > "$blobs"
[ -s "$blobs" ] || bad "lista de blobs da fixture vazia"
tracked=$(git -C "$root" ls-files -s -- ':!scripts/testdata/')
[ -n "$tracked" ] || bad "ls-files do repo vazio"
leak=$(printf '%s\n' "$tracked" | awk '{print $2}' | sort -u | comm -12 - "$blobs")
[ -z "$leak" ] && ok "nenhum conteúdo de fixture rastreado fora de scripts/testdata/" || bad "conteúdo de fixture rastreado no repo: $leak"

# 8. entradas inválidas saem com USO (exit 2) sem efeito colateral
uso() { # uso <descrição> <dir> <args…>: roda gen.sh em <dir> e exige exit 2
  local desc=$1 dir=$2 rc=0; shift 2
  (cd "$dir" && bash "$gen" "$@" >/dev/null 2>&1) || rc=$?
  [ "$rc" -eq 2 ] && ok "$desc recusado com USO (exit 2)" || bad "$desc: exit $rc (esperado 2)"
}
mkdir "$tmp/full" && : > "$tmp/full/x"
uso "saída não vazia" "$tmp" "$tmp/full"
uso "scaffold em cwd não vazio" "$tmp/full" --scaffold app
[ ! -e "$tmp/full/.git" ] || bad "scaffold recusado deixou .git em cwd não vazio"
uso "argumento vazio" "$tmp" ""
uso "flag desconhecida" "$tmp" --sbobra
[ ! -e "$tmp/--sbobra" ] || bad "flag desconhecida criou diretório"

# 9. GIT_DIR do chamador (hook de git) não desvia o commit da fixture
mkdir "$tmp/host" && git -C "$tmp/host" init -q
host_before=$(git -C "$tmp/host" rev-parse -q --verify HEAD || true)
GIT_DIR="$tmp/host/.git" bash "$gen" "$tmp/c" >/dev/null
host_after=$(git -C "$tmp/host" rev-parse -q --verify HEAD || true)
[ "$host_before" = "$host_after" ] && ok "GIT_DIR do chamador intocado" || bad "fixture commitada no repo do chamador"
[ "$(git -C "$tmp/c/app" rev-parse HEAD)" = "$(git -C "$tmp/a/app" rev-parse HEAD)" ] && ok "fixture com GIT_DIR herdado tem o mesmo HEAD" || bad "fixture com GIT_DIR herdado difere"

# 10. #207: o caminho determinístico do `/blueprint --sim` na app. O agente de cada camada fica no prompt
# (o fan-out e o teto de leituras não têm script); aqui as respostas são as listas do testdata, e os
# tokens do render dão o resumo do passo 7.
bp=$root/skills/blueprint/scripts
sim=$tmp/sim
cp -R "$tmp/a/app" "$sim"
c_out=$(bash "$bp/collect.sh" "$sim") && case "$c_out" in OK\ *) ok "sim: coleta OK" ;; *) bad "sim: coleta '$c_out'" ;; esac
bash "$bp/entradas.sh" "$sim" > "$tmp/cand.json" && jq -e '[.entradas[] | select(.candidato)] | length > 0' "$tmp/cand.json" >/dev/null \
  && ok "sim: candidatos da camada lógica" || bad "sim: entradas.sh sem candidato"
jq --slurpfile e "$bp/testdata/lista-er-app.json" '{folhas: [., $e[0]]}' "$bp/testdata/lista-app.json" > "$tmp/l-runtime.json"
inf=0; parc=0; toks=""
for cam in runtime assembly flows; do
  case "$cam" in
    runtime) l=$tmp/l-runtime.json ;;
    assembly) l=$bp/testdata/lista-assembly-app.json ;;
    flows) l=$bp/testdata/lista-flows-app.json ;;
  esac
  rc=0; t=$(bash "$bp/render.sh" "$sim" "$l") || rc=$?
  if [ "$rc" -eq 0 ] && [[ "$t" =~ ^OK\ docs/architecture/$cam\.md\ inferidos=([0-9]+)\ movidas=[0-9]+\ parciais=([0-9]+)$ ]]; then
    inf=$((inf + BASH_REMATCH[1])); parc=$((parc + BASH_REMATCH[2])); toks=$toks${toks:+,}$cam
  else bad "sim: render $cam '$t' (exit $rc)"; fi
done
[ "$toks" = runtime,assembly,flows ] && ok "sim: as 3 camadas com o token OK" || bad "sim: camadas com OK '$toks'"
# Folhas de cada camada = blocos mermaid: peças + ER, módulos + build/deploy, índice + 3 fluxos.
folhas=$(for cam in runtime assembly flows; do printf '%s=%s\n' "$cam" "$(grep -c '^```mermaid$' "$sim/docs/architecture/$cam.md" 2>/dev/null || true)"; done | paste -sd, -)
[ "$folhas" = "runtime=2,assembly=2,flows=4" ] && ok "sim: folhas por camada ($folhas)" || bad "sim: folhas '$folhas'"
[ "$parc" -eq 0 ] && ok "sim: resumo com parciais=0" || bad "sim: parciais=$parc"
[ "$inf" -gt 0 ] && [ "$inf" -eq "$(cat "$sim"/docs/architecture/{runtime,assembly,flows}.md | grep -c '^| [A-Za-z0-9_]* | inferido |' || true)" ] \
  && ok "sim: inferidos do resumo ($inf) = as linhas inferido das tabelas" || bad "sim: inferidos=$inf não bate com as tabelas"
# Runtime com a 1ª folha marcada parcial, numa cópia: o token conta parciais=1 e a marca sai no arquivo.
simp=$tmp/sim-parcial
cp -R "$tmp/a/app" "$simp"
bash "$bp/collect.sh" "$simp" >/dev/null
jq '.folhas[0].folha |= (.parcial = true | .fora = ["x/y"])' "$tmp/l-runtime.json" > "$tmp/l-runtime-parcial.json"
rc=0; t=$(bash "$bp/render.sh" "$simp" "$tmp/l-runtime-parcial.json") || rc=$?
[ "$rc" -eq 0 ] && [[ "$t" =~ ^OK\ docs/architecture/runtime\.md\ inferidos=[0-9]+\ movidas=[0-9]+\ parciais=1$ ]] \
  && grep -qxF -- '- `x/y`' "$simp/docs/architecture/runtime.md" \
  && ok "sim: runtime com folha parcial dá parciais=1 e lista o que ficou de fora" || bad "sim: runtime parcial '$t' (exit $rc)"

exit "$fail"
