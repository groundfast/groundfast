#!/usr/bin/env bash
# Testa os scripts determinísticos do blueprint (collect, check, render, verify, entradas e polish), sem LLM, sobre as fixtures de scripts/testdata/blueprint/gen.sh.
set -euo pipefail

# Hook de git herdado (GIT_DIR) desviaria os commits das cópias de fixture.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../../.." && pwd -P)
gen=$root/scripts/testdata/blueprint/gen.sh
collect=$here/collect.sh
check=$here/check.sh
render=$here/render.sh
pf=$here/preflight.sh
lista_app=$here/testdata/lista-app.json
golden=$here/testdata/runtime-app.md
lista_asm=$here/testdata/lista-assembly-app.json
reservados=$here/reservados.txt
golden_asm=$here/testdata/assembly-app.md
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
eq()  { # eq <descrição> <obtido> <esperado>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (obtido '$2', esperado '$3')"; fi
}

bash "$gen" "$tmp/fx" >/dev/null
fxapp=$tmp/fx/app
fxlib=$tmp/fx/lib

# mkapp <nome>: cópia da fixture app (repo git) com uma peça extra não versionada: notes/edge.txt
# (pipe e crase na mesma linha, para a tabela). Imprime o caminho.
mkapp() {
  cp -R "$fxapp" "$tmp/$1"
  mkdir -p "$tmp/$1/notes"
  printf '%s\n' 'if (a || b) { return `x`; }' > "$tmp/$1/notes/edge.txt"
  commit_all "$tmp/$1" edge
  printf '%s\n' "$tmp/$1"
}
# commit_all <dir> <msg>: commita tudo que está na árvore da cópia.
commit_all() {
  git -C "$1" add -A
  git -C "$1" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m "$2"
}
# prepend <arquivo> <linha>: insere uma linha no topo.
prepend() { { printf '%s\n' "$2"; cat "$1"; } > "$1.new"; mv "$1.new" "$1"; }
# mk1 <arquivo> <linha> <trecho>: lista mínima, um nó observado com uma evidência.
mk1() {
  jq -n --arg a "$1" --argjson l "$2" --arg t "$3" '
    {folha: {camada: "runtime", assunto: "t", tipo: "flowchart", parcial: false, fora: []},
     nos: [{id: "n", rotulo: "N", fronteira: "processo", status: "observado",
            evidencias: [{arquivo: $a, linha: $l, trecho: $t}]}], setas: []}'
}
# runc/runr copiam a lista para um arquivo regular (process substitution só se lê uma vez).
runc() { cat "$2" > "$tmp/cur.json"; rc=0; out=$(bash "$check" "$1" "$tmp/cur.json" 2>&1) || rc=$?; }
runr() { cat "$2" > "$tmp/cur.json"; rc=0; out=$(bash "$render" "$1" "$tmp/cur.json" 2>&1) || rc=$?; }
ev() { jq -r "$1" <<<"$out"; } # consulta sobre o JSON do check em $out

# ============================ collect ==========================================================
cp -R "$fxapp" "$tmp/capp"; cp -R "$fxlib" "$tmp/clib"
capp=$tmp/capp
# Arquivo versionado dentro de docs/architecture/ (nome que parece manifest): fora do inventário.
mkdir -p "$capp/docs/architecture"
printf '{\n  "name": "intruso2"\n}\n' > "$capp/docs/architecture/package.json"
commit_all "$capp" arch
rc=0; out=$(bash "$collect" "$capp") || rc=$?
inv=$capp/docs/architecture/inventory.json
eq "collect app: exit 0" "$rc" 0
[[ "$out" =~ ^OK\ docs/architecture/inventory\.json\ pecas=[0-9]+$ ]] && ok "collect app: token OK com pecas" || bad "collect app: saída '$out'"
[ -f "$inv" ] && ok "collect app: inventory.json existe" || bad "collect app: sem inventory.json"
eq "collect app: versao" "$(jq -r '.versao' "$inv")" 1
eq "collect app: pecas do token = pecas do JSON" "$out" "OK docs/architecture/inventory.json pecas=$(jq '.pecas | length' "$inv")"
eq "collect app: serviços do compose com a linha do nome" \
  "$(jq -r '[.compose[] | "\(.servico):\(.linha)"] | sort | join(",")' "$inv")" "api:2,postgres:11,redis:9,worker:6"
eq "collect app: image e build do compose" \
  "$(jq -r '[.compose[] | "\(.servico)=\(.image.valor // "-")/\(.build.valor // "-")"] | sort | join(",")' "$inv")" \
  "api=-/.,postgres=postgres:16/-,redis=redis:7/-,worker=-/./worker"
eq "collect app: Dockerfile com CMD na linha 5" \
  "$(jq -r '.dockerfiles[] | select(.arquivo == "Dockerfile") | .cmd.linha' "$inv")" 5
eq "collect app: worker/Dockerfile com CMD na linha 5" \
  "$(jq -r '.dockerfiles[] | select(.arquivo == "worker/Dockerfile") | .cmd.linha' "$inv")" 5
eq "collect app: FROM do Dockerfile na linha 1" \
  "$(jq -r '.dockerfiles[] | select(.arquivo == "Dockerfile") | .from[0] | "\(.linha) \(.imagem)"' "$inv")" "1 oven/bun:1"
eq "collect app: job deploy do workflow" \
  "$(jq -r '[.ci[] | select(.job == "deploy") | .arquivo] | join(",")' "$inv")" ".github/workflows/deploy.yml"
eq "collect app: nomes do env" "$(jq -r '[.env[] | "\(.arquivo):\(.linha):\(.nome)"] | join(",")' "$inv")" \
  "env.example:1:REDIS_URL,env.example:2:DATABASE_URL"
grep -qF 'postgres://app:app' "$inv" && bad "collect app: valor do env vazou (postgres://app:app)" || ok "collect app: sem postgres://app:app"
grep -qF 'redis://redis' "$inv" && bad "collect app: valor do env vazou (redis://redis)" || ok "collect app: sem redis://redis"
eq "collect app: manifests" "$(jq -r '[.manifests[] | "\(.arquivo)=\(.nome // "-")"] | join(",")' "$inv")" \
  "package.json=orders-monorepo,packages/api/package.json=@orders/api,packages/shared/package.json=@orders/shared,worker/requirements.txt=-"
eq "collect app: linha do name no package.json" "$(jq -r '.manifests[] | select(.arquivo == "packages/api/package.json") | .linha' "$inv")" 2
eq "collect app: sha curto de HEAD" "$(jq -r '.sha' "$inv")" "$(git -C "$capp" rev-parse --short HEAD)"
grep -qF intruso2 "$inv" && bad "collect app: docs/architecture/package.json versionado entrou" || ok "collect app: docs/architecture/ versionado fica de fora"
eq "collect app: preflight ignora docs/architecture/ também" "$(cd "$capp" && bash "$pf" | grep '^Manifests:')" "Manifests: package.json=3 requirements.txt=1"
eq "collect app: peças derivadas" "$(jq -r '[.pecas[] | .id] | join(",")' "$inv")" \
  "api,worker,redis,postgres,Dockerfile,worker_Dockerfile,orders_monorepo,orders_api,orders_shared"
cp "$inv" "$tmp/inv1.json"
rm -f "$inv"
bash "$collect" "$capp" >/dev/null
cmp -s "$tmp/inv1.json" "$inv" && ok "collect app: duas coletas dão o JSON idêntico" || bad "collect app: JSON difere entre coletas"
bash "$collect" "$capp" >/dev/null
cmp -s "$tmp/inv1.json" "$inv" && ok "collect app: recoletar com inventory.json existente não muda nada" || bad "collect app: o inventory.json antigo entrou na coleta"
[ -z "$(find "$capp/docs/architecture" -mindepth 1 -maxdepth 1 ! -name inventory.json ! -name package.json)" ] && ok "collect app: sem sobra no destino" || bad "collect app: sobra no destino"

rc=0; out=$(bash "$collect" "$tmp/clib") || rc=$?
linv=$tmp/clib/docs/architecture/inventory.json
eq "collect lib: exit 0" "$rc" 0
eq "collect lib: compose, dockerfiles, deploy e ci vazios" \
  "$(jq -r '[.compose, .dockerfiles, .deploy, .ci] | map(length) | join(",")' "$linv")" "0,0,0,0"
# Paridade: o preflight conta os mesmos manifests que o collect lista.
psum() { (cd "$1" && bash "$pf" | grep '^Manifests:' | tr ' ' '\n' | awk -F= 'NF == 2 { s += $2 } END { print s + 0 }'); }
eq "paridade app: soma do preflight = manifests do inventory" "$(psum "$capp")" "$(jq '.manifests | length' "$inv")"
eq "paridade lib: soma do preflight = manifests do inventory" "$(psum "$tmp/clib")" "$(jq '.manifests | length' "$linv")"
eq "collect lib: manifest slugify-lite" "$(jq -r '[.manifests[] | .nome] | join(",")' "$linv")" "slugify-lite"

# Extras versionados: Cargo, pyproject, go.mod, Procfile, compose com 4 espaços, node_modules,
# segredo, nome repetido, Dockerfile com dois CMD, arquivo não versionado.
x=$(mkapp xtra)
rm -rf "$x/notes"
mkdir -p "$x/svc" "$x/node_modules/dep" "$x/deploy" "$x/other"
printf '[workspace]\nmembers = []\n\n[package]\nname = "crab" # nota\nversion = "0.1.0"\n' > "$x/svc/Cargo.toml"
printf '[build-system]\nrequires = []\n\n[project]\nname = "py-thing"\n' > "$x/svc/pyproject.toml"
printf '// nota\nmodule example.com/gomod\n\ngo 1.22\n' > "$x/svc/go.mod"
printf 'web: bun run start\n# comentario\nrelease: API_KEY=sk-ant-abcdef123456789xyz bun run migrate\nworker: DB_PASS=hunter2 node s.js --api-secret s3cr3t\n' > "$x/Procfile"
printf '{\n  "name": "intruso"\n}\n' > "$x/node_modules/dep/package.json"
printf '{\n  "name": "@orders/api"\n}\n' > "$x/other/package.json"
printf 'services:\n    web:\n        image: nginx:1\n        build:\n            context: ./web\n    cache:\n        image: "redis:7" # comentario\n    db:\n        image: user:pa55w0rd@registry.example.com/db\nvolumes:\n    data: {}\n' > "$x/deploy/compose.yaml"
printf '{}\n' > "$x/railway.json"
: > "$x/bun.lock"
printf 'pipeline {}\n' > "$x/Jenkinsfile"
printf 'FROM node:22 AS build\nFROM --platform=linux/amd64 gcr.io/distroless/nodejs22 AS final\nCMD ["a"]\nCMD ["b", "--password", "hunter2pw"]\n' > "$x/svc/Dockerfile"
mkdir -p "$x/other2"; printf 'FROM tok3n:t0p53cr3t@reg.example.com/base:1\n' > "$x/other2/Dockerfile"
mkdir -p "$x/other3"; printf 'FROM ubuntu@sha256:0123abcd\n' > "$x/other3/Dockerfile"
commit_all "$x" extras
printf 'FROM scratch\n' > "$x/Dockerfile.untracked"
bash "$collect" "$x" >/dev/null
xi=$x/docs/architecture/inventory.json
eq "collect extras: Cargo [package] name" "$(jq -r '.manifests[] | select(.arquivo == "svc/Cargo.toml") | "\(.linha):\(.nome)"' "$xi")" "5:crab"
eq "collect extras: pyproject [project] name" "$(jq -r '.manifests[] | select(.arquivo == "svc/pyproject.toml") | "\(.linha):\(.nome)"' "$xi")" "5:py-thing"
eq "collect extras: go.mod module" "$(jq -r '.manifests[] | select(.arquivo == "svc/go.mod") | "\(.linha):\(.nome)"' "$xi")" "2:example.com/gomod"
eq "collect extras: Procfile só com processo e linha" "$(jq -c '.procfile | map(keys) | unique' "$xi")" '[["arquivo","linha","processo"]]'
eq "collect extras: Procfile" "$(jq -r '[.procfile[] | "\(.linha):\(.processo)"] | join(",")' "$xi")" "1:web,3:release,4:worker"
for sec in hunter2 s3cr3t hunter2pw pa55w0rd tok3n t0p53cr3t; do
  grep -qF "$sec" "$xi" && bad "collect extras: '$sec' vazou para o inventory.json" || ok "collect extras: '$sec' fora do inventory.json"
done
eq "collect extras: compose com 4 espaços e build em bloco" \
  "$(jq -r '.compose[] | select(.arquivo == "deploy/compose.yaml") | "\(.servico):\(.linha):\(.image.valor // "-"):\(.build.valor // "-")"' "$xi" | paste -sd, -)" \
  "web:2:nginx:1:./web,cache:6:redis:7:-,db:8:registry.example.com/db:-"
eq "collect extras: Dockerfile com dois FROM e dois CMD guarda o último CMD" \
  "$(jq -r '.dockerfiles[] | select(.arquivo == "svc/Dockerfile") | "\([.from[].linha] | join("+")):\(.cmd.linha)"' "$xi")" "1+2:4"
eq "collect extras: FROM guarda só a imagem (sem flags nem AS)" \
  "$(jq -r '.dockerfiles[] | select(.arquivo == "svc/Dockerfile") | [.from[].imagem] | join(",")' "$xi")" "node:22,gcr.io/distroless/nodejs22"
eq "collect extras: FROM sem userinfo" "$(jq -r '.dockerfiles[] | select(.arquivo == "other2/Dockerfile") | .from[0].imagem' "$xi")" "reg.example.com/base:1"
eq "collect extras: digest @sha256 da imagem não é userinfo" "$(jq -r '.dockerfiles[] | select(.arquivo == "other3/Dockerfile") | .from[0].imagem' "$xi")" "ubuntu@sha256:0123abcd"
eq "collect extras: cmd guarda só a linha" "$(jq -c '.dockerfiles[] | select(.arquivo == "svc/Dockerfile") | .cmd' "$xi")" '{"linha":4}'
eq "collect extras: lockfile" "$(jq -r '[.lockfiles[] | .arquivo] | join(",")' "$xi")" "bun.lock"
eq "collect extras: Jenkinsfile é um registro de CI sem job" "$(jq -r '[.ci[] | select(.arquivo == "Jenkinsfile") | "\(.linha):\(.job)"] | join(",")' "$xi")" "1:null"
eq "collect extras: deploy railway" "$(jq -r '[.deploy[] | .tipo] | join(",")' "$xi")" "railway"
grep -qF intruso "$xi" && bad "collect extras: node_modules/ entrou" || ok "collect extras: node_modules/ fica de fora"
grep -qF Dockerfile.untracked "$xi" && bad "collect extras: arquivo não versionado entrou" || ok "collect extras: só arquivo versionado"
grep -qF abcdef123456789xyz "$xi" && bad "collect extras: segredo do Procfile vazou" || ok "collect extras: segredo do Procfile mascarado"

eq "collect extras: colisão de id vira _2" "$(jq -r '[.pecas[] | select(.arquivo | endswith("package.json")) | .id] | join(",")' "$xi")" \
  "orders_api,orders_monorepo,orders_api_2,orders_shared"

# Colisão de id: api_2 (compose), api (compose) e api (Procfile) ficam únicos.
col=$tmp/col; mkdir "$col"; git -C "$col" init -q -b main
printf 'services:\n  api_2:\n    image: a\n  api:\n    image: b\n' > "$col/docker-compose.yml"
printf 'api: node a.js\n' > "$col/Procfile"
commit_all "$col" col
bash "$collect" "$col" >/dev/null
eq "collect: ids de peça únicos mesmo com api_2 já ocupado" "$(jq -r '[.pecas[].id] | join(",")' "$col/docs/architecture/inventory.json")" "api_2,api,api_3"

# Falha de leitura: PULADO leitura-falhou (root lê tudo, então a CI pula)
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: leitura-falhou (root lê qualquer arquivo)"
else
  lf=$(mkapp lfail1); printf 'module x\n' > "$lf/go.mod"; commit_all "$lf" gomod; chmod 000 "$lf/go.mod"
  rc=0; out=$(bash "$collect" "$lf") || rc=$?
  eq "collect: go.mod ilegível → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou go.mod/3"
  [ ! -e "$lf/docs" ] && ok "collect: leitura falha sem escrever" || bad "collect: escreveu apesar da leitura falha"
  lf=$(mkapp lfail2); chmod 000 "$lf/Dockerfile"
  rc=0; out=$(bash "$collect" "$lf") || rc=$?
  eq "collect: Dockerfile ilegível → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou Dockerfile/3"
fi

# ---- rodada 3: falhas que antes passavam caladas -------------------------------------------
# git ls-files que falha (índice corrompido): PULADO git-falhou e o inventory.json anterior fica.
gf=$(mkapp gfail); bash "$collect" "$gf" >/dev/null
cp "$gf/docs/architecture/inventory.json" "$tmp/gf.before"
printf x > "$gf/.git/index"
rc=0; out=$(bash "$collect" "$gf") || rc=$?
eq "collect: índice corrompido → PULADO git-falhou" "$out/$rc" "PULADO git-falhou/3"
cmp -s "$tmp/gf.before" "$gf/docs/architecture/inventory.json" && ok "collect: git-falhou deixa o inventory.json anterior intacto" || bad "collect: git-falhou mexeu no inventory.json"

# manifest sem JSON: PULADO manifest-invalido; sem "name" é legítimo (nome null).
mi=$(mkapp mfail); printf '{ nao json\n' > "$mi/package.json"; commit_all "$mi" badjson
rc=0; out=$(bash "$collect" "$mi") || rc=$?
eq "collect: package.json inválido → PULADO manifest-invalido" "$out/$rc" "PULADO manifest-invalido package.json/3"
[ ! -e "$mi/docs/architecture/inventory.json" ] && ok "collect: manifest inválido sem escrever" || bad "collect: escreveu apesar do manifest inválido"
printf '[1]\n' > "$mi/package.json"; commit_all "$mi" arrayjson
rc=0; out=$(bash "$collect" "$mi") || rc=$?
eq "collect: package.json que não é objeto → PULADO manifest-invalido" "$out/$rc" "PULADO manifest-invalido package.json/3"
printf '{ "x": \n' > "$mi/package.json"; printf '{"name":"acme/web"}\n' > "$mi/composer.json"; commit_all "$mi" badjson2
rc=0; out=$(bash "$collect" "$mi") || rc=$?
eq "collect: o composer.json válido não salva o package.json inválido" "$out/$rc" "PULADO manifest-invalido package.json/3"
printf '{"x":1}\n' > "$mi/package.json"; printf '{ nao\n' > "$mi/composer.json"; commit_all "$mi" badjson3
rc=0; out=$(bash "$collect" "$mi") || rc=$?
eq "collect: composer.json inválido → PULADO manifest-invalido" "$out/$rc" "PULADO manifest-invalido composer.json/3"
printf '{"version":"1"}\n' > "$mi/composer.json"; commit_all "$mi" noname
rc=0; out=$(bash "$collect" "$mi") || rc=$?
eq "collect: manifest sem name é legítimo (exit 0)" "$rc" 0
eq "collect: manifest sem name → nome null" "$(jq -c '[.manifests[] | select(.arquivo == "package.json" or .arquivo == "composer.json") | .nome]' "$mi/docs/architecture/inventory.json")" "[null,null]"

# arquivo versionado apagado da árvore (sem commit) segue ignorado; sem permissão de busca, não.
dl=$(mkapp delet); rm "$dl/worker/main.py"
rc=0; out=$(bash "$collect" "$dl") || rc=$?
eq "collect: arquivo versionado apagado da árvore é ignorado (exit 0)" "$rc" 0
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: collect leitura-falhou por diretório e escrita-falhou (root ignora permissão)"
else
  lf=$(mkapp lfail3); mkdir -p "$lf/priv/fundo"; printf 'oi\n' > "$lf/priv/fundo/leia.txt"; commit_all "$lf" priv
  chmod 000 "$lf/priv"
  rc=0; out=$(bash "$collect" "$lf") || rc=$?
  chmod 755 "$lf/priv"
  eq "collect: arquivo versionado em diretório sem permissão → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou priv/fundo/leia.txt/3"
  [ ! -e "$lf/docs/architecture/inventory.json" ] && ok "collect: leitura-falhou por diretório sem escrever" || bad "collect: escreveu apesar do diretório ilegível"
  ew=$(mkapp ewrite); bash "$collect" "$ew" >/dev/null
  cp "$ew/docs/architecture/inventory.json" "$tmp/ew.before"
  chmod 555 "$ew/docs/architecture"
  rc=0; out=$(bash "$collect" "$ew") || rc=$?
  chmod 755 "$ew/docs/architecture"
  eq "collect: destino sem permissão de escrita → PULADO escrita-falhou" "$out/$rc" "PULADO escrita-falhou/3"
  cmp -s "$tmp/ew.before" "$ew/docs/architecture/inventory.json" && ok "collect: escrita-falhou deixa o inventory.json anterior" || bad "collect: escrita-falhou mexeu no inventory.json"
fi

# jq quebrado (stub no PATH): sanity no início; e erro inesperado depois sai com token.
realjq=$(command -v jq)
mkdir -p "$tmp/jqbroken" "$tmp/jqlate" "$tmp/jqrend" "$tmp/jqsub"
printf '#!/bin/sh\nexit 5\n' > "$tmp/jqbroken/jq"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in -s|-L) exit 5 ;; esac; done\nexec %s "$@"\n' "$realjq" > "$tmp/jqlate/jq"
# jqrend falha só onde o render usa (-L); jqsub só dentro de uma substituição de comando do collect.
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in -L) exit 5 ;; esac; done\nexec %s "$@"\n' "$realjq" > "$tmp/jqrend/jq"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in ".pecas | length") exit 5 ;; esac; done\nexec %s "$@"\n' "$realjq" > "$tmp/jqsub/jq"
chmod +x "$tmp/jqbroken/jq" "$tmp/jqlate/jq" "$tmp/jqrend/jq" "$tmp/jqsub/jq"
rc=0; out=$(PATH="$tmp/jqbroken:$PATH" bash "$collect" "$fxlib") || rc=$?
eq "collect: jq quebrado → PULADO jq-quebrado" "$out/$rc" "PULADO jq-quebrado/3"
ej=$(mkapp ejq)
rc=0; out=$(PATH="$tmp/jqlate:$PATH" bash "$collect" "$ej") || rc=$?
eq "collect: falha inesperada do jq depois do início → PULADO erro-interno" "$out/$rc" "PULADO erro-interno/3"
[ ! -e "$ej/docs/architecture/inventory.json" ] && ok "collect: erro-interno sem inventory.json parcial" || bad "collect: erro-interno deixou inventory.json"
rc=0; out=$(PATH="$tmp/jqsub:$PATH" bash "$collect" "$ej") || rc=$?
eq "collect: falha dentro de substituição de comando → um só PULADO erro-interno" "$out/$rc" "PULADO erro-interno/3"

# id de peça sugerido igual a palavra reservada do Mermaid ganha _svc (e a colisão segue valendo).
rv=$tmp/rsv; mkdir "$rv"; git -C "$rv" init -q -b main
printf 'services:\n  end:\n    image: a\n  Default:\n    image: b\n  end_svc:\n    image: c\n  Graph:\n    image: d\n' > "$rv/docker-compose.yml"
printf 'processos: node a.js\nclassDef: node b.js\n' > "$rv/Procfile"
commit_all "$rv" rsv
bash "$collect" "$rv" >/dev/null
eq "collect: id reservado vira _svc (case-insensitive), sem colidir com end_svc" \
  "$(jq -r '[.pecas[].id] | join(",")' "$rv/docs/architecture/inventory.json")" "end_svc,Default_svc,end_svc_2,Graph_svc,processos_svc,classDef_svc"

# a lista inteira de palavras reservadas (a mesma do check.sh), uma peça por palavra.
rl=$tmp/rsvall; mkdir "$rl"; git -C "$rl" init -q -b main
{ printf 'services:\n'
  while IFS= read -r w; do printf '  %s:\n    image: a\n' "$w"; done < "$reservados"
} > "$rl/docker-compose.yml"
commit_all "$rl" rsvall
bash "$collect" "$rl" >/dev/null
nres=$(grep -c . "$reservados")
eq "collect: as $nres palavras de reservados.txt viram _svc, uma peça cada" \
  "$(jq -r '[.pecas[].id] | map(select(endswith("_svc"))) | length' "$rl/docs/architecture/inventory.json")/$(jq '.pecas | length' "$rl/docs/architecture/inventory.json")" "$nres/$nres"

# ramos da coleta que nenhum teste pisava.
br=$tmp/br; mkdir -p "$br/vendor" "$br/x/vendor" "$br/.github/workflows/sub" "$br/.circleci" "$br/svc2" "$br/min" "$br/poet" "$br/php"
git -C "$br" init -q -b main
printf 'FROM vend1:1\nCMD ["a"]\n' > "$br/vendor/Dockerfile"
printf '{\n  "name": "vend2"\n}\n' > "$br/x/vendor/package.json"
printf 'on: push\njobs:\n  sub:\n    runs-on: x\n' > "$br/.github/workflows/sub/x.yml"
printf 'on: push\njobs:\n  top:\n    runs-on: x\n' > "$br/.github/workflows/ci.yaml"
printf 'stages: []\n' > "$br/.gitlab-ci.yml"
printf 'version: 2.1\n' > "$br/.circleci/config.yml"
printf '# comentario\nexport FOO=1\n  BAR = 2\nnao_e_var\n' > "$br/.env.example"
printf 'SAMPLE_ONE=x\n' > "$br/.env.sample"
printf 'EX_ONE=x\n# EX_TWO=y\n' > "$br/example.env"
printf 'app = "a"\n' > "$br/fly.toml"
printf '{}\n' > "$br/vercel.json"
printf '[build]\n' > "$br/netlify.toml"
printf 'services: []\n' > "$br/render.yaml"
printf 'runtime: nodejs\n' > "$br/app.yaml"
printf '[build]\n' > "$br/railway.toml"
printf '{"name":"minificado"}\n' > "$br/min/package.json"
printf '{"name":"acme/web"}\n' > "$br/php/composer.json"
printf '[tool.poetry]\nname = "poetica"\n' > "$br/poet/pyproject.toml"
commit_all "$br" ramos
bash "$collect" "$br" >/dev/null
bi=$br/docs/architecture/inventory.json
grep -qE 'vend1|vend2' "$bi" && bad "collect ramos: vendor/ e x/vendor/ entraram" || ok "collect ramos: vendor/ e x/vendor/ ficam de fora"
eq "collect ramos: workflow em subpasta não vira job, o da raiz da pasta sim" "$(jq -r '[.ci[] | select(.job != null) | "\(.arquivo):\(.job)"] | join(",")' "$bi")" ".github/workflows/ci.yaml:top"
eq "collect ramos: .gitlab-ci.yml e .circleci/config.yml são um registro sem job" \
  "$(jq -r '[.ci[] | select(.job == null) | "\(.arquivo):\(.linha)"] | join(",")' "$bi")" ".circleci/config.yml:1,.gitlab-ci.yml:1"
eq "collect ramos: nomes de env dos três arquivos (export, espaço, sem comentário)" \
  "$(jq -r '[.env[] | "\(.arquivo):\(.linha):\(.nome)"] | join(",")' "$bi")" ".env.example:2:FOO,.env.example:3:BAR,.env.sample:1:SAMPLE_ONE,example.env:1:EX_ONE"
eq "collect ramos: tipos de deploy" "$(jq -r '[.deploy[] | "\(.arquivo)=\(.tipo)"] | join(",")' "$bi")" \
  "app.yaml=appengine,fly.toml=fly,netlify.toml=netlify,railway.toml=railway,render.yaml=render,vercel.json=vercel"
eq "collect ramos: composer.json, [tool.poetry] e package.json minificado (name sem linha própria → linha 1)" \
  "$(jq -r '[.manifests[] | "\(.arquivo)=\(.nome):\(.linha)"] | join(",")' "$bi")" "min/package.json=minificado:1,php/composer.json=acme/web:1,poet/pyproject.toml=poetica:2"

# symlink versionado nunca entra, nem Dockerfile nem compose.
sl=$tmp/sl; mkdir -p "$sl/svc2"; git -C "$sl" init -q -b main
printf 'FROM leak:1\nCMD ["x"]\n' > "$tmp/fora.Dockerfile"
printf 'services:\n  leakysvc:\n    image: leak:2\n' > "$tmp/fora-compose.yml"
ln -s "$tmp/fora.Dockerfile" "$sl/svc2/Dockerfile"; ln -s "$tmp/fora-compose.yml" "$sl/docker-compose.yml"
commit_all "$sl" symlinks
bash "$collect" "$sl" >/dev/null
eq "collect: symlink versionado (Dockerfile e compose) não entra no inventário" \
  "$(jq -c '[.dockerfiles, .compose, .pecas] | map(length)' "$sl/docs/architecture/inventory.json")" "[0,0,0]"
grep -qF leak "$sl/docs/architecture/inventory.json" && bad "collect: conteúdo de symlink vazou" || ok "collect: nada do alvo do symlink no inventário"

# corte em 200 depois da máscara: o segredo que cruza a posição 200 não deixa pedaço.
cut=$tmp/cut; mkdir "$cut"; git -C "$cut" init -q -b main
big=$(head -c 190 /dev/zero | tr '\0' a)
printf 'services:\n  big:\n    image: reg.example.com/%s:ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ\n' "$big" > "$cut/docker-compose.yml"
printf 'FROM reg.example.com/%s:ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ\n' "$big" > "$cut/Dockerfile"
commit_all "$cut" cut
bash "$collect" "$cut" >/dev/null
ci_=$cut/docs/architecture/inventory.json
eq "collect corte: image do compose com 200 caracteres" "$(jq -r '.compose[0].image.valor | length' "$ci_")" 200
eq "collect corte: FROM com 200 caracteres" "$(jq -r '.dockerfiles[0].from[0].imagem | length' "$ci_")" 200
grep -qE 'ghs_|ABCDEF' "$ci_" && bad "collect corte: pedaço do segredo no inventário" || ok "collect corte: nada do segredo no inventário"

# ---- #204: cortes por fronteira declarada, reserva por pasta e --path ----------------------------
# cortes_de <raiz>: "pasta=origem:arquivo:linha:nome" por corte, em ordem, separados por vírgula.
cortes_de() { jq -r '[.cortes[] | "\(.pasta)=\(.origem):\(.arquivo // "-"):\(.linha // "-"):\(.nome)"] | join(",")' "$1/docs/architecture/inventory.json"; }
# mkrepo <nome>: repo git vazio; imprime o caminho. commit_all grava o que a seguir for escrito.
mkrepo() { mkdir -p "$tmp/$1"; git -C "$tmp/$1" init -q -b main; printf '%s\n' "$tmp/$1"; }

eq "collect app: cortes (2 pacotes do workspace e o serviço do Compose com build de subpasta)" "$(cortes_de "$capp")" \
  "packages/api=workspaces:packages/api/package.json:2:@orders/api,packages/shared=workspaces:packages/shared/package.json:2:@orders/shared,worker=compose:docker-compose.yml:6:worker"
eq "collect app: sem --path, path null" "$(jq -r '.path' "$inv")" null

# workspaces do package.json em forma de objeto, `**` atravessa pastas, `*` vale um segmento, `!` exclui.
nw=$(mkrepo nws); mkdir -p "$nw"/apps/web "$nw"/apps/deep/x "$nw"/libs/ui/inner "$nw"/libs/old "$nw"/libs/fora
printf '{\n  "name": "r",\n  "workspaces": {"packages": ["apps/**", "./libs/*/", "!libs/old"]}\n}\n' > "$nw/package.json"
for q in apps/web apps/deep/x libs/ui libs/ui/inner libs/old libs/fora; do printf '{\n  "name": "n-%s"\n}\n' "${q//\//-}" > "$nw/$q/package.json"; done
commit_all "$nw" nw; bash "$collect" "$nw" >/dev/null
eq "collect cortes: workspaces objeto, ** , * de um segmento e ! (libs/ui/inner e o root ficam de fora)" "$(cortes_de "$nw")" \
  "apps/deep/x=workspaces:apps/deep/x/package.json:2:n-apps-deep-x,apps/web=workspaces:apps/web/package.json:2:n-apps-web,libs/fora=workspaces:libs/fora/package.json:2:n-libs-fora,libs/ui=workspaces:libs/ui/package.json:2:n-libs-ui"
# package.json sem `workspaces` não declara nada.
nn=$(mkrepo nnows); mkdir -p "$nn/a"; printf '{\n  "name": "r"\n}\n' > "$nn/package.json"; printf '{\n  "name": "a"\n}\n' > "$nn/a/package.json"
printf 'x\n' > "$nn/a/f.txt"; commit_all "$nn" nn; bash "$collect" "$nn" >/dev/null
eq "collect cortes: sem workspaces cai na reserva por pasta" "$(cortes_de "$nn")" "a=pasta:-:-:a"

# go.work: bloco `use ( … )` com comentário e `use` de uma linha; go.mod fora do use não vira corte.
gw=$(mkrepo gw); mkdir -p "$gw"/svc/a "$gw"/svc/b "$gw"/svc/c "$gw"/tools
printf 'go 1.22\n\nuse (\n\t./svc/a // principal\n\t./svc/b\n)\n\nuse ./tools\n' > "$gw/go.work"
for q in svc/a svc/b svc/c tools; do printf 'module example.com/%s\n\ngo 1.22\n' "${q//\//-}" > "$gw/$q/go.mod"; done
commit_all "$gw" gw; bash "$collect" "$gw" >/dev/null
eq "collect cortes: go.work (bloco e linha única; svc/c fora)" "$(cortes_de "$gw")" \
  "svc/a=go.work:svc/a/go.mod:1:example.com/svc-a,svc/b=go.work:svc/b/go.mod:1:example.com/svc-b,tools=go.work:tools/go.mod:1:example.com/tools"

# Cargo: members com glob, `exclude` tira, members de [workspace.dependencies] não conta.
cw=$(mkrepo cw); mkdir -p "$cw"/crates/a "$cw"/crates/b "$cw"/crates/skip "$cw"/tools/cli "$cw"/other/z
printf '[workspace]\nmembers = [\n  "crates/*",\n  "tools/cli", # cli\n]\nexclude = ["crates/skip"]\n\n[workspace.dependencies]\nmembers = ["other/z"]\n' > "$cw/Cargo.toml"
for q in crates/a crates/b crates/skip tools/cli other/z; do printf '[package]\nname = "%s"\n' "${q//\//-}" > "$cw/$q/Cargo.toml"; done
commit_all "$cw" cw; bash "$collect" "$cw" >/dev/null
eq "collect cortes: Cargo members menos exclude" "$(cortes_de "$cw")" \
  "crates/a=cargo:crates/a/Cargo.toml:2:crates-a,crates/b=cargo:crates/b/Cargo.toml:2:crates-b,tools/cli=cargo:tools/cli/Cargo.toml:2:tools-cli"

# Compose: só build de subpasta versionada; `.`, URL, variável e subpasta sem arquivo não contam; a pasta que o
# workspace já cortou fica com a origem do workspace.
cc=$(mkrepo ccomp); mkdir -p "$cc"/web "$cc"/pkg/a
printf '{\n  "name": "r",\n  "workspaces": ["pkg/*"]\n}\n' > "$cc/package.json"
printf '{\n  "name": "a"\n}\n' > "$cc/pkg/a/package.json"
printf 'x\n' > "$cc/web/index.html"
printf 'services:\n  web:\n    build: ./web/\n  a:\n    build:\n      context: pkg/a\n  raiz:\n    build: .\n  git:\n    build: https://example.com/x.git\n  v:\n    build: ${DIR}\n  vazio:\n    build: nada\n' > "$cc/docker-compose.yml"
commit_all "$cc" cc; bash "$collect" "$cc" >/dev/null
eq "collect cortes: Compose com build de subpasta; o workspace vence na mesma pasta" "$(cortes_de "$cc")" \
  "pkg/a=workspaces:pkg/a/package.json:2:a,web=compose:docker-compose.yml:2:web"

# Reserva: pasta de primeiro nível, sem arquivo:linha; ignora ponto, node_modules, vendor e arquivos da raiz.
eq "collect lib: reserva por pasta de primeiro nível" "$(cortes_de "$tmp/clib")" "src=pasta:-:-:src"
rs1=$(mkrepo reserva); mkdir -p "$rs1"/app/sub "$rs1"/docs "$rs1"/.github "$rs1"/node_modules/x "$rs1"/vendor/y
for q in app/sub/f.txt docs/g.md .github/h.yml node_modules/x/i.js vendor/y/j.go raiz.txt; do printf 'x\n' > "$rs1/$q"; done
commit_all "$rs1" reserva; bash "$collect" "$rs1" >/dev/null
eq "collect reserva: app e docs, nada de ponto, node_modules, vendor nem raiz" "$(cortes_de "$rs1")" "app=pasta:-:-:app,docs=pasta:-:-:docs"
rs2=$(mkrepo reserva2); printf 'x\n' > "$rs2/so-raiz.txt"; commit_all "$rs2" r2; bash "$collect" "$rs2" >/dev/null
eq "collect reserva: só arquivos na raiz, nenhum corte" "$(jq -c '.cortes' "$rs2/docs/architecture/inventory.json")" "[]"

# --path: restringe o inventário, mas a declaração do workspace (na raiz) ainda vale.
pa1=$tmp/p-packages; cp -R "$fxapp" "$pa1"
rc=0; out=$(bash "$collect" "$pa1" --path packages) || rc=$?
pinv=$pa1/docs/architecture/inventory.json
eq "collect --path: token OK" "${out%% *}/$rc" "OK/0"
eq "collect --path: path no inventário" "$(jq -r '.path' "$pinv")" packages
eq "collect --path: só manifests dentro do path" "$(jq -r '[.manifests[].arquivo] | join(",")' "$pinv")" "packages/api/package.json,packages/shared/package.json"
eq "collect --path: sem compose, Dockerfile nem CI de fora" "$(jq -c '[.compose, .dockerfiles, .ci, .env]' "$pinv")" "[[],[],[],[]]"
eq "collect --path: cortes dentro do path (o worker do Compose, de fora, sai)" "$(cortes_de "$pa1")" \
  "packages/api=workspaces:packages/api/package.json:2:@orders/api,packages/shared=workspaces:packages/shared/package.json:2:@orders/shared"
cp "$pinv" "$tmp/pinv1.json"
# Outras grafias do mesmo recorte: o inventário velho sai antes, para a comparação ser da coleta nova.
rm -f "$pinv"
rc=0; out=$(bash "$collect" "$pa1" --sobrescrever --path ./packages/) || rc=$?
eq "collect --path ./packages/: OK" "${out%% *}/$rc" "OK/0"
cmp -s "$tmp/pinv1.json" "$pinv" && ok "collect --path: ./packages/ dá o mesmo inventário de packages" || bad "collect --path: ./packages/ difere de packages"
ln -s packages/api "$pa1/alias"   # symlink interno, não versionado
for forma in packages//api packages/./api alias ./packages/api/; do
  rm -f "$pinv"; rc=0; out=$(bash "$collect" "$pa1" --sobrescrever --path "$forma") || rc=$?
  eq "collect --path $forma: recorte canônico packages/api" "${out%% *}/$rc/$(jq -r '.path' "$pinv" 2>/dev/null)" "OK/0/packages/api"
done
rm -f "$pinv"; bash "$collect" "$pa1" --sobrescrever --path . >/dev/null
eq "collect --path .: a raiz inteira, path null" "$(jq -r '.path' "$pinv")/$(jq '.manifests | length' "$pinv")" "null/4"
# o corte igual ao próprio --path vira a reserva por pasta dentro dele
bash "$collect" "$pa1" --sobrescrever --path packages/api >/dev/null
eq "collect --path igual a um corte: reserva por pasta de primeiro nível dentro dele" "$(cortes_de "$pa1")" "packages/api/src=pasta:-:-:src"
bash "$collect" "$pa1" --sobrescrever --path worker >/dev/null
eq "collect --path worker: só o que está dentro dele" "$(jq -r '[.manifests[].arquivo] | join(",")' "$pinv")/$(jq -c '.cortes' "$pinv")" "worker/requirements.txt/[]"
# USO: um token por causa, e nada escrito
pu=$tmp/p-uso; cp -R "$fxapp" "$pu"; mkdir "$pu/nao-versionado"; printf x > "$pu/nao-versionado/f"; mkdir "$tmp/p-fora"; ln -s "$tmp/p-fora" "$pu/elo"
# Cada guarda de path-invalido é provada por uma entrada que o `-d` sozinho aceitaria.
mkdir "$pu/"'a\b' "$pu/c"$'\t't
pbase=$(basename "$pu")
for caso in "/packages|path-invalido" "../$pbase/packages|path-invalido" "..|path-invalido" "packages/..|path-invalido" "packages/../worker|path-invalido" "a\\b|path-invalido" "c"$'\t'"t|path-invalido" "package.json|path-invalido" "nao-existe|path-invalido" "elo|path-fora-da-raiz" "nao-versionado|path-sem-arquivos"; do
  rc=0; out=$(bash "$collect" "$pu" --path "${caso%%|*}") || rc=$?
  eq "collect --path ${caso%%|*}: USO ${caso##*|}" "$out/$rc" "USO ${caso##*|}/2"
done
[ ! -e "$pu/docs" ] && ok "collect --path inválido: nada escrito" || bad "collect --path inválido: escreveu docs/"
rc=0; out=$(bash "$collect" "$pu" --path) || rc=$?
eq "collect: --path sem valor → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$collect" "$pu" --paths packages) || rc=$?
eq "collect: flag desconhecida → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$collect" "$pu" --path packages extra) || rc=$?
eq "collect: --path com argumento extra → USO exit 2" "${out%% *}/$rc" "USO/2"

# package.json inválido fora do --path para a coleta como dentro dele.
pbad=$tmp/p-bad; cp -R "$fxapp" "$pbad"; printf '{ nao eh json\n' > "$pbad/package.json"; commit_all "$pbad" bad
rc=0; out=$(bash "$collect" "$pbad" --path packages) || rc=$?
eq "collect --path: package.json inválido fora do recorte → PULADO manifest-invalido" "$out/$rc" "PULADO manifest-invalido package.json/3"
[ ! -e "$pbad/docs" ] && ok "collect --path: manifest inválido não escreve" || bad "collect --path: manifest inválido escreveu docs/"

# #243: o desenho salvo é de outro recorte → USO recorte-diverge antes de coletar; só --sobrescrever segue.
pg=$tmp/p-guarda; cp -R "$fxapp" "$pg"; pginv=$pg/docs/architecture/inventory.json
mkdir "$pg/com espaco"; printf 'x\n' > "$pg/com espaco/f.txt"; commit_all "$pg" espaco
ginv() { if [ -p "$pginv" ]; then echo fifo; else cksum < "$pginv"; fi; }
# gcol <descrição> <esperado: token/exit> [args do collect]: o inventory.json só muda quando sai OK.
gcol() {
  local d=$1 want=$2; shift 2; local antes; antes=$(ginv 2>/dev/null || true)
  rc=0; out=$(timeout 20 bash "$collect" "$pg" "$@") || rc=$?
  eq "guarda recorte: $d" "$out/$rc" "$want"
  case "$out" in OK*) ;; *) eq "guarda recorte: $d (inventory intacto)" "$(ginv 2>/dev/null || true)" "$antes" ;; esac
}
gcol "sem desenho, --path segue" "OK docs/architecture/inventory.json pecas=$(jq '.pecas|length' <(bash "$collect" "$pg" --stdout --path packages))/0" --path packages
eq "guarda recorte: o path gravado" "$(jq -r .path "$pginv")" packages
gcol "recorte A salvo + --path A segue" "OK docs/architecture/inventory.json pecas=$(jq '.pecas|length' "$pginv")/0" --path packages
gcol "recorte A salvo + --path ./packages/ segue (canônico)" "OK docs/architecture/inventory.json pecas=$(jq '.pecas|length' "$pginv")/0" --path ./packages/
gcol "recorte A salvo + --path B para" "USO recorte-diverge salvo=packages pedido=worker/2" --path worker
gcol "recorte salvo + rodada sem --path (repo inteiro) para" "USO recorte-diverge salvo=packages pedido=(repo-inteiro)/2"
gcol "recorte salvo + --path . (repo inteiro) para" "USO recorte-diverge salvo=packages pedido=(repo-inteiro)/2" --path .
gcol "pedido com espaço sai numa linha" "USO recorte-diverge salvo=packages pedido=com?espaco/2" --path "com espaco"
bash "$collect" "$pg" --stdout --path worker >/dev/null && ok "guarda recorte: --stdout não passa pela guarda" || bad "guarda recorte: --stdout recusado"
eq "guarda recorte: --stdout não escreve" "$(jq -r .path "$pginv")" packages
rc=0; out=$(bash "$collect" "$pg" --sobrescrever --path .) || rc=$?
eq "guarda recorte: --sobrescrever grava o repo inteiro" "${out%% *}/$rc/$(jq -r '.path' "$pginv")" "OK/0/null"
gcol "completo salvo + --path para" "USO recorte-diverge salvo=(repo-inteiro) pedido=packages/2" --path packages
gcol "completo salvo + repo inteiro segue" "OK docs/architecture/inventory.json pecas=$(jq '.pecas|length' "$pginv")/0"
jq 'del(.path)' "$pginv" > "$tmp/semchave.json"; cp "$tmp/semchave.json" "$pginv"
gcol "inventory sem a chave path é repo inteiro" "USO recorte-diverge salvo=(repo-inteiro) pedido=packages/2" --path packages
# path salvo é texto do repo: controle, formato (U+202E), espaço e quebra de linha viram ?, corte em 100.
x96=$(printf 'x%.0s' $(seq 1 96))
jq --arg p "a b"$'\n'$'\xe2\x80\xae'"$x96$x96" '.path = $p' "$pginv" > "$tmp/longo.json"; cp "$tmp/longo.json" "$pginv"
gcol "path salvo numa linha: ? no lugar de espaço, \\n e U+202E; corte em 100" "USO recorte-diverge salvo=a?b??$(printf 'x%.0s' $(seq 1 95)) pedido=packages/2" --path packages
# ilegível ≠ recorte diferente: PULADO leitura-falhou, arquivo intocado; --sobrescrever refaz.
tokenl="PULADO leitura-falhou docs/architecture/inventory.json/3"
for ruim in '' '   ' '{ nao eh json' 'null' '[1]' '{"path":false}' '{"path":7}' '{"path":""}' '{"path":"packages"}'$'\n''{"path":"packages"}'; do
  printf '%s\n' "$ruim" > "$pginv"
  gcol "inventory ilegível ($(printf '%s' "$ruim" | tr '\n' '|')) → leitura-falhou" "$tokenl" --path packages
done
cp "$tmp/semchave.json" "$tmp/real.json"; rm -f "$pginv"; ln -s "$tmp/real.json" "$pginv"
gcol "inventory symlink → leitura-falhou" "$tokenl" --path packages
rm -f "$pginv"; mkfifo "$pginv"
gcol "inventory FIFO → leitura-falhou, sem travar" "$tokenl" --path packages
rm -f "$pginv"; printf '{ nao eh json\n' > "$pginv"
rc=0; out=$(bash "$collect" "$pg" --sobrescrever --path packages) || rc=$?
eq "guarda recorte: --sobrescrever refaz o inventory ilegível" "${out%% *}/$rc/$(jq -r '.path' "$pginv")" "OK/0/packages"

# Precedência por pasta: workspaces > go.work > cargo > compose, qualquer que seja a ordem dos arquivos.
pr_=$(mkrepo prec); mkdir -p "$pr_"/crates/a "$pr_"/x/b
printf '{\n  "name": "r",\n  "workspaces": ["crates/*"]\n}\n' > "$pr_/package.json"
printf '[workspace]\nmembers = ["crates/*", "x/b"]\n' > "$pr_/Cargo.toml"
printf 'use ./x/b\n' > "$pr_/go.work"
printf '{\n  "name": "a-js"\n}\n' > "$pr_/crates/a/package.json"
printf '[package]\nname = "a-rs"\n' > "$pr_/crates/a/Cargo.toml"
printf 'module example.com/b\n' > "$pr_/x/b/go.mod"
printf '[package]\nname = "b-rs"\n' > "$pr_/x/b/Cargo.toml"
commit_all "$pr_" prec; bash "$collect" "$pr_" >/dev/null
eq "collect cortes: package.json vence Cargo.toml e go.work vence Cargo.toml na mesma pasta" "$(cortes_de "$pr_")" \
  "crates/a=workspaces:crates/a/package.json:2:a-js,x/b=go.work:x/b/go.mod:1:example.com/b"

# Reserva: a saída da própria skill (docs/architecture/) não é módulo.
rs3=$(mkrepo reserva3); mkdir -p "$rs3"/app "$rs3"/docs/architecture
printf 'x\n' > "$rs3/app/f.txt"; printf 'x\n' > "$rs3/docs/architecture/runtime.md"; printf '{}\n' > "$rs3/docs/architecture/inventory.json"
commit_all "$rs3" r3; bash "$collect" "$rs3" >/dev/null
eq "collect reserva: docs/architecture/ versionado não vira módulo" "$(cortes_de "$rs3")" "app=pasta:-:-:app"

# Reserva: nome de pasta é dado cru. Aspas, barra invertida e controle saem; mais de 100 bytes sai; o resto passa pelo redact.
rs4=$(mkrepo reserva4)
n100=$(head -c 100 /dev/zero | tr '\0' x); n101=${n100}x
for q in ok 'a"b' 'c\d' $'e\tf' "$n100" "$n101" 'API_KEY=sk-ant-abcdef123456789xyz'; do mkdir -p "$rs4/$q"; printf 'x\n' > "$rs4/$q/f.txt"; done
commit_all "$rs4" r4; bash "$collect" "$rs4" >/dev/null
eq "collect reserva: sem aspas, barra, controle nem nome > 100; segredo mascarado" \
  "$(jq -r '[.cortes[] | "\(.pasta)|\(.nome)"] | join(",")' "$rs4/docs/architecture/inventory.json")" \
  "API_KEY=[REDACTED]|API_KEY=[REDACTED],ok|ok,$n100|$n100"
grep -qF abcdef123456789xyz "$rs4/docs/architecture/inventory.json" && bad "collect reserva: segredo do nome de pasta vazou" || ok "collect reserva: nada do segredo no inventário"

# Entradas inválidas
mkdir "$tmp/naogit"
rc=0; out=$(bash "$collect" "$tmp/naogit") || rc=$?
eq "collect: raiz não-git → USO nao-e-repo-git" "$out/$rc" "USO nao-e-repo-git/2"
[ ! -e "$tmp/naogit/docs" ] && ok "collect: raiz não-git sem efeito colateral" || bad "collect: escreveu em raiz não-git"
rc=0; out=$(bash "$collect") || rc=$?
eq "collect: sem argumento → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$collect" "$fxapp" extra) || rc=$?
eq "collect: argumento extra → USO exit 2" "${out%% *}/$rc" "USO/2"
mkdir "$tmp/semjq"
rc=0; out=$(PATH="$tmp/semjq" "$BASH" "$collect" "$fxapp") || rc=$?
eq "collect: sem jq → PULADO sem-jq exit 3" "$out/$rc" "PULADO sem-jq/3"
mkdir -p "$tmp/nr/skills/blueprint/scripts"
cp "$here"/collect.sh "$here"/check.sh "$here"/render.sh "$tmp/nr/skills/blueprint/scripts/"
rc=0; out=$(bash "$tmp/nr/skills/blueprint/scripts/collect.sh" "$fxapp") || rc=$?
eq "collect: sem redact → PULADO sem-redact exit 3" "$out/$rc" "PULADO sem-redact/3"
cp -R "$fxapp" "$tmp/lnk"; rm -rf "$tmp/lnk/docs"; mkdir "$tmp/fora-dest"; ln -s "$tmp/fora-dest" "$tmp/lnk/docs"
rc=0; out=$(bash "$collect" "$tmp/lnk") || rc=$?
eq "collect: docs/ symlink → USO destino-fora-da-raiz" "$out/$rc" "USO destino-fora-da-raiz/2"
[ -z "$(ls -A "$tmp/fora-dest")" ] && ok "collect: nada escrito pelo symlink" || bad "collect: escreveu através do symlink"

# ============================ check ============================================================
a=$(mkapp chk)
before=$(git -C "$a" status --porcelain)
runc "$a" "$lista_app"
nev=$(jq '[.nos[], .setas[] | (.evidencias // []) | length] | add' "$lista_app")
eq "check válida: exit 0" "$rc" 0
eq "check válida: tudo confere" "$(ev '.resumo | "\(.confere)/\(.movida)/\(.quebrada)"')" "$nev/0/0"
eq "check válida: um registro por evidência" "$(ev '.evidencias | length')" "$nev"
eq "check válida: registro da seta" \
  "$(ev '.evidencias[] | select(.elemento == "s1") | "\(.tipo) \(.indice) \(.arquivo) \(.linha) \(.status) \(.nova_linha) \(.motivo)"')" \
  "seta 0 packages/api/src/server.ts 11 confere null null"
eq "check válida: tipo no" "$(ev '[.evidencias[] | select(.elemento == "api") | .tipo] | unique | join(",")')" "no"
eq "check: nunca escreve na raiz" "$(git -C "$a" status --porcelain)" "$before"
[ ! -e "$a/docs" ] && ok "check: sem docs/ criado" || bad "check: criou docs/"

# movida: uma linha no topo empurra tudo
m=$(mkapp mov)
prepend "$m/packages/api/src/server.ts" "// topo"
runc "$m" "$lista_app"
eq "check movida: exit 0" "$rc" 0
eq "check movida: listen 15 → 16" "$(ev '.evidencias[] | select(.elemento == "api" and .indice == 0) | "\(.status) \(.linha) \(.nova_linha)"')" "movida 15 16"
eq "check movida: lpush 11 → 12" "$(ev '.evidencias[] | select(.elemento == "s1") | "\(.status) \(.nova_linha)"')" "movida 12"
eq "check movida: resumo" "$(ev '.resumo | "\(.confere)/\(.movida)/\(.quebrada)"')" "$((nev - 3))/3/0"

# trecho em duas linhas: a mais perto; empate: a de número menor
dd=$(mkapp dup)
awk 'BEGIN { for (i = 1; i <= 20; i++) print (i == 3 || i == 10 || i == 20) ? "foo" : "l" i }' > "$dd/dup.txt"
awk 'BEGIN { for (i = 1; i <= 15; i++) print (i == 8 || i == 12) ? "foo" : "l" i }' > "$dd/tie.txt"
commit_all "$dd" dup
mk1 dup.txt 12 foo > "$tmp/l-dup.json"; runc "$dd" "$tmp/l-dup.json"
eq "check duas ocorrências: escolhe a mais perto (12 → 10)" "$(ev '.evidencias[0] | "\(.status) \(.nova_linha)"')" "movida 10"
mk1 dup.txt 19 foo > "$tmp/l-dup2.json"; runc "$dd" "$tmp/l-dup2.json"
eq "check duas ocorrências: 19 → 20" "$(ev '.evidencias[0] | "\(.status) \(.nova_linha)"')" "movida 20"
mk1 tie.txt 10 foo > "$tmp/l-tie.json"; runc "$dd" "$tmp/l-tie.json"
eq "check empate: a de número menor (10 → 8)" "$(ev '.evidencias[0] | "\(.status) \(.nova_linha)"')" "movida 8"
mk1 dup.txt 10 foo > "$tmp/l-dup3.json"; runc "$dd" "$tmp/l-dup3.json"
eq "check ocorrência na linha citada: confere" "$(ev '.evidencias[0] | "\(.status) \(.nova_linha)"')" "confere null"
mk1 dup.txt 10 "  foo  " > "$tmp/l-trim.json"; runc "$dd" "$tmp/l-trim.json"
eq "check trecho com espaços nas pontas é aparado" "$(ev '.evidencias[0].status')" "confere"
mk1 dup.txt 10 "o" > "$tmp/l-sub.json"; runc "$dd" "$tmp/l-sub.json"
eq "check casa por substring dentro da linha" "$(ev '.evidencias[0].status')" "confere"
mk1 dup.txt 1 'l.' > "$tmp/l-lit.json"; runc "$dd" "$tmp/l-lit.json"
eq "check compara literal, não regex (l. não casa l1)" "$(ev '.evidencias[0] | "\(.status) \(.motivo)"')" "quebrada trecho-ausente"
runc "$dd" <(mk1 dup.txt 1 $'l1\nl2')
eq "check trecho de duas linhas nunca casa" "$(ev '.evidencias[0] | "\(.status) \(.motivo)"')" "quebrada trecho-ausente"

# linha apagada
q=$(mkapp apag)
grep -vF 'app.listen(3000);' "$q/packages/api/src/server.ts" > "$q/s.new"; mv "$q/s.new" "$q/packages/api/src/server.ts"
runc "$q" "$lista_app"
eq "check apagada: quebrada trecho-ausente" "$(ev '.evidencias[] | select(.elemento == "api" and .indice == 0) | "\(.status) \(.motivo) \(.nova_linha)"')" "quebrada trecho-ausente null"
eq "check apagada: resumo" "$(ev '.resumo | "\(.confere)/\(.movida)/\(.quebrada)"')" "$((nev - 1))/0/1"
runc "$a" <(mk1 nao/existe.txt 3 foo)
eq "check arquivo inexistente: quebrada arquivo-ausente (exit 0)" "$rc $(ev '.evidencias[0] | "\(.status) \(.motivo)"')" "0 quebrada arquivo-ausente"
runc "$a" <(mk1 worker/nada.py 3 foo)
eq "check arquivo ausente em diretório existente: arquivo-ausente" "$rc $(ev '.evidencias[0].motivo')" "0 arquivo-ausente"
runc "$a" <(mk1 packages 3 foo)
eq "check diretório no lugar do arquivo: arquivo-ausente" "$(ev '.evidencias[0].motivo')" "arquivo-ausente"

# trust boundary: INVALIDO exit 1, uma linha por problema
inval() { # inval <descrição> <raiz> <lista> <trecho esperado na saída>
  runc "$2" "$3"
  if [ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$out" | sed -n 1p)" = INVALIDO ] && printf '%s\n' "$out" | grep -qF -- "$4"; then
    ok "$1"
  else bad "$1 (exit $rc, saída: $(printf '%s' "$out" | head -n 3 | tr '\n' '|'))"; fi
}
inval "check INVALIDO: arquivo com .." "$a" <(mk1 '../x' 1 foo) ".nos[0].evidencias[0].arquivo"
inval "check INVALIDO: .. no meio do caminho" "$a" <(mk1 'packages/../../x' 1 foo) "segmento .."
inval "check INVALIDO: caminho absoluto" "$a" <(mk1 /etc/passwd 1 root) "caminho absoluto"
inval "check INVALIDO: barra invertida" "$a" <(mk1 'a\b' 1 foo) "barra invertida"
inval "check INVALIDO: caractere de controle no arquivo" "$a" <(mk1 $'a\tb' 1 foo) "caractere de controle"
inval "check INVALIDO: linha 0" "$a" <(mk1 worker/main.py 0 foo) ".linha: inteiro >= 1"
inval "check INVALIDO: linha fracionária" "$a" <(jq '.nos[0].evidencias[0].linha = 1.5' <(mk1 worker/main.py 1 foo)) ".linha: inteiro >= 1"
inval "check INVALIDO: linha como string" "$a" <(jq '.nos[0].evidencias[0].linha = "1"' <(mk1 worker/main.py 1 foo)) ".linha: inteiro >= 1"
long=$(head -c 61 /dev/zero | tr '\0' x)
inval "check INVALIDO: trecho com 61 caracteres" "$a" <(mk1 worker/main.py 1 "$long") ".trecho: 1 a 60 caracteres"
runc "$a" <(mk1 worker/main.py 1 "$(head -c 60 /dev/zero | tr '\0' x)")
eq "check: trecho com 60 caracteres é válido" "$rc" 0
inval "check INVALIDO: trecho com mais de 1000 caracteres mesmo com miolo curto" "$a" <(mk1 worker/main.py 1 "$(printf '%1001s' '')foo") ".trecho: 1 a 60 caracteres"
inval "check INVALIDO: trecho vazio" "$a" <(mk1 worker/main.py 1 "") ".trecho:"
inval "check INVALIDO: trecho só de espaços" "$a" <(mk1 worker/main.py 1 "   ") ".trecho: so espacos"
inval "check INVALIDO: JSON quebrado" "$a" <(echo '{ nao eh json') ".: JSON invalido"
inval "check INVALIDO: id duplicado" "$a" <(jq '.setas[0].id = "api"' "$lista_app") ".setas[0].id: id duplicado api"
inval "check INVALIDO: id fora do padrão" "$a" <(jq '.nos[0].id = "a-b"' "$lista_app") ".nos[0].id: id invalido"
inval "check INVALIDO: id reservado do Mermaid" "$a" <(jq '.nos[0].id = "End"' "$lista_app") ".nos[0].id: id reservado do Mermaid"
inval "check INVALIDO: seta para nó inexistente" "$a" <(jq '.setas[0].para = "fantasma"' "$lista_app") ".setas[0].para: no inexistente"
inval "check INVALIDO: seta sem origem" "$a" <(jq 'del(.setas[0].de)' "$lista_app") ".setas[0].de: no inexistente"
inval "check INVALIDO: fronteira fora do enum" "$a" <(jq '.nos[0].fronteira = "nuvem"' "$lista_app") ".nos[0].fronteira"
inval "check INVALIDO: status fora do enum" "$a" <(jq '.nos[0].status = "talvez"' "$lista_app") ".nos[0].status"
inval "check INVALIDO: folha flows solta no topo (a camada vem em {\"fluxos\": […]})" "$a" <(jq '.folha.camada = "flows"' "$lista_app") ".folha: flows pede o objeto fluxos"
inval "check INVALIDO: camada desconhecida" "$a" <(jq '.folha.camada = "x"' "$lista_app") ".folha: camada/tipo nao suportado nesta versao"
inval "check INVALIDO: tipo sequence na camada runtime (só a flows)" "$a" <(jq '.folha.tipo = "sequence"' "$lista_app") ".folha: camada/tipo nao suportado nesta versao"
inval "check INVALIDO: tipo desconhecido" "$a" <(jq '.folha.tipo = "pizza"' "$lista_app") ".folha: camada/tipo nao suportado nesta versao"
inval "check INVALIDO: assunto com comentário HTML" "$a" <(jq '.folha.assunto = "x <!-- y -->"' "$lista_app") ".folha.assunto"
inval "check INVALIDO: assunto com link markdown" "$a" <(jq '.folha.assunto = "[x](http://a.example)"' "$lista_app") ".folha.assunto"
runc "$a" <(jq '.folha.assunto = "Pedidos (API) em São Paulo: v1.2, fila_x/y"' "$lista_app")
eq "check: assunto com letras acentuadas e pontuação simples é válido" "$rc" 0
inval "check INVALIDO: rótulo de nó com segredo" "$a" <(jq '.nos[0].rotulo = "x ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ"' "$lista_app") ".nos[0].rotulo: contem segredo"
inval "check INVALIDO: rótulo de seta com segredo" "$a" <(jq '.setas[0].rotulo = "ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ"' "$lista_app") ".setas[0].rotulo: contem segredo"
inval "check INVALIDO: assunto com segredo" "$a" <(jq '.folha.assunto = "ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ"' "$lista_app") ".folha.assunto: contem segredo"
inval "check INVALIDO: id processos reservado" "$a" <(jq '.nos[0].id = "processos"' "$lista_app") ".nos[0].id: id reservado do Mermaid"
inval "check INVALIDO: id Inferido reservado" "$a" <(jq '.nos[0].id = "Inferido"' "$lista_app") ".nos[0].id: id reservado do Mermaid"
many() { jq --argjson n "$1" '.nos = [range(0; $n) | {id: "n\(.)", rotulo: "r", fronteira: "processo", status: "inferido"}] | .setas = []' "$lista_app"; }
runc "$a" <(many 200)
eq "check: 200 elementos é válido" "$rc" 0
inval "check INVALIDO: 201 elementos" "$a" <(many 201) "no maximo 200 elementos"
inval "check INVALIDO: soma de nós e setas passa de 200" "$a" <(jq --argjson n 200 '.nos = [range(0; $n) | {id: "n\(.)", rotulo: "r", fronteira: "processo", status: "inferido"}] | .setas = [{id: "s", de: "n0", para: "n1", rotulo: "r", status: "inferido"}]' "$lista_app") "no maximo 200 elementos"
runc "$a" <(jq '.nos[0].evidencias = [range(0; 5) as $i | .nos[0].evidencias[0]]' "$lista_app")
eq "check: 5 evidências por elemento é válido" "$rc" 0
inval "check INVALIDO: 6 evidências no elemento" "$a" <(jq '.nos[0].evidencias = [range(0; 6) as $i | .nos[0].evidencias[0]]' "$lista_app") ".nos[0].evidencias: no maximo 5 por elemento"
mk1 dup.txt 10 "$(printf '%70s' '')foo" > "$tmp/l-indent.json"; runc "$dd" "$tmp/l-indent.json"
eq "check trecho com indentação longa e miolo curto é válido e confere" "$rc $(ev '.evidencias[0].status')" "0 confere"
mk1 worker/main.py 1 'import json' | sed 's/"linha": 1,/"linha": 1.0,/' > "$tmp/l-ponto.json"
inval "check INVALIDO: linha 1.0 não é inteiro" "$a" "$tmp/l-ponto.json" ".linha: inteiro >= 1"
mk1 worker/main.py 1 'import json' | sed 's/"linha": 1,/"linha": 1e0,/' > "$tmp/l-exp.json"
inval "check INVALIDO: linha 1e0 não é inteiro" "$a" "$tmp/l-exp.json" ".linha: inteiro >= 1"
runc "$a" <(mk1 worker/main.py 1 'import json')
eq "check: linha inteira simples confere" "$rc $(ev '.evidencias[0].status')" "0 confere"

# Só arquivo versionado, nunca dentro de .git
un=$(mkapp unv)
printf '%s\n' 'API_KEY=sk-ant-abcdef123456789xyz' > "$un/.env"
printf x > "$un/aXb.txt"; printf x > "$un/a*b.txt"
ln -s .env "$un/link-env"; git -C "$un" add link-env aXb.txt; git -C "$un" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m link
inval "check INVALIDO: arquivo não versionado (.env)" "$un" <(mk1 .env 1 'API_KEY=[REDACTED]') ".nos[0].evidencias[0].arquivo: nao versionado"
inval "check INVALIDO: symlink versionado para arquivo não versionado" "$un" <(mk1 link-env 1 'API_KEY=[REDACTED]') "nao versionado"
inval "check INVALIDO: .git/config" "$un" <(mk1 .git/config 1 core) ".nos[0].evidencias[0].arquivo: dentro de .git"
ln -s .git/config "$un/link-git"; git -C "$un" add link-git; git -C "$un" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m lg
inval "check INVALIDO: symlink versionado para .git/config" "$un" <(mk1 link-git 1 core) "dentro de .git"
inval "check INVALIDO: .GIT/config (maiúsculas)" "$un" <(mk1 .GIT/config 1 core) "dentro de .git"
inval "check INVALIDO: subpasta/.git/HEAD" "$un" <(mk1 notes/.git/HEAD 1 ref) "dentro de .git"
inval "check INVALIDO: glob no nome não casa arquivo versionado (a*b.txt × aXb.txt)" "$un" <(mk1 'a*b.txt' 1 x) "nao versionado"
runr "$un" <(mk1 .env 1 'API_KEY=[REDACTED]')
eq "render: arquivo não versionado → INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1p)/$rc" "INVALIDO/1"
runr "$un" <(mk1 .git/config 1 core)
eq "render: .git/config → INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1p)/$rc" "INVALIDO/1"
[ ! -e "$un/docs" ] && ok "render: nada escrito para evidência não versionada" || bad "render: escreveu apesar da evidência não versionada"
mkdir "$tmp/naogit2"; cp "$lista_app" "$tmp/naogit2/l.json"
rc=0; out=$(bash "$check" "$tmp/naogit2" "$lista_app") || rc=$?
eq "check: raiz não-git → USO nao-e-repo-git" "$out/$rc" "USO nao-e-repo-git/2"

inval "check INVALIDO: rótulo vazio" "$a" <(jq '.nos[0].rotulo = ""' "$lista_app") ".nos[0].rotulo"
inval "check INVALIDO: rótulo com 61 caracteres" "$a" <(jq --arg r "$long" '.nos[0].rotulo = $r' "$lista_app") ".nos[0].rotulo"
inval "check INVALIDO: observado sem evidência" "$a" <(jq '.nos[0].evidencias = []' "$lista_app") ".nos[0].evidencias: observado exige"
inval "check INVALIDO: lista que não é objeto" "$a" <(echo '[1]') ".: deve ser objeto"
inval "check INVALIDO: um problema por linha" "$a" <(jq '.nos[0].rotulo = "" | .nos[1].status = "x"' "$lista_app") ".nos[1].status"
runc "$a" <(jq '.nos[0].status = "inferido" | .nos[0].evidencias = []' "$lista_app")
eq "check: inferido sem evidência é válido" "$rc" 0

# symlinks: fora da raiz é INVALIDO; dentro é arquivo comum
s=$(mkapp sym)
ln -s /etc/passwd "$s/link-arquivo"
ln -s /etc "$s/link-dir"
ln -s "$tmp/inexistente-fora" "$s/link-solto"
ln -s packages/api/src/server.ts "$s/link-dentro"
ln -s link-dentro "$s/link-cadeia"
commit_all "$s" links
inval "check INVALIDO: symlink de arquivo para fora" "$s" <(mk1 link-arquivo 1 root) ".nos[0].evidencias[0].arquivo: fora da raiz"
inval "check INVALIDO: symlink de diretório para fora" "$s" <(mk1 link-dir/passwd 1 root) "fora da raiz"
inval "check INVALIDO: symlink solto para fora" "$s" <(mk1 link-solto 1 root) "fora da raiz"
runc "$s" <(mk1 link-dentro 15 'app.listen(3000);')
eq "check: symlink para dentro da raiz confere" "$rc $(ev '.evidencias[0].status')" "0 confere"
runc "$s" <(mk1 link-cadeia 15 'app.listen(3000);')
eq "check: cadeia de symlinks dentro da raiz confere" "$rc $(ev '.evidencias[0].status')" "0 confere"
ln -s nao-existe-aqui "$s/link-quebrado"
commit_all "$s" link2
runc "$s" <(mk1 link-quebrado 1 foo)
eq "check: symlink quebrado dentro da raiz = arquivo-ausente" "$rc $(ev '.evidencias[0].motivo')" "0 arquivo-ausente"
# um INVALIDO impede qualquer resultado parcial
runc "$s" <(jq '.nos[0].evidencias += [{"arquivo": "link-arquivo", "linha": 1, "trecho": "root"}]' "$lista_app")
eq "check: um symlink para fora invalida a lista toda" "$(printf '%s\n' "$out" | sed -n 1p)/$rc" "INVALIDO/1"

# segredo: o arquivo é redigido, e a lista traz o trecho já mascarado
sec=$(mkapp seg)
printf '%s\n' 'API_KEY=sk-ant-abcdef123456789xyz' 'OUTRA=1' > "$sec/secret.env"
commit_all "$sec" secret
runc "$sec" <(mk1 secret.env 1 'API_KEY=[REDACTED]')
eq "check segredo: trecho mascarado confere" "$rc $(ev '.evidencias[0].status')" "0 confere"
jq -n --rawfile t <(printf '%s' 'API_KEY=sk-ant-abcdef123456789xyz') '
  {folha: {camada: "runtime", assunto: "t", tipo: "flowchart", parcial: false, fora: []},
   nos: [{id: "n", rotulo: "N", fronteira: "processo", status: "observado",
          evidencias: [{arquivo: "secret.env", linha: 1, trecho: $t}]}], setas: []}' > "$tmp/l-seg.json"
runc "$sec" "$tmp/l-seg.json"
eq "check segredo: trecho cru também confere (passa pelo redact)" "$rc $(ev '.evidencias[0].status')" "0 confere"
grep -qF abcdef123456789xyz <<<"$out" && bad "check segredo: saída do check vazou o segredo" || ok "check segredo: saída sem o segredo"

# ---- rodada 3: lacunas e falhas caladas do check ------------------------------------------
# \n e \t no rótulo e no assunto (o \n final passaria pelo regex do assunto: `$` casa antes dele).
inval "check INVALIDO: \\n no meio do rótulo de nó" "$a" <(jq '.nos[0].rotulo = "a\nb"' "$lista_app") ".nos[0].rotulo"
inval "check INVALIDO: \\t no rótulo de nó" "$a" <(jq '.nos[0].rotulo = "a\tb"' "$lista_app") ".nos[0].rotulo"
inval "check INVALIDO: \\n no rótulo de seta" "$a" <(jq '.setas[0].rotulo = "a\nb"' "$lista_app") ".setas[0].rotulo"
inval "check INVALIDO: \\t no rótulo de seta" "$a" <(jq '.setas[0].rotulo = "a\tb"' "$lista_app") ".setas[0].rotulo"
inval "check INVALIDO: \\n final no assunto" "$a" <(jq '.folha.assunto = "abc\n"' "$lista_app") ".folha.assunto"
inval "check INVALIDO: \\t no assunto" "$a" <(jq '.folha.assunto = "a\tb"' "$lista_app") ".folha.assunto"
# Todos os ids reservados, em minúsculas e em maiúsculas.
while IFS= read -r rid; do
  up=$(printf '%s' "$rid" | tr 'a-z' 'A-Z')
  inval "check INVALIDO: id reservado $rid" "$a" <(jq --arg i "$rid" '.nos[0].id = $i' "$lista_app") ".nos[0].id: id reservado do Mermaid"
  inval "check INVALIDO: id reservado $up" "$a" <(jq --arg i "$up" '.nos[0].id = $i' "$lista_app") ".nos[0].id: id reservado do Mermaid"
done < "$reservados"
# Tipos errados em parcial, fora e evidencias.
inval "check INVALIDO: parcial string" "$a" <(jq '.folha.parcial = "x"' "$lista_app") ".folha.parcial: boolean"
inval "check INVALIDO: fora com número" "$a" <(jq '.folha.fora = [1]' "$lista_app") ".folha.fora: array de strings"
inval "check INVALIDO: fora que não é array" "$a" <(jq '.folha.fora = "x"' "$lista_app") ".folha.fora: array de strings"
inval "check INVALIDO: evidencias objeto" "$a" <(jq '.nos[0].evidencias = {}' "$lista_app") ".nos[0].evidencias: deve ser array"
# linha: inteiro com teto. A chave escrita com h escapa do grep de texto e cai no floor do jq.
mk1 worker/main.py 1 'import json' | sed 's/"linha": 1,/"lin\\u0068a": 2.5,/' > "$tmp/l-esc25.json"
inval "check INVALIDO: linha 2.5 (chave com escape unicode)" "$a" "$tmp/l-esc25.json" ".linha: inteiro >= 1"
inval "check INVALIDO: linha 2.5" "$a" <(jq '.nos[0].evidencias[0].linha = 2.5' "$lista_app") ".linha: inteiro >= 1"
inval "check INVALIDO: linha acima do teto (1000000000)" "$a" <(mk1 worker/main.py 1000000000 foo) ".linha: inteiro >= 1"
inval "check INVALIDO: linha 100000001" "$a" <(mk1 worker/main.py 100000001 foo) ".linha: inteiro >= 1"
runc "$a" <(mk1 worker/main.py 100000000 foo)
eq "check: linha 100000000 (o teto) é válida" "$rc" 0
# Symlink para fora cujo pai nem existe; para dentro, com pai inexistente, é arquivo ausente.
ln -s /nao/existe/x "$s/link-fora-sem-pai"; ln -s sub/inexistente/x "$s/link-dentro-sem-pai"
commit_all "$s" links3
inval "check INVALIDO: symlink para fora com diretório pai inexistente" "$s" <(mk1 link-fora-sem-pai 1 root) "fora da raiz"
runc "$s" <(mk1 link-dentro-sem-pai 1 foo)
eq "check: symlink para dentro com pai inexistente = arquivo-ausente" "$rc $(ev '.evidencias[0].motivo')" "0 arquivo-ausente"

# git que falha: PULADO git-falhou em vez de "nao versionado".
gk=$(mkapp cgit); printf x > "$gk/.git/index"
rc=0; out=$(bash "$check" "$gk" "$lista_app") || rc=$?
eq "check: índice corrompido → PULADO git-falhou" "$out/$rc" "PULADO git-falhou/3"
runr "$gk" "$lista_app"
eq "render: PULADO git-falhou do check passa adiante" "$out/$rc" "PULADO git-falhou/3"
[ ! -e "$gk/docs" ] && ok "render: git-falhou sem escrever" || bad "render: escreveu apesar do git-falhou"

# jq quebrado e falha inesperada.
rc=0; out=$(PATH="$tmp/jqbroken:$PATH" bash "$check" "$a" "$lista_app") || rc=$?
eq "check: jq quebrado → PULADO jq-quebrado" "$out/$rc" "PULADO jq-quebrado/3"
rc=0; out=$(PATH="$tmp/jqbroken:$PATH" bash "$render" "$a" "$lista_app") || rc=$?
eq "render: jq quebrado → PULADO jq-quebrado (do check)" "$out/$rc" "PULADO jq-quebrado/3"
rc=0; out=$(PATH="$tmp/jqlate:$PATH" bash "$check" "$a" "$lista_app") || rc=$?
eq "check: falha inesperada do jq → PULADO erro-interno" "$out/$rc" "PULADO erro-interno/3"
# falha dentro de função e de substituição de comando (o readlink do resolve): um só token.
mkdir -p "$tmp/rlbad"; printf '#!/bin/sh\nexit 1\n' > "$tmp/rlbad/readlink"; chmod +x "$tmp/rlbad/readlink"
mk1 link-dentro 15 'app.listen(3000);' > "$tmp/l-ld.json"
rc=0; out=$(PATH="$tmp/rlbad:$PATH" bash "$check" "$s" "$tmp/l-ld.json") || rc=$?
eq "check: falha do readlink dentro do resolve → um só PULADO erro-interno" "$out/$rc" "PULADO erro-interno/3"

# Sem permissão: PULADO leitura-falhou, nunca arquivo-ausente nem redacao-falhou.
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: check leitura-falhou (root lê qualquer arquivo)"
else
  cp_=$(mkapp cperm); mkdir -p "$cp_/priv/fundo"; printf 'oi\n' > "$cp_/priv/fundo/leia.txt"; printf 'tchau\n' > "$cp_/fechado.txt"
  commit_all "$cp_" perm
  chmod 000 "$cp_/priv"
  runc "$cp_" <(mk1 priv/fundo/leia.txt 1 oi)
  eq "check: diretório sem permissão → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou priv/fundo/leia.txt/3"
  chmod 755 "$cp_/priv"
  chmod 000 "$cp_/fechado.txt"
  runc "$cp_" <(mk1 fechado.txt 1 tchau)
  eq "check: arquivo sem permissão de leitura → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou fechado.txt/3"
  runr "$cp_" <(mk1 fechado.txt 1 tchau)
  eq "render: PULADO leitura-falhou do check passa adiante" "$out/$rc" "PULADO leitura-falhou fechado.txt/3"
  chmod 644 "$cp_/fechado.txt"
  # symlink versionado cujo alvo mora em diretório sem permissão
  ln -s priv/fundo/leia.txt "$cp_/lnk-priv"; commit_all "$cp_" lnk
  chmod 000 "$cp_/priv"
  runc "$cp_" <(mk1 lnk-priv 1 oi)
  chmod 755 "$cp_/priv"
  eq "check: symlink para diretório sem permissão → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou lnk-priv/3"
  # lista ilegível
  mk1 worker/main.py 1 'import json' > "$tmp/l-ileg.json"; chmod 000 "$tmp/l-ileg.json"
  rc=0; out=$(bash "$check" "$a" "$tmp/l-ileg.json" 2>&1) || rc=$?
  eq "check: lista sem permissão de leitura → PULADO leitura-falhou lista" "$out/$rc" "PULADO leitura-falhou lista/3"
  rc=0; out=$(bash "$render" "$a" "$tmp/l-ileg.json" 2>&1) || rc=$?
  eq "render: lista sem permissão de leitura → PULADO leitura-falhou lista" "$out/$rc" "PULADO leitura-falhou lista/3"
  chmod 644 "$tmp/l-ileg.json"
fi

# USO e PULADO
rc=0; out=$(bash "$check" "$a") || rc=$?
eq "check: um argumento → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$check" "$a" "$lista_app" extra) || rc=$?
eq "check: argumento extra → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$check" "$a" "$tmp/nao-existe.json") || rc=$?
eq "check: lista ausente → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(PATH="$tmp/semjq" "$BASH" "$check" "$a" "$lista_app") || rc=$?
eq "check: sem jq → PULADO sem-jq exit 3" "$out/$rc" "PULADO sem-jq/3"
rc=0; out=$(bash "$tmp/nr/skills/blueprint/scripts/check.sh" "$a" "$lista_app") || rc=$?
eq "check: sem redact → PULADO sem-redact exit 3" "$out/$rc" "PULADO sem-redact/3"

# ---- #204: check da camada assembly (um arquivo com as duas folhas) --------------------------------
n1=$(jq '[.folhas[0] | .nos[], .setas[] | (.evidencias // []) | length] | add' "$lista_asm")
n2=$(jq '[.folhas[1] | .nos[], .setas[] | (.evidencias // []) | length] | add' "$lista_asm")
runc "$a" "$lista_asm"
eq "check assembly: as duas folhas conferem inteiras" "$rc/$(ev '[.folhas[].resumo | "\(.confere)/\(.movida)/\(.quebrada)"] | join(",")')" "0/$n1/0/0,$n2/0/0"
inval "check INVALIDO assembly: fronteira de runtime na folha 0" "$a" <(jq '.folhas[0].nos[0].fronteira = "processo"' "$lista_asm") ".folhas[0].nos[0].fronteira: modulo|etapa|destino"
inval "check INVALIDO assembly: o índice da folha aparece (folha 1)" "$a" <(jq '.folhas[1].nos[0].fronteira = "processo"' "$lista_asm") ".folhas[1].nos[0].fronteira: modulo|etapa|destino"
runc "$a" <(jq '.folhas[0].nos[0].fronteira = "processo" | .folhas[1].nos[0].fronteira = "processo"' "$lista_asm")
eq "check INVALIDO assembly: problemas das duas folhas juntos, sob um só INVALIDO" "$(printf '%s\n' "$out" | grep -c '^\.folhas\[')/$(printf '%s\n' "$out" | grep -c '^INVALIDO$')/$rc" "2/1/1"
inval "check INVALIDO assembly: uma folha só" "$a" <(jq '.folhas |= .[:1]' "$lista_asm") ".folhas: array de 2 folhas"
inval "check INVALIDO assembly: folhas não é array" "$a" <(jq '.folhas = {}' "$lista_asm") ".folhas: array de 2 folhas"
inval "check INVALIDO assembly: folha de runtime dentro de folhas" "$a" <(jq '.folhas[1].folha.camada = "runtime"' "$lista_asm") ".folhas: assembly usa 2 folhas flowchart; runtime usa pecas (flowchart) e ER"
inval "check INVALIDO runtime: fronteira de assembly no nó" "$a" <(jq '.nos[0].fronteira = "modulo"' "$lista_app") ".nos[0].fronteira: processo|armazenamento|externo"
# reservados.txt é parte da conferência: sem ele, PULADO (nunca INVALIDO por engano).
mkdir -p "$tmp/nres/skills/blueprint/scripts" "$tmp/nres/scripts"
cp "$check" "$collect" "$render" "$tmp/nres/skills/blueprint/scripts/"; cp "$root/scripts/redact.sh" "$tmp/nres/scripts/"
rc=0; out=$(bash "$tmp/nres/skills/blueprint/scripts/check.sh" "$a" "$lista_app") || rc=$?
eq "check: sem reservados.txt → PULADO sem-reservados exit 3" "$out/$rc" "PULADO sem-reservados/3"
rc=0; out=$(bash "$tmp/nres/skills/blueprint/scripts/collect.sh" "$a") || rc=$?
eq "collect: sem reservados.txt → PULADO sem-reservados exit 3" "$out/$rc" "PULADO sem-reservados/3"

# ============================ render ===========================================================
g=$(mkapp gold)
sha=$(git -C "$g" rev-parse --short HEAD)
runr "$g" "$lista_app"
eq "render golden: token" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=0 parciais=0/0"
sed "s/@SHA@/$sha/" "$golden" > "$tmp/golden.expected"
if cmp -s "$tmp/golden.expected" "$g/docs/architecture/runtime.md"; then ok "render golden: runtime.md igual ao testdata/runtime-app.md"
else bad "render golden: runtime.md difere do testdata"; diff "$tmp/golden.expected" "$g/docs/architecture/runtime.md" | head -n 20 || true; fi
cp "$g/docs/architecture/runtime.md" "$tmp/gold1.md"
runr "$g" "$lista_app"
cmp -s "$tmp/gold1.md" "$g/docs/architecture/runtime.md" && ok "render: segunda geração idêntica" || bad "render: geração não determinística"
[ -z "$(find "$g/docs/architecture" -mindepth 1 -maxdepth 1 ! -name runtime.md)" ] && ok "render: sem sobra no destino" || bad "render: sobra no destino"

# movida aplicada
mv_=$(mkapp rmov)
prepend "$mv_/packages/api/src/server.ts" "// topo"
runr "$mv_" "$lista_app"
r=$mv_/docs/architecture/runtime.md
eq "render movida: token com movidas=3" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=3 parciais=0/0"
grep -qF 'api["API HTTP<br/>packages/api/src/server.ts:16"]' "$r" && ok "render movida: rótulo do nó com a linha nova" || bad "render movida: rótulo sem a linha nova"
grep -qF '| api | `packages/api/src/server.ts:16` | `app.listen(3000);` |' "$r" && ok "render movida: tabela com a linha nova" || bad "render movida: tabela sem a linha nova"
grep -qF 'packages/api/src/server.ts:15' "$r" && bad "render movida: linha antiga ficou" || ok "render movida: linha antiga sumiu"
grep -qF 'enfileira<br/>packages/api/src/server.ts:12' "$r" && ok "render movida: seta com a linha nova" || bad "render movida: seta sem a linha nova"

# quebrada vira inferido
qb=$(mkapp rquebra)
grep -vF 'app.listen(3000);' "$qb/packages/api/src/server.ts" > "$qb/s.new"; mv "$qb/s.new" "$qb/packages/api/src/server.ts"
jq '.nos[0].evidencias = [.nos[0].evidencias[0]]' "$lista_app" > "$tmp/l-unica.json"
runr "$qb" "$tmp/l-unica.json"
r=$qb/docs/architecture/runtime.md
eq "render quebrada: token com inferidos=3" "$out/$rc" "OK docs/architecture/runtime.md inferidos=3 movidas=0 parciais=0/0"
grep -qF 'api["API HTTP<br/>inferido"]' "$r" && ok "render quebrada: nó api sai inferido" || bad "render quebrada: nó api não virou inferido"
grep -qF '  class api,pagamentos inferido' "$r" && ok "render quebrada: class lista api e pagamentos" || bad "render quebrada: class sem api"
grep -qF '| api | inferido | — |' "$r" && ok "render quebrada: linha inferido na tabela" || bad "render quebrada: tabela sem linha inferido"
grep -qF 'app.listen' "$r" && bad "render quebrada: trecho descartado apareceu" || ok "render quebrada: trecho descartado não aparece"
# com 2 evidências e só 1 quebrada, o nó segue observado com a que sobrou
runr "$qb" "$lista_app"
r=$qb/docs/architecture/runtime.md
grep -qF 'api["API HTTP<br/>packages/api/src/server.ts:9"]' "$r" && ok "render parcial: nó segue observado pela evidência que sobrou" || bad "render parcial: nó perdeu a evidência que sobrou"
grep -qF '| api |' "$r" && [ "$(grep -cF '| api |' "$r")" -eq 1 ] && ok "render parcial: uma linha de tabela para o nó" || bad "render parcial: linhas de tabela do nó"
# sem inferido nenhum: sem classDef
jq 'del(.nos[5], .setas[3])' "$lista_app" > "$tmp/l-sem-inf.json"
runr "$g" "$tmp/l-sem-inf.json"
eq "render sem inferido: token" "$out/$rc" "OK docs/architecture/runtime.md inferidos=0 movidas=0 parciais=0/0"
grep -qE 'classDef|^  class ' "$g/docs/architecture/runtime.md" && bad "render sem inferido: classDef/class presente" || ok "render sem inferido: sem classDef nem class"
grep -qF 'subgraph externos' "$g/docs/architecture/runtime.md" && bad "render: subgraph vazio não foi omitido" || ok "render: subgraph vazio omitido"

# segredo na tabela
rs=$(mkapp rseg)
printf '%s\n' 'API_KEY=sk-ant-abcdef123456789xyz' > "$rs/secret.env"
commit_all "$rs" secret
runr "$rs" "$tmp/l-seg.json"
eq "render segredo: token" "$rc" 0
grep -qF abcdef123456789xyz "$rs/docs/architecture/runtime.md" && bad "render segredo: segredo vazou para o runtime.md" || ok "render segredo: segredo não vazou"
grep -qF '| n | `secret.env:1` | `API_KEY=[REDACTED]` |' "$rs/docs/architecture/runtime.md" && ok "render segredo: trecho mascarado na tabela" || bad "render segredo: trecho mascarado ausente"

# crase no rótulo vira entidade (não abre markdown string do Mermaid)
rb=$(mkapp rbt)
runr "$rb" <(jq '.nos[0].rotulo = "a`b"' <(mk1 worker/main.py 13 "brpop(ORDERS_QUEUE)"))
grep -qF 'n["a#96;b<br/>worker/main.py:13"]' "$rb/docs/architecture/runtime.md" && ok "render rótulo: crase escapada" || bad "render rótulo: crase sem escape"

# camada/tipo não suportados e passagem do check
rg=$(mkapp rcam)
# Uma folha flows solta não é a camada: ela vem em {"fluxos": […]}. O check recusa, e o render também.
flows1() { jq '.folha.camada = "flows" | .nos |= map(.fronteira = (if .fronteira == "processo" then "passo" else .fronteira end))' "$lista_app"; }
runr "$rg" <(flows1)
eq "render folha flows solta: INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1p)/$rc" "INVALIDO/1"
eq "render folha flows solta: motivo" "$(printf '%s\n' "$out" | sed -n 2p)" ".folha: flows pede o objeto fluxos"
[ ! -e "$rg/docs" ] && ok "render folha flows solta: nada escrito" || bad "render folha flows solta: escreveu"
runr "$rg" <(jq '.folha.tipo = "sequence"' "$lista_app")
eq "render tipo sequence: INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1p)/$rc" "INVALIDO/1"
# O guard do render é a 2ª linha de defesa: com um check que aceita tudo, ele ainda recusa.
mkdir -p "$tmp/stub/skills/blueprint/scripts" "$tmp/stub/scripts"
cp "$here/render.sh" "$tmp/stub/skills/blueprint/scripts/"; cp "$root/scripts/redact.sh" "$tmp/stub/scripts/"
cat > "$tmp/stub/skills/blueprint/scripts/check.sh" <<'STUB'
echo '{"resumo":{"confere":0,"movida":0,"quebrada":0},"evidencias":[]}'
STUB
jq '.folha.camada = "pizza"' "$lista_app" > "$tmp/l-flows.json"
rc=0; out=$(bash "$tmp/stub/skills/blueprint/scripts/render.sh" "$rg" "$tmp/l-flows.json") || rc=$?
eq "render: guard próprio recusa camada desconhecida mesmo com check permissivo" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|.folha: camada/tipo nao suportado nesta versao/1"
flows1 > "$tmp/l-flows.json"
rc=0; out=$(bash "$tmp/stub/skills/blueprint/scripts/render.sh" "$rg" "$tmp/l-flows.json") || rc=$?
eq "render: guard próprio recusa folha flows solta mesmo com check permissivo" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|.folha: flows pede o objeto fluxos/1"
runr "$rg" <(jq '.nos[0].fronteira = "nuvem"' "$lista_app")
eq "render: INVALIDO do check passa adiante com as linhas" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|.nos[0].fronteira: processo|armazenamento|externo/1"
[ ! -e "$rg/docs" ] && ok "render INVALIDO: nada escrito" || bad "render INVALIDO: escreveu"
rc=0; out=$(bash "$render" "$rg") || rc=$?
eq "render: um argumento → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$render" "$rg" "$lista_app" extra) || rc=$?
eq "render: argumento extra → USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(bash "$tmp/nr/skills/blueprint/scripts/render.sh" "$rg" "$lista_app") || rc=$?
eq "render: PULADO do check passa adiante" "$out/$rc" "PULADO sem-redact/3"
cp -R "$fxapp" "$tmp/rlnk"; rm -rf "$tmp/rlnk/docs"; mkdir "$tmp/rfora-dest"; ln -s "$tmp/rfora-dest" "$tmp/rlnk/docs"
mkdir -p "$tmp/rlnk/notes"; cp "$rg/notes/edge.txt" "$tmp/rlnk/notes/"; commit_all "$tmp/rlnk" notes
runr "$tmp/rlnk" "$lista_app"
eq "render: docs/ symlink → USO destino-fora-da-raiz" "$out/$rc" "USO destino-fora-da-raiz/2"
[ -z "$(ls -A "$tmp/rfora-dest")" ] && ok "render: nada escrito pelo symlink" || bad "render: escreveu através do symlink"

# ---- #204: render da camada assembly (duas folhas) -------------------------------------------------
ga=$(mkapp gasm)
sha=$(git -C "$ga" rev-parse --short HEAD)
rc=0; out=$(bash "$render" "$ga" "$lista_asm" 2>&1) || rc=$?
eq "render assembly golden: token" "$out/$rc" "OK docs/architecture/assembly.md inferidos=2 movidas=0 parciais=0/0"
sed "s/@SHA@/$sha/" "$golden_asm" > "$tmp/golden-asm.expected"
if cmp -s "$tmp/golden-asm.expected" "$ga/docs/architecture/assembly.md"; then ok "render assembly golden: assembly.md igual ao testdata/assembly-app.md"
else bad "render assembly golden: assembly.md difere do testdata"; diff "$tmp/golden-asm.expected" "$ga/docs/architecture/assembly.md" | head -n 20 || true; fi
[ -z "$(find "$ga/docs/architecture" -mindepth 1 -maxdepth 1 ! -name assembly.md)" ] && ok "render assembly: sem sobra no destino" || bad "render assembly: sobra no destino"
# movida na 2ª folha corrige a linha só nela; quebrada na 2ª vira inferido
gm=$(mkapp gasmm)
prepend "$gm/.github/workflows/deploy.yml" "# topo"
rc=0; out=$(bash "$render" "$gm" "$lista_asm" 2>&1) || rc=$?
eq "render assembly movida: token com as movidas da 2ª folha" "$out/$rc" "OK docs/architecture/assembly.md inferidos=2 movidas=8 parciais=0/0"
grep -qF 'job["Job deploy do CI<br/>.github/workflows/deploy.yml:7"]' "$gm/docs/architecture/assembly.md" && ok "render assembly movida: nó da 2ª folha com a linha nova" || bad "render assembly movida: nó sem a linha nova"
gq=$(mkapp gasmq)
grep -vF 'docker push orders-api' "$gq/.github/workflows/deploy.yml" > "$gq/d.new"; mv "$gq/d.new" "$gq/.github/workflows/deploy.yml"
rc=0; out=$(bash "$render" "$gq" "$lista_asm" 2>&1) || rc=$?
eq "render assembly quebrada: nó e seta da 2ª folha viram inferido" "$out/$rc" "OK docs/architecture/assembly.md inferidos=4 movidas=0 parciais=0/0"
grep -qF 'registry["Imagem orders-api<br/>inferido"]' "$gq/docs/architecture/assembly.md" && ok "render assembly quebrada: nó registry inferido" || bad "render assembly quebrada: registry"
# uma folha de assembly sozinha, folhas de outra camada e camadas misturadas
gn=$(mkapp gasmn)
rinv() { # rinv <descrição> <lista> <motivo>: INVALIDO exit 1 com o motivo na linha 2, nada escrito
  rc=0; out=$(bash "$render" "$gn" "$2" 2>&1) || rc=$?
  eq "$1" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|$3/1"
  [ ! -e "$gn/docs" ] && ok "$1: nada escrito" || bad "$1: escreveu"
}
jq '.folhas[0]' "$lista_asm" > "$tmp/l-um.json"
rinv "render assembly com uma folha solta" "$tmp/l-um.json" ".folha: assembly pede o objeto folhas com 2 folhas"
jq -n --slurpfile a "$lista_app" --slurpfile m "$lista_asm" '{folhas: [$m[0].folhas[0], $a[0]]}' > "$tmp/l-mix.json"
rinv "render folhas com camadas misturadas" "$tmp/l-mix.json" ".folhas: assembly usa 2 folhas flowchart; runtime usa pecas (flowchart) e ER"
jq '.folhas[1].nos[0].fronteira = "processo"' "$lista_asm" > "$tmp/l-asm-inv.json"
rinv "render assembly: INVALIDO do check na 2ª folha passa adiante" "$tmp/l-asm-inv.json" ".folhas[1].nos[0].fronteira: modulo|etapa|destino"

# repo sem commit: sha sem-commit
rn=$(mkapp rsemgit)
rm -rf "$rn/.git"; git -C "$rn" init -q -b main; git -C "$rn" add -A   # índice sem nenhum commit
runr "$rn" "$lista_app"
eq "render sem git: token" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=0 parciais=0/0"
grep -qF 'em `sem-commit`.' "$rn/docs/architecture/runtime.md" && ok "render sem git: sha sem-commit" || bad "render sem git: sha sem-commit ausente"

# trecho redigido e só depois cortado em 60: a máscara alonga a linha, o corte vem depois
rt=$(mkapp rtrunc)
nome=X_TOKEN_$(head -c 47 /dev/zero | tr '\0' X)
printf '%s=zz\n' "$nome" > "$rt/long.env"
commit_all "$rt" long
runr "$rt" <(mk1 long.env 1 "$nome=zz")
cel=$(grep -F '| n | `long.env:1` |' "$rt/docs/architecture/runtime.md" | sed -E 's/^.*\| `(.*)` \|$/\1/')
eq "render trecho: máscara aplicada antes do corte em 60" "${#cel}/${cel##*=}" "60/[RED"

# ---- rodada 3: render ---------------------------------------------------------------------
# Redact por trecho: o cabeçalho de chave PEM de um trecho não pode mascarar o trecho seguinte.
rp=$(mkapp rpem)
printf '%s\n' '-----BEGIN RSA PRIVATE KEY-----' > "$rp/pem.txt"
printf '%s\n' 'queueNameForOrdersXYZ' > "$rp/other.txt"
commit_all "$rp" pem
jq -n '{folha: {camada: "runtime", assunto: "t", tipo: "flowchart", parcial: false, fora: []},
  nos: [{id: "m1", rotulo: "M1", fronteira: "processo", status: "observado", evidencias: [{arquivo: "pem.txt", linha: 1, trecho: "-----BEGIN RSA PRIVATE KEY-----"}]},
        {id: "m2", rotulo: "M2", fronteira: "processo", status: "observado", evidencias: [{arquivo: "other.txt", linha: 1, trecho: "queueNameForOrdersXYZ"}]}], setas: []}' > "$tmp/l-pem.json"
runr "$rp" "$tmp/l-pem.json"
eq "render PEM: token" "$rc" 0
grep -qF '| m2 | `other.txt:1` | `queueNameForOrdersXYZ` |' "$rp/docs/architecture/runtime.md" && ok "render PEM: o trecho seguinte sai literal" || bad "render PEM: trecho seguinte mascarado pelo estado do anterior"

# `#` no rótulo é escapado primeiro (Mermaid lê #…; como entidade).
rh=$(mkapp rhash)
runr "$rh" <(jq '.nos[0].rotulo = "fila #1;"' <(mk1 worker/main.py 13 "brpop(ORDERS_QUEUE)"))
grep -qF 'n["fila #35;1;<br/>worker/main.py:13"]' "$rh/docs/architecture/runtime.md" && ok "render rótulo: # escapado como #35;" || bad "render rótulo: # sem escape"
runr "$rh" <(jq '.nos[0].rotulo = "q\"#b"' <(mk1 worker/main.py 13 "brpop(ORDERS_QUEUE)"))
grep -qF 'n["q#quot;#35;b<br/>' "$rh/docs/architecture/runtime.md" && ok "render rótulo: # escapado antes das outras entidades" || bad "render rótulo: ordem do escape de # errada"

# Controle no trecho vira espaço: uma linha de tabela só, sem tab nem CR no arquivo.
rc_=$(mkapp rctl)
printf 'x\ty\rz\n' > "$rc_/ctl.txt"; commit_all "$rc_" ctl
runr "$rc_" <(mk1 ctl.txt 1 $'x\ty\rz')
eq "render controle: token" "$out/$rc" "OK docs/architecture/runtime.md inferidos=0 movidas=0 parciais=0/0"
eq "render controle: uma linha de tabela" "$(grep -c '^| n | ' "$rc_/docs/architecture/runtime.md")" 1
grep -qF '| n | `ctl.txt:1` | `x y z` |' "$rc_/docs/architecture/runtime.md" && ok "render controle: tab e CR viram espaço" || bad "render controle: trecho com controle fora do esperado"
LC_ALL=C grep -q "[$(printf '\t\r')]" "$rc_/docs/architecture/runtime.md" && bad "render controle: caractere de controle no runtime.md" || ok "render controle: runtime.md sem tab nem CR"

# Falhas: erro inesperado, escrita sem permissão.
re=$(mkapp rerr)
rc=0; out=$(PATH="$tmp/jqrend:$PATH" bash "$render" "$re" "$lista_app") || rc=$?
eq "render: falha inesperada do jq → PULADO erro-interno" "$out/$rc" "PULADO erro-interno/3"
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: render escrita-falhou (root escreve em qualquer diretório)"
else
  rw=$(mkapp rwrite); runr "$rw" "$lista_app"; cp "$rw/docs/architecture/runtime.md" "$tmp/rw.before"
  chmod 555 "$rw/docs/architecture"
  runr "$rw" "$lista_app"
  chmod 755 "$rw/docs/architecture"
  eq "render: destino sem permissão de escrita → PULADO escrita-falhou" "$out/$rc" "PULADO escrita-falhou/3"
  cmp -s "$tmp/rw.before" "$rw/docs/architecture/runtime.md" && ok "render: escrita-falhou deixa o runtime.md anterior" || bad "render: escrita-falhou mexeu no runtime.md"
fi

# ============================ preflight ========================================================
pa=$(mkapp pfapp)
snap() { (cd "$1" && find . -path ./.git -prune -o -type f -exec cksum {} + | sort | cksum); }
snap0=$(snap "$pa")
rc=0; out=$(cd "$pa" && bash "$pf") || rc=$?
eq "preflight app: exit 0" "$rc" 0
eq "preflight app: Repo" "$(printf '%s\n' "$out" | sed -n 1p)" "Repo: $(cd "$pa" && git rev-parse --show-toplevel)"
eq "preflight app: Arquivos versionados" "$(printf '%s\n' "$out" | sed -n 2p)" "Arquivos versionados: 14"
kib=$(cd "$pa" && git ls-files | while IFS= read -r p; do wc -c < "$p"; done | awk '{ s += $1 } END { printf "%d", int((s + 1023) / 1024) }')
eq "preflight app: Tamanho em KiB dos blobs de HEAD" "$(printf '%s\n' "$out" | sed -n 3p)" "Tamanho: $kib KiB"
eq "preflight app: Manifests por tipo" "$(printf '%s\n' "$out" | sed -n 4p)" "Manifests: package.json=3 requirements.txt=1"
eq "preflight app: sem desenho" "$(printf '%s\n' "$out" | sed -n 5p)" "Desenho existente: ausente"
mkdir -p "$pa/docs/architecture"
printf '# ADR 1\n\n## Contexto\n' > "$pa/docs/architecture/0001-adr.md"
eq "preflight app: pasta com ADR à mão e sem Evidências não é desenho" "$(cd "$pa" && bash "$pf" | sed -n 5p)" "Desenho existente: ausente"
printf '# Arquitetura: x\n\n## Evidências\n\n| Elemento | Evidência | Trecho |\n' > "$pa/docs/architecture/runtime.md"
snap0=$(snap "$pa")
eq "preflight app: desenho existente (md com seção Evidências)" "$(cd "$pa" && bash "$pf" | sed -n 5p)" "Desenho existente: docs/architecture/"
eq "preflight: nunca escreve (conteúdo da árvore intacto)" "$(snap "$pa")" "$snap0"
rc=0; out=$(cd "$tmp/naogit" && bash "$pf") || rc=$?
eq "preflight fora do git: exit 0, nao-git" "$rc/$(printf '%s\n' "$out" | sed -n 1p)" "0/Repo: nao-git"
eq "preflight fora do git: Tamanho sem-commit" "$(printf '%s\n' "$out" | grep '^Tamanho:')" "Tamanho: sem-commit"
eq "preflight fora do git: manifests nenhum" "$(printf '%s\n' "$out" | grep '^Manifests:')" "Manifests: nenhum"
mkdir "$tmp/vazio" && git -C "$tmp/vazio" init -q -b main
rc=0; out=$(cd "$tmp/vazio" && bash "$pf") || rc=$?
eq "preflight sem commit: Tamanho sem-commit, exit 0" "$rc/$(printf '%s\n' "$out" | grep '^Tamanho:')" "0/Tamanho: sem-commit"
eq "preflight lib: Manifests" "$(cd "$fxlib" && bash "$pf" | grep '^Manifests:')" "Manifests: package.json=1"
# Git que falha (índice corrompido): desconhecido, nunca 0 nem nenhum; ainda exit 0.
pk=$(mkapp pfbad); printf x > "$pk/.git/index"
rc=0; out=$(cd "$pk" && bash "$pf" 2>/dev/null) || rc=$?
eq "preflight índice corrompido: exit 0" "$rc" 0
eq "preflight índice corrompido: Arquivos versionados desconhecido" "$(printf '%s\n' "$out" | grep '^Arquivos versionados:')" "Arquivos versionados: desconhecido"
eq "preflight índice corrompido: Manifests desconhecido" "$(printf '%s\n' "$out" | grep '^Manifests:')" "Manifests: desconhecido"
eq "preflight índice corrompido: Tamanho segue (HEAD é legível)" "$(printf '%s\n' "$out" | grep -c '^Tamanho: [0-9]* KiB$')" 1
# Árvore de HEAD ilegível (objeto sumido): Tamanho desconhecido.
pt=$(mkapp pftree); tr_=$(git -C "$pt" rev-parse 'HEAD^{tree}')
rm -f "$pt/.git/objects/${tr_%"${tr_#??}"}/${tr_#??}"
rc=0; out=$(cd "$pt" && bash "$pf" 2>/dev/null) || rc=$?
eq "preflight árvore de HEAD ilegível: exit 0 e Tamanho desconhecido" "$rc/$(printf '%s\n' "$out" | grep '^Tamanho:')" "0/Tamanho: desconhecido"

# ============================ verify (doc viva) ================================================
vf=$here/verify.sh
cii=$here/ci-install.sh
cic=$here/conferir-ci.sh
# mkdes <nome> [lista]: cópia da fixture app com o desenho gerado e commitado. Imprime o caminho.
mkdes() {
  local d; d=$(mkapp "$1")
  printf '%s\n' 'API_KEY=sk-ant-abcdef123456789xyz' > "$d/notes/sec.env"
  commit_all "$d" sec
  cat "${2:-$lista_app}" > "$tmp/cur.json"
  bash "$render" "$d" "$tmp/cur.json" >/dev/null
  commit_all "$d" desenho
  printf '%s\n' "$d"
}
# vrun <raiz> [--fix]: $out/$rc do verify.
vrun() { rc=0; out=$(bash "$vf" "$@" 2>&1) || rc=$?; }
# tree <dir>: hash do conteúdo de tudo que não é .git (a árvore inteira, não só o que o git vê).
tree() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs shasum | shasum); }
# lista com os ids que sobram na fixture como nós inferidos (id cobre a peça), mais um nó com segredo.
jq '.nos += [
      {id: "Dockerfile", rotulo: "Dockerfile", fronteira: "processo", status: "inferido", evidencias: []},
      {id: "orders_monorepo", rotulo: "Raiz", fronteira: "processo", status: "inferido", evidencias: []},
      {id: "orders_shared", rotulo: "Shared", fronteira: "processo", status: "inferido", evidencias: []},
      {id: "seg", rotulo: "Config", fronteira: "processo", status: "observado",
       evidencias: [{arquivo: "notes/sec.env", linha: 1, trecho: "API_KEY=sk-ant-abcdef123456789xyz"}]}]' \
  "$lista_app" > "$tmp/l-cheia.json"
lista_er=$here/testdata/lista-er-app.json
# mkder <nome> <er-lista> [sql]: como mkdes (desenho cheio), com a folha ER; o sql extra entra na migration
# antes da coleta, e o inventário vai no commit do desenho.
mkder() {
  local d; d=$(mkapp "$1")
  printf '%s\n' 'API_KEY=sk-ant-abcdef123456789xyz' > "$d/notes/sec.env"
  [ -z "${3:-}" ] || printf '\n%s\n' "$3" >> "$d/db/migrations/001_init.sql"
  commit_all "$d" sec
  bash "$collect" "$d" >/dev/null
  jq --slurpfile e "$2" '{folhas: [., $e[0]]}' "$tmp/l-cheia.json" > "$tmp/cur.json"
  bash "$render" "$d" "$tmp/cur.json" >/dev/null
  commit_all "$d" desenho
  printf '%s\n' "$d"
}

# --- peça nova vira sem-caixa; id e evidência cobrem as demais ---
v0=$(mkdes vbase)
vrun "$v0"
eq "verify base: exit 1 e veredito com as 3 peças sem id nem prova" "$rc/$(printf '%s\n' "$out" | sed -n 1p)" \
  "1/DIVERGE conferidas=9 movidas=0 quebradas=0 sem-caixa=5 corrigidas=0"
eq "verify base: sem-caixa = Dockerfile, manifests e as tabelas (sem folha ER), sem api (id) nem redis (image)" \
  "$(printf '%s\n' "$out" | grep '^sem-caixa' | cut -f2 | paste -sd, -)" "Dockerfile,orders_monorepo,orders_shared,orders,order_items"
v1=$(mkdes vnova)
printf '  scheduler:\n    image: cron:1\n' >> "$v1/docker-compose.yml"; commit_all "$v1" scheduler
vrun "$v1"
eq "verify peça nova: scheduler vira sem-caixa com a linha do compose" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "sem-caixa" && $2 == "scheduler"' | tr '\t' ' ')" "sem-caixa scheduler compose docker-compose.yml:17"
eq "verify peça nova: o cabeçalho conta 4" "$(printf '%s\n' "$out" | sed -n 1p)" \
  "DIVERGE conferidas=9 movidas=0 quebradas=0 sem-caixa=6 corrigidas=0"
v2=$(mkder vcheia "$lista_er")
vrun "$v2"
eq "verify desenho cheio: OK exit 0 (id cobre a peça; segredo mascarado confere; folha ER cobre as tabelas)" "$rc/$out" "0/OK conferidas=13 corrigidas=0"

# --- sem --fix nunca escreve (mesmo com movida e quebrada) ---
v3=$(mkdes vsem)
prepend "$v3/packages/api/src/server.ts" "// topo"
grep -v 'INSERT INTO orders' "$v3/worker/main.py" > "$v3/w.new"; mv "$v3/w.new" "$v3/worker/main.py"
commit_all "$v3" drift
h0=$(tree "$v3"); g0=$(git -C "$v3" status --porcelain --ignored)
vrun "$v3"
eq "verify drift: veredito" "$rc/$(printf '%s\n' "$out" | sed -n 1p)" "1/DIVERGE conferidas=5 movidas=3 quebradas=1 sem-caixa=5 corrigidas=0"
eq "verify drift: movida acusa a linha nova" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "movida"' | head -n 1 | tr '\t' ' ')" "movida docs/architecture/runtime.md 31 api packages/api/src/server.ts:15 16"
eq "verify drift: quebrada acusa s3 com o motivo" \
  "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "quebrada"' | tr '\t' ' ')" "quebrada docs/architecture/runtime.md 40 s3 worker/main.py:16 trecho-ausente"
eq "verify sem --fix: árvore byte a byte intacta" "$(tree "$v3")" "$h0"
eq "verify sem --fix: git status idêntico (sem inventory.json novo)" "$(git -C "$v3" status --porcelain --ignored)" "$g0"
[ ! -e "$v3/docs/architecture/inventory.json" ] && ok "verify: não gravou inventory.json" || bad "verify: gravou inventory.json"

# --- --fix: corrige a movida (tabela e rótulo) e não toca a quebrada ---
cp "$v3/docs/architecture/runtime.md" "$tmp/antes.md"
vrun "$v3" --fix
eq "verify --fix: veredito com 3 corrigidas e a quebrada restante" "$rc/$(printf '%s\n' "$out" | sed -n 1p)" \
  "1/DIVERGE conferidas=5 movidas=0 quebradas=1 sem-caixa=5 corrigidas=3"
r=$v3/docs/architecture/runtime.md
grep -qF 'api["API HTTP<br/>packages/api/src/server.ts:16"]' "$r" && ok "verify --fix: rótulo do nó com a linha nova" || bad "verify --fix: rótulo do nó sem a linha nova"
grep -qF 'enfileira<br/>packages/api/src/server.ts:12"' "$r" && ok "verify --fix: rótulo da seta com a linha nova" || bad "verify --fix: rótulo da seta sem a linha nova"
grep -qF '| api | `packages/api/src/server.ts:16` | `app.listen(3000);` |' "$r" && ok "verify --fix: tabela com a linha nova" || bad "verify --fix: tabela sem a linha nova"
grep -qF '| s3 | `worker/main.py:16` | `INSERT INTO orders` |' "$r" && ok "verify --fix: linha da quebrada intacta na tabela" || bad "verify --fix: tocou a linha da quebrada"
grep -qF 'worker -->|"grava<br/>worker/main.py:16"| banco' "$r" && ok "verify --fix: rótulo da quebrada intacto" || bad "verify --fix: tocou o rótulo da quebrada"
eq "verify --fix: só 5 linhas do md mudaram (3 da tabela, nó api e seta)" "$(diff "$tmp/antes.md" "$r" | grep -c '^>')" 5
eq "verify --fix: nada além do md mudou" "$(git -C "$v3" status --porcelain)" " M docs/architecture/runtime.md"
vrun "$v3"
eq "verify após --fix: sem movida" "$(printf '%s\n' "$out" | sed -n 1p)" "DIVERGE conferidas=8 movidas=0 quebradas=1 sem-caixa=5 corrigidas=0"
cp "$r" "$tmp/depois.md"; vrun "$v3" --fix
cmp -s "$tmp/depois.md" "$r" && ok "verify --fix: segunda rodada não muda o md" || bad "verify --fix: não idempotente"
# --fix recusa o arquivo cujo rótulo não bate (a prova segue movida, nada escrito)
v4=$(mkdes vguarda)
prepend "$v4/packages/api/src/server.ts" "// topo"; commit_all "$v4" drift
sed -i.bak 's|enfileira<br/>packages/api/src/server.ts:11|enfileira<br/>OUTRO:1|' "$v4/docs/architecture/runtime.md"; rm "$v4/docs/architecture/runtime.md.bak"
commit_all "$v4" mexeu; h4=$(tree "$v4")
vrun "$v4" --fix
eq "verify --fix: rótulo que não bate → nada escrito, movida segue" "$(tree "$v4")/$(printf '%s\n' "$out" | sed -n 1p)" \
  "$h4/DIVERGE conferidas=6 movidas=3 quebradas=0 sem-caixa=5 corrigidas=0"

# --- USO e PULADO ---
vrun "$fxlib"
eq "verify sem desenho: USO sem-desenho exit 2, nada escrito" "$out/$rc/$([ -e "$fxlib/docs" ] && echo escreveu || echo limpo)" "USO sem-desenho/2/limpo"
vrun "$tmp/naogit"; eq "verify fora do git: USO exit 2" "${out%% *}/$rc" "USO/2"
vrun; eq "verify sem argumento: USO exit 2" "${out%% *}/$rc" "USO/2"
vrun "$v0" --nada; eq "verify flag desconhecida: USO exit 2" "${out%% *}/$rc" "USO/2"
rc=0; out=$(PATH="$tmp/semjq" "$BASH" "$vf" "$v0") || rc=$?
eq "verify sem jq: PULADO sem-jq exit 3" "$out/$rc" "PULADO sem-jq/3"
v5=$(mkdes vinval)
sed -i.bak 's#^| api | `packages/api/src/server.ts:15`#| api | `/etc/passwd:1`#' "$v5/docs/architecture/runtime.md"; rm "$v5/docs/architecture/runtime.md.bak"
vrun "$v5"
eq "verify tabela editada à mão (caminho absoluto): INVALIDO do check, exit 1" "$(printf '%s\n' "$out" | sed -n 1p)/$rc" "INVALIDO/1"
cp -R "$v0" "$tmp/vlnk"; mv "$tmp/vlnk/docs" "$tmp/vlnk-docs"; ln -s "$tmp/vlnk-docs" "$tmp/vlnk/docs"
vrun "$tmp/vlnk"; eq "verify docs/ symlink: USO destino-fora-da-raiz" "$out/$rc" "USO destino-fora-da-raiz/2"

# --- collect --stdout: mesmo JSON do arquivo, sem escrever ---
cs=$(mkapp cstd); h5=$(tree "$cs")
rc=0; out=$(bash "$collect" "$cs" --stdout) || rc=$?
eq "collect --stdout: exit 0 e nada escrito" "$rc/$(tree "$cs")" "0/$h5"
bash "$collect" "$cs" >/dev/null
eq "collect --stdout: JSON igual ao inventory.json gravado" "$(jq -S . <<<"$out" | shasum)" "$(jq -S . "$cs/docs/architecture/inventory.json" | shasum)"

# ============================ #209: camada vazia e folha ER ====================================
lista_rtlib=$here/testdata/lista-runtime-lib.json
lista_asmlib=$here/testdata/lista-assembly-lib.json
golden_er=$here/testdata/runtime-er-app.md
golden_rtlib=$here/testdata/runtime-lib.md
golden_asmlib=$here/testdata/assembly-lib.md
# mklib <nome>: cópia da fixture lib (repo git).
mklib() { cp -R "$fxlib" "$tmp/$1"; printf '%s\n' "$tmp/$1"; }
# invsch <raiz>: "id=origem:arquivo:linha" de cada tabela do inventário, separados por vírgula.
invsch() { jq -r '[.schema[] | "\(.id)=\(.origem):\(.arquivo):\(.linha)"] | join(",")' "$1/docs/architecture/inventory.json"; }
# A lista de peças do app mais a folha ER, no formato {"folhas": [peças, ER]}.
jq --slurpfile e "$lista_er" '{folhas: [., $e[0]]}' "$lista_app" > "$tmp/l-rt-er.json"

# --- collect: o schema do inventário ---
cs1=$(mkapp sch1); bash "$collect" "$cs1" >/dev/null
eq "collect schema app: tabelas da migration com origem e a linha do CREATE TABLE" "$(invsch "$cs1")" \
  "orders=sql:db/migrations/001_init.sql:2,order_items=sql:db/migrations/001_init.sql:7"
cl1=$(mklib sch2); bash "$collect" "$cl1" >/dev/null
eq "collect schema lib: sem schema, lista vazia (não ausente)" "$(jq -c '.schema' "$cl1/docs/architecture/inventory.json")" "[]"

# Todos os formatos numa pasta só: SQL (aspas, schema., IF NOT EXISTS, TEMP e colchetes fora, comentário, ALTER, nome com
# dígito na frente, duplicata sem diferenciar maiúsculas, CRLF), Prisma, Drizzle, SQLAlchemy, id
# reservado, nome que o redact muda e arquivo cujo nome começa com `-` (não pode virar opção do awk).
cs2=$(mkrepo sch3)
mkdir -p "$cs2/db" "$cs2/prisma" "$cs2/src" "$cs2/app" "$cs2/node_modules/pkg"
printf '%s\n' 'CREATE TABLE dashed (id int);' > "$cs2/-x.sql"
printf '%s\n' 'class Thing(Base):' '    id = 1' '    __tablename__ = "py_things"' > "$cs2/app/models.py"
printf '%s\n' '-- CREATE TABLE comentario (id int);' 'CREATE TABLE IF NOT EXISTS "public"."users" (id int);' \
  'create temporary table Tmp_One(id int);' 'CREATE TABLE `orders_x` (id int);' 'CREATE TABLE [dbo].[Legacy] (id int);' \
  'CREATE TABLE 9bad (id int);' 'ALTER TABLE users ADD x int;' '   CREATE   TABLE   Spaced  (id int);' 'create table USERS (id int);' > "$cs2/db/a.sql"
printf '%s\n' 'CREATE TABLE title (id int);' 'CREATE TABLE _2fa (id int);' > "$cs2/db/b.sql"
printf '%s\n' 'CREATE TABLE AKIAIOSFODNN7EXAMPLE (id int);' > "$cs2/db/c.sql"
printf 'CREATE TABLE crlf\r\n(id int);\r\n' > "$cs2/db/d.sql"
printf '%s\n' 'generator client {' '}' 'model Account {' '  id Int @id' '}' > "$cs2/prisma/schema.prisma"
printf '%s\n' 'export const posts = pgTable("posts", {' "export const t2 = sqliteTable('t2_tbl', {" 'export const m = mysqlTable(`m_tbl`, {' > "$cs2/src/schema.ts"
printf '%s\n' 'CREATE TABLE ignorada (id int);' > "$cs2/node_modules/pkg/s.sql"
commit_all "$cs2" schema
bash "$collect" "$cs2" >/dev/null
eq "collect schema: SQL, Prisma, Drizzle e SQLAlchemy; dedup sem caixa, id reservado, id sem dígito na frente, nome mascarado, CRLF" "$(invsch "$cs2")" \
  "dashed=sql:-x.sql:1,py_things=sqlalchemy:app/models.py:3,users=sql:db/a.sql:2,orders_x=sql:db/a.sql:4,Spaced=sql:db/a.sql:8,title_svc=sql:db/b.sql:1,t_2fa=sql:db/b.sql:2,mascarada=sql:db/c.sql:1,crlf=sql:db/d.sql:1,Account=prisma:prisma/schema.prisma:3,posts=drizzle:src/schema.ts:1,t2_tbl=drizzle:src/schema.ts:2,m_tbl=drizzle:src/schema.ts:3"
eq "collect schema: o nome tem o redact antes do JSON (a chave de exemplo não vai ao inventário)" \
  "$(grep -c 'AKIAIOSFODNN7EXAMPLE' "$cs2/docs/architecture/inventory.json" || true)" "0"
# --path: só os arquivos do recorte
cs3=$(mkrepo sch4); mkdir -p "$cs3/pkgs/a" "$cs3/pkgs/b"
printf '%s\n' 'CREATE TABLE so_a (id int);' > "$cs3/pkgs/a/db.sql"; printf '%s\n' 'CREATE TABLE so_b (id int);' > "$cs3/pkgs/b/db.sql"
commit_all "$cs3" paths
bash "$collect" "$cs3" --path pkgs/a >/dev/null
eq "collect schema --path: só a tabela do recorte" "$(invsch "$cs3")" "so_a=sql:pkgs/a/db.sql:1"
# DROP, comentário, aspas com espaço, OR REPLACE, linha enorme, arquivo acima de 2 MB.
cs6=$(mkrepo sch6); mkdir -p "$cs6/db"
printf '%s\n' 'CREATE TABLE sessions (id int);' 'CREATE TABLE "Order Items" (id int);' 'CREATE OR REPLACE TABLE replaced (id int);' \
  '/* bloco' 'CREATE TABLE old_stuff (x int);' '*/' 'CREATE TABLE keep_it (x int); /* inline */' 'CREATE TABLE gone (id int);' \
  'DROP TABLE IF EXISTS sessions, gone;' 'CREATE TABLE "Quoted" (id int);' > "$cs6/db/001.sql"
printf '%s\n' 'CREATE TABLE sessions (id int);' > "$cs6/db/002.sql"
printf 'CREATE TABLE long_one (id int, %s);\n' "$(head -c 2100 /dev/zero | tr '\0' x)" > "$cs6/db/003.sql"
{ echo 'CREATE TABLE big_one (id int);'; head -c 2200000 /dev/zero | tr '\0' x; echo; } > "$cs6/db/big.sql"
printf '%s\n' '// export const comentada = pgTable("comentada", {' 'export const u = pgTable("users", {' > "$cs6/a.ts"
commit_all "$cs6" schema6
bash "$collect" "$cs6" >/dev/null
eq "collect schema: DROP tira a tabela (e CREATE depois a traz), comentário e // não contam, aspas com espaço fora, OR REPLACE, linha > 2000 e arquivo > 2 MB fora" "$(invsch "$cs6")" \
  "users=drizzle:a.ts:2,replaced=sql:db/001.sql:3,keep_it=sql:db/001.sql:7,Quoted=sql:db/001.sql:10,sessions=sql:db/002.sql:1"
# Código que a varredura lê e não abre não vira "sem schema" (root lê tudo, então a CI pula).
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: schema leitura-falhou (root lê qualquer arquivo)"
else
  cs4=$(mkapp sch5); printf '%s\n' 'export const x = 1;' > "$cs4/packages/api/src/x.ts"; commit_all "$cs4" xts; chmod 000 "$cs4/packages/api/src/x.ts"
  rc=0; out=$(bash "$collect" "$cs4") || rc=$?
  chmod 644 "$cs4/packages/api/src/x.ts"
  eq "collect schema: .ts ilegível → PULADO leitura-falhou, nunca sem schema" "$out/$rc" "PULADO leitura-falhou packages/api/src/x.ts/3"
fi

# --- check: a folha ER e a lista vazia ---
runc "$a" "$lista_er"
eq "check ER: as 3 evidências conferem" "$rc/$(ev '.resumo | "\(.confere)/\(.movida)/\(.quebrada)"')" "0/3/0/0"
runc "$a" "$tmp/l-rt-er.json"
eq "check runtime com ER: duas folhas, a ER confere inteira" "$rc/$(ev '.folhas[1].resumo | "\(.confere)/\(.movida)/\(.quebrada)"')" "0/3/0/0"
inval "check INVALIDO ER: id começa com dígito" "$a" <(jq '.nos[0].id = "1orders" | .setas[0].para = "1orders"' "$lista_er") ".nos[0].id: id de ER comeca com letra ou _"
inval "check INVALIDO ER: fronteira de flowchart" "$a" <(jq '.nos[0].fronteira = "processo"' "$lista_er") ".nos[0].fronteira: tabela"
inval "check INVALIDO ER: folha sem tabela" "$a" <(jq '.nos = [] | .setas = []' "$lista_er") ".nos: folha ER sem tabela"
inval "check INVALIDO flowchart: fronteira tabela" "$a" <(jq '.nos[0].fronteira = "tabela"' "$lista_app") ".nos[0].fronteira: processo|armazenamento|externo"
inval "check INVALIDO: ER só na camada runtime" "$a" <(jq '.folha.camada = "assembly"' "$lista_er") ".folha: camada/tipo nao suportado nesta versao"
inval "check INVALIDO ER: folha 1 de runtime dentro de folhas com tipo flowchart" "$a" <(jq -n --slurpfile x "$lista_app" '{folhas: [$x[0], $x[0]]}') ".folhas: assembly usa 2 folhas flowchart; runtime usa pecas (flowchart) e ER"
inval "check INVALIDO ER: erro da folha ER leva o índice" "$a" <(jq '.folhas[1].nos[0].fronteira = "processo"' "$tmp/l-rt-er.json") ".folhas[1].nos[0].fronteira: tabela"
for w in erDiagram title accTitle accDescr one Many TO; do
  inval "check INVALIDO ER: id $w é palavra reservada do Mermaid" "$a" <(jq --arg w "$w" '.nos[0].id = $w | .setas[0].para = $w' "$lista_er") ".nos[0].id: id reservado do Mermaid"
done
# Falha distinta de vazio: lista sem nos/setas, ou texto no lugar do JSON, é INVALIDO; só array vazio é "nada encontrado".
inval "check INVALIDO: lista sem nos não é folha vazia" "$a" <(jq 'del(.nos)' "$lista_rtlib") ".nos: deve ser array"
inval "check INVALIDO: lista sem setas não é folha vazia" "$a" <(jq 'del(.setas)' "$lista_rtlib") ".setas: deve ser array"
printf '%s\n' 'Não consegui ler docker-compose.yml' > "$tmp/texto-no-lugar.json"
inval "check INVALIDO: texto de erro no lugar do JSON" "$a" "$tmp/texto-no-lugar.json" ".: JSON invalido"
runc "$a" "$lista_rtlib"
eq "check: nos e setas vazios são válidos, sem nenhuma evidência" "$rc/$(ev '.resumo | "\(.confere)/\(.movida)/\(.quebrada)"')" "0/0/0/0"

# --- render: folha vazia ---
gl=$(mklib gvazio)
sha=$(git -C "$gl" rev-parse --short HEAD)
runr "$gl" "$lista_rtlib"
eq "render folha vazia (lib, runtime): token" "$out/$rc" "OK docs/architecture/runtime.md inferidos=0 movidas=0 parciais=0/0"
sed "s/@SHA@/$sha/" "$golden_rtlib" > "$tmp/golden-rtlib.expected"
if cmp -s "$tmp/golden-rtlib.expected" "$gl/docs/architecture/runtime.md"; then ok "render folha vazia: runtime.md igual ao testdata/runtime-lib.md"
else bad "render folha vazia: runtime.md difere do testdata"; diff "$tmp/golden-rtlib.expected" "$gl/docs/architecture/runtime.md" | head -n 20 || true; fi
rc=0; out=$(bash "$render" "$gl" "$lista_asmlib" 2>&1) || rc=$?
eq "render folha vazia (lib, build/deploy): token" "$out/$rc" "OK docs/architecture/assembly.md inferidos=0 movidas=0 parciais=0/0"
sed "s/@SHA@/$sha/" "$golden_asmlib" > "$tmp/golden-asmlib.expected"
if cmp -s "$tmp/golden-asmlib.expected" "$gl/docs/architecture/assembly.md"; then ok "render folha vazia: assembly.md igual ao testdata/assembly-lib.md"
else bad "render folha vazia: assembly.md difere do testdata"; diff "$tmp/golden-asmlib.expected" "$gl/docs/architecture/assembly.md" | head -n 20 || true; fi
# A lista inválida nunca vira folha vazia: nada escrito
gl2=$(mklib gvazio2)
runr "$gl2" <(jq 'del(.nos)' "$lista_rtlib")
eq "render lista sem nos: INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|.nos: deve ser array/1"
[ ! -e "$gl2/docs" ] && ok "render lista sem nos: nenhuma folha 'nada encontrado' escrita" || bad "render lista sem nos: escreveu"

# --- render: folha ER ---
ge=$(mkapp gold-er); bash "$collect" "$ge" >/dev/null
sha=$(git -C "$ge" rev-parse --short HEAD)
runr "$ge" "$tmp/l-rt-er.json"
eq "render ER: token (runtime.md com as duas folhas)" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=0 parciais=0/0"
sed "s/@SHA@/$sha/" "$golden_er" > "$tmp/golden-er.expected"
if cmp -s "$tmp/golden-er.expected" "$ge/docs/architecture/runtime.md"; then ok "render ER: runtime.md igual ao testdata/runtime-er-app.md"
else bad "render ER: runtime.md difere do testdata"; diff "$tmp/golden-er.expected" "$ge/docs/architecture/runtime.md" | head -n 20 || true; fi
# Sem schema a folha ER não aparece: o render recusa, e um inventário que não se lê é PULADO.
glx=$(mklib gersem); bash "$collect" "$glx" >/dev/null
jq -n '{folha: {camada: "runtime", assunto: "Tabelas", tipo: "er", parcial: false, fora: []},
  nos: [{id: "slugify", rotulo: "slugify", fronteira: "tabela", status: "observado", evidencias: [{arquivo: "src/index.ts", linha: 1, trecho: "export function slugify"}]}], setas: []}' > "$tmp/er-lib.json"
jq -n --slurpfile x "$lista_rtlib" --slurpfile e "$tmp/er-lib.json" '{folhas: [$x[0], $e[0]]}' > "$tmp/l-er-lib.json"
runr "$glx" "$tmp/l-er-lib.json"
eq "render ER sem schema (lib): INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|.folhas[1]: folha ER sem schema no inventario/1"
[ ! -e "$glx/docs/architecture/runtime.md" ] && ok "render ER sem schema: runtime.md não escrito" || bad "render ER sem schema: escreveu runtime.md"
gla=$(mkapp gerinv)
runr "$gla" "$tmp/l-rt-er.json"
eq "render ER sem inventory.json: PULADO leitura-falhou, não INVALIDO" "$out/$rc" "PULADO leitura-falhou docs/architecture/inventory.json/3"
mkdir -p "$gla/docs/architecture"; printf '{"versao":1}\n' > "$gla/docs/architecture/inventory.json"
runr "$gla" "$tmp/l-rt-er.json"
eq "render ER com inventário sem a chave schema: PULADO inventario-sem-schema, não leitura-falhou" "$out/$rc" "PULADO inventario-sem-schema/3"
[ ! -e "$gla/docs/architecture/runtime.md" ] && ok "render ER com inventário ilegível: nada escrito" || bad "render ER com inventário ilegível: escreveu"
# Uma folha só com o inventário em que há schema não passa: pede as duas.
gsl=$(mkapp gsingle); bash "$collect" "$gsl" >/dev/null
runr "$gsl" "$lista_app"
eq "render lista única com schema no inventário: INVALIDO exit 1" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" \
  'INVALIDO|.folha: o inventario tem schema; envie {"folhas": [pecas, ER]}/1'
[ ! -e "$gsl/docs/architecture/runtime.md" ] && ok "render lista única com schema: runtime.md não escrito" || bad "render lista única com schema: escreveu"
# % e \ no rótulo estragam o erDiagram: saem como entidade.
gp=$(mkapp gerpct); bash "$collect" "$gp" >/dev/null
jq '.folhas[1].nos[0].rotulo = "ord%er\\s" | .folhas[1].setas[0].rotulo = "o%id\\x"' "$tmp/l-rt-er.json" > "$tmp/l-er-pct.json"
runr "$gp" "$tmp/l-er-pct.json"
eq "render ER com % e \\ no rótulo: token" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=0 parciais=0/0"
grep -qF 'orders["ord#37;er#92;s @ db/migrations/001_init.sql:2"]' "$gp/docs/architecture/runtime.md" \
  && grep -qF ': "o#37;id#92;x @ db/migrations/001_init.sql:9"' "$gp/docs/architecture/runtime.md" && ok "render ER: % e \\ viram entidade no rótulo" || bad "render ER: % ou \\ cru no rótulo"
# Inferido: o nó e a relação sem prova saem com `inferido` e a relação pontilhada.
gi=$(mkapp gerinf); bash "$collect" "$gi" >/dev/null
jq '.folhas[1].nos[1].evidencias[0].trecho = "CREATE TABLE nunca_existiu" | .folhas[1].setas[0].evidencias[0].trecho = "REFERENCES nada (id)"' "$tmp/l-rt-er.json" > "$tmp/l-er-inf.json"
runr "$gi" "$tmp/l-er-inf.json"
eq "render ER quebrada: token com 4 inferidos" "$out/$rc" "OK docs/architecture/runtime.md inferidos=4 movidas=0 parciais=0/0"
grep -qxF '  order_items["order_items @ inferido"]' "$gi/docs/architecture/runtime.md" && ok "render ER: entidade sem prova diz inferido" || bad "render ER: entidade inferida"
grep -qxF '  order_items }o..|| orders : "order_id @ inferido"' "$gi/docs/architecture/runtime.md" && ok "render ER: relação sem prova é pontilhada e inferida" || bad "render ER: relação inferida"
grep -qxF '| fk_order_items_orders | inferido | — |' "$gi/docs/architecture/runtime.md" && ok "render ER: tabela Evidências marca o inferido" || bad "render ER: tabela do inferido"
# Movida: a linha nova entra no rótulo e na tabela.
gm2=$(mkapp germov); bash "$collect" "$gm2" >/dev/null; prepend "$gm2/db/migrations/001_init.sql" "-- topo"
runr "$gm2" "$tmp/l-rt-er.json"
eq "render ER movida: token com as 3 movidas" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=3 parciais=0/0"
grep -qxF '  order_items }o--|| orders : "order_id @ db/migrations/001_init.sql:10"' "$gm2/docs/architecture/runtime.md" \
  && grep -qxF '| orders | `db/migrations/001_init.sql:3` | `CREATE TABLE orders (` |' "$gm2/docs/architecture/runtime.md" && ok "render ER movida: relação e tabela com a linha nova" || bad "render ER movida: linha nova ausente"

# --- verify: a folha vazia e a folha ER lidas sem falso positivo ---
vl=$(mklib vlib)
bash "$render" "$vl" "$lista_rtlib" >/dev/null; bash "$render" "$vl" "$lista_asmlib" >/dev/null; commit_all "$vl" desenho
vrun "$vl"
eq "verify lib com runtime vazio e build/deploy vazio: OK, sem falso positivo" "$rc/$out" "0/OK conferidas=1 corrigidas=0"
printf 'services:\n  api:\n    image: x\n' > "$vl/docker-compose.yml"; commit_all "$vl" compose
vrun "$vl"
eq "verify lib: runtime vazio não cobre serviço novo do Compose" "$rc/$(printf '%s\n' "$out" | tr '\t' ' ' | paste -sd'|' -)" \
  "1/DIVERGE conferidas=1 movidas=0 quebradas=0 sem-caixa=1 corrigidas=0|sem-caixa api compose docker-compose.yml:2"
# tabela nova depois do desenho
printf '\nCREATE TABLE payments (id INT);\n' >> "$v2/db/migrations/001_init.sql"; commit_all "$v2" payments
vrun "$v2"
eq "verify tabela nova: sem-caixa com a origem e a linha do CREATE TABLE" "$rc/$(printf '%s\n' "$out" | tr '\t' ' ' | paste -sd'|' -)" \
  "1/DIVERGE conferidas=13 movidas=0 quebradas=0 sem-caixa=1 corrigidas=0|sem-caixa payments sql db/migrations/001_init.sql:13"
# chave estrangeira que sumiu: a prova da relação quebra
v7=$(mkder vderq "$lista_er")
grep -v 'REFERENCES orders' "$v7/db/migrations/001_init.sql" > "$v7/m.new"; mv "$v7/m.new" "$v7/db/migrations/001_init.sql"; commit_all "$v7" semfk
vrun "$v7"
eq "verify ER: FK removida vira quebrada trecho-ausente na relação" "$rc/$(printf '%s\n' "$out" | sed -n 1p)/$(printf '%s\n' "$out" | awk -F'\t' '$1 == "quebrada" { print $4 " " $6 }')" \
  "1/DIVERGE conferidas=12 movidas=0 quebradas=1 sem-caixa=0 corrigidas=0/fk_order_items_orders trecho-ausente"
# --fix na folha ER: relação e entidades com a linha nova, sem tocar a folha de peças
v8=$(mkder vderf "$lista_er")
prepend "$v8/db/migrations/001_init.sql" "-- topo"; commit_all "$v8" drift
cp "$v8/docs/architecture/runtime.md" "$tmp/er-antes.md"
vrun "$v8"
eq "verify ER movida: 3 movidas, uma por prova da folha ER" "$rc/$(printf '%s\n' "$out" | sed -n 1p)" "1/DIVERGE conferidas=10 movidas=3 quebradas=0 sem-caixa=0 corrigidas=0"
vrun "$v8" --fix
eq "verify ER --fix: 3 corrigidas e o veredito fecha em OK" "$rc/$(printf '%s\n' "$out" | sed -n 1p)/$(printf '%s\n' "$out" | grep -c '^corrigida')" "0/OK conferidas=10 corrigidas=3/3"
grep -qxF '  order_items }o--|| orders : "order_id @ db/migrations/001_init.sql:10"' "$v8/docs/architecture/runtime.md" \
  && grep -qxF '  orders["orders @ db/migrations/001_init.sql:3"]' "$v8/docs/architecture/runtime.md" \
  && grep -qF '| orders | `db/migrations/001_init.sql:3` | `CREATE TABLE orders (` |' "$v8/docs/architecture/runtime.md" && ok "verify ER --fix: rótulo da entidade, da relação e a tabela com a linha nova" || bad "verify ER --fix: linha nova ausente"
eq "verify ER --fix: só 6 linhas do md mudaram (3 da tabela, 2 entidades e a relação)" "$(diff "$tmp/er-antes.md" "$v8/docs/architecture/runtime.md" | grep -c '^>')" 6
vrun "$v8"
eq "verify ER após --fix: sem movida" "$rc/$out" "0/OK conferidas=13 corrigidas=0"
# a tabela sem prova conferida (inferida) fica coberta pelo id do elemento da folha ER
jq '.nos[].evidencias[0].trecho = "CREATE TABLE nunca_existiu" | .setas[0].evidencias[0].trecho = "REFERENCES nada (id)"' "$lista_er" > "$tmp/er-inf2.json"
v10=$(mkder vderidonly "$tmp/er-inf2.json")
vrun "$v10"
eq "verify ER: tabela inferida é coberta só pelo id do elemento da folha ER" "$rc/$out" "0/OK conferidas=10 corrigidas=0"
# o id de uma tabela não cobre a peça do flowchart que tem o mesmo nome
jq '.nos += [{id: "scheduler", rotulo: "scheduler", fronteira: "tabela", status: "observado", evidencias: [{arquivo: "db/migrations/001_init.sql", linha: 13, trecho: "CREATE TABLE scheduler ("}]}]' "$lista_er" > "$tmp/er-sched.json"
v9=$(mkder vderid "$tmp/er-sched.json" 'CREATE TABLE scheduler (id INT);')
printf '  scheduler:\n    image: cron:1\n' >> "$v9/docker-compose.yml"; commit_all "$v9" servico
vrun "$v9"
eq "verify: tabela scheduler (ER) não cobre o serviço scheduler do Compose" "$rc/$(printf '%s\n' "$out" | tr '\t' ' ' | paste -sd'|' -)" \
  "1/DIVERGE conferidas=14 movidas=0 quebradas=0 sem-caixa=1 corrigidas=0|sem-caixa scheduler compose docker-compose.yml:17"

# ============================ workflow de CI (ci-install + conferir-ci) ========================
# Sem aceite o CI do alvo não muda: gerar e conferir não tocam em .github/ (a guarda de produção é
# o ci-install só rodar quando chamado; abaixo, a recusa ja-existe deixa .github intacto).
w=$(mkapp wf)
runr "$w" "$lista_app"; commit_all "$w" desenho
vrun "$w"
rc=0; out=$(bash "$cii" "$w") || rc=$?
eq "ci-install: OK com 8 arquivos" "$out/$rc" "OK .github/workflows/blueprint-conferencia.yml arquivos=8/0"
wf=$w/.github/workflows/blueprint-conferencia.yml
[ -f "$wf" ] && [ -f "$w/.github/blueprint/scripts/redact.sh" ] && [ -f "$w/.github/blueprint/skills/blueprint/scripts/verify.sh" ] \
  && ok "ci-install: workflow, scripts e redact copiados" || bad "ci-install: arquivo faltando"
rc=0; out=$(bash "$cii" "$w") || rc=$?
eq "ci-install: segunda vez recusa (.github/blueprint já existe)" "$out/$rc" "USO ja-existe .github/blueprint/2"
# recusa não escreve: arquivo editado à mão em .github/blueprint sobrevive, .github fica idêntico
printf '# editado\n' >> "$w/.github/blueprint/scripts/redact.sh"; ghx=$(tree "$w/.github")
rc=0; out=$(bash "$cii" "$w") || rc=$?
eq "ci-install: recusa ja-existe deixa .github byte a byte intacto" "$out/$(tree "$w/.github")" "USO ja-existe .github/blueprint/$ghx"
rm -rf "$w/.github/blueprint"; ghy=$(tree "$w/.github")
rc=0; out=$(bash "$cii" "$w") || rc=$?
eq "ci-install: workflow existente também recusa" "$out/$(tree "$w/.github")" "USO ja-existe .github/workflows/blueprint-conferencia.yml/$ghy"
rm -f "$wf"; bash "$cii" "$w" >/dev/null
# Actions fixadas por SHA
nuses=$(grep -cE '^[[:space:]]*-?[[:space:]]*uses:' "$wf" || true)
npin=$(grep -cE 'uses: .*@[0-9a-f]{40}( |$)' "$wf" || true)
[ "$nuses" -ge 1 ] && eq "workflow: toda action fixada por SHA" "$npin" "$nuses" || bad "workflow: sem uses"
# O passo do workflow, executado como o runner faria, com prova quebrada: exit 0, resumo e anotação.
grep -v 'INSERT INTO orders' "$w/worker/main.py" > "$w/w.new"; mv "$w/w.new" "$w/worker/main.py"
commit_all "$w" quebra
passo=$(sed -n 's/^ *run: //p' "$wf")
eq "workflow: um passo run" "$(printf '%s\n' "$passo" | wc -l | tr -d ' ')" 1
: > "$tmp/sum.md"
rc=0; out=$(cd "$w" && GITHUB_STEP_SUMMARY="$tmp/sum.md" bash -c "$passo" 2>&1) || rc=$?
eq "workflow: passo sai 0 mesmo com prova quebrada" "$rc" 0
grep -qF '::warning file=docs/architecture/runtime.md,line=40,title=blueprint::prova quebrada: s3 worker/main.py:16' <<<"$out" && ok "workflow: anotação no arquivo" || bad "workflow: sem anotação ($out)"
grep -qF '::warning file=Dockerfile,line=5,' <<<"$out" && ok "workflow: anotação de peça sem caixa no arquivo da peça" || bad "workflow: sem anotação de sem-caixa"
grep -qF 'quebrada   docs/architecture/runtime.md:40 s3 worker/main.py:16 (trecho-ausente)' "$tmp/sum.md" && ok "workflow: aviso no resumo do job" || bad "workflow: resumo sem o aviso ($(cat "$tmp/sum.md"))"
# Sem GITHUB_STEP_SUMMARY o passo também sai 0; sem desenho e com USO/PULADO também.
rc=0; out=$(cd "$w" && env -u GITHUB_STEP_SUMMARY bash -c "$passo" 2>&1) || rc=$?
eq "workflow: sem GITHUB_STEP_SUMMARY sai 0" "$rc" 0
: > "$tmp/sum2.md"; rc=0; out=$(GITHUB_STEP_SUMMARY="$tmp/sum2.md" bash "$cic" "$fxlib" 2>&1) || rc=$?
eq "workflow: sem desenho sai 0 e diz no resumo" "$rc/$(cat "$tmp/sum2.md")" "0/### Blueprint: sem desenho commitado em docs/architecture/"
# Texto do repo no resumo e na anotação é escapado: nome de peça com % e < não vira comando nem HTML.
: > "$tmp/sum3.md"
printf '%s\n' '#!/usr/bin/env bash' 'printf "DIVERGE conferidas=0 movidas=0 quebradas=1 sem-caixa=0 corrigidas=0\n"' \
  'printf "quebrada\tdocs/architecture/r.md\t3\t<b>%%41\tx.ts:1\tmotivo\n"' > "$tmp/fake-verify.sh"
mkdir -p "$tmp/fakeci" && cp "$cic" "$tmp/fakeci/conferir-ci.sh" && cp "$tmp/fake-verify.sh" "$tmp/fakeci/verify.sh"
rc=0; out=$(GITHUB_STEP_SUMMARY="$tmp/sum3.md" bash "$tmp/fakeci/conferir-ci.sh" . 2>&1) || rc=$?
grep -qF 'prova quebrada: <b>%2541 x.ts:1 (motivo)' <<<"$out" && ok "workflow: % escapado na anotação" || bad "workflow: % sem escape ($out)"
grep -qF '&lt;b&gt;%41' "$tmp/sum3.md" && ok "workflow: HTML escapado no resumo" || bad "workflow: resumo sem escape ($(cat "$tmp/sum3.md"))"
# ci-install: symlink em .github e fonte ausente
cp -R "$fxlib" "$tmp/cilnk"; mkdir "$tmp/cifora"; ln -s "$tmp/cifora" "$tmp/cilnk/.github"
rc=0; out=$(bash "$cii" "$tmp/cilnk") || rc=$?
eq "ci-install: .github symlink → USO destino-fora-da-raiz, nada escrito" "$out/$rc/$(ls -A "$tmp/cifora" | wc -l | tr -d ' ')" "USO destino-fora-da-raiz/2/0"
rc=0; out=$(bash "$cii") || rc=$?; eq "ci-install sem argumento: USO exit 2" "${out%% *}/$rc" "USO/2"

# ============================ rodada 2: tabela, TAB, assembly, instalador ======================
# --- tabela editada, alinhada, CRLF: nada some calado ---
base_v=$(vrun "$v0"; printf '%s' "$out")
vc=$(mkdes vcel)
sed -i.bak 's#^| api | `packages/api/src/server.ts:15` |#| api | packages/api/src/server.ts:15 |#' "$vc/docs/architecture/runtime.md"; rm "$vc/docs/architecture/runtime.md.bak"
commit_all "$vc" semcrase
vrun "$vc"
eq "verify célula sem crase: quebrada celula-ilegivel, nunca OK" "$rc/$(printf '%s\n' "$out" | awk -F'\t' '$1 == "quebrada"' | cut -f1,4,6 | tr '\t' ' ')" "1/quebrada api celula-ilegivel"
vc2=$(mkdes vcel2)
sed -i.bak 's#^| worker | `worker/main.py:13` |#| worker | `worker/main.py` |#' "$vc2/docs/architecture/runtime.md"; rm "$vc2/docs/architecture/runtime.md.bak"
commit_all "$vc2" semlinha; vrun "$vc2"
eq "verify célula sem :linha: quebrada celula-ilegivel" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "quebrada" { print $4 " " $6 }')" "worker celula-ilegivel"
vc3=$(mkdes vcel3)
sed -i.bak 's#^| borda | .*#| borda | so duas colunas |#' "$vc3/docs/architecture/runtime.md"; rm "$vc3/docs/architecture/runtime.md.bak"
commit_all "$vc3" colunas; vrun "$vc3"
eq "verify linha com colunas a menos: quebrada celula-ilegivel" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "quebrada" { print $4 " " $6 }')" "- celula-ilegivel"
va=$(mkdes valin)
awk '/^\| [A-Za-z0-9_]+ \| / && !/^\| Elemento/ { n = split($0, c, " \\| "); gsub(/^\| /, "", c[1]); gsub(/ \|$/, "", c[n]); printf "|  %-12s |  %s   |  %s  |\n", c[1], c[2], c[3]; next } { print }' \
  "$va/docs/architecture/runtime.md" > "$tmp/alin.md"
cp "$tmp/alin.md" "$va/docs/architecture/runtime.md"; commit_all "$va" alinhada
vrun "$va"
eq "verify tabela alinhada com espaços: mesmo veredito da tabela original, não sem-desenho" "$out" "$base_v"
vcr=$(mkdes vcrlf)
awk '{ printf "%s\r\n", $0 }' "$vcr/docs/architecture/runtime.md" > "$tmp/crlf.md"; cp "$tmp/crlf.md" "$vcr/docs/architecture/runtime.md"; commit_all "$vcr" crlf
vrun "$vcr"
eq "verify CRLF: mesmo veredito da tabela original" "$out" "$base_v"
prepend "$vcr/packages/api/src/server.ts" "// topo"; commit_all "$vcr" drift
ncr0=$(grep -c $'\r' "$vcr/docs/architecture/runtime.md")
vrun "$vcr" --fix
eq "verify --fix em CRLF: 3 corrigidas" "$(printf '%s\n' "$out" | sed -n 1p)" "DIVERGE conferidas=6 movidas=0 quebradas=0 sem-caixa=5 corrigidas=3"
eq "verify --fix em CRLF: os CR continuam todos lá" "$(grep -c $'\r' "$vcr/docs/architecture/runtime.md")" "$ncr0"
grep -qF 'api["API HTTP<br/>packages/api/src/server.ts:16"]' "$vcr/docs/architecture/runtime.md" && ok "verify --fix em CRLF: rótulo corrigido" || bad "verify --fix em CRLF: rótulo não corrigido"
# seção Evidências sem tabela legível: token próprio
vt=$(mkdes vtab)
printf '# x\n\n## Evidências\n\nsó texto, sem tabela\n' > "$vt/docs/architecture/runtime.md"; commit_all "$vt" semtabela
vrun "$vt"; eq "verify seção Evidências sem tabela: USO tabela-ilegivel" "$out/$rc" "USO tabela-ilegivel docs/architecture/runtime.md/2"

# --- TAB no trecho: o render troca por espaço, a conferência normaliza a linha ---
vtab=$(mkapp vmake)
printf 'run:\tbin/serve\n' > "$vtab/Makefile"; commit_all "$vtab" make
jq '.nos += [{id: "make", rotulo: "Make", fronteira: "processo", status: "observado",
              evidencias: [{arquivo: "Makefile", linha: 1, trecho: "run:\tbin/serve"}]}]' "$lista_app" > "$tmp/l-make.json"
runr "$vtab" "$tmp/l-make.json"; commit_all "$vtab" desenho
grep -qF '| make | `Makefile:1` | `run: bin/serve` |' "$vtab/docs/architecture/runtime.md" && ok "render: TAB do trecho vira espaço na tabela" || bad "render: tabela do Makefile inesperada"
vrun "$vtab"
eq "verify trecho com TAB: confere (não quebrada logo depois de gerar)" "$(printf '%s\n' "$out" | sed -n 1p)" "DIVERGE conferidas=10 movidas=0 quebradas=0 sem-caixa=5 corrigidas=0"

# --- assembly: tabelas ### Evidências por folha ---
vas=$(mkapp vasm)
runa() { rc=0; out=$(bash "$render" "$vas" "$lista_asm" 2>&1) || rc=$?; }
runa; commit_all "$vas" assembly
vrun "$vas"
nasm=$(jq '[.folhas[] | .nos[], .setas[] | (.evidencias // []) | length] | add' "$lista_asm")
eq "verify assembly: as duas folhas conferem" "$(printf '%s\n' "$out" | sed -n 1p | sed 's/ sem-caixa=[0-9]*//')" "DIVERGE conferidas=$nasm movidas=0 quebradas=0 corrigidas=0"
prepend "$vas/packages/api/src/server.ts" "// topo"
sed -i.bak '1i\
# topo' "$vas/Dockerfile"; rm "$vas/Dockerfile.bak"; commit_all "$vas" drift
vrun "$vas" --fix
eq "verify assembly --fix: movidas das duas folhas viram corrigidas" "$(printf '%s\n' "$out" | sed -n 1p | grep -o 'movidas=0 quebradas=0')/$(printf '%s\n' "$out" | grep -c '^corrigida')" "movidas=0 quebradas=0/$(printf '%s\n' "$out" | grep -c '^corrigida')"
[ "$(printf '%s\n' "$out" | grep -c '^corrigida')" -ge 2 ] && ok "verify assembly --fix: pelo menos uma por folha" || bad "verify assembly --fix: poucas corrigidas ($out)"
grep -qF 'api -->|"importa<br/>packages/api/src/server.ts:4"| shared' "$vas/docs/architecture/assembly.md" && ok "verify assembly --fix: seta da folha 1 com a linha nova" || bad "verify assembly --fix: seta da folha 1"
grep -qF 'dockerfile["Dockerfile da API<br/>Dockerfile:2"]' "$vas/docs/architecture/assembly.md" && ok "verify assembly --fix: nó da folha 2 com a linha nova" || bad "verify assembly --fix: nó da folha 2"
grep -qF '| dockerfile | `Dockerfile:2` | `FROM oven/bun:1` |' "$vas/docs/architecture/assembly.md" && ok "verify assembly --fix: tabela da folha 2 com a linha nova" || bad "verify assembly --fix: tabela da folha 2"
vrun "$vas"; [ "$(printf '%s\n' "$out" | sed -n 1p | grep -c 'movidas=0 quebradas=0')" -eq 1 ] && ok "verify assembly após --fix: sem movida" || bad "verify assembly após --fix: $out"

# --- ci-install: atômico (workflow por último; falha desfaz tudo) ---
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: ci-install escrita-falhou (root ignora permissão)"
else
  cf=$(mkapp cifail); ghc=$(tree "$cf/.github"); chmod 555 "$cf/.github/workflows"
  rc=0; out=$(bash "$cii" "$cf") || rc=$?
  chmod 755 "$cf/.github/workflows"
  eq "ci-install: workflow sem permissão → PULADO escrita-falhou exit 3" "$out/$rc" "PULADO escrita-falhou/3"
  eq "ci-install: falha no meio não deixa nada (nem scripts órfãos)" "$(tree "$cf/.github")/$([ -e "$cf/.github/blueprint" ] && echo sobrou || echo limpo)" "$ghc/limpo"
  rc=0; out=$(bash "$cii" "$cf") || rc=$?
  eq "ci-install: reexecução depois da falha instala" "$out/$rc" "OK .github/workflows/blueprint-conferencia.yml arquivos=8/0"
fi
# symlink mais fundo que o instalador checava: .github/blueprint/skills -> fora
cs2=$(mkapp cisym); mkdir -p "$cs2/.github/blueprint" "$tmp/fora2"; ln -s "$tmp/fora2" "$cs2/.github/blueprint/skills"
rc=0; out=$(bash "$cii" "$cs2") || rc=$?
eq "ci-install: .github/blueprint/skills symlink → recusa e nada escrito fora" "$out/$rc/$(ls -A "$tmp/fora2" | wc -l | tr -d ' ')" "USO ja-existe .github/blueprint/2/0"
cs3=$(mkapp cisym2); ln -s "$tmp/fora2" "$cs3/.github/blueprint"
rc=0; out=$(bash "$cii" "$cs3") || rc=$?
eq "ci-install: .github/blueprint symlink → recusa" "$out/$rc/$(ls -A "$tmp/fora2" | wc -l | tr -d ' ')" "USO ja-existe .github/blueprint/2/0"

# --- conferir-ci: o token não carrega controle (CR forjaria workflow command) ---
printf '#!/usr/bin/env bash\nprintf "PULADO leitura-falhou a\\r::stop-commands::x\\n"\nexit 3\n' > "$tmp/fakeci/verify.sh"
rc=0; out=$(GITHUB_STEP_SUMMARY="$tmp/sum4.md" bash "$tmp/fakeci/conferir-ci.sh" . 2>&1) || rc=$?
case "$out" in *$'\r'*) bad "conferir-ci: CR do repo chegou ao stdout do job" ;; *) ok "conferir-ci: stdout sem CR" ;; esac
eq "conferir-ci: token com controle ainda sai 0" "$rc" 0

# --- o conferir-ci instalado roda de verdade (layout copiado completo) ---
ci2=$(mkapp ciok); runr "$ci2" "$lista_app"; commit_all "$ci2" desenho
bash "$cii" "$ci2" >/dev/null
: > "$tmp/sum5.md"
rc=0; out=$(cd "$ci2" && GITHUB_STEP_SUMMARY="$tmp/sum5.md" bash .github/blueprint/skills/blueprint/scripts/conferir-ci.sh . 2>&1) || rc=$?
case "$(printf '%s\n' "$out" | tail -n 1)" in OK\ *|DIVERGE\ *) ok "conferir-ci instalado: a conferência rodou (não PULADO)" ;; *) bad "conferir-ci instalado: não rodou ($out)" ;; esac
eq "conferir-ci instalado: exit 0" "$rc" 0
# ============================ #205: camada lógica (flows) ======================================
entradas=$here/entradas.sh
lista_fl=$here/testdata/lista-flows-app.json
# ents <raiz>: "nome=classe(sinal)@arquivo:linha" de cada ponto de entrada do inventário, por vírgula.
ents() { jq -r '[.entradas[] | "\(.nome)=\(if .apoio then "apoio(\(.sinal))" else "produto" end)@\(.arquivo):\(.linha)"] | join(",")' "$1/docs/architecture/inventory.json"; }
# exe <raiz> <arquivo>: executável versionável (modo 100755), com shebang na linha 1.
exe() { mkdir -p "$(dirname "$1/$2")"; printf '#!/bin/sh\necho %s\n' "${2##*/}" > "$1/$2"; chmod 755 "$1/$2"; }
# commit_em <raiz> <dias atrás> <msg>: commit com data de autor e de commit controladas.
commit_em() { local t=$(( $(date +%s) - $2 * 86400 )); GIT_AUTHOR_DATE="$t +0000" GIT_COMMITTER_DATE="$t +0000" commit_all "$1" "$3"; }
# fluxo <entrada> <arquivo> <ln> <trecho> [<arquivo:linha:trecho>…]: um fluxo de um nó de entrada e um
# nó por prova extra, em cadeia; o assunto é "fluxo <entrada sem pe_>".
fluxo() {
  local e=$1 a=$2 l=$3 t=$4; shift 4
  printf '%s\n' "$@" | jq -R -s --arg e "$e" --arg a "$a" --argjson l "$l" --arg t "$t" '
    split("\n") | map(select(length > 0) | capture("^(?<arquivo>[^:]+):(?<linha>[0-9]+):(?<trecho>.*)$") | .linha |= tonumber) as $x
    | {entrada: $e, folha: {camada: "flows", assunto: ("fluxo " + ($e | ltrimstr("pe_"))), tipo: "flowchart", parcial: false, fora: []},
       nos: ([{id: "n0", rotulo: "entrada", fronteira: "passo", status: "observado", evidencias: [{arquivo: $a, linha: $l, trecho: $t}]}]
             + [range(0; $x | length) as $i | {id: "n\($i + 1)", rotulo: "passo", fronteira: "armazenamento", status: "observado", evidencias: [$x[$i]]}]),
       setas: [range(0; $x | length) as $i | {id: "s\($i)", de: "n\($i)", para: "n\($i + 1)", rotulo: "chama", status: "inferido", evidencias: []}]}'
}
# titulos <raiz>: os H2 dos fluxos desenhados no flows.md, por vírgula.
titulos() { grep -E '^## Fluxo [0-9]+: ' "$1/docs/architecture/flows.md" | sed 's/^## //' | paste -sd, -; }

# --- collect: os pontos de entrada da fixture app ---
fe=$(mkapp ent1); bash "$collect" "$fe" >/dev/null
eq "collect entradas app: CMD com o nome do serviço do Compose que o constrói, job de CI como apoio" "$(ents "$fe")" \
  "deploy=apoio(ci: .github/workflows/deploy.yml)@.github/workflows/deploy.yml:6,api=produto@Dockerfile:5,worker=produto@worker/Dockerfile:5"
eq "collect entradas app: ids pe_ e nada fora do teto" "$(jq -r '[.entradas[].id] | join(",")' "$fe/docs/architecture/inventory.json")/$(jq '.entradas_fora' "$fe/docs/architecture/inventory.json")" "pe_deploy,pe_api,pe_worker/0"

# --- collect: sinais de apoio por palavra separada, nunca por substring ---
ap=$(mkrepo apoio)
exe "$ap" test.sh; exe "$ap" latest.sh; exe "$ap" checkout.sh; exe "$ap" scripts/sub.sh
mkdir -p "$ap/tools/build-adapters/src" "$ap/tools/eval/src" "$ap/cmd/srv" "$ap/tools/big/src"
printf '[package]\nname = "gf-build"\n' > "$ap/tools/build-adapters/Cargo.toml"
printf 'use std::env;\nfn main() {}\n' > "$ap/tools/build-adapters/src/main.rs"
printf '[package]\nname = "gf-eval"\n' > "$ap/tools/eval/Cargo.toml"
printf 'fn main() {}\n' > "$ap/tools/eval/src/main.rs"
# Arquivo acima de 2 MB não é lido: o ponto sai na linha 1 (o `fn main` real está depois).
printf '[package]\nname = "big"\n' > "$ap/tools/big/Cargo.toml"
{ head -c 2200000 /dev/zero | tr '\0' '\n'; printf 'fn main() {}\n'; } > "$ap/tools/big/src/main.rs"
printf '{\n  "name": "x",\n  "bin": { "cli": "cli.js" },\n  "scripts": {\n    "test": "bash test.sh",\n    "test:unit": "x",\n    "typecheck": "tsc",\n    "start": "node ."\n  }\n}\n' > "$ap/package.json"
printf 'release:\n\t./latest.sh\nrun: dep\n\t./latest.sh\nVAR := 1\n' > "$ap/Makefile"
printf '[project]\nname = "py"\n[project.scripts]\nserve = "app:main"\n' > "$ap/pyproject.toml"
printf 'package main\n\nfunc main() {}\n' > "$ap/cmd/srv/main.go"
commit_all "$ap" apoio
bash "$collect" "$ap" >/dev/null
eq "collect apoio: test.sh e build-adapters são apoio, latest e checkout não; scripts e alvos pelo nome" "$(ents "$ap")" \
  "release=apoio(alvo: release)@Makefile:1,run=produto@Makefile:3,checkout.sh=produto@checkout.sh:1,srv=produto@cmd/srv/main.go:3,latest.sh=produto@latest.sh:1,cli=produto@package.json:3,test=apoio(script: test)@package.json:5,test:unit=apoio(script: test:unit)@package.json:6,typecheck=produto@package.json:7,start=produto@package.json:8,serve=produto@pyproject.toml:4,test.sh=apoio(nome: test.sh)@test.sh:1,big=produto@tools/big/src/main.rs:1,gf-build=apoio(caminho: build-adapters)@tools/build-adapters/src/main.rs:2,gf-eval=produto@tools/eval/src/main.rs:1"

# Teto de 200 pontos de entrada no inventário; o resto é contado em entradas_fora.
tt=$(mkrepo teto); for i in $(seq 1 205); do exe "$tt" "x$i.sh"; done; commit_all "$tt" teto
bash "$collect" "$tt" >/dev/null
eq "collect entradas: teto de 200 e o resto contado" "$(jq '"\(.entradas | length)/\(.entradas_fora)"' -r "$tt/docs/architecture/inventory.json")" "200/5"
# Arquivo acima de 2 MB não é lido (package.json, main.go, Makefile): a coleta segue e não dá ponto dele.
bg=$(mkrepo grande); pad() { head -c 2200000 /dev/zero | tr '\0' "$1"; }
{ printf '{\n  "name": "g",'; pad '\n'; printf '  "scripts": { "start": "x" }\n}\n'; } > "$bg/package.json"
{ pad '\n'; printf 'func main() {}\n'; } > "$bg/main.go"
{ pad '\n'; printf 'run:\n\ttrue\n'; } > "$bg/Makefile"
commit_all "$bg" grande
rc=0; bash "$collect" "$bg" >/dev/null || rc=$?
eq "collect entradas: arquivo acima de 2 MB não dá ponto de entrada" "$rc/$(jq -c '.entradas' "$bg/docs/architecture/inventory.json")" "0/[]"
gp=$(mkrepo grandepy); { printf '[project]\nname = "g"\n[project.scripts]\nserve = "a:b"\n'; head -c 2200000 /dev/zero | tr '\0' '\n'; } > "$gp/pyproject.toml"
commit_all "$gp" grandepy
rc=0; bash "$collect" "$gp" >/dev/null || rc=$?
eq "collect entradas: pyproject acima de 2 MB não dá ponto de entrada" "$rc/$(jq -c '.entradas' "$gp/docs/architecture/inventory.json")" "0/[]"
# Palavras de apoio spec, specs e ci, cada uma separada.
pw=$(mkrepo palavras); exe "$pw" run-specs.sh
printf '{\n  "name": "p",\n  "scripts": {\n    "spec": "x",\n    "ci:local": "x"\n  }\n}\n' > "$pw/package.json"
commit_all "$pw" palavras
bash "$collect" "$pw" >/dev/null
eq "collect entradas: spec, specs e ci são palavras de apoio" "$(ents "$pw")" \
  "spec=apoio(script: spec)@package.json:4,ci:local=apoio(script: ci:local)@package.json:5,run-specs.sh=apoio(nome: run-specs.sh)@run-specs.sh:1"
# Caractere invisível (bidi, C1): no caminho, o ponto fica de fora; no nome, vira espaço.
bd=$(mkrepo bidi); exe "$bd" "$(printf 'a\342\200\256b.sh')"
mkdir -p "$bd/.github/workflows"; printf 'on: push\njobs:\n  "x\342\200\217y\302\205z":\n    runs-on: x\n' > "$bd/.github/workflows/w.yml"
commit_all "$bd" bidi
bash "$collect" "$bd" >/dev/null
eq "collect entradas: bidi no caminho fica de fora, no nome vira espaço" "$(ents "$bd")" "x y z=apoio(ci: .github/workflows/w.yml)@.github/workflows/w.yml:3"
# bin em string (o nome do pacote) e receitas do justfile (com parâmetro; atribuição `:=` não é receita).
bs=$(mkrepo binstr)
printf '{\n  "name": "ferramenta",\n  "bin": "cli.js"\n}\n' > "$bs/package.json"
printf 'set shell := ["bash"]\nbuild alvo:\n\techo\nserve:\n\techo\n' > "$bs/justfile"
commit_all "$bs" binstr
bash "$collect" "$bs" >/dev/null
eq "collect entradas: bin em string e receitas do justfile" "$(ents "$bs")" \
  "build=apoio(alvo: build)@justfile:2,serve=produto@justfile:4,ferramenta=produto@package.json:3"
# Nomes: alvo com segredo no nome sai mascarado, e executável com segredo no caminho fica de fora (o
# caminho é a prova); chave vazia e chave com aspas ficam de fora; nome
# cortado em 40; controle no job de CI vira espaço; scripts do Poetry e binários de src/bin do Cargo.
nm=$(mkrepo nomes); longo=$(head -c 50 /dev/zero | tr '\0' l)
printf '{\n  "name": "n",\n  "scripts": {\n    "": "x",\n    "a\\"b": "y",\n    "%s": "z"\n  }\n}\n' "$longo" > "$nm/package.json"
printf '[tool.poetry]\nname = "p"\n\n[tool.poetry.scripts]\nserve = "m:main"\n' > "$nm/pyproject.toml"
mkdir -p "$nm/src/bin"; printf '[package]\nname = "crate"\n' > "$nm/Cargo.toml"; printf 'use x;\nfn main() {}\n' > "$nm/src/bin/tool.rs"
exe "$nm" 'API_TOKEN=supersecret1'; printf 'sk-ant-abcdef123456789xyz:\n\ttrue\n' > "$nm/Makefile"
mkdir -p "$nm/.github/workflows"; printf 'on: push\njobs:\n  "a\001b":\n    runs-on: x\n' > "$nm/.github/workflows/w.yml"
commit_all "$nm" nomes
bash "$collect" "$nm" >/dev/null
eq "collect entradas: nome mascarado, vazio, com aspas, longo, Poetry e src/bin" "$(ents "$nm")" \
  "a b=apoio(ci: .github/workflows/w.yml)@.github/workflows/w.yml:3,sk-ant-abcdef[REDACTED]=produto@Makefile:1,$(head -c 40 /dev/zero | tr '\0' l)=produto@package.json:6,serve=produto@pyproject.toml:5,tool=produto@src/bin/tool.rs:2"

# package.json: só as chaves de topo abrem `scripts` e `bin` (directories.bin e config.scripts não), e cada
# script sai na linha dele, não na de uma chave homônima aninhada.
nk=$(mkrepo aninhado)
printf '{\n  "name": "n",\n  "directories": { "bin": "./b" },\n  "config": {\n    "scripts": {\n      "start": "aninhado"\n    }\n  },\n  "scripts": {\n    "a": { "start": "n" },\n    "start": "x"\n  },\n  "bin": { "cli": "c.js" }\n}\n' > "$nk/package.json"
commit_all "$nk" aninhado
bash "$collect" "$nk" >/dev/null
eq "collect entradas: scripts e bin de topo, na linha certa" "$(ents "$nk")" "a=produto@package.json:10,start=produto@package.json:11,cli=produto@package.json:13"
# 30 mil scripts (cerca de 600 KB): a leitura é uma passada só, e a coleta termina em segundos.
gk=$(mkrepo muitos)
{ printf '{\n  "name": "m",\n  "scripts": {\n'; seq 1 30000 | awk '{ printf "    \"s%d\": \"echo %d\"%s\n", $1, $1, ($1 < 30000 ? "," : "") }'; printf '  }\n}\n'; } > "$gk/package.json"
commit_all "$gk" muitos
rc=0; to=(); command -v timeout >/dev/null 2>&1 && to=(timeout 20)
"${to[@]}" bash "$collect" "$gk" >/dev/null || rc=$?
eq "collect entradas: 30 mil scripts em menos de 20 s, teto de 200" "$rc/$(jq -r '"\(.entradas | length)/\(.entradas_fora)/\(.entradas[0].linha)"' "$gk/docs/architecture/inventory.json")" "0/200/29800/4"

# --- entradas.sh: churn de 90 dias e candidatos ---
ch=$(mkrepo churn)
for x in a b c d e f g; do exe "$ch" "$x.sh"; done; exe "$ch" test.sh
commit_em "$ch" 200 base
echo '# velho' >> "$ch/f.sh"; commit_em "$ch" 120 f-velho
echo '# 1' >> "$ch/g.sh"; commit_em "$ch" 10 g1
echo '# 2' >> "$ch/g.sh"; commit_em "$ch" 5 g2
echo '# 1' >> "$ch/a.sh"; echo '# x' >> "$ch/test.sh"; commit_em "$ch" 3 a1
bash "$collect" "$ch" >/dev/null
rc=0; out=$(bash "$entradas" "$ch") || rc=$?
eq "entradas.sh: exit 0" "$rc" 0
eq "entradas.sh: churn só dos últimos 90 dias" "$(ev '[.entradas[] | "\(.nome)=\(.churn)"] | join(",")')" \
  "a.sh=1,b.sh=0,c.sh=0,d.sh=0,e.sh=0,f.sh=0,g.sh=2,test.sh=1"
eq "entradas.sh: 6 candidatos de produto pelo churn, apoio de fora" "$(ev '[.entradas[] | select(.candidato) | .nome] | join(",")')" "a.sh,b.sh,c.sh,d.sh,e.sh,g.sh"
# Com menos de 3 de produto, o apoio completa os candidatos.
pa=$(mkrepo poucos); exe "$pa" run.sh; exe "$pa" test.sh; exe "$pa" lint.sh; exe "$pa" build.sh; commit_all "$pa" poucos
bash "$collect" "$pa" >/dev/null
rc=0; out=$(bash "$entradas" "$pa") || rc=$?
eq "entradas.sh: com 1 de produto, os de apoio também são candidatos" "$(ev '[.entradas[] | select(.candidato) | .nome] | join(",")')" "build.sh,lint.sh,run.sh,test.sh"
# Raiz numa subpasta do repo: o churn casa os caminhos relativos à raiz dada, como os do inventário.
sb=$(mkrepo fora); mkdir -p "$sb/sub"; exe "$sb" sub/a.sh; commit_em "$sb" 200 base
echo '# 1' >> "$sb/sub/a.sh"; commit_em "$sb" 2 a
bash "$collect" "$sb/sub" >/dev/null
rc=0; out=$(bash "$entradas" "$sb/sub") || rc=$?
eq "entradas.sh: raiz em subpasta conta o churn do arquivo" "$(ev '[.entradas[] | "\(.nome)=\(.churn)"] | join(",")')" "a.sh=1"
rc=0; out=$(bash "$entradas" "$fxapp") || rc=$?
eq "entradas.sh: sem inventário, leitura-falhou" "$out/$rc" "PULADO leitura-falhou docs/architecture/inventory.json/3"
ev0=$(mkapp entv); bash "$collect" "$ev0" >/dev/null
jq 'del(.entradas)' "$ev0/docs/architecture/inventory.json" > "$tmp/inv-sem.json"; cp "$tmp/inv-sem.json" "$ev0/docs/architecture/inventory.json"
rc=0; out=$(bash "$entradas" "$ev0") || rc=$?
eq "entradas.sh: inventário sem entradas é inventario-sem-entradas, não lista vazia" "$out/$rc" "PULADO inventario-sem-entradas/3"
# Nível antes do churn: 7 scripts comuns no package.json da raiz, com churn, não tiram o CMD da API
# nem o do worker (processos de runtime) dos candidatos.
nv=$(mkapp nivel)
printf '{\n  "name": "orders-monorepo",\n  "private": true,\n  "workspaces": ["packages/*"],\n  "scripts": {\n    "dev": "x",\n    "start": "x",\n    "format": "x",\n    "typecheck": "x",\n    "prepare": "x",\n    "db:migrate": "x",\n    "storybook": "x"\n  }\n}\n' > "$nv/package.json"
commit_all "$nv" scripts
bash "$collect" "$nv" >/dev/null
rc=0; out=$(bash "$entradas" "$nv") || rc=$?
eq "entradas.sh: processos de runtime antes dos scripts, mesmo com o churn dos scripts" \
  "$rc/$(ev '[.entradas[] | select(.candidato) | .id] | join(",")')/$(ev '[.entradas[] | select(.id == "pe_api" or .id == "pe_dev") | "\(.id)=\(.nivel)"] | join(",")')" \
  "0/pe_api,pe_dev,pe_start,pe_format,pe_typecheck,pe_worker/pe_api=1,pe_dev=2"
# A janela de 90 dias conta da data do commit do HEAD, não do relógio: num repo de 2020 o churn ainda
# aparece, e o commit de 200 dias antes do HEAD fica de fora.
hd=$(mkrepo headdata); exe "$hd" a.sh; exe "$hd" b.sh
em2020() { local t=$((1577836800 - $2 * 86400)); GIT_AUTHOR_DATE="$t +0000" GIT_COMMITTER_DATE="$t +0000" commit_all "$1" "$3"; }
em2020 "$hd" 200 base; echo '# 1' >> "$hd/b.sh"; em2020 "$hd" 150 b1; echo '# 1' >> "$hd/a.sh"; em2020 "$hd" 10 a1
echo '# 2' >> "$hd/a.sh"; em2020 "$hd" 0 a2
bash "$collect" "$hd" >/dev/null
rc=0; out=$(bash "$entradas" "$hd") || rc=$?
eq "entradas.sh: janela de 90 dias a partir do HEAD" "$rc/$(ev '[.entradas[] | "\(.nome)=\(.churn)"] | join(",")')" "0/a.sh=2,b.sh=0"
# Nenhum nome de arquivo imita o separador de commits do log: `@@` tem churn como os outros.
sp=$(mkrepo separador); exe "$sp" '@@'; commit_all "$sp" base; echo '# 1' >> "$sp/@@"; commit_all "$sp" um
bash "$collect" "$sp" >/dev/null
rc=0; out=$(bash "$entradas" "$sp") || rc=$?
eq "entradas.sh: arquivo @@ conta churn" "$rc/$(ev '[.entradas[] | "\(.nome)=\(.churn)"] | join(",")')" "0/@@=2"
# HEAD não nascido: os pontos do índice, churn 0. Ref quebrada e objeto ausente: git-falhou.
un=$(mkrepo naonascido); exe "$un" a.sh; git -C "$un" add -A
bash "$collect" "$un" >/dev/null
rc=0; out=$(bash "$entradas" "$un") || rc=$?
eq "entradas.sh: HEAD não nascido dá churn 0" "$rc/$(ev '[.entradas[] | "\(.nome)=\(.churn)"] | join(",")')" "0/a.sh=0"
rq=$(mkrepo refquebrada); exe "$rq" a.sh; commit_all "$rq" base; bash "$collect" "$rq" >/dev/null
echo lixo > "$rq/.git/refs/heads/main"
rc=0; out=$(bash "$entradas" "$rq") || rc=$?
eq "entradas.sh: ref quebrada → PULADO git-falhou" "$out/$rc" "PULADO git-falhou/3"
oa=$(mkrepo objausente); exe "$oa" a.sh; commit_all "$oa" base
for i in 1 2; do echo "# $i" >> "$oa/a.sh"; commit_all "$oa" "c$i"; done
bash "$collect" "$oa" >/dev/null
# Sem o avô, o `log -1` do HEAD ainda lê; só o log do churn, que anda a história, falha.
avo=$(git -C "$oa" rev-parse HEAD~2); rm -f "$oa/.git/objects/${avo:0:2}/${avo:2}"
rc=0; out=$(bash "$entradas" "$oa") || rc=$?
eq "entradas.sh: commit ausente no log do churn → PULADO git-falhou" "$out/$rc" "PULADO git-falhou/3"
# Binário do Cargo e script do pyproject são processos (nível 1): ganham dos scripts do package.json,
# mesmo com o churn deles.
nb=$(mkrepo nivelbin); mkdir -p "$nb/src"
printf '[package]\nname = "crate"\n' > "$nb/Cargo.toml"; printf 'fn main() {}\n' > "$nb/src/main.rs"
printf '[project]\nname = "py"\n[project.scripts]\nserve = "app:main"\n' > "$nb/pyproject.toml"
printf '{\n  "name": "n",\n  "scripts": {\n    "a": "x",\n    "b": "x",\n    "c": "x",\n    "d": "x",\n    "e": "x"\n  }\n}\n' > "$nb/package.json"
commit_all "$nb" base; echo ' ' >> "$nb/package.json"; commit_all "$nb" pkg
bash "$collect" "$nb" >/dev/null
rc=0; out=$(bash "$entradas" "$nb") || rc=$?
eq "entradas.sh: bin do Cargo e script do pyproject no nível 1" "$rc/$(ev '[.entradas[] | select(.candidato) | .nome] | join(",")')" "0/a,b,c,d,serve,crate"

# --- check: a camada flows em {"fluxos": […]} ---
runc "$fe" "$lista_fl"
eq "check fluxos: exit 0 e um resultado por fluxo" "$rc/$(ev '.fluxos | length')/$(ev '[.fluxos[].resumo.quebrada] | add')" "0/3/0"
inval "check fluxos: entrada fora do inventário" "$fe" <(jq '.fluxos[0].entrada = "pe_x"' "$lista_fl") ".fluxos[0].entrada: ponto de entrada fora do inventario"
inval "check fluxos: entrada repetida" "$fe" <(jq '.fluxos[1].entrada = "pe_worker"' "$lista_fl") ".fluxos[1].entrada: fluxo repetido para pe_worker"
inval "check fluxos: nenhum fluxo com pontos de entrada no inventário" "$fe" <(jq '.fluxos = []' "$lista_fl") ".fluxos: ao menos um fluxo"
inval "check fluxos: mais de 10" "$fe" <(jq '.fluxos = [range(0; 11) as $i | .fluxos[0]]' "$lista_fl") ".fluxos: array de ate 10 fluxos"
inval "check fluxos: erro de um fluxo leva .fluxos[i] no caminho" "$fe" <(jq '.fluxos[1].nos[0].fronteira = "processo"' "$lista_fl") ".fluxos[1].nos[0].fronteira: passo|armazenamento|externo"
inval "check fluxos: fluxo de outra camada" "$fe" <(jq '.fluxos[2].folha.camada = "runtime"' "$lista_fl") ".fluxos[2].folha.camada: flows"
inval "check fluxos: rótulo com bidi (U+202E)" "$fe" <(jq '.fluxos[0].nos[0].rotulo = "a\u202eb"' "$lista_fl") ".fluxos[0].nos[0].rotulo: string de 1 a 60 caracteres sem controle"
inval "check fluxos: rótulo com C1 (U+0085)" "$fe" <(jq '.fluxos[0].nos[0].rotulo = "a\u0085b"' "$lista_fl") ".fluxos[0].nos[0].rotulo: string de 1 a 60 caracteres sem controle"
runc "$fxapp" "$lista_fl"
eq "check fluxos: sem inventário, leitura-falhou" "$out/$rc" "PULADO leitura-falhou docs/architecture/inventory.json/3"
runc "$ev0" "$lista_fl"
eq "check fluxos: inventário sem entradas" "$out/$rc" "PULADO inventario-sem-entradas/3"

# --- render: a fixture app, com o fluxo principal do gabarito no top 3 ---
fr=$(mkapp flr); bash "$collect" "$fr" >/dev/null
runr "$fr" "$lista_fl"
fmd=$fr/docs/architecture/flows.md
eq "render flows: token" "$out/$rc" "OK docs/architecture/flows.md inferidos=1 movidas=0 parciais=0/0"
eq "render flows: os 3 fluxos por alcance, apoio por último" "$(titulos "$fr")" \
  "Fluxo 1: Pedido HTTP até o banco,Fluxo 2: Worker grava pedidos,Fluxo 3: Deploy da imagem"
# As setas do gabarito no fluxo 1, casadas pelo arquivo das provas das pontas (não pelo rótulo).
awk '/^## Fluxo 1: /{f=1; next} /^## /{f=0} f' "$fmd" > "$tmp/fl1.md"
gab=$tmp/fx/gabarito.json
faltam=$(jq -R -s -r --slurpfile g "$gab" '
  split("\n") as $L
  | ([$L[] | capture("^\\| (?<id>[A-Za-z0-9_]+) \\| `(?<a>[^:`]+):[0-9]+` \\|")] | group_by(.id) | map({key: .[0].id, value: .[0].a}) | from_entries) as $arq
  | [$L[] | capture("^  (?<de>[A-Za-z0-9_]+)->>(?<para>[A-Za-z0-9_]+): ")] as $E
  | [$g[0].app.fluxo.setas[] | . as $s | select([$E[] | select($arq[.de] == $s.arquivo_de and $arq[.para] == $s.arquivo_para)] | length == 0) | "\(.de)->\(.para)"]
  | join(",")' "$tmp/fl1.md")
eq "render flows: o fluxo 1 tem as setas HTTP → fila → worker → banco do gabarito" "${faltam:-nenhuma}" "nenhuma"
grep -qF "$(jq -r '.app.fluxo.entrada | "\(.arquivo):\(.linha)"' "$gab")" "$tmp/fl1.md" && ok "render flows: o fluxo 1 parte do ponto de entrada do gabarito" || bad "render flows: fluxo 1 sem o ponto de entrada"
grep -qxF 'Fluxos traçados: 3 de 3 pontos de entrada; viram folha os 3 de maior **alcance** (peças do inventário que o fluxo alcança), produto antes de **apoio**.' "$fmd" \
  && ok "render flows: a folha-índice diz o que foi traçado e escolhido" || bad "render flows: sem a linha do critério"
grep -qF '| `pe_deploy` | `deploy` | apoio | `ci: .github/workflows/deploy.yml` | 1 | 0 | fluxo 3 (flowchart) |' "$fmd" && ok "render flows: o ponto de apoio mostra o sinal" || bad "render flows: linha do deploy sem o sinal"
grep -qF '| `pe_api` | `api` | produto | — | 7 | 0 | fluxo 1 (sequence) |' "$fmd" && ok "render flows: alcance e tipo do fluxo da API (7 peças, sequence)" || bad "render flows: alcance da API"
# #206: o tipo é do gerador, pela evidência. O fluxo principal (o do gabarito, que cruza 4 peças) sai
# sequence; o do worker, com 2 peças, fica flowchart.
eq "render flows: o fluxo 1 sai no tipo do gabarito, com a linha do ponto e do tipo" \
  "$(sed -n '/^```mermaid$/{n;p;q;}' "$tmp/fl1.md")/$(grep -c '^Ponto de entrada: `pe_api` · tipo `sequence`\.$' "$tmp/fl1.md")" \
  "$(jq -r '.app.fluxo.tipo | if . == "sequence" then "sequenceDiagram" else . end' "$gab")/1"
eq "render flows: fluxo de 2 peças fica flowchart" "$(awk '/^## Fluxo 2: /{f=1; next} /^## /{f=0} f' "$fmd" | sed -n '/^```mermaid$/{n;p;q;}')" "flowchart LR"
grep -qxF '  participant aviso as notifica o cliente<br/>inferido' "$tmp/fl1.md" && grep -qxF '  api->>fila: publica o pedido<br/>packages/api/src/server.ts:11' "$tmp/fl1.md" \
  && ok "render flows sequence: participante por nó (inferido sem prova) e mensagem por seta" || bad "render flows sequence: participante ou mensagem"
grep -qF '    pe_api["api · fluxo 1<br/>Dockerfile:5"]' "$fmd" && grep -qF '| pe_api | `Dockerfile:5` | `CMD ["bun", "packages/api/src/server.ts"]` |' "$fmd" \
  && ok "render flows: a folha-índice desenha o ponto com a prova e o fluxo" || bad "render flows: nó ou prova do ponto api"
[ "$(grep -c '^```mermaid$' "$fmd")" -eq 4 ] && ok "render flows: 4 blocos Mermaid (índice e 3 fluxos)" || bad "render flows: blocos Mermaid"
# doc viva: o --fix corrige a linha nova no índice e no fluxo.
commit_all "$fr" desenho
prepend "$fr/Dockerfile" "# topo"; commit_all "$fr" topo
bash "$vf" "$fr" --fix >/dev/null || true
grep -qF '    pe_api["api · fluxo 1<br/>Dockerfile:6"]' "$fmd" && grep -qxF '  participant cmd as bun sobe a API<br/>Dockerfile:6' "$fmd" \
  && ok "verify --fix: prova movida corrigida na folha-índice e no fluxo" || bad "verify --fix: flows.md sem a linha nova"
runr "$fr" <(jq '.fluxos[0].entrada = "pe_x"' "$lista_fl")
eq "render flows: INVALIDO do check passa adiante" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" "INVALIDO|.fluxos[0].entrada: ponto de entrada fora do inventario/1"
grep -A2 -F '  subgraph sg_apoio["Apoio (rebaixado)"]' "$fmd" | grep -qF '    pe_deploy["deploy · fluxo 3<br/>.github/workflows/deploy.yml:6"]' \
  && grep -A1 -F '  subgraph sg_produto["Produto"]' "$fmd" | grep -qF '    pe_api[' \
  && ok "render flows: o índice agrupa o apoio no subgraph Apoio (rebaixado)" || bad "render flows: subgraph de apoio do índice"
# Linha do ponto com bidi: o índice escreve espaço no lugar, a prova segue observada e o verify confere.
bf=$(mkrepo bidilinha); printf 'web: x\342\201\247y node\n' > "$bf/Procfile"; commit_all "$bf" bidi
bash "$collect" "$bf" >/dev/null
runr "$bf" <(fluxo pe_web Procfile 1 'web: x' | jq -s '{fluxos: .}')
git -C "$bf" add -A >/dev/null; git -C "$bf" -c user.name=t -c user.email=t@t commit -qm desenho
rc2=0; vo=$(bash "$vf" "$bf") || rc2=$?
eq "render flows: linha com bidi sai com espaço e confere no verify" "$out/$rc/$(grep -F '| pe_web |' "$bf/docs/architecture/flows.md")/$(printf '%s' "$vo" | sed -n 1p)/$rc2" \
  "OK docs/architecture/flows.md inferidos=0 movidas=0 parciais=0/0/| pe_web | \`Procfile:1\` | \`web: x y node\` |/OK conferidas=2 corrigidas=0/0"
# Seletor de variação e filler Hangul na linha do ponto: somem sem ser formato, então não entram na régua
# de evidência (`invisivel` casa com o semctrl.sed do check.sh): a prova segue observada e o verify confere.
for cp in '\357\270\217:fe0f' '\343\205\244:3164'; do
  bv=$(mkrepo "sumido-${cp#*:}"); printf "web: x${cp%%:*}y node\n" > "$bv/Procfile"; commit_all "$bv" sumido
  bash "$collect" "$bv" >/dev/null
  runr "$bv" <(fluxo pe_web Procfile 1 'web: x' | jq -s '{fluxos: .}')
  git -C "$bv" add -A >/dev/null; git -C "$bv" -c user.name=t -c user.email=t@t commit -qm desenho
  rc2=0; vo=$(bash "$vf" "$bv") || rc2=$?
  eq "render flows: linha com ${cp#*:} segue observada e confere no verify" "$out/$rc/$(grep -F '| pe_web |' "$bv/docs/architecture/flows.md" | cut -d'|' -f2-3)/$(printf '%s' "$vo" | sed -n 1p)/$rc2" \
    "OK docs/architecture/flows.md inferidos=0 movidas=0 parciais=0/0/ pe_web | \`Procfile:1\` /OK conferidas=2 corrigidas=0/0"
done
# lib: `seminvis` remove cada codepoint de `sumido` (e as bordas das faixas) sem tocar nos vizinhos; `temctrl` não os acusa.
eq "lib: seminvis remove o sumido e poupa os vizinhos; temctrl não acusa o sumido" \
  "$(jq -n -c -L "$here" 'include "lib";
    ([847, 4447, 4448, 6158, 8293, 12644, 65024, 65039, 65440, 65529, 65531] | map([97, ., 98] | implode | seminvis) | unique),
    ([32, 65040, 65528, 65532] | map([97, ., 98] | implode | seminvis | explode | length) | unique),
    ([65039, 65531, 847] | map([97, ., 98] | implode | temctrl) | unique)' | paste -sd/ -)" \
  '["ab"]/[3]/[false]'
# Falha do awk que lê a linha do ponto: leitura-falhou, não redacao-falhou.
mkdir -p "$tmp/awkfalha"; cat > "$tmp/awkfalha/awk" <<STUB
#!/bin/sh
case "\$*" in *"NR == n {"*) exit 2 ;; esac
exec $(command -v awk) "\$@"
STUB
chmod +x "$tmp/awkfalha/awk"
fluxo pe_web Procfile 1 'web: x' | jq -s '{fluxos: .}' > "$tmp/l-awk.json"
rc=0; out=$(PATH="$tmp/awkfalha:$PATH" bash "$render" "$bf" "$tmp/l-awk.json") || rc=$?
eq "render flows: awk que falha na linha do ponto → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou Procfile/3"

# --- render: alcance, desempate por churn e apoio rebaixado, numa fixture com empate ---
# p1 alcança 3 peças; p2, p3 e p4, 2 cada; test.sh (apoio) alcança as 4. Churn: p4=2, p3=1, p2=0.
ti=$(mkrepo empate)
printf 'services:\n  s1:\n    image: a\n  s2:\n    image: b\n  s3:\n    image: c\n  s4:\n    image: d\n' > "$ti/docker-compose.yml"
for x in p1 p2 p3 p4; do exe "$ti" "$x.sh"; done; exe "$ti" test.sh
commit_em "$ti" 200 base
echo '# 1' >> "$ti/p4.sh"; commit_em "$ti" 20 p4a
echo '# 2' >> "$ti/p4.sh"; echo '# 1' >> "$ti/p3.sh"; commit_em "$ti" 10 p4b
echo '# 3' >> "$ti/p4.sh"; commit_em "$ti" 5 p4c
bash "$collect" "$ti" >/dev/null
{ fluxo pe_p1_sh p1.sh 1 '#!/bin/sh' 'docker-compose.yml:3:image: a' 'docker-compose.yml:5:image: b' 'docker-compose.yml:7:image: c'
  fluxo pe_p2_sh p2.sh 1 '#!/bin/sh' 'docker-compose.yml:3:image: a' 'docker-compose.yml:5:image: b'
  fluxo pe_p3_sh p3.sh 1 '#!/bin/sh' 'docker-compose.yml:5:image: b' 'docker-compose.yml:7:image: c'
  fluxo pe_p4_sh p4.sh 1 '#!/bin/sh' 'docker-compose.yml:7:image: c' 'docker-compose.yml:9:image: d'
  fluxo pe_test_sh test.sh 1 '#!/bin/sh' 'docker-compose.yml:3:image: a' 'docker-compose.yml:5:image: b' 'docker-compose.yml:7:image: c' 'docker-compose.yml:9:image: d'
} | jq -s '{fluxos: .}' > "$tmp/l-empate.json"
runr "$ti" "$tmp/l-empate.json"
eq "render empate: token (as setas do fluxo de teste são inferidas)" "$out/$rc" "OK docs/architecture/flows.md inferidos=7 movidas=0 parciais=0/0"
eq "render empate: alcance primeiro, churn desempata, apoio fica de fora" "$(titulos "$ti")" "Fluxo 1: fluxo p1_sh,Fluxo 2: fluxo p4_sh,Fluxo 3: fluxo p3_sh"
grep -qF '| `p2.sh` | produto | — | 2 | 0 | — |' "$ti/docs/architecture/flows.md" && ok "render empate: o traçado fora do top 3 aparece no índice sem fluxo" || bad "render empate: linha do p2"
grep -qF '| `test.sh` | apoio | `nome: test.sh` | 4 | 0 | — |' "$ti/docs/architecture/flows.md" && ok "render empate: o apoio de maior alcance fica rebaixado" || bad "render empate: linha do test.sh"

# --- render: repo só com testes ainda sai com fluxos desenhados ---
st=$(mkrepo sotestes); exe "$st" test.sh; exe "$st" lint.sh; exe "$st" check.sh
printf '{\n  "name": "t",\n  "scripts": { "test": "bash test.sh" }\n}\n' > "$st/package.json"; commit_all "$st" testes
bash "$collect" "$st" >/dev/null
rc=0; out=$(bash "$entradas" "$st") || rc=$?
eq "só testes: todos os pontos são apoio e candidatos" "$(ev '[.entradas[] | select(.candidato and .apoio) | .nome] | join(",")')" "check.sh,lint.sh,test,test.sh"
{ fluxo pe_check_sh check.sh 1 '#!/bin/sh'; fluxo pe_lint_sh lint.sh 1 '#!/bin/sh'; fluxo pe_test_sh test.sh 1 '#!/bin/sh' 'test.sh:2:echo test.sh'
  fluxo pe_test package.json 3 '"test": "bash test.sh"'; } | jq -s '{fluxos: .}' > "$tmp/l-testes.json"
runr "$st" "$tmp/l-testes.json"
eq "só testes: 3 fluxos desenhados" "$rc/$(grep -cE '^## Fluxo [0-9]+: ' "$st/docs/architecture/flows.md")" "0/3"

# --- render: o trecho do índice passa pelo redact antes do corte; linha acima de 2000 bytes = inferido ---
ps=$(mkrepo procseg)
{ printf 'web: API_KEY=sk-ant-abcdef123456789xyz node x\n'; printf 'long: %s\n' "$(head -c 2100 /dev/zero | tr '\0' a)"
  printf 'work: %s\n' "$(head -c 70 /dev/zero | tr '\0' b)"; } > "$ps/Procfile"
commit_all "$ps" proc
bash "$collect" "$ps" >/dev/null
fluxo pe_web Procfile 1 'web: API_KEY=sk-ant-abcdef123456789xyz node x' | jq -s '{fluxos: .}' > "$tmp/l-proc.json"
runr "$ps" "$tmp/l-proc.json"
grep -qF abcdef123456789xyz "$ps/docs/architecture/flows.md" && bad "render flows: segredo vazou para o flows.md" || ok "render flows: segredo não vazou"
grep -qF '| pe_web | `Procfile:1` | `web: API_KEY=[REDACTED]' "$ps/docs/architecture/flows.md" && ok "render flows: trecho do índice mascarado" || bad "render flows: trecho do índice sem máscara"
grep -qF '| pe_long | inferido | — |' "$ps/docs/architecture/flows.md" && ok "render flows: linha acima de 2000 bytes sai inferido" || bad "render flows: linha longa entrou como prova"
grep -qF "| pe_work | \`Procfile:3\` | \`work: $(head -c 54 /dev/zero | tr '\0' b)\` |" "$ps/docs/architecture/flows.md" && ok "render flows: trecho do índice cortado em 60" || bad "render flows: trecho do índice sem o corte em 60"
# Mascarar antes de cortar: o token que cruza a posição 60 não deixa pedaço sem máscara.
pg=$(mkrepo procgh)
printf 'tok: %sghp_abcdefghijklmnopqrstuvwxyz0123456789\n' "$(head -c 42 /dev/zero | tr '\0' y)" > "$pg/Procfile"; commit_all "$pg" gh
bash "$collect" "$pg" >/dev/null
runr "$pg" <(fluxo pe_tok Procfile 1 'tok:' | jq -s '{fluxos: .}')
eq "render flows: o token que cruza o corte sai mascarado, e a prova segue observada" "$out/$rc/$(grep -F '| pe_tok |' "$pg/docs/architecture/flows.md")" \
  "OK docs/architecture/flows.md inferidos=0 movidas=0 parciais=0/0/| pe_tok | \`Procfile:1\` | \`tok: $(head -c 42 /dev/zero | tr '\0' y)ghp_[REDACTED\` |"
# Ponto de entrada que aponta para fora do repo ou para arquivo não versionado (inventário editado à
# mão): o render não lê o arquivo, e o ponto sai inferido. Arquivo versionado ilegível: leitura-falhou.
printf 'segredo-de-fora\n' > "$tmp/fora.txt"; printf 'segredo-solto\n' > "$pg/solto.txt"
printf '#!/bin/sh\necho priv\n' > "$pg/priv.sh"; ln -s "$tmp/fora.txt" "$pg/link.sh"; commit_all "$pg" priv; git -C "$pg" rm -q --cached solto.txt 2>/dev/null || true
jq '.entradas += [{apoio: false, arquivo: "../fora.txt", id: "pe_fora", linha: 1, nome: "fora", sinal: null, tipo: "executavel"},
                  {apoio: false, arquivo: "solto.txt", id: "pe_solto", linha: 1, nome: "solto", sinal: null, tipo: "executavel"},
                  {apoio: false, arquivo: "link.sh", id: "pe_link", linha: 1, nome: "link", sinal: null, tipo: "executavel"},
                  {apoio: false, arquivo: "priv.sh", id: "pe_priv", linha: 1, nome: "priv", sinal: null, tipo: "executavel"}]' \
  "$pg/docs/architecture/inventory.json" > "$tmp/inv.json" && cat "$tmp/inv.json" > "$pg/docs/architecture/inventory.json"
runr "$pg" <(fluxo pe_tok Procfile 1 'tok:' | jq -s '{fluxos: .}')
eq "render flows: ponto fora do repo, não versionado e symlink saem inferidos, sem ler o arquivo" \
  "$out/$rc/$(grep -cE '^\| pe_(fora|solto|link) \| inferido \| — \|$' "$pg/docs/architecture/flows.md")/$(grep -c 'segredo-' "$pg/docs/architecture/flows.md")" \
  "OK docs/architecture/flows.md inferidos=3 movidas=0 parciais=0/0/3/0"
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: render flows leitura-falhou (root lê qualquer arquivo)"
else
  chmod 000 "$pg/priv.sh"; runr "$pg" <(fluxo pe_tok Procfile 1 'tok:' | jq -s '{fluxos: .}'); chmod 644 "$pg/priv.sh"
  eq "render flows: ponto de entrada ilegível → PULADO leitura-falhou" "$out/$rc" "PULADO leitura-falhou priv.sh/3"
fi

# --- render: repo sem ponto de entrada: folha-índice vazia, sem fluxo ---
ne=$(mkrepo semponto); printf 'oi\n' > "$ne/README.md"; commit_all "$ne" r
bash "$collect" "$ne" >/dev/null
runr "$ne" <(jq -n '{fluxos: []}')
eq "render sem ponto de entrada: token" "$out/$rc" "OK docs/architecture/flows.md inferidos=0 movidas=0 parciais=0/0"
grep -qF 'vazio["Nada encontrado<br/>Procurado em:' "$ne/docs/architecture/flows.md" && ! grep -qE '^## Fluxo ' "$ne/docs/architecture/flows.md" \
  && ok "render sem ponto de entrada: índice diz nada encontrado e não há fluxo" || bad "render sem ponto de entrada: índice"

# ============================ #206: tipo pela evidência, fluxo nomeado e ponto achado pelo agente =====
# chkf <raiz> <lista>: check de uma folha flows solta, pelo caminho interno (--fluxo) do render.sh.
chkf() { cat "$2" > "$tmp/cur.json"; rc=0; out=$(bash "$check" "$1" "$tmp/cur.json" --fluxo 2>&1) || rc=$?; }
# secao <md> <k>: o texto do H2 `## Fluxo k:` até o próximo H2 de fluxo.
secao() { awk -v k="## Fluxo $2: " 'index($0, k) == 1 {f=1; print; next} /^## Fluxo [0-9]+: /{f=0} f' "$1"; }
# --- check: o agente manda flowchart; a folha tipada (render.sh) confere o formato dela ---
inval "check fluxos: o agente manda flowchart, o tipo é do gerador" "$fe" <(jq '.fluxos[0].folha.tipo = "sequence"' "$lista_fl") ".fluxos[0].folha.tipo: flowchart (o tipo final e do gerador)"
jq '.fluxos[2] | del(.entrada) | .folha.tipo = "sequence"' "$lista_fl" > "$tmp/fseq.json"
chkf "$fe" "$tmp/fseq.json"
eq "check folha sequence (caminho do render): confere" "$rc/$(ev '.resumo.quebrada')" "0/0"
jq '.nos[0].fronteira = "estado" | .folha.tipo = "state"' "$tmp/fseq.json" > "$tmp/fst1.json"
chkf "$fe" "$tmp/fst1.json"
eq "check folha state com 1 estado: INVALIDO" "$rc/$(printf '%s\n' "$out" | sed -n 2p)" "1/.nos: folha state pede 2 estados"
inval "check fluxos: id de fluxo começa por letra ou _" "$fe" <(jq '.fluxos[0].nos[0].id = "9x" | .fluxos[0].setas[0].de = "9x"' "$lista_fl") ".fluxos[0].nos[0].id: id de fluxo comeca com letra ou _"
for w in participant state scale href; do
  inval "check fluxos: id reservado do sequenceDiagram/stateDiagram ($w)" "$fe" <(jq --arg w "$w" '.fluxos[0].nos[0].id = $w | .fluxos[0].setas[0].de = $w' "$lista_fl") ".fluxos[0].nos[0].id: id reservado do Mermaid"
done

# --- render: state pela máquina de estados provada; sem a prova, volta a flowchart ---
sm=$(mkapp estado)
printf 'class Pedido:\n    RECEBIDO = "recebido"\n    PAGO = "pago"\n\n    def pagar(self):\n        self.estado = self.PAGO\n' > "$sm/worker/estados.py"
commit_all "$sm" estados; bash "$collect" "$sm" >/dev/null
jq -n '{fluxos: [{entrada: "pe_worker", folha: {camada: "flows", assunto: "Estados do pedido", tipo: "flowchart", parcial: false, fora: []},
  nos: [{id: "recebido", rotulo: "Recebido; 100% #x", fronteira: "estado", status: "observado", evidencias: [{arquivo: "worker/estados.py", linha: 2, trecho: "RECEBIDO = \"recebido\""}]},
        {id: "pago", rotulo: "Pago \\ `x`", fronteira: "estado", status: "observado", evidencias: [{arquivo: "worker/estados.py", linha: 3, trecho: "PAGO = \"pago\""}]},
        {id: "enviado", rotulo: "Enviado", fronteira: "estado", status: "inferido", evidencias: []}],
  setas: [{id: "pagar", de: "recebido", para: "pago", rotulo: "Pedido::pagar; cobra", status: "observado", evidencias: [{arquivo: "worker/estados.py", linha: 6, trecho: "self.estado = self.PAGO"}]},
          {id: "enviar", de: "pago", para: "enviado", rotulo: "envia", status: "inferido", evidencias: []}]}]}' > "$tmp/l-estado.json"
runr "$sm" "$tmp/l-estado.json"
secao "$sm/docs/architecture/flows.md" 1 > "$tmp/st1.md"
eq "render state: token" "$out/$rc" "OK docs/architecture/flows.md inferidos=2 movidas=0 parciais=0/0"
eq "render state: 2 estados e a transição provados dão stateDiagram-v2" "$(sed -n '/^```mermaid$/{n;p;q;}' "$tmp/st1.md")/$(grep -c '^Ponto de entrada: `pe_worker` · tipo `state`\.$' "$tmp/st1.md")" "stateDiagram-v2/1"
grep -qxF '  state "Recebido#59; 100#37; #35;x<br/>worker/estados.py:2" as recebido' "$tmp/st1.md" \
  && grep -qxF '  state "Pago #92; #96;x#96;<br/>worker/estados.py:3" as pago' "$tmp/st1.md" \
  && grep -qxF '  recebido --> pago : Pedido#58;#58;pagar#59; cobra<br/>worker/estados.py:6' "$tmp/st1.md" \
  && grep -qxF '  class enviado inferido' "$tmp/st1.md" \
  && ok "render state: estado e transição com ; % # \\ e crase como entidade, : na transição, e o inferido marcado" || bad "render state: linhas do stateDiagram"
# Sem a prova de um estado, a máquina não está provada: o fluxo volta a flowchart, com os estados no subgraph.
jq '.fluxos[0].nos[1].evidencias[0].trecho = "PAGO = 42"' "$tmp/l-estado.json" > "$tmp/l-estado2.json"
sm2=$(mkapp estado2); cp "$sm/worker/estados.py" "$sm2/worker/estados.py"; commit_all "$sm2" estados; bash "$collect" "$sm2" >/dev/null
runr "$sm2" "$tmp/l-estado2.json"
eq "render state sem a prova de um estado: flowchart com o subgraph Estados" \
  "$(secao "$sm2/docs/architecture/flows.md" 1 | sed -n '/^```mermaid$/{n;p;q;}')/$(secao "$sm2/docs/architecture/flows.md" 1 | grep -c '^  subgraph sg_estados\["Estados"\]$')" "flowchart LR/1"
# 2 estados provados sem transição provada entre eles: não é máquina, fica flowchart. Com a transição e
# 3 peças alcançadas (a fila e o banco do Compose), state vence sequence.
sm3=$(mkapp estado3); cp "$sm/worker/estados.py" "$sm3/worker/estados.py"; commit_all "$sm3" estados; bash "$collect" "$sm3" >/dev/null
jq '.fluxos[0].setas[0] |= (.status = "inferido" | .evidencias = [])' "$tmp/l-estado.json" > "$tmp/l-estado3.json"
runr "$sm3" "$tmp/l-estado3.json"
eq "render state: 2 estados sem transição provada entre eles ficam flowchart" "$rc/$(secao "$sm3/docs/architecture/flows.md" 1 | sed -n '/^```mermaid$/{n;p;q;}')" "0/flowchart LR"
jq '.fluxos[0].nos += [{id: "fila", rotulo: "fila", fronteira: "armazenamento", status: "observado", evidencias: [{arquivo: "docker-compose.yml", linha: 10, trecho: "image: redis:7"}]},
                      {id: "banco", rotulo: "banco", fronteira: "armazenamento", status: "observado", evidencias: [{arquivo: "docker-compose.yml", linha: 12, trecho: "image: postgres:16"}]}]' \
  "$tmp/l-estado.json" > "$tmp/l-estado4.json"
runr "$sm3" "$tmp/l-estado4.json"
eq "render state: com 3 peças alcançadas, state vence sequence" "$rc/$(grep -c '^| `pe_worker` | `worker` | produto | — | 3 | [0-9]* | fluxo 1 (state) |$' "$sm3/docs/architecture/flows.md")/$(secao "$sm3/docs/architecture/flows.md" 1 | sed -n '/^```mermaid$/{n;p;q;}')" "0/1/stateDiagram-v2"
# doc viva: o --fix acha o estado e a transição do stateDiagram-v2.
commit_all "$sm" desenho; prepend "$sm/worker/estados.py" "# topo"; commit_all "$sm" topo
bash "$vf" "$sm" --fix >/dev/null || true
grep -qxF '  state "Pago #92; #96;x#96;<br/>worker/estados.py:4" as pago' "$sm/docs/architecture/flows.md" \
  && grep -qxF '  recebido --> pago : Pedido#58;#58;pagar#59; cobra<br/>worker/estados.py:7' "$sm/docs/architecture/flows.md" \
  && ok "verify --fix: estado e transição com a linha nova" || bad "verify --fix: stateDiagram sem a linha nova"

# --- /blueprint flows <ponto>: entradas.sh marca só o ponto pedido ---
rc=0; out=$(bash "$entradas" "$fe" --nomeado pe_worker) || rc=$?
eq "entradas --nomeado: o único candidato é o ponto pedido" "$rc/$(ev '[.entradas[] | select(.candidato) | .id] | join(",")')" "0/pe_worker"
rc=0; out=$(bash "$entradas" "$fe" --nomeado pe_nada) || rc=$?
eq "entradas --nomeado: ponto fora do inventário" "$out/$rc" "USO fluxo-inexistente/2"
rc=0; out=$(bash "$entradas" "$fe" --nomeado 'pe_x;rm') || rc=$?
eq "entradas --nomeado: ponto sem a forma de id" "$out/$rc" "USO fluxo-invalido/2"
rc=0; out=$(bash "$entradas" "$fe" --nomeado '') || rc=$?
eq "entradas --nomeado vazio: fluxo-invalido, nunca o modo completo" "$out/$rc" "USO fluxo-invalido/2"
fn=$(mkapp nomeado); bash "$collect" "$fn" >/dev/null
printf '# Lógica\n\nfolha à mão\n' > "$fn/docs/architecture/flows.md"
rc=0; out=$(bash "$entradas" "$fn" --nomeado pe_worker) || rc=$?
eq "entradas --nomeado: folha-índice ilegível para antes do agente" "$out/$rc" "USO indice-ilegivel docs/architecture/flows.md/2"
rm "$fn/docs/architecture/flows.md"
# Sem flows.md: o nomeado sai sozinho, como Fluxo 1.
jq '{fluxos: [.fluxos[] | select(.entrada == "pe_worker") | .folha.assunto = "Worker refeito"]}' "$lista_fl" > "$tmp/l-nom.json"
rc=0; out=$(bash "$render" "$fn" "$tmp/l-nom.json" --nomeado pe_worker) || rc=$?
eq "render --nomeado sem flows.md: índice e o fluxo pedido" "$out/$rc/$(titulos "$fn")" "OK docs/architecture/flows.md inferidos=0 movidas=0 parciais=0/0/Fluxo 1: Worker refeito"
# Sobre o flows.md escrito: o fluxo pedido entra no lugar do dele, e o resto fica byte a byte.
runr "$fn" "$lista_fl"; cp "$fn/docs/architecture/flows.md" "$tmp/nom-antes.md"
rc=0; out=$(bash "$render" "$fn" "$tmp/l-nom.json" --nomeado pe_worker) || rc=$?
eq "render --nomeado: só o título do fluxo pedido muda" "$rc/$(diff "$tmp/nom-antes.md" "$fn/docs/architecture/flows.md" | sed -n '/^[<>]/p' | paste -sd'|' -)" \
  "0/< ## Fluxo 2: Worker grava pedidos|> ## Fluxo 2: Worker refeito"
for bad_ in '{fluxos: .fluxos[0:2]}' '{fluxos: [.fluxos[1]]}'; do
  jq "$bad_" "$lista_fl" > "$tmp/l-nom-bad.json"
  rc=0; out=$(bash "$render" "$fn" "$tmp/l-nom-bad.json" --nomeado pe_worker) || rc=$?
  eq "render --nomeado: lista com outro fluxo ($bad_) é INVALIDO" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" \
    "INVALIDO|.fluxos: o fluxo nomeado pede um fluxo so, com entrada igual ao ponto pedido/1"
done
for l_ in "$lista_app" "$lista_asm"; do
  rc=0; out=$(bash "$render" "$fn" "$l_" --nomeado pe_worker) || rc=$?
  eq "render --nomeado com outra camada ($(basename "$l_")): USO" "$out/$rc" "USO nomeado-sem-flows/2"
done
cp "$fn/docs/architecture/flows.md" "$tmp/nom-ok.md"
rc=0; out=$(bash "$render" "$fn" "$tmp/l-nom.json" --nomeado '') || rc=$?
eq "render --nomeado vazio: fluxo-invalido, sem escrever" "$out/$rc/$(cmp -s "$fn/docs/architecture/flows.md" "$tmp/nom-ok.md" && echo igual || echo mudou)" "USO fluxo-invalido/2/igual"
# Dois pontos dizem fluxo 2 e há dois `## Fluxo 2:`: a contagem bate, mas um H2 se repete.
sed -e '/^| `pe_deploy` |/s/| fluxo 3 (flowchart) |$/| fluxo 2 (flowchart) |/' -e 's/^## Fluxo 3: /## Fluxo 2: /' "$tmp/nom-ok.md" > "$fn/docs/architecture/flows.md"
rc=0; out=$(bash "$entradas" "$fn" --nomeado pe_worker) || rc=$?
eq "entradas --nomeado: H2 de fluxo repetido é folha-índice ilegível" "$out/$rc" "USO indice-ilegivel docs/architecture/flows.md/2"
# Corpo de um fluxo preservado fora do formato do gerador (HTML, link javascript:): ilegível, nos dois scripts.
for planta in '<script>alert(1)</script>' '[x](javascript:alert(1))'; do
  awk -v p="$planta" '{print} /^\| api_fila \|/ && !f {print ""; print p; f=1}' "$tmp/nom-ok.md" > "$fn/docs/architecture/flows.md"
  grep -qxF -- "$planta" "$fn/docs/architecture/flows.md" || bad "corpo plantado: a planta não entrou"
  rc=0; out=$(bash "$entradas" "$fn" --nomeado pe_worker) || rc=$?
  rc2=0; out2=$(bash "$render" "$fn" "$tmp/l-nom.json" --nomeado pe_worker) || rc2=$?
  eq "flows <ponto>: corpo preservado com $planta é ilegível" "$out/$rc/$out2/$rc2" "USO indice-ilegivel docs/architecture/flows.md/2/USO indice-ilegivel docs/architecture/flows.md/2"
done
cp "$tmp/nom-ok.md" "$fn/docs/architecture/flows.md"
# A folha-índice velha não descreve mais o inventário: o ponto do fluxo 3 sumiu, ou o id pe_worker
# passou a ser de um Procfile (e o worker do Dockerfile virou pe_worker_2).
dz=$(mkapp desat1); bash "$collect" "$dz" >/dev/null; runr "$dz" "$lista_fl"; commit_all "$dz" desenho
git -C "$dz" rm -q .github/workflows/deploy.yml; commit_all "$dz" sem-deploy; bash "$collect" "$dz" >/dev/null
cp "$dz/docs/architecture/flows.md" "$tmp/dz.md"
jq '{fluxos: [.fluxos[] | select(.entrada == "pe_api")]}' "$lista_fl" > "$tmp/l-api.json"
rc=0; out=$(bash "$entradas" "$dz" --nomeado pe_api) || rc=$?
rc2=0; out2=$(bash "$render" "$dz" "$tmp/l-api.json" --nomeado pe_api) || rc2=$?
eq "flows <ponto>: ponto com fluxo que sumiu do inventário é folha-índice desatualizada, sem escrever" \
  "$out/$rc/$out2/$rc2/$(cmp -s "$dz/docs/architecture/flows.md" "$tmp/dz.md" && echo igual || echo mudou)" \
  "USO indice-desatualizado docs/architecture/flows.md/2/USO indice-desatualizado docs/architecture/flows.md/2/igual"
dw=$(mkapp desat2); bash "$collect" "$dw" >/dev/null; runr "$dw" "$lista_fl"; commit_all "$dw" desenho
printf 'worker: python worker/main.py\n' > "$dw/Procfile"; commit_all "$dw" procfile; bash "$collect" "$dw" >/dev/null
eq "collect: o Procfile toma o id pe_worker" "$(jq -r '[.entradas[] | select(.id | startswith("pe_worker")) | "\(.id)=\(.arquivo)"] | join(",")' "$dw/docs/architecture/inventory.json")" "pe_worker=Procfile,pe_worker_2=worker/Dockerfile"
rc=0; out=$(bash "$entradas" "$dw" --nomeado pe_api) || rc=$?
rc2=0; out2=$(bash "$render" "$dw" "$tmp/l-api.json" --nomeado pe_api) || rc2=$?
eq "flows <ponto>: id do fluxo que trocou de dono é folha-índice desatualizada" "$out/$rc/$out2/$rc2" \
  "USO indice-desatualizado docs/architecture/flows.md/2/USO indice-desatualizado docs/architecture/flows.md/2"
# A tabela diz fluxo 9, e não há `## Fluxo 9:`: a folha-índice não bate com os fluxos.
sed '/^| `pe_worker` |/s/| fluxo 2 (flowchart) |$/| fluxo 9 (flowchart) |/' "$fn/docs/architecture/flows.md" > "$tmp/nom-ruim.md"
cp "$tmp/nom-ruim.md" "$fn/docs/architecture/flows.md"
rc=0; out=$(bash "$render" "$fn" "$tmp/l-nom.json" --nomeado pe_worker) || rc=$?
eq "render --nomeado: folha-índice que não bate com os fluxos, sem escrever" "$out/$rc/$(cmp -s "$fn/docs/architecture/flows.md" "$tmp/nom-ruim.md" && echo igual || echo mudou)/$(cmp -s "$tmp/nom-ruim.md" "$tmp/nom-antes.md" && echo igual || echo mudou)" \
  "USO indice-ilegivel docs/architecture/flows.md/2/igual/mudou"
# Ponto traçado e não desenhado: entra depois do último, e o índice o marca.
cp "$ti/docs/architecture/flows.md" "$tmp/emp-antes.md"
fluxo pe_p2_sh p2.sh 1 '#!/bin/sh' 'docker-compose.yml:3:image: a' | jq -s '{fluxos: .}' > "$tmp/l-p2.json"
rc=0; out=$(bash "$render" "$ti" "$tmp/l-p2.json" --nomeado pe_p2_sh) || rc=$?
eq "render --nomeado de um ponto sem fluxo: entra como Fluxo 4" "$rc/$(titulos "$ti")" "0/Fluxo 1: fluxo p1_sh,Fluxo 2: fluxo p4_sh,Fluxo 3: fluxo p3_sh,Fluxo 4: fluxo p2_sh"
# Do `## Fluxo 1:` ao fim do flows.md velho = do `## Fluxo 1:` à linha em branco antes do `## Fluxo 4:`.
n1=$(grep -n '^## Fluxo 1: ' "$ti/docs/architecture/flows.md" | cut -d: -f1); n4=$(grep -n '^## Fluxo 4: ' "$ti/docs/architecture/flows.md" | cut -d: -f1)
eq "render --nomeado: os fluxos 1 a 3 ficam byte a byte" "$(sed -n "$(grep -n '^## Fluxo 1: ' "$tmp/emp-antes.md" | cut -d: -f1),\$p" "$tmp/emp-antes.md" | cksum)" \
  "$(sed -n "${n1:-1},$((${n4:-2} - 2))p" "$ti/docs/architecture/flows.md" | cksum)"
grep -qF '| `pe_p2_sh` | `p2.sh` | produto | — | 1 | 0 | fluxo 4 (flowchart) |' "$ti/docs/architecture/flows.md" \
  && grep -qF '| `pe_p1_sh` | `p1.sh` | produto | — | 3 | 0 | fluxo 1 (sequence) |' "$ti/docs/architecture/flows.md" \
  && ok "render --nomeado: o índice traz o novo fluxo e preserva alcance, fluxo e tipo dos outros" || bad "render --nomeado: linhas do índice"

# --- ponto achado pelo agente ---
ag=$(mkapp achado); mkdir -p "$ag/app/routes" "$ag/tests/e2e"
printf 'export function GET() {\n  return new Response("ok");\n}\n' > "$ag/app/routes/health.ts"
printf 'export async function run() {\n}\n' > "$ag/tests/e2e/run.ts"
printf 'export const x = 1;\n' > "$ag/solto.ts"; mkdir -p "$ag/.git/info"; echo solto.ts >> "$ag/.git/info/exclude"
commit_all "$ag" rotas
bash "$collect" "$ag" >/dev/null
# achado <nome> <arquivo> <linha> <trecho> [<arquivo:linha:trecho>…]: fluxo de um ponto achado pelo agente.
achado() {
  local n=$1; shift
  fluxo pe_tmp "$@" | jq --arg n "$n" --arg a "$1" --argjson l "$2" --arg t "$3" 'del(.entrada) | .achado = {nome: $n, arquivo: $a, linha: $l, trecho: $t} | .folha.assunto = "achado"'
}
{ jq -c '.fluxos[]' "$lista_fl"
  achado "$(printf 'rota\342\200\256health\342\200\213sk-ant-abcdef123456789xyz')" app/routes/health.ts 1 'export function GET() {' 'docker-compose.yml:2:api:' 'docker-compose.yml:10:image: redis:7' 'docker-compose.yml:12:image: postgres:16'
  achado "$(printf 'e2e\363\240\201\277')" tests/e2e/run.ts 2 'export async function run() {'; } | jq -s '{fluxos: .}' > "$tmp/l-ach.json"
# Recusas: a prova do achado é conferida como evidência, e um ponto sem prova não existe.
ach1() { jq --arg k "$1" --argjson v "$2" '.fluxos[3].achado[$k] = $v' "$tmp/l-ach.json"; }
inval "check achado: arquivo não versionado é recusado" "$ag" <(ach1 arquivo '"solto.ts"') ".fluxos[3].achado.arquivo: nao versionado"
eq "check achado: o INVALIDO sai numa linha só" "$(printf '%s\n' "$out" | grep -c 'achado')" 1
inval "check achado: arquivo fora do repo é recusado" "$ag" <(ach1 arquivo '"../fora.ts"') ".fluxos[3].achado.arquivo: segmento .."
inval "check achado: prova quebrada é INVALIDO" "$ag" <(ach1 trecho '"export function POST() {"') ".fluxos[3].achado: prova quebrada (trecho-ausente)"
inval "check achado: ponto já no inventário" "$ag" <(jq '.fluxos[3].achado += {arquivo: "Dockerfile", linha: 5, trecho: "CMD"}' "$tmp/l-ach.json") ".fluxos[3].achado: ponto ja no inventario (pe_api)"
inval "check achado: achado repetido" "$ag" <(jq '.fluxos[4].achado = .fluxos[3].achado' "$tmp/l-ach.json") ".fluxos[4].achado: achado repetido (app/routes/health.ts:1)"
inval "check achado: entrada e achado juntos" "$ag" <(jq '.fluxos[3].entrada = "pe_api"' "$tmp/l-ach.json") ".fluxos[3]: entrada ou achado, nunca os dois"
inval "check achado: nome vazio" "$ag" <(ach1 nome '"  "') ".fluxos[3].achado.nome: string de 1 a 200 caracteres"
agi=$ag/docs/architecture/inventory.json
runr "$ag" "$tmp/l-ach.json"
eq "render achado: token" "$out/$rc" "OK docs/architecture/flows.md inferidos=4 movidas=0 parciais=0/0"
eq "render achado: gravado no inventory.json com a prova, a linha nova e o apoio pela mesma régua" \
  "$(jq -r '[.entradas[] | select(.achado) | "\(.id)|\(.tipo)|\(.arquivo):\(.linha)|\(.trecho)|\(.apoio)|\(.sinal)"] | join(",")' "$agi")" \
  "pe_rota_health_sk_ant_abcdef_REDACTED|agente|app/routes/health.ts:1|export function GET() {|false|null,pe_e2e|agente|tests/e2e/run.ts:1|export async function run() {|true|caminho: tests"
grep -qF abcdef123456789xyz "$agi" "$ag/docs/architecture/flows.md" && bad "render achado: segredo do nome vazou" || ok "render achado: segredo do nome mascarado"
eq "render achado: bidi e largura zero do nome viram espaço" "$(jq -r '.entradas[] | select(.tipo == "agente") | .nome' "$agi" | head -1)" "rota health sk-ant-abcdef[REDACTED]"
eq "render achado: disputa o top 3 pelo alcance (3 peças), e sai sequence" "$(titulos "$ag")" "Fluxo 1: Pedido HTTP até o banco,Fluxo 2: achado,Fluxo 3: Worker grava pedidos"
grep -qF '| `pe_rota_health_sk_ant_abcdef_REDACTED` | `rota health sk-ant-abcdef[REDACTED]` (achado pelo agente) | produto | — | 3 | 1 | fluxo 2 (sequence) |' "$ag/docs/architecture/flows.md" \
  && grep -qF '| `pe_e2e` | `e2e` (achado pelo agente) | apoio | `caminho: tests` |' "$ag/docs/architecture/flows.md" \
  && grep -qF '    pe_e2e["e2e (agente)<br/>tests/e2e/run.ts:1"]' "$ag/docs/architecture/flows.md" \
  && ok "render achado: o índice marca achado pelo agente, com a classe e a prova" || bad "render achado: linhas do índice"
# A coleta seguinte mantém o achado (nenhum sinal o acha de novo), com o mesmo id; o nome que chega
# com segredo (inventário editado à mão) sai mascarado.
cp "$agi" "$tmp/agi-antes.json"
bash "$collect" "$ag" >/dev/null
eq "collect: o achado do agente passa para o inventário novo, com o mesmo id" "$(jq -c '[.entradas[] | select(.achado)]' "$agi")" "$(jq -c '[.entradas[] | select(.achado)]' "$tmp/agi-antes.json")"
jq '(.entradas[] | select(.id == "pe_e2e") | .nome) = "e2e sk-ant-abcdef123456789xyz"' "$tmp/agi-antes.json" > "$agi"
bash "$collect" "$ag" >/dev/null
eq "collect: nome do achado no inventário salvo passa pelo redact" "$(jq -r '.entradas[] | select(.tipo == "agente" and (.arquivo | startswith("tests/"))) | .nome' "$agi")" "e2e sk-ant-abcdef[REDACTED]"
# Achado salvo no mesmo arquivo:linha de um ponto que a coleta acha: o ponto da coleta fica, o achado sai.
jq '.entradas += [{achado: true, tipo: "agente", id: "pe_dup", nome: "dup", arquivo: "Dockerfile", linha: 5, trecho: "CMD", apoio: false, sinal: null}]' "$tmp/agi-antes.json" > "$agi"
bash "$collect" "$ag" >/dev/null
eq "collect: achado salvo na linha de um ponto da coleta sai do inventário" "$(jq -r '[.entradas[] | select(.arquivo == "Dockerfile" and .linha == 5) | .id] | join(",")' "$agi")" "pe_api"
cp "$tmp/agi-antes.json" "$agi"
# Doc viva: o verify confere a prova do achado gravada no inventory.json.
commit_all "$ag" desenho
rc=0; out=$(bash "$vf" "$ag") || rc=$?
prepend "$ag/app/routes/health.ts" "// topo"; commit_all "$ag" topo
rc=0; out=$(bash "$vf" "$ag") || rc=$?
ln_=$(grep -n '"id": "pe_rota_health_sk_ant_abcdef_REDACTED"' "$agi" | cut -d: -f1)
printf '%s\n' "$out" | grep -qxF "$(printf 'movida\tdocs/architecture/inventory.json\t%s\tpe_rota_health_sk_ant_abcdef_REDACTED\tapp/routes/health.ts:1\t2' "$ln_")" \
  && ok "verify: prova do achado movida, apontada no inventory.json" || bad "verify: achado movido sem achado ($out)"
bash "$vf" "$ag" --fix >/dev/null || true
eq "verify --fix: a linha nova do achado vai ao inventory.json" "$(jq -r '.entradas[] | select(.id == "pe_rota_health_sk_ant_abcdef_REDACTED") | .linha' "$agi")" 2
commit_all "$ag" fix
grep -v 'export async function run' "$ag/tests/e2e/run.ts" > "$tmp/run.ts"; cp "$tmp/run.ts" "$ag/tests/e2e/run.ts"; commit_all "$ag" quebra
rc=0; out=$(bash "$vf" "$ag") || rc=$?
printf '%s\n' "$out" | grep -qE "^quebrada$(printf '\t')docs/architecture/inventory.json$(printf '\t')[0-9]+$(printf '\t')pe_e2e$(printf '\t')tests/e2e/run.ts:1$(printf '\t')trecho-ausente\$" \
  && ok "verify: prova quebrada do achado vira achado da conferência" || bad "verify: achado quebrado ($out)"
echo app/routes/health.ts >> "$ag/.git/info/exclude"; git -C "$ag" rm -q --cached app/routes/health.ts; commit_all "$ag" solto2
rc=0; out=$(bash "$vf" "$ag") || rc=$?
eq "verify: achado em arquivo não versionado é recusado, apontado pela linha do índice" "$(printf '%s\n' "$out" | sed -n 1p)/$rc/$(printf '%s\n' "$out" | sed -n 2p | sed -E 's/:[0-9]+ / N /')" \
  "INVALIDO/1/docs/architecture/flows.md N pe_rota_health_sk_ant_abcdef_REDACTED.arquivo: nao versionado"
bash "$collect" "$ag" >/dev/null
eq "collect: achado em arquivo que deixou de ser versionado sai do inventário" "$(jq -r '[.entradas[] | select(.achado) | .id] | join(",")' "$agi")" "pe_e2e"
# A prova de um achado não é caixa de peça: o achado na linha do manifest do pacote shared deixa a peça
# orders_shared sem caixa. E o achado em arquivo não versionado é apontado pela linha dele no inventory.json.
vi_=$(mkapp invach); bash "$collect" "$vi_" >/dev/null; runr "$vi_" "$lista_fl"
printf 'export const x = 1;\n' > "$vi_/solto.ts"; mkdir -p "$vi_/.git/info"; echo solto.ts >> "$vi_/.git/info/exclude"
jq '.entradas += [{achado: true, tipo: "agente", id: "pe_shared", nome: "shared", arquivo: "packages/shared/package.json", linha: 2, trecho: "@orders/shared", apoio: false, sinal: null}]' \
  "$vi_/docs/architecture/inventory.json" > "$tmp/vi.json" && cp "$tmp/vi.json" "$vi_/docs/architecture/inventory.json"
commit_all "$vi_" desenho
rc=0; out=$(bash "$vf" "$vi_") || rc=$?
printf '%s\n' "$out" | grep -qxF "$(printf 'sem-caixa\torders_shared\tmanifest\tpackages/shared/package.json:2')" \
  && printf '%s\n' "$out" | grep -q '^DIVERGE conferidas=[0-9]* movidas=0 quebradas=0 ' \
  && ok "verify: a prova do achado confere e não cobre a peça" || bad "verify: achado cobriu a peça ($out)"
jq '.entradas += [{achado: true, tipo: "agente", id: "pe_solto", nome: "solto", arquivo: "solto.ts", linha: 1, trecho: "export const x", apoio: false, sinal: null}]' \
  "$tmp/vi.json" > "$vi_/docs/architecture/inventory.json"; commit_all "$vi_" solto
ln_=$(grep -n '"id": "pe_solto"' "$vi_/docs/architecture/inventory.json" | cut -d: -f1)
rc=0; out=$(bash "$vf" "$vi_") || rc=$?
eq "verify: achado em arquivo não versionado é apontado no inventory.json" "$(printf '%s\n' "$out" | sed -n 1,2p | paste -sd'|' -)/$rc" \
  "INVALIDO|docs/architecture/inventory.json:$ln_ pe_solto.arquivo: nao versionado/1"

# ============================ #207: teto de leituras e folha parcial ===========================
# A folha que esgota o teto de 60 leituras sai `parcial: true`, com `fora` listando o que não foi lido
# (references/contrato.md §Teto de leituras). O check recusa a marca malformada; o render escreve a marca
# e a lista antes do bloco mermaid e conta `parciais=`; o verify não lê a lista como evidência.
# parc <jq de .folha> <lista>: a lista com a folha marcada (o filtro recebe .folha).
parc() { jq ".folha |= ($1)" "$2"; }
pa=$(mkapp parc-chk)
runc "$pa" <(parc '.parcial = true | .fora = ["packages/api/src/routes", "worker/jobs"]' "$lista_app")
eq "check folha parcial com fora: válida" "$rc" "0"
inval "check INVALIDO: parcial sem fora" "$pa" <(parc '.parcial = true | .fora = []' "$lista_app") ".folha.fora: folha parcial lista o que ficou de fora"
inval "check INVALIDO: parcial com fora ausente" "$pa" <(parc '.parcial = true | del(.fora)' "$lista_app") ".folha.fora: folha parcial lista o que ficou de fora"
inval "check INVALIDO: fora numa folha que não é parcial" "$pa" <(parc '.parcial = false | .fora = ["x"]' "$lista_app") ".folha.fora: so na folha parcial (parcial: true)"
inval "check INVALIDO: fora sem parcial" "$pa" <(parc 'del(.parcial) | .fora = ["x"]' "$lista_app") ".folha.fora: so na folha parcial (parcial: true)"
inval "check INVALIDO: fora acima de 50 itens" "$pa" <(parc '.parcial = true | .fora = [range(0; 51) | "f\(.)"]' "$lista_app") ".folha.fora: no maximo 50 itens"
runc "$pa" <(parc '.parcial = true | .fora = [range(0; 50) | "f\(.)"]' "$lista_app")
eq "check fora com 50 itens: válida (o teto é 50)" "$rc" "0"
inval "check INVALIDO: item de fora acima de 200 caracteres" "$pa" <(parc '.parcial = true | .fora = ["ok", ([range(0; 201) | "a"] | join(""))]' "$lista_app") ".folha.fora[1]: string de 1 a 200 caracteres"
runc "$pa" <(parc '.parcial = true | .fora = [([range(0; 200) | "a"] | join(""))]' "$lista_app")
eq "check item de fora com 200 caracteres: válido" "$rc" "0"
inval "check INVALIDO: item de fora só invisível e espaço" "$pa" <(parc '.parcial = true | .fora = ["ok", " \t​ "]' "$lista_app") ".folha.fora[1]: string de 1 a 200 caracteres"
inval "check INVALIDO: item de fora vazio" "$pa" <(parc '.parcial = true | .fora = [""]' "$lista_app") ".folha.fora[0]: string de 1 a 200 caracteres"
inval "check INVALIDO: item de fora sem letra nem número" "$pa" <(parc '.parcial = true | .fora = ["ok", "/ - ."]' "$lista_app") ".folha.fora[1]: string de 1 a 200 caracteres"
inval "check INVALIDO: item de fora com quebra de linha" "$pa" <(parc '.parcial = true | .fora = ["ok", "a\nb"]' "$lista_app") ".folha.fora[1]: uma linha so"
inval "check INVALIDO: item de fora com retorno de carro" "$pa" <(parc '.parcial = true | .fora = ["a\rb"]' "$lista_app") ".folha.fora[0]: uma linha so"
inval "check INVALIDO: parcial sem fora na 2ª folha da assembly aponta .folhas[1]" "$pa" <(jq '.folhas[1].folha.parcial = true' "$lista_asm") ".folhas[1].folha.fora: folha parcial lista o que ficou de fora"
inval "check INVALIDO: fora sem parcial num fluxo aponta .fluxos[1]" "$fr" <(jq '.fluxos[1].folha.fora = ["x"]' "$lista_fl") ".fluxos[1].folha.fora: so na folha parcial (parcial: true)"

# --- render: a marca e a lista antes do bloco mermaid; o resto da folha não muda ---
pr_=$(mkapp parc-rt)
sha=$(git -C "$pr_" rev-parse --short HEAD)
longo=$(head -c 110 /dev/zero | tr '\0' x)
jq --arg l "${longo}ghp_abcdefghijklmnopqrstuvwxyz0123456789AB" \
  '.folha.parcial = true | .folha.fora = ["packages/api/src/routes", "  a|b `c`  ", "linha\u0007com‮controle", $l, "ghp_\u034fzyxwvutsrqponmlkjihgfedcba9876543210"]' "$lista_app" > "$tmp/l-parc.json"
runr "$pr_" "$tmp/l-parc.json"
eq "render parcial: token com parciais=1" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=0 parciais=1/0"
prmd=$pr_/docs/architecture/runtime.md
eq "render parcial: a marca e um item por linha, antes do bloco mermaid" \
  "$(awk '/^\*\*Folha parcial\*\*/{f=1} f && /^```mermaid$/{exit} f' "$prmd" | paste -sd'|' -)" \
  "**Folha parcial**: o teto de leituras acabou antes do fim. Ficou de fora:||- \`packages/api/src/routes\`|- \`\` a\\|b \`c\` \`\`|- \`linhacomcontrole\`|- \`${longo}ghp_[REDAC\`|- \`ghp_[REDACTED]\`|"
grep -qF 'ghp_abcdef' "$prmd" && bad "render parcial: segredo de fora chegou ao desenho" || ok "render parcial: segredo de fora mascarado antes do corte"
grep -qF 'zyxwvu' "$prmd" && bad "render parcial: segredo partido por invisível chegou ao desenho" || ok "render parcial: segredo partido por invisível (U+034F) mascarado"
sed "s/@SHA@/$sha/" "$golden" > "$tmp/golden-parc.expected"
awk '/^\*\*Folha parcial\*\*/{s=1} s && /^```mermaid$/{s=0} !s' "$prmd" > "$tmp/parc-sem-bloco.md"
cmp -s "$tmp/golden-parc.expected" "$tmp/parc-sem-bloco.md" && ok "render parcial: sem o bloco, a folha é a do testdata/runtime-app.md" \
  || { bad "render parcial: a folha mudou fora do bloco"; diff "$tmp/golden-parc.expected" "$tmp/parc-sem-bloco.md" | head -n 10 || true; }
runr "$pr_" <(parc '.parcial = false | .fora = []' "$lista_app")
grep -qF 'Folha parcial' "$prmd" && bad "render não parcial: escreveu a marca" || ok "render não parcial: sem a marca"
# Assembly: só a 2ª folha parcial; ER: as duas folhas parciais contam 2.
runr "$pr_" <(jq '.folhas[1].folha.parcial = true | .folhas[1].folha.fora = [".github/workflows/deploy.yml"]' "$lista_asm")
eq "render assembly com a 2ª folha parcial: token" "$out/$rc" "OK docs/architecture/assembly.md inferidos=2 movidas=0 parciais=1/0"
eq "render assembly parcial: a marca sai sob o H2 da 2ª folha" \
  "$(awk '/^## /{h=$0} /^\*\*Folha parcial\*\*/{print h}' "$pr_/docs/architecture/assembly.md")" "$(jq -r '"## " + .folhas[1].folha.assunto' "$lista_asm")"
pe_=$(mkapp parc-er); bash "$collect" "$pe_" >/dev/null
runr "$pe_" <(jq '.folhas[].folha |= (.parcial = true | .fora = ["db/migrations"])' "$tmp/l-rt-er.json")
eq "render ER com as duas folhas parciais: parciais=2" "$out/$rc" "OK docs/architecture/runtime.md inferidos=2 movidas=0 parciais=2/0"

# --- verify: a lista do que ficou de fora não é evidência ---
pv=$(mkapp parc-vf)
printf '%s\n' 'API_KEY=sk-ant-abcdef123456789xyz' > "$pv/notes/sec.env"; commit_all "$pv" sec
bash "$collect" "$pv" >/dev/null
jq --slurpfile e "$lista_er" '{folhas: [(. | .folha.parcial = true | .folha.fora = ["`notes/edge.txt:1` | x |", "packages/api/src/server.ts:99"]),
  ($e[0] | .folha.parcial = true | .folha.fora = ["db/migrations/002.sql"])]}' "$tmp/l-cheia.json" > "$tmp/cur.json"
bash "$render" "$pv" "$tmp/cur.json" >/dev/null; commit_all "$pv" desenho
vrun "$pv"
eq "verify desenho parcial: o mesmo OK do desenho cheio, sem contar a lista de fora" "$rc/$out" "0/OK conferidas=13 corrigidas=0"

# --- flows: o fluxo parcial; o flows <ponto> preserva o fluxo parcial byte a byte ---
pf_=$(mkapp parc-fl); bash "$collect" "$pf_" >/dev/null
jq '(.fluxos[] | select(.entrada == "pe_api") | .folha) |= (.parcial = true | .fora = ["packages/api/src/middleware"])' "$lista_fl" > "$tmp/l-fl-parc.json"
runr "$pf_" "$tmp/l-fl-parc.json"
eq "render flows com o fluxo 1 parcial: token" "$out/$rc" "OK docs/architecture/flows.md inferidos=1 movidas=0 parciais=1/0"
eq "render flows parcial: a marca sai no fluxo 1, depois da linha do ponto" \
  "$(awk '/^## /{h=$0} /^\*\*Folha parcial\*\*/{print h}' "$pf_/docs/architecture/flows.md")" "## Fluxo 1: Pedido HTTP até o banco"
cp "$pf_/docs/architecture/flows.md" "$tmp/fl-parc-antes.md"
jq '{fluxos: [.fluxos[] | select(.entrada == "pe_worker") | .folha.assunto = "Worker refeito"]}' "$lista_fl" > "$tmp/l-nom2.json"
rc=0; out=$(bash "$render" "$pf_" "$tmp/l-nom2.json" --nomeado pe_worker) || rc=$?
eq "render --nomeado sobre um fluxo parcial: o fluxo parcial fica byte a byte" \
  "$out/$rc/$(diff "$tmp/fl-parc-antes.md" "$pf_/docs/architecture/flows.md" | sed -n '/^[<>]/p' | paste -sd'|' -)" \
  "OK docs/architecture/flows.md inferidos=0 movidas=0 parciais=0/0/< ## Fluxo 2: Worker grava pedidos|> ## Fluxo 2: Worker refeito"
# Bloco fora do formato do gerador (item sem code span): o corpo não é do gerador, o índice não se lê.
sed 's/^- `packages\/api\/src\/middleware`$/- [link](http:\/\/x)/' "$tmp/fl-parc-antes.md" > "$pf_/docs/architecture/flows.md"
rc=0; out=$(bash "$render" "$pf_" "$tmp/l-nom2.json" --nomeado pe_worker) || rc=$?
eq "render --nomeado: lista de fora fora do formato do gerador é indice-ilegivel" "$out/$rc" "USO indice-ilegivel docs/architecture/flows.md/2"
# Marca sem lista no formato do gerador: lista vazia, sem a linha em branco após a marca, sem a linha em branco após a lista.
for cut in 'vazia:/^- `packages\/api\/src\/middleware`$/d' 'sembranco-marca:/^\*\*Folha parcial\*\*/{n;d;}' 'texto-apos-lista:/^- `packages\/api\/src\/middleware`$/{n;s/^$/texto solto/;}'; do
  sed "${cut#*:}" "$tmp/fl-parc-antes.md" > "$pf_/docs/architecture/flows.md"
  cmp -s "$pf_/docs/architecture/flows.md" "$tmp/fl-parc-antes.md" && bad "render --nomeado marca ${cut%%:*}: o sed não mudou o arquivo"
  rc=0; out=$(bash "$render" "$pf_" "$tmp/l-nom2.json" --nomeado pe_worker) || rc=$?
  eq "render --nomeado: marca com lista $(printf '%s' "${cut%%:*}") fora do formato é indice-ilegivel" "$out/$rc" "USO indice-ilegivel docs/architecture/flows.md/2"
done
# verify sobre o fluxo parcial: o mesmo OK do desenho sem parcial (a lista de fora não é evidência).
vb=$(mkapp parc-vf-base); bash "$collect" "$vb" >/dev/null; runr "$vb" "$lista_fl"; commit_all "$vb" desenho; vrun "$vb"; base_vf=$rc/$out
vp=$(mkapp parc-vf-fl); bash "$collect" "$vp" >/dev/null
jq '(.fluxos[] | select(.entrada == "pe_api") | .folha) |= (.parcial = true | .fora = ["packages/api/src/middleware:3"])' "$lista_fl" > "$tmp/l-fl-parc-vf.json"
runr "$vp" "$tmp/l-fl-parc-vf.json"; commit_all "$vp" desenho; vrun "$vp"
eq "verify flows com fluxo parcial: o mesmo OK do desenho sem parcial" "$rc/$out" "$base_vf"

# ============================ polish ===========================================================
# Sem Chrome nem rede: um Chrome falso (scripts/testdata/blueprint/chrome-falso.ts) fala CDP pelo
# pipe; o caminho real é o tools/smoke/blueprint-polish.sh.
polish=$here/polish.sh
falso=$root/scripts/testdata/blueprint/chrome-falso.ts
pp=$(mkapp pol)
runr "$pp" "$lista_app"
psha=$(git -C "$pp" rev-parse --short HEAD)
mkdir "$tmp/pol-out" "$tmp/pol-tmp"
printf 'x\n' > "$tmp/chrome-sem-x"
printf '#!/bin/sh\nexit 1\n' > "$tmp/chrome-quebrado"; chmod +x "$tmp/chrome-quebrado"
printf 'nao sou binario\n' > "$tmp/chrome-texto"; chmod +x "$tmp/chrome-texto"
for c in ok navegou morre sem-rede assinatura sem-logo logo-trocado; do
  mkdir "$tmp/cap-$c"
  printf '#!/bin/sh\nexec bun --no-install "%s" %s "%s" "$@"\n' "$falso" "$c" "$tmp/cap-$c" > "$tmp/chrome-$c"
  chmod +x "$tmp/chrome-$c"
done
to=(); command -v timeout >/dev/null 2>&1 && to=(timeout 20)
# runp <chrome> <args…>: polish com TMPDIR $ptmp (padrão pol-tmp) e teto $pteto (ms, opcional);
# $out = stdout, $rc = exit, stderr em $tmp/pol-err. O timeout 20 derruba espera que dependa do teto.
runp() {
  local c=$1; shift
  rc=0; out=$(env GROUNDFAST_CHROME="$c" TMPDIR="${ptmp:-$tmp/pol-tmp}" ${pteto:+GROUNDFAST_POLISH_TETO_MS=$pteto} \
    ${to[@]+"${to[@]}"} bash "$polish" "$@" 2>"$tmp/pol-err") || rc=$?
}
vazio() { [ -z "$(find "$1" -mindepth 1 -print -quit)" ]; }
puso="USO polish.sh <raiz> [--format pdf|svg|png] [--logo <png|jpeg>] [--out <dir>]"
# Logos: o tipo vem dos bytes iniciais, nunca da extensão (o SVG chega com nome .png).
printf '\211PNG\r\n\032\nlogo-png' > "$tmp/logo.png"
printf '\377\330\377\340logo-jpeg' > "$tmp/logo.jpg"
printf '<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg"/>\n' > "$tmp/logo-svg.png"
printf 'GIF89a' > "$tmp/logo.gif"
: > "$tmp/logo-vazio.png"
{ printf '\211PNG\r\n\032\n'; head -c 2097144 /dev/zero; } > "$tmp/logo-teto.png"
{ cat "$tmp/logo-teto.png"; printf 'x'; } > "$tmp/logo-grande.png"
mkdir "$tmp/logo-dir"
psnap=$(snap "$pp"); pst=$(git -C "$pp" status --porcelain); phead=$(git -C "$pp" rev-parse HEAD)
runp "$tmp/nao-existe" "$pp" --out "$tmp/pol-out"
eq "polish sem Chrome: PULADO chrome-ausente, exit 3" "$out/$rc" "PULADO chrome-ausente/3"
vazio "$tmp/pol-out" && ok "polish sem Chrome: --out fica vazio" || bad "polish sem Chrome: arquivo em --out"
vazio "$tmp/pol-tmp" && ok "polish sem Chrome: nada no TMPDIR" || bad "polish sem Chrome: sobra no TMPDIR"
runp "$tmp/chrome-sem-x" "$pp"
eq "polish Chrome sem permissão de execução: chrome-ausente" "$out/$rc" "PULADO chrome-ausente/3"
runp "$tmp/nao-existe"
eq "polish sem raiz: USO" "$out/$rc" "$puso/2"
runp "$tmp/nao-existe" "$pp" --out
eq "polish --out sem valor: USO" "$out/$rc" "$puso/2"
runp "$tmp/nao-existe" "$pp" --out "$tmp/pol-nada"
eq "polish --out inexistente: USO saida-inexistente" "$out/$rc" "USO saida-inexistente/2"
runp "$tmp/nao-existe" "$pp" --out "$pp/docs"
eq "polish --out dentro do repo: USO saida-dentro-do-repo" "$out/$rc" "USO saida-dentro-do-repo/2"
runp "$tmp/nao-existe" "$pp/packages" --out "$pp/notes"
eq "polish --out no toplevel do git, fora da raiz: USO saida-dentro-do-repo" "$out/$rc" "USO saida-dentro-do-repo/2"
for f in svg png; do
  runp "$tmp/nao-existe" "$pp" --format "$f" --out "$pp/docs"
  eq "polish --format $f --out dentro do repo: USO saida-dentro-do-repo" "$out/$rc" "USO saida-dentro-do-repo/2"
done
runp "$tmp/nao-existe" "$pp" --format gif
eq "polish --format desconhecido: USO" "$out/$rc" "$puso/2"
runp "$tmp/nao-existe" "$pp" --logo
eq "polish --logo sem valor: USO" "$out/$rc" "$puso/2"
# Logo recusado antes do Chrome (o candidato nem existe): token próprio, nada em --out nem no TMPDIR.
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-svg.png" --out "$tmp/pol-out"
eq "polish logo SVG (com nome .png): USO logo-svg" "$out/$rc" "USO logo-svg/2"
grep -q '^AVISO logo-svg: o Ferroprint recusa logo SVG' "$tmp/pol-err" && ok "polish logo SVG: aviso no stderr" || bad "polish logo SVG: sem aviso"
vazio "$tmp/pol-out" && vazio "$tmp/pol-tmp" && ok "polish logo SVG: nenhum arquivo polido nem sobra" || bad "polish logo SVG: arquivo deixado"
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo.gif"
eq "polish logo que não é PNG nem JPEG: USO logo-formato" "$out/$rc" "USO logo-formato/2"
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-vazio.png"
eq "polish logo vazio: USO logo-vazio" "$out/$rc" "USO logo-vazio/2"
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-grande.png"
eq "polish logo acima de 2 MiB: USO logo-grande" "$out/$rc" "USO logo-grande/2"
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-teto.png"
eq "polish logo de 2 MiB exatos: aceito (segue até o Chrome)" "$out/$rc" "PULADO chrome-ausente/3"
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-nada.png"
eq "polish logo inexistente: USO logo-inexistente" "$out/$rc" "USO logo-inexistente/2"
runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-dir"
eq "polish logo que é diretório: USO logo-nao-arquivo" "$out/$rc" "USO logo-nao-arquivo/2"
if [ "$(id -u)" -ne 0 ]; then
  cp "$tmp/logo.png" "$tmp/logo-000.png"; chmod 000 "$tmp/logo-000.png"
  runp "$tmp/nao-existe" "$pp" --logo "$tmp/logo-000.png"
  eq "polish logo ilegível: PULADO leitura-falhou logo" "$out/$rc" "PULADO leitura-falhou logo/3"
  chmod 644 "$tmp/logo-000.png"
fi
vazio "$tmp/pol-tmp" && ok "polish logos recusados: nada no TMPDIR" || bad "polish logos recusados: sobra no TMPDIR"
if [ "$(id -u)" -eq 0 ]; then
  echo "PULADO: polish folha ilegível (root lê tudo)"
else
  pr_=$(mkapp polleit); runr "$pr_" "$lista_app"
  printf '```mermaid\nflowchart LR\n  a\n```\n' > "$pr_/docs/architecture/z.md"; chmod 000 "$pr_/docs/architecture/z.md"
  runp "$tmp/chrome-quebrado" "$pr_"
  eq "polish folha ilegível: PULADO leitura-falhou com o arquivo" "$out/$rc" "PULADO leitura-falhou docs/architecture/z.md/3"
  chmod 644 "$pr_/docs/architecture/z.md"
fi
if command -v bun >/dev/null 2>&1; then
  runp "$tmp/chrome-ok" "$pp" --out "$tmp/pol-out"
  eq "polish Chrome falso: OK com o PDF em --out" "$out/$rc" "OK $tmp/pol-out/pol-blueprint-$psha.pdf folhas=1/0"
  eq "polish Chrome falso: PDF publicado inteiro" "$(head -c 5 "$tmp/pol-out/pol-blueprint-$psha.pdf" 2>/dev/null)" "%PDF-"
  eq "polish Chrome falso: carimbo no JSON reaberto (projeto, revisão, autor, título)" \
    "$(jq -r '[.meta.project, .meta.rev, .meta.drawnBy, .sheets[0].name] | join("|")' "$tmp/cap-ok/open-2-folha-1.ferroprint.json" 2>/dev/null)" \
    "pol|$psha|groundfast blueprint|Arquitetura: Pedidos: API, fila e worker"
  grep -qF '<td><code>app.listen(3000);</code></td>' "$tmp/cap-ok/polish.html" && ok "polish: Evidências na página impressa" || bad "polish: Evidências fora da página impressa"
  eq "polish trava de saída: app passa, outro host falha" "$(tr '\n' ' ' < "$tmp/cap-ok/fetch")" "Fetch.continueRequest r1 Fetch.failRequest r2 "
  grep -qx 'AVISO bloqueado evil.example' "$tmp/pol-err" && ok "polish trava de saída: bloqueio no stderr" || bad "polish trava de saída: bloqueio sem registro"
  rm -f "$tmp/pol-out"/* "$tmp/cap-ok"/*
  vazio "$tmp/pol-tmp" && ok "polish OK: nada no TMPDIR" || bad "polish OK: sobra no TMPDIR"
  # Worktree: o projeto é o repo principal, não o nome do diretório do worktree.
  pw=$(mkapp polwt); git -C "$pw" worktree add -q "$tmp/outro-nome" 2>/dev/null; runr "$tmp/outro-nome" "$lista_app"
  runp "$tmp/chrome-ok" "$tmp/outro-nome" --out "$tmp/pol-out"
  eq "polish num worktree: projeto do carimbo = repo principal" \
    "$(jq -r '.meta.project' "$tmp/cap-ok/open-2-folha-1.ferroprint.json" 2>/dev/null)/$rc" "polwt/0"
  rm -f "$tmp/pol-out"/* "$tmp/cap-ok"/*
  # A folha chega ao app e à página como está escrita: sem segunda redação comendo crase e aspas.
  p7=$(mkapp polc7); mkdir -p "$p7/docs/architecture"
  printf '%s\n' '# Arquitetura: c7' '' '```mermaid' 'flowchart LR' '  api["MY_TOKEN=abc<br/>a.ts:1"]' '```' '' '## Evidências' '' \
    '| Elemento | Evidência | Trecho |' '| :-- | :-- | :-- |' '| api | `Dockerfile:3` | `ENV API_KEY=x` |' > "$p7/docs/architecture/runtime.md"
  runp "$tmp/chrome-ok" "$p7" --out "$tmp/pol-out"
  grep -qxF '  api["MY_TOKEN=abc<br/>a.ts:1"]' "$tmp/cap-ok/open-1-folha-1.mmd" 2>/dev/null && ok "polish: rótulo Mermaid intacto no OPEN" || bad "polish: rótulo Mermaid alterado no OPEN"
  grep -qF '<td><code>ENV API_KEY=x</code></td>' "$tmp/cap-ok/polish.html" && ok "polish: célula da tabela intacta" || bad "polish: célula da tabela alterada"
  rm -f "$tmp/pol-out"/* "$tmp/cap-ok"/*
  # #209: a folha ER e a folha vazia passam pelo leitor de blocos do polimento (cada bloco é uma folha do app).
  pe=$(mkder polER "$lista_er")
  runp "$tmp/chrome-ok" "$pe" --out "$tmp/pol-out"
  case "$out/$rc" in "OK "*"folhas=2/0") ok "polish: runtime.md com a folha ER vira 2 folhas" ;; *) bad "polish folha ER: '$out/$rc'" ;; esac
  eq "polish: a folha ER chega ao app como erDiagram" "$(grep -lx erDiagram "$tmp"/cap-ok/open-*.mmd 2>/dev/null | wc -l | tr -d ' ')" 1
  rm -f "$tmp/pol-out"/* "$tmp/cap-ok"/*
  pv=$(mklib polvazio)
  bash "$render" "$pv" "$lista_rtlib" >/dev/null; bash "$render" "$pv" "$lista_asmlib" >/dev/null
  runp "$tmp/chrome-ok" "$pv" --out "$tmp/pol-out"
  case "$out/$rc" in "OK "*"folhas=3/0") ok "polish: runtime vazio + módulos + build/deploy vazio viram 3 folhas" ;; *) bad "polish folhas vazias: '$out/$rc'" ;; esac
  eq "polish: as 2 folhas vazias chegam ao app com o nó Nada encontrado" "$(grep -l '^  vazio\["Nada encontrado' "$tmp"/cap-ok/open-*.mmd 2>/dev/null | wc -l | tr -d ' ')" 2
  rm -f "$tmp/pol-out"/* "$tmp/cap-ok"/*
  # `#` no TMPDIR: a página impressa abre por URL file:// codificada, não pela página de erro.
  mkdir "$tmp/pol#tmp"
  ptmp=$tmp/pol#tmp runp "$tmp/chrome-ok" "$pp"
  case "$out/$rc" in "OK $tmp/pol#tmp/blueprint-polish-out."*"/pol-blueprint-$psha.pdf folhas=1/0") ok "polish com # no TMPDIR: OK" ;; *) bad "polish com # no TMPDIR: '$out/$rc'" ;; esac
  [ -s "$tmp/cap-ok/polish.html" ] && ok "polish com # no TMPDIR: a página certa foi impressa" || bad "polish com # no TMPDIR: página impressa errada"
  rm -rf "$tmp/pol#tmp" "$tmp/cap-ok"/*
  # Avulso: um arquivo por folha, direto do app, num diretório publicado de uma vez.
  pav=$tmp/pol-out/pol-blueprint-$psha
  runp "$tmp/chrome-ok" "$pp" --format svg --out "$tmp/pol-out"
  eq "polish --format svg: OK com o diretório" "$out/$rc" "OK $pav-svg folhas=1/0"
  eq "polish --format svg: um .svg por folha, nomeado pelo título" "$(ls "$pav-svg" 2>/dev/null)" "01-arquitetura-pedidos-api-fila-e-worker.svg"
  eq "polish --format svg: o arquivo é o SVG do app" "$(head -c 4 "$pav-svg/01-arquitetura-pedidos-api-fila-e-worker.svg" 2>/dev/null)" "<svg"
  # Segunda corrida no mesmo --out: o diretório antigo sai inteiro, sem sobra ao lado.
  : > "$pav-svg/velho.txt"
  runp "$tmp/chrome-ok" "$pp" --format svg --out "$tmp/pol-out"
  eq "polish --format svg de novo: substitui o diretório anterior" "$rc/$(ls "$pav-svg" 2>/dev/null | tr '\n' ' ')/$(ls -A "$tmp/pol-out" | tr '\n' ' ')" \
    "0/01-arquitetura-pedidos-api-fila-e-worker.svg /pol-blueprint-$psha-svg "
  # O rename do conjunto novo falha: o diretório antigo volta inteiro, sem .polish-* ao lado.
  : > "$pav-svg/velho.txt"
  mkdir "$tmp/mv-falso"
  printf '#!/bin/sh\ncase "$1" in */.polish.*) exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$tmp/mv-falso/mv"; chmod +x "$tmp/mv-falso/mv"
  PATH=$tmp/mv-falso:$PATH runp "$tmp/chrome-ok" "$pp" --format svg --out "$tmp/pol-out"
  eq "polish rename do conjunto falha: escrita-falhou, antigo restaurado, sem sobra" \
    "$out/$rc/$(ls "$pav-svg" 2>/dev/null | tr '\n' ' ')/$(ls -A "$tmp/pol-out" | tr '\n' ' ')" \
    "PULADO escrita-falhou/3/01-arquitetura-pedidos-api-fila-e-worker.svg velho.txt /pol-blueprint-$psha-svg "
  rm -rf "$tmp/pol-out"/* "$tmp/cap-ok"/*
  runp "$tmp/chrome-ok" "$pp" --format png --logo "$tmp/logo.png" --out "$tmp/pol-out"
  eq "polish --format png: OK com o diretório" "$out/$rc" "OK $pav-png folhas=1/0"
  eq "polish --format png: o arquivo é PNG" "$(od -An -tx1 -N8 "$pav-png/01-arquitetura-pedidos-api-fila-e-worker.png" 2>/dev/null | tr -d ' \n')" "89504e470d0a1a0a"
  eq "polish --logo PNG: logo no JSON reaberto (meta.logo + files, data URL do arquivo)" \
    "$(jq -r '.meta.logo + "|" + .files[.meta.logo]' "$tmp/cap-ok/open-2-folha-1.ferroprint.json" 2>/dev/null)" \
    "logo|data:image/png;base64,$(base64 < "$tmp/logo.png" | tr -d '\n')"
  rm -rf "$tmp/pol-out"/* "$tmp/cap-ok"/*
  runp "$tmp/chrome-ok" "$pp" --logo "$tmp/logo.jpg" --out "$tmp/pol-out"
  eq "polish --logo JPEG no PDF: OK, data URL image/jpeg" \
    "$out/$rc/$(jq -r '.files.logo | startswith("data:image/jpeg;base64,")' "$tmp/cap-ok/open-2-folha-1.ferroprint.json" 2>/dev/null)" \
    "OK $tmp/pol-out/pol-blueprint-$psha.pdf folhas=1/0/true"
  rm -rf "$tmp/pol-out"/* "$tmp/cap-ok"/*
  # O app descarta o logo do JSON reaberto: falha com causa própria, sem arquivo.
  runp "$tmp/chrome-sem-logo" "$pp" --format png --logo "$tmp/logo.png" --out "$tmp/pol-out"
  eq "polish logo descartado pelo app: FALHOU logo-recusado" "$out/$rc" "FALHOU logo-recusado/1"
  # meta.logo volta, mas com outro arquivo: o data URL também precisa ser o do logo.
  runp "$tmp/chrome-logo-trocado" "$pp" --format png --logo "$tmp/logo.png" --out "$tmp/pol-out"
  eq "polish logo trocado pelo app: FALHOU logo-recusado" "$out/$rc" "FALHOU logo-recusado/1"
  # Export que não é imagem: assinatura-inválida em cada formato, sem nada publicado.
  for f in svg png pdf; do
    runp "$tmp/chrome-assinatura" "$pp" --format "$f" --out "$tmp/pol-out"
    eq "polish --format $f com export que não é imagem: FALHOU assinatura-inválida" "$out/$rc" "FALHOU assinatura-inválida/1"
  done
  vazio "$tmp/pol-out" && ok "polish logo recusado e assinatura inválida: --out fica vazio" || bad "polish logo recusado e assinatura inválida: arquivo em --out"
  # Navegação no meio da avaliação: transitória, com a nova tentativa (2 navegações ao app).
  pteto=2000 runp "$tmp/chrome-navegou" "$pp" --out "$tmp/pol-out"
  eq "polish navegação durante a espera: FALHOU timeout-pronto depois da nova tentativa" "$out/$rc/$(cat "$tmp/cap-navegou/navs" 2>/dev/null)" "FALHOU timeout-pronto/1/2"
  runp "$tmp/chrome-sem-rede" "$pp" --out "$tmp/pol-out"
  eq "polish sem rede: PULADO sem-rede" "$out/$rc" "PULADO sem-rede/3"
  # Chrome que cai, antes ou no meio: chrome-falhou na hora, sem depender do teto (600 s).
  pteto=600000 runp "$tmp/chrome-quebrado" "$pp" --out "$tmp/pol-out"
  eq "polish Chrome que cai na partida: FALHOU chrome-falhou, exit 1" "$out/$rc" "FALHOU chrome-falhou/1"
  pteto=600000 runp "$tmp/chrome-morre" "$pp" --out "$tmp/pol-out"
  eq "polish Chrome que cai no meio: FALHOU chrome-falhou sem esperar o teto" "$out/$rc" "FALHOU chrome-falhou/1"
  runp "$tmp/chrome-texto" "$pp" --out "$tmp/pol-out"
  eq "polish executável que não é binário: FALHOU chrome-falhou" "$out/$rc" "FALHOU chrome-falhou/1"
  vazio "$tmp/pol-out" && ok "polish nas falhas: --out fica vazio" || bad "polish nas falhas: arquivo em --out"
  vazio "$tmp/pol-tmp" && ok "polish nas falhas: nada no TMPDIR" || bad "polish nas falhas: sobra no TMPDIR"
  # Motor que começa a escrever o PDF e falha: nada publicado nem deixado.
  mkdir "$tmp/bun-falso"
  printf '#!/bin/sh\nprintf %%s %%PDF-parcial > "$6"\necho "FALHOU download-vazio"\nexit 1\n' > "$tmp/bun-falso/bun"; chmod +x "$tmp/bun-falso/bun"
  PATH=$tmp/bun-falso:$PATH runp "$tmp/chrome-ok" "$pp" --out "$tmp/pol-out"
  eq "polish motor que falha escrevendo: o token dele passa adiante" "$out/$rc" "FALHOU download-vazio/1"
  vazio "$tmp/pol-out" && ok "polish motor que falha escrevendo: --out fica vazio" || bad "polish motor que falha escrevendo: PDF parcial em --out"
  vazio "$tmp/pol-tmp" && ok "polish motor que falha escrevendo: nada no TMPDIR" || bad "polish motor que falha escrevendo: sobra no TMPDIR"
  pl=$(mkapp polsem)
  runp "$tmp/chrome-quebrado" "$pl"
  eq "polish sem folha escrita: PULADO sem-folhas" "$out/$rc" "PULADO sem-folhas/3"
  # Cerca de abertura sem fechamento: o shell aceita, o motor não acha folha.
  mkdir -p "$pl/docs/architecture"; printf '```mermaid\nflowchart LR\n  a\n' > "$pl/docs/architecture/runtime.md"
  runp "$tmp/chrome-quebrado" "$pl"
  eq "polish bloco sem cerca de fechamento: PULADO sem-folhas" "$out/$rc" "PULADO sem-folhas/3"
else
  [ "${GROUNDFAST_CI:-}" = 1 ] && bad "polish: bun ausente na CI" || echo "PULADO: polish com bun (sem bun)"
fi
eq "polish: repo intacto (conteúdo)" "$(snap "$pp")" "$psnap"
eq "polish: repo intacto (status e HEAD)" "$(git -C "$pp" status --porcelain)/$(git -C "$pp" rev-parse HEAD)" "$pst/$phead"

exit "$fail"
