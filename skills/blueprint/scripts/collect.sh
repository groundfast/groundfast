#!/usr/bin/env bash
# Coleta sem agente do blueprint: lê os arquivos versionados da raiz e grava
# <raiz>/docs/architecture/inventory.json (versao 1: sha, manifests, lockfiles, dockerfiles, compose,
# procfile, ci, deploy, env, cortes, schema, path, pecas, entradas, entradas_fora). Uso: collect.sh <raiz> [--path <dir>] [--sobrescrever] [--stdout]
# `--stdout` (usado pelo verify.sh) imprime o JSON em vez de gravar: não escreve nada na raiz.
# Stdout, um token por causa:
#   OK docs/architecture/inventory.json pecas=<n>   exit 0
#   USO …                                           exit 2  (argumentos; `nao-e-repo-git`;
#                                                            `destino-fora-da-raiz` se docs/ ou
#                                                            docs/architecture/ é symlink; `path-invalido`
#                                                            se --path é absoluto, tem `..`, controle
#                                                            ou não é diretório; `path-fora-da-raiz` se
#                                                            resolve para fora; `path-sem-arquivos` se
#                                                            não tem arquivo versionado;
#                                                            `recorte-diverge salvo=<x> pedido=<y>` se o
#                                                            inventory.json salvo é de outro recorte, `(repo-inteiro)`
#                                                            = sem `path`; só `--sobrescrever` segue)
#   PULADO sem-jq | jq-quebrado | sem-redact | sem-reservados | redacao-falhou   exit 3
#   PULADO git-falhou                               exit 3  (git ls-files falhou: índice corrompido)
#   PULADO leitura-falhou <arquivo>                 exit 3  (arquivo versionado que o script lê, ou
#                                                            que não se vê por falta de permissão)
#   PULADO leitura-falhou docs/architecture/inventory.json   exit 3  (o salvo existe e não se lê:
#                                                            ilegível ≠ recorte diferente)
#   PULADO manifest-invalido <arquivo>              exit 3  (package.json/composer.json sem JSON; o
#                                                            package.json também vale fora do --path)
#   PULADO escrita-falhou                           exit 3  (destino sem permissão de escrita)
#   PULADO erro-interno                             exit 3  (qualquer outra falha, nunca calada)
# Em qualquer PULADO o inventory.json anterior fica como estava.
# Guarda de recorte (#243): `--path` grava no mesmo inventory.json do desenho completo, e refazer custa
# ~100k tokens por camada; só `--sobrescrever` (a confirmação do usuário) pula a comparação. `--stdout` não escreve.
# `schema`: as tabelas do banco, uma por nome (sem diferenciar maiúsculas), cada uma com a linha que a
# declara, na ordem dos arquivos: `CREATE [OR REPLACE] [UNLOGGED] TABLE [IF NOT EXISTS]` em `.sql`
# (migrations; `DROP TABLE` depois tira a tabela; comentário `--` e `/* */` não conta), `model` em
# `.prisma`, `pgTable|mysqlTable|sqliteTable("nome"` em ts/js (Drizzle; linha `//` não conta) e
# `__tablename__ = "nome"` em `.py` (SQLAlchemy). Sem nenhum, `schema` é `[]`. Nome `[A-Za-z_][A-Za-z0-9_]*`
# até 100 caracteres, com ou sem aspas/crase e `schema.` na frente; o que não casa não entra, e nome que o
# redact muda vira `mascarada`. Falsos negativos que ficam: nome na linha seguinte ao `CREATE TABLE`, nome
# com espaço ou fora do padrão, tabela temporária, arquivo acima de 2 MB, linha acima de 2000 bytes (bundle
# minificado), ORM fora dos quatro. Código que a varredura lê e não abre é `PULADO leitura-falhou`, nunca
# "sem schema". Id sugerido como o das peças (`_svc` se reservada).
# `entradas`: os pontos de entrada, com a classe produto ou apoio e o sinal de apoio (regras na seção
# entradas, abaixo). Nunca o texto da linha: o trecho vai para o desenho pelo render.sh, redigido.
# `cortes`: as fronteiras de módulo, uma por pasta, com a linha que as declara (arquivo/linha do
# manifest do membro, ou do serviço no Compose). Origens, nesta ordem de precedência por pasta:
# `workspaces` (package.json), `go.work`, `cargo` (members menos exclude), `compose` (serviço com
# build de subpasta versionada). Sem nenhum corte declarado, a reserva `pasta`: cada pasta de
# primeiro nível (sem arquivo:linha; fora `docs/architecture/`, pasta com aspas, barra invertida ou
# controle (o git as escreve entre aspas) e nome acima de 100 bytes; o nome passa pelo redact). Glob de membro: `*` vale um
# segmento, `**` atravessa pastas.
# `--path <dir>`: só os arquivos versionados dentro de <dir> entram no inventário (`path` guarda o
# caminho canônico do `pwd -P`); a declaração do workspace é lida em toda a árvore, mas só os
# membros dentro de <dir> viram corte, e um corte igual ao próprio <dir> cai para a reserva por
# pasta de primeiro nível dentro dele.
# Fonte: `git ls-files` (ignora node_modules/, vendor/ e docs/architecture/); só arquivo regular,
# nunca symlink; arquivo versionado apagado da árvore sem commit é ignorado. Todo texto extraído do
# repo passa pelo redact ANTES de ir ao JSON, e só depois é truncado. O inventory.json é commitável:
# nada de texto livre de comando (Procfile guarda só processo e linha; Dockerfile guarda a linha do
# último CMD/ENTRYPOINT e, no FROM, só a imagem sem flags nem userinfo; image do compose sem
# userinfo; `@sha256:…` é digest e fica). `sha` é o `git rev-parse --short HEAD` (null sem commit).
# Env example: só o NOME da variável, nunca o valor. Id de peça sugerido: slug do nome, com `_svc`
# se cair numa palavra reservada do Mermaid, e `_2`, `_3`… se repetir. JSON determinístico (`jq -S`,
# arquivos em ordem LC_ALL=C). O parse de YAML é awk por indentação: cobre o formato usual de
# compose e de workflow, não o YAML inteiro (flow style, âncoras e multi-documento ficam de fora).
set -Eeuo pipefail

usage() { echo "USO collect.sh <raiz> [--path <dir>] [--sobrescrever] [--stdout]"; exit 2; }
[ $# -ge 1 ] && [ -n "$1" ] || usage
raiz_arg=$1; shift
saida=arquivo; path_arg=""; sobrescrever=0
while [ $# -gt 0 ]; do
  case "$1" in
    --stdout) saida=stdout; shift ;;
    --sobrescrever) sobrescrever=1; shift ;;
    --path) [ $# -ge 2 ] && [ -n "$2" ] || usage; path_arg=$2; shift 2 ;;
    *) usage ;;
  esac
done
# O resto do script lê $1 (raiz) e, com --path, $2/$3.
set -- "$raiz_arg" ${path_arg:+--path "$path_arg"}
command -v jq >/dev/null 2>&1 || { echo "PULADO sem-jq"; exit 3; }
jq -n 1 >/dev/null 2>&1 || { echo "PULADO jq-quebrado"; exit 3; }
d=$(cd "$(dirname "$0")" && pwd -P)
[ -r "$d/../../../scripts/redact.sh" ] || { echo "PULADO sem-redact"; exit 3; }
# shellcheck source=../../../scripts/redact.sh
. "$d/../../../scripts/redact.sh"
[ -r "$d/reservados.txt" ] || { echo "PULADO sem-reservados"; exit 3; }
# Falha inesperada nunca sai calada: um token, não um código solto. O fd 9 é o stdout original
# (a função com redirecionamento não o engoliria); subshell sai quieto e o pai é quem fala.
exec 9>&1
trap '[ "$BASH_SUBSHELL" -eq 0 ] || exit 3; echo "PULADO erro-interno" >&9; exit 3' ERR

# canon <caminho>: tira `./` do começo e `/` do fim até estabilizar; `.` e vazio saem vazios.
canon() {
  local p=$1
  while :; do
    case "$p" in ./*) p=${p#./} ;; */) p=${p%/} ;; *) break ;; esac
  done
  [ "$p" != . ] || p=""
  printf '%s' "$p"
}

[ -d "$1" ] || { echo "USO nao-e-repo-git"; exit 2; }
raiz=$(cd "$1" && pwd -P)
git -C "$raiz" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "USO nao-e-repo-git"; exit 2; }
# O destino não pode ser symlink: o mkdir -p seguiria o link para fora da raiz.
if [ "$saida" = arquivo ] && { [ -L "$raiz/docs" ] || [ -L "$raiz/docs/architecture" ]; }; then echo "USO destino-fora-da-raiz"; exit 2; fi

# --path: relativo à raiz, diretório que resolve para dentro dela. O caminho de trabalho sai do
# `pwd -P`: `packages//api`, `packages/./api` e symlink interno viram o mesmo recorte; a raiz
# inteira (`.`) é sem recorte.
path=""
if [ $# -eq 3 ]; then
  case "$3" in
    /*|*\\*|..|../*|*/..|*/../*) echo "USO path-invalido"; exit 2 ;;
  esac
  [[ "$3" != *[[:cntrl:]]* ]] || { echo "USO path-invalido"; exit 2; }
  [ -d "$raiz/$3" ] || { echo "USO path-invalido"; exit 2; }
  preal=$(cd "$raiz/$3" && pwd -P) || { echo "USO path-invalido"; exit 2; }
  if [ "$preal" != "$raiz" ]; then
    case "$preal" in "$raiz"/*) path=${preal#"$raiz"/} ;; *) echo "USO path-fora-da-raiz"; exit 2 ;; esac
  fi
fi

# Guarda de recorte: antes de gastar, e só quando a coleta vai gravar. Leitura estrita: arquivo regular
# (nem symlink nem FIFO) com exatamente 1 documento objeto; `.path` ausente/null = repo inteiro, string =
# recorte, o resto é ilegível. Texto do repo sai numa linha: controle, formato, separador e espaço viram `?`.
inv_salvo=$raiz/docs/architecture/inventory.json
if [ "$saida" = arquivo ] && [ "$sobrescrever" -eq 0 ] && { [ -e "$inv_salvo" ] || [ -L "$inv_salvo" ]; }; then
  leitura_falhou() { echo "PULADO leitura-falhou docs/architecture/inventory.json"; exit 3; }
  { [ ! -L "$inv_salvo" ] && [ -f "$inv_salvo" ]; } || leitura_falhou
  dif=$(jq -sr --arg p "$path" '
    def una: gsub("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}\\p{Zs}]"; "?");
    if length != 1 or (.[0] | type) != "object" then error("inventory") else .[0] end
    | (if has("path") then .path else null end) as $s
    | if $s == null then "" elif ($s | type) == "string" and $s != "" then $s else error("path") end
    | if . == $p then empty
      else [(if . == "" then "(repo-inteiro)" else una | .[0:100] end),
            (if $p == "" then "(repo-inteiro)" else $p | una end)] | join("\t") end' "$inv_salvo" 2>/dev/null) \
    || leitura_falhou
  if [ -n "$dif" ]; then
    echo "USO recorte-diverge salvo=${dif%%$'\t'*} pedido=${dif#*$'\t'}"; exit 2
  fi
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-collect.XXXXXX") || { echo "PULADO escrita-falhou"; exit 3; }
tmpf=""
trap 'rm -rf "$work" ${tmpf:+"$tmpf"}' EXIT

# A lista de arquivos vai primeiro para um arquivo: num `< <(git …)` a falha do git se perderia.
git -C "$raiz" -c core.quotepath=off ls-files > "$work/files.raw" 2>/dev/null || { echo "PULADO git-falhou"; exit 3; }
LC_ALL=C sort "$work/files.raw" > "$work/files.all"
if [ -n "$path" ]; then
  LC_ALL=C awk -v p="$path/" 'index($0, p) == 1' "$work/files.all" > "$work/files.txt"
  [ -s "$work/files.txt" ] || { echo "USO path-sem-arquivos"; exit 2; }
else
  cp "$work/files.all" "$work/files.txt"
fi

# --- programas awk (em arquivo, não inline: aspas livres) ------------------------------------
# yaml.awk: filhos de um mapa de topo. -v top=services|jobs -v deep=1|0 -v file=<rel>.
# Chave de filho = 1ª indentação sob o topo; com deep, image/build na 1ª indentação do filho.
cat > "$work/yaml.awk" <<'AWK'
function trim(s) { sub(/^[ ]+/, "", s); sub(/[ ]+$/, "", s); return s }
function indent(s,  t) { t = s; sub(/[^ ].*$/, "", t); return length(t) }
function unq(s) {
  s = trim(s); sub(/[ ]+#.*$/, "", s); s = trim(s)
  if (s ~ /^".*"$/ || s ~ /^'.*'$/) s = substr(s, 2, length(s) - 2)
  return s
}
# Tira `user:senha@` do começo (nunca o `@sha256:` de digest).
function nouser(s,  rest) {
  if (match(s, /^[^\/@]*@/)) { rest = substr(s, RLENGTH + 1); if (rest !~ /^sha[0-9]+:/) s = rest }
  return s
}
function keyof(s) {
  if (!match(s, /:([ ]|$)/)) return ""
  return unq(substr(s, 1, RSTART - 1))
}
function valof(s) { match(s, /:([ ]|$)/); return unq(substr(s, RSTART + 1)) }
function flush() {
  if (cur == "") return
  if (deep) print "S\t" file "\t" curline "\t" cur "\t" il "\t" iv "\t" bl "\t" bv
  else print "J\t" file "\t" curline "\t" cur
  cur = ""
}
BEGIN { inb = 0; cind = -1; cur = "" }
{ sub(/\r$/, ""); gsub(/\t/, " ") }
/^[ ]*(#|$)/ { next }
{
  ind = indent($0)
  if (ind == 0) {
    flush(); cind = -1; inb = 0
    if ($0 ~ ("^" top ":([ ]|$)")) inb = 1
    next
  }
  if (!inb) next
  if (cind < 0) cind = ind
  t = trim($0)
  if (ind == cind) {
    flush()
    k = keyof(t)
    if (k == "" || k ~ /^-/ || k ~ /^</) next
    cur = k; curline = NR; il = 0; iv = ""; bl = 0; bv = ""; sub_ind = -1; inbuild = 0
    next
  }
  if (ind < cind || cur == "" || !deep) next
  if (sub_ind < 0) sub_ind = ind
  if (ind == sub_ind) {
    inbuild = 0
    if (t ~ /^image:([ ]|$)/) { il = NR; iv = nouser(valof(t)) }
    else if (t ~ /^build:([ ]|$)/) { bl = NR; bv = valof(t); if (bv == "") inbuild = 1 }
  } else if (inbuild && ind > sub_ind && bv == "" && t ~ /^context:([ ]|$)/) bv = valof(t)
}
END { flush() }
AWK

# dockerfile.awk: -v file=<rel>. FROM (todos) e o último CMD/ENTRYPOINT; 1ª linha da instrução.
cat > "$work/dockerfile.awk" <<'AWK'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function nouser(s,  rest) {
  if (match(s, /^[^\/@]*@/)) { rest = substr(s, RLENGTH + 1); if (rest !~ /^sha[0-9]+:/) s = rest }
  return s
}
BEGIN { print "F\t" file; cl = 0 }
{ sub(/\r$/, ""); gsub(/\t/, " ") }
{
  t = trim($0); w = toupper(t); sub(/[ ].*$/, "", w)
  if (w == "FROM") {
    n = split(t, a, " "); im = ""
    for (i = 2; i <= n; i++) if (a[i] !~ /^--/) { im = nouser(a[i]); break }
    print "FROM\t" file "\t" NR "\t" im
  } else if (w == "CMD" || w == "ENTRYPOINT") cl = NR
}
END { if (cl) print "CMD\t" file "\t" cl }
AWK

# toml.awk: nome de [package] (Cargo) ou [project]/[tool.poetry] (pyproject). -v secs=a,b
cat > "$work/toml.awk" <<'AWK'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
BEGIN { n = split(secs, S, ","); want = 0; done = 0 }
{ sub(/\r$/, "") }
done { next }
/^[ \t]*\[/ {
  h = trim($0); sub(/[ \t]*#.*$/, "", h); want = 0
  for (i = 1; i <= n; i++) if (h == "[" S[i] "]") want = 1
  next
}
want && /^[ \t]*name[ \t]*=/ {
  v = $0; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t]*#.*$/, "", v); v = trim(v)
  gsub(/^["']|["']$/, "", v); gsub(/\t/, " ", v)
  print NR "\t" v; done = 1
}
AWK

cat > "$work/env.awk" <<'AWK'
{ sub(/\r$/, "") }
/^[ \t]*#/ { next }
{
  l = $0; sub(/^[ \t]*(export[ \t]+)?/, "", l)
  if (match(l, /^[A-Za-z_][A-Za-z0-9_]*[ \t]*=/)) {
    n = substr(l, 1, RLENGTH - 1); sub(/[ \t]+$/, "", n)
    print file "\t" NR "\t" n
  }
}
AWK

cat > "$work/procfile.awk" <<'AWK'
{ sub(/\r$/, ""); gsub(/\t/, " ") }
/^[ ]*(#|$)/ { next }
match($0, /^[A-Za-z0-9_-]+:/) {
  print file "\t" NR "\t" substr($0, 1, RLENGTH - 1)
}
AWK

# schema.awk: origem, arquivo, linha e nome de cada tabela declarada (origem `drop` = tabela removida). O
# tipo vem da extensão. ident devolve a última parte de um nome qualificado, entre aspas ou não.
cat > "$work/schema.awk" <<'AWK'
function ident(r,  nm, c, j) {
  while (1) {
    c = substr(r, 1, 1)
    if (c == "\"" || c == "`" || c == "\047") {
      r = substr(r, 2); j = index(r, c)
      if (!j) return ""
      nm = substr(r, 1, j - 1); r = substr(r, j + 1)
    } else {
      if (!match(r, /^[^ \t(;."`\047,]+/)) return ""
      nm = substr(r, 1, RLENGTH); r = substr(r, RLENGTH + 1)
    }
    if (substr(r, 1, 1) != ".") return nm
    r = substr(r, 2)
  }
}
function emit(origem, nome,  f) {
  if (nome !~ /^[A-Za-z_][A-Za-z0-9_]*$/ || length(nome) > 100) return
  f = FILENAME; sub(/^\.\//, "", f)
  print origem "\t" f "\t" FNR "\t" nome
}
# Texto fora de /* */; `inc` guarda o bloco aberto, que pode cruzar linhas.
function nocomment(l,  a, b, out) {
  out = ""
  while (1) {
    if (inc) { b = index(l, "*/"); if (!b) return out; l = substr(l, b + 2); inc = 0 }
    a = index(l, "/*")
    if (!a) return out l
    out = out substr(l, 1, a - 1); l = substr(l, a + 2); inc = 1
  }
}
FNR == 1 { inc = 0 }
{ sub(/\r$/, "") }
length($0) > 2000 { next }
{
  ext = FILENAME; sub(/^.*\./, "", ext)
  l = $0
  if (ext == "sql") {
    l = nocomment(l); t = tolower(l)
    if (match(t, /^[ \t]*create[ \t]+(or[ \t]+replace[ \t]+)?(unlogged[ \t]+)?table[ \t]+(if[ \t]+not[ \t]+exists[ \t]+)?/)) {
      emit("sql", ident(substr(l, RLENGTH + 1)))
    } else if (match(t, /^[ \t]*drop[ \t]+table[ \t]+(if[ \t]+exists[ \t]+)?/)) {
      r = substr(l, RLENGTH + 1); sub(/;.*$/, "", r)
      n = split(r, parts, ",")
      for (i = 1; i <= n; i++) { p = parts[i]; sub(/^[ \t]+/, "", p); emit("drop", ident(p)) }
    }
  } else if (ext == "prisma") {
    if (match(l, /^[ \t]*model[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*\{/)) {
      r = substr(l, RSTART, RLENGTH); sub(/^[ \t]*model[ \t]+/, "", r); sub(/[ \t]*\{$/, "", r)
      emit("prisma", r)
    }
  } else if (ext == "py") {
    if (match(l, /^[ \t]*__tablename__[ \t]*=[ \t]*["\047][^"\047]+["\047]/)) {
      r = substr(l, RSTART, RLENGTH); sub(/^[^=]*=[ \t]*/, "", r)
      emit("sqlalchemy", ident(r))
    }
  } else if (l !~ /^[ \t]*\/\// && match(l, /(pgTable|mysqlTable|sqliteTable)[ \t]*\([ \t]*["\047`][A-Za-z0-9_]+["\047`]/)) {
    r = substr(l, RSTART, RLENGTH); sub(/^[^(]*\([ \t]*/, "", r)
    emit("drizzle", ident(r))
  }
}
AWK

# --- coleta ----------------------------------------------------------------------------------
# redf <arquivo>: o conteúdo redigido em $work/r.txt (em arquivo, não em pipe: falha do redact aparece).
redf() { REDACT_MAXCOL=1000000 redact < "$1" > "$work/r.txt" || { echo "PULADO redacao-falhou"; exit 3; }; }
# noaccess <dir>: o ancestral existente mais fundo de <dir> não tem permissão de busca.
noaccess() {
  local q=$1
  while [ ! -d "$q" ] && [ "$q" != / ] && [ "$q" != . ]; do q=$(dirname "$q"); done
  [ ! -x "$q" ]
}

for k in manifests lockfiles dockerfiles compose procfile ci deploy env; do : > "$work/$k.tsv"; done
: > "$work/schemafiles.nul"

# Linha do "name" do package.json: a de menor indentação (a do topo do objeto).
json_name_line() {
  awk '/^[ \t]*"name"[ \t]*:/ { t = $0; sub(/[^ \t].*$/, "", t); if (best == 0 || length(t) < bl) { best = NR; bl = length(t) } }
       END { print best + 0 }' "$1"
}
tab=$(printf '\t')

while IFS= read -r f; do
  # Fora: dependências, o próprio destino, nomes citados pelo git (aspas, tab) que quebrariam o TSV.
  case "$f" in
    node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|docs/architecture/*) continue ;;
    '"'*|*"$tab"*) continue ;;
  esac
  abs=$raiz/$f
  if [ -L "$abs" ]; then continue; fi
  if [ ! -e "$abs" ]; then
    # Apagado da árvore sem commit: segue. Pai sem permissão de busca: não dá para ver o arquivo.
    if noaccess "$(dirname "$abs")"; then echo "PULADO leitura-falhou $f"; exit 3; fi
    continue
  fi
  [ -f "$abs" ] || continue
  b=${f##*/}
  # Arquivo cujo conteúdo vamos ler e que não abre: sem coleta parcial calada.
  case "$b:$f" in
    package.json:*|composer.json:*|Cargo.toml:*|pyproject.toml:*|go.mod:*|Dockerfile:*|Dockerfile.*:*|*.Dockerfile:*|docker-compose.yml:*|docker-compose.yaml:*|compose.yml:*|compose.yaml:*|Procfile:*|env.example:*|.env.example:*|.env.sample:*|example.env:*|*:.github/workflows/*.yml|*:.github/workflows/*.yaml|*.sql:*|*.prisma:*|*.ts:*|*.tsx:*|*.js:*|*.mjs:*|*.cjs:*|*.py:*)
      [ -r "$abs" ] || { echo "PULADO leitura-falhou $f"; exit 3; } ;;
  esac
  case "$b" in
    package.json|composer.json)
      redf "$abs"
      jq -e 'type == "object"' "$work/r.txt" >/dev/null 2>&1 || { echo "PULADO manifest-invalido $f"; exit 3; }
      nome=$(jq -r '(.name | strings | split("\n")[0] | gsub("\t"; " ")) // empty' "$work/r.txt")
      ln=1
      if [ "$b" = package.json ] && [ -n "$nome" ]; then ln=$(json_name_line "$work/r.txt"); [ "$ln" -ge 1 ] || ln=1; fi
      printf '%s\t%s\t%s\t%s\n' "$f" "$ln" "$b" "$nome" >> "$work/manifests.tsv" ;;
    Cargo.toml|pyproject.toml)
      if [ "$b" = Cargo.toml ]; then secs=package; else secs=project,tool.poetry; fi
      redf "$abs"
      LC_ALL=C awk -v secs="$secs" -f "$work/toml.awk" "$work/r.txt" > "$work/got.txt"
      got=$(sed -n 1p "$work/got.txt")
      if [ -n "$got" ]; then printf '%s\t%s\t%s\t%s\n' "$f" "${got%%"$tab"*}" "$b" "${got#*"$tab"}" >> "$work/manifests.tsv"
      else printf '%s\t1\t%s\t\n' "$f" "$b" >> "$work/manifests.tsv"; fi ;;
    go.mod)
      redf "$abs"
      got=$(LC_ALL=C awk '{ sub(/\r$/, "") } $1 == "module" { n = $2; gsub(/^"|"$/, "", n); print NR "\t" n; exit }' "$work/r.txt")
      if [ -n "$got" ]; then printf '%s\t%s\t%s\t%s\n' "$f" "${got%%"$tab"*}" "$b" "${got#*"$tab"}" >> "$work/manifests.tsv"
      else printf '%s\t1\t%s\t\n' "$f" "$b" >> "$work/manifests.tsv"; fi ;;
    requirements.txt|Gemfile|pom.xml|build.gradle)
      printf '%s\t1\t%s\t\n' "$f" "$b" >> "$work/manifests.tsv" ;;
    package-lock.json|bun.lock|bun.lockb|pnpm-lock.yaml|yarn.lock|Cargo.lock|poetry.lock|uv.lock|Pipfile.lock|go.sum|Gemfile.lock|composer.lock)
      printf '%s\n' "$f" >> "$work/lockfiles.tsv" ;;
    Dockerfile|Dockerfile.*|*.Dockerfile)
      redf "$abs"; LC_ALL=C awk -v file="$f" -f "$work/dockerfile.awk" "$work/r.txt" >> "$work/dockerfiles.tsv" ;;
    docker-compose.yml|docker-compose.yaml|compose.yml|compose.yaml)
      redf "$abs"; LC_ALL=C awk -v file="$f" -v top=services -v deep=1 -f "$work/yaml.awk" "$work/r.txt" >> "$work/compose.tsv" ;;
    Procfile)
      redf "$abs"; LC_ALL=C awk -v file="$f" -f "$work/procfile.awk" "$work/r.txt" >> "$work/procfile.tsv" ;;
    railway.toml|railway.json) printf '%s\trailway\n' "$f" >> "$work/deploy.tsv" ;;
    fly.toml) printf '%s\tfly\n' "$f" >> "$work/deploy.tsv" ;;
    vercel.json) printf '%s\tvercel\n' "$f" >> "$work/deploy.tsv" ;;
    netlify.toml) printf '%s\tnetlify\n' "$f" >> "$work/deploy.tsv" ;;
    render.yaml) printf '%s\trender\n' "$f" >> "$work/deploy.tsv" ;;
    app.yaml) printf '%s\tappengine\n' "$f" >> "$work/deploy.tsv" ;;
    env.example|.env.example|.env.sample|example.env)
      redf "$abs"; LC_ALL=C awk -v file="$f" -f "$work/env.awk" "$work/r.txt" >> "$work/env.tsv" ;;
  esac
  # Schema: os arquivos onde a varredura procura tabela (o awk lê todos de uma vez, depois do laço); acima de 2 MB não entra.
  case "$b" in
    *.sql|*.prisma|*.ts|*.tsx|*.js|*.mjs|*.cjs|*.py)
      [ "$(wc -c < "$abs")" -gt 2097152 ] || printf './%s\0' "$f" >> "$work/schemafiles.nul" ;;
  esac
  # CI: jobs dos workflows do GitHub (só a raiz da pasta), um registro por arquivo nos demais.
  case "$f" in
    .github/workflows/*.yml|.github/workflows/*.yaml)
      case "${f#.github/workflows/}" in
        */*) ;;
        *) redf "$abs"; LC_ALL=C awk -v file="$f" -v top=jobs -v deep=0 -f "$work/yaml.awk" "$work/r.txt" >> "$work/ci.tsv" ;;
      esac ;;
    .gitlab-ci.yml|*/.gitlab-ci.yml|.circleci/config.yml|*/.circleci/config.yml|Jenkinsfile|*/Jenkinsfile)
      printf 'J\t%s\t1\t\n' "$f" >> "$work/ci.tsv" ;;
  esac
done < "$work/files.txt"

# --- cortes ----------------------------------------------------------------------------------
# cortes.tsv: pasta, origem, arquivo, linha, nome (arquivo e linha vazios na reserva por pasta).
: > "$work/cortes.tsv"
# glob_match <pasta> <padrão>: `*` vale um segmento, `**` atravessa pastas.
glob_match() {
  local d=$1 p=$2 sd sp
  case "$p" in
    *'**'*) ;;
    *) sd=${d//[!\/]/}; sp=${p//[!\/]/}; [ "${#sd}" -eq "${#sp}" ] || return 1 ;;
  esac
  case "$d" in $p) return 0 ;; esac
  return 1
}
# membros <pasta-da-declaração> <origem> <basename-do-manifest> <arquivo-de-padrões>: um corte por
# manifest cuja pasta, relativa à declaração, casa algum padrão e nenhum `!padrão`. Os padrões do
# arquivo já saem sem `./` nem `/` final.
membros() {
  local mf ml mb mn mdir rel hit neg pat
  while IFS="$tab" read -r mf ml mb mn; do
    [ "$mb" = "$3" ] || continue
    mdir=$(dirname "$mf")
    [ "$mdir" != . ] || continue
    if [ -n "$1" ]; then
      case "$mdir" in "$1"/*) rel=${mdir#"$1"/} ;; *) continue ;; esac
    else
      rel=$mdir
    fi
    hit=0; neg=0
    while IFS= read -r pat; do
      case "$pat" in
        '!'*) if glob_match "$rel" "${pat#!}"; then neg=1; fi ;;
        *) if glob_match "$rel" "$pat"; then hit=1; fi ;;
      esac
    done < "$4"
    if [ "$hit" -eq 1 ] && [ "$neg" -eq 0 ]; then
      printf '%s\t%s\t%s\t%s\t%s\n' "$mdir" "$2" "$mf" "$ml" "${mn:-${mdir##*/}}" >> "$work/cortes.tsv"
    fi
  done < "$work/manifests.tsv"
}
# normpat <arquivo>: cada padrão do arquivo passa por canon (o `!` do começo fica); padrão vazio sai.
normpat() {
  local l neg c
  while IFS= read -r l; do
    neg=""
    case "$l" in '!'*) neg='!'; l=${l#!} ;; esac
    c=$(canon "$l")
    [ -z "$c" ] || printf '%s%s\n' "$neg" "$c"
  done < "$1" > "$1.n"
  mv "$1.n" "$1"
}

# Declarações de workspace: em toda a árvore (a raiz do workspace pode estar fora do --path).
while IFS= read -r f; do
  case "$f" in
    node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|docs/architecture/*) continue ;;
    '"'*|*"$tab"*) continue ;;
  esac
  b=${f##*/}
  case "$b" in package.json|go.work|Cargo.toml) ;; *) continue ;; esac
  abs=$raiz/$f
  { [ -f "$abs" ] && [ ! -L "$abs" ]; } || continue
  [ -r "$abs" ] || { echo "PULADO leitura-falhou $f"; exit 3; }
  ddir=$(dirname "$f"); [ "$ddir" != . ] || ddir=""
  redf "$abs"
  case "$b" in
    package.json)
      # Também fora do --path: manifest inválido para a coleta, como dentro dele.
      jq -e 'type == "object"' "$work/r.txt" >/dev/null 2>&1 || { echo "PULADO manifest-invalido $f"; exit 3; }
      jq -r '(.workspaces | if type == "array" then . elif type == "object" then (.packages // []) else [] end)
             | if type == "array" then .[] | strings else empty end' "$work/r.txt" > "$work/pat.txt"
      origem=workspaces ;;
    go.work)
      LC_ALL=C awk '{ sub(/\r$/, ""); sub(/\/\/.*$/, ""); gsub(/"/, "") }
        /^[ \t]*use[ \t]*\(/ { inb = 1; next }
        inb && /^[ \t]*\)/ { inb = 0; next }
        inb { t = $0; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t); if (t != "") print t; next }
        /^[ \t]*use[ \t]+/ { t = $0; sub(/^[ \t]*use[ \t]+/, "", t); sub(/[ \t]+$/, "", t); if (t != "") print t }' "$work/r.txt" > "$work/pat.txt"
      origem=go.work ;;
    Cargo.toml)
      LC_ALL=C awk '{ sub(/\r$/, "") }
        /^[ \t]*\[/ { h = $0; sub(/[ \t]*#.*$/, "", h); gsub(/[ \t]/, "", h); sec = (h == "[workspace]"); inm = 0; next }
        sec && /^[ \t]*members[ \t]*=/ { inm = 1 }
        sec && /^[ \t]*exclude[ \t]*=/ { inm = 2 }
        inm { l = $0; sub(/#.*$/, "", l); neg = (inm == 2) ? "!" : ""
              while (match(l, /"[^"]*"/)) { print neg substr(l, RSTART + 1, RLENGTH - 2); l = substr(l, RSTART + RLENGTH) }
              if (l ~ /\]/) inm = 0 }' "$work/r.txt" > "$work/pat.txt"
      origem=cargo ;;
  esac
  [ -s "$work/pat.txt" ] || continue
  normpat "$work/pat.txt"
  case "$b" in package.json) mb=package.json ;; go.work) mb=go.mod ;; *) mb=Cargo.toml ;; esac
  membros "$ddir" "$origem" "$mb" "$work/pat.txt"
done < "$work/files.all"

# Serviços do Compose com build de subpasta versionada.
# (awk escolhe os campos: `read` com tab como IFS juntaria os campos vazios do meio.)
LC_ALL=C awk -F"$tab" '$8 != "" { print $2 "\t" $3 "\t" $4 "\t" $8 }' "$work/compose.tsv" > "$work/cbuild.tsv"
while IFS="$tab" read -r cf cl csvc cbv; do
  cbv=$(canon "$cbv")
  case "$cbv" in ''|*[:\$\{\}\ ]*|/*|*..*) continue ;; esac
  cdir=$(dirname "$cf")
  if [ "$cdir" = . ]; then pasta=$cbv; else pasta=$cdir/$cbv; fi
  LC_ALL=C awk -v p="$pasta/" 'index($0, p) == 1 { f = 1; exit } END { exit !f }' "$work/files.txt" || continue
  printf '%s\tcompose\t%s\t%s\t%s\n' "$pasta" "$cf" "$cl" "$csvc" >> "$work/cortes.tsv"
done < "$work/cbuild.tsv"

# Uma linha por pasta, pela origem de maior precedência (workspaces > go.work > cargo > compose); o
# --path não é corte de si mesmo.
LC_ALL=C awk -F"$tab" -v OFS="$tab" 'BEGIN { r["workspaces"] = 1; r["go.work"] = 2; r["cargo"] = 3; r["compose"] = 4 } { print r[$2], $0 }' "$work/cortes.tsv" \
  | LC_ALL=C sort -t "$tab" -k1,1n \
  | LC_ALL=C awk -F"$tab" -v OFS="$tab" -v p="$path" '!seen[$2]++ && $2 != p { $1 = ""; print substr($0, 2) }' \
  | LC_ALL=C sort -t "$tab" -k1,1 > "$work/cortes.u"
# Reserva: nenhuma fronteira declarada → pastas de primeiro nível (dentro do --path, se houver). Nome
# de pasta é dado cru: até 100 bytes, sem aspas, e passa pelo redact. O `git ls-files` escreve entre
# aspas todo caminho com aspas, barra invertida ou controle, então o filtro de aspas pega os três.
if [ ! -s "$work/cortes.u" ]; then
  LC_ALL=C awk -v p="${path:+$path/}" '
    index($0, p) == 1 && index($0, "docs/architecture/") != 1 { r = substr($0, length(p) + 1); n = index(r, "/")
      if (n > 1) { t = substr(r, 1, n - 1)
        if (t !~ /^\./ && t != "node_modules" && t != "vendor" && length(t) <= 100 && index(t, "\"") == 0 && !(t in s)) { s[t] = 1; print t } } }' \
    "$work/files.txt" > "$work/tops.txt"
  : > "$work/cortes.u"
  while IFS= read -r t; do
    t=$(printf '%s\n' "$t" | REDACT_MAXCOL=1000000 redact) || { echo "PULADO redacao-falhou"; exit 3; }
    printf '%s\tpasta\t\t\t%s\n' "${path:+$path/}$t" "$t" >> "$work/cortes.u"
  done < "$work/tops.txt"
  LC_ALL=C sort -t "$tab" -k1,1 "$work/cortes.u" > "$work/cortes.s"
  mv "$work/cortes.s" "$work/cortes.u"
fi
mv "$work/cortes.u" "$work/cortes.tsv"

# --- schema ----------------------------------------------------------------------------------
# schema.tsv: origem, arquivo, linha, nome, nome redigido. O ./ na frente (já no .nul) impede que um
# arquivo `-x.sql` vire opção do awk. `DROP TABLE` tira a tabela, e um CREATE depois a põe de novo;
# o resto, uma por nome (a primeira).
: > "$work/schema.tsv"
if [ -s "$work/schemafiles.nul" ]; then
  (cd "$raiz" && LC_ALL=C xargs -0 awk -f "$work/schema.awk" < "$work/schemafiles.nul") > "$work/schema.raw"
  LC_ALL=C awk -F"$tab" '
    $1 == "drop" { k = tolower($4); if (k in idx) { dead[idx[k]] = 1; delete idx[k] }; next }
    { k = tolower($4); if (k in idx) next; n++; rec[n] = $0; idx[k] = n }
    END { for (i = 1; i <= n; i++) if (!(i in dead)) print rec[i] }' "$work/schema.raw" > "$work/schema.u"
  cut -f4 "$work/schema.u" > "$work/schema.nomes"
  REDACT_MAXCOL=1000000 redact < "$work/schema.nomes" > "$work/schema.red" || { echo "PULADO redacao-falhou"; exit 3; }
  [ "$(wc -l < "$work/schema.nomes")" -eq "$(wc -l < "$work/schema.red")" ] || { echo "PULADO redacao-falhou"; exit 3; }
  paste "$work/schema.u" "$work/schema.red" > "$work/schema.tsv"
fi

# --- entradas --------------------------------------------------------------------------------
# entradas.tsv: tipo, arquivo, linha, nome (o nome ainda cru; o redact passa no fim, em lote). Os pontos
# de entrada vindos de compose, Procfile, Dockerfile e CI saem do JSON, no jq final; aqui ficam os que
# pedem ler arquivo: scripts e bin do package.json, scripts do pyproject, binários do Cargo e do Go,
# executáveis da raiz e alvos de Makefile/justfile da raiz. Arquivo acima de 2 MB não é lido (o binário
# sai na linha 1; package.json, pyproject, Go e Makefile não dão ponto); linha acima de 2000 bytes não conta.
: > "$work/entradas.tsv"
grande() { [ "$(wc -c < "$1")" -gt 2097152 ]; }
# versionado <arquivo>: está na lista do recorte e é arquivo regular, nunca symlink.
versionado() { grep -qxF -- "$1" "$work/files.txt" && [ -f "$raiz/$1" ] && [ ! -L "$raiz/$1" ]; }
# fnline <arquivo> <regex awk>: a 1ª linha que casa, ou 1 (arquivo grande: 1, sem ler). Quem chama já
# conferiu a leitura: dentro do $( ) o PULADO viraria valor.
fnline() {
  if grande "$raiz/$1"; then echo 1; return; fi
  LC_ALL=C awk -v re="$2" 'length($0) <= 2000 && $0 ~ re { print NR; f = 1; exit } END { if (!f) print 1 }' "$raiz/$1"
}
cat > "$work/jsonkeys.awk" <<'AWK'
# Linha de cada chave do objeto de topo `sec` (-v sec=scripts|bin), numa passada: só a chave de
# profundidade 1 abre a seção, e só as chaves do objeto dela contam. Imprime `\t<linha de "sec">` e
# depois `<chave>\t<linha>` de cada nome de -v nf (sem achar, a linha de "sec"). Sem "sec" no topo, nada.
BEGIN { while ((getline n < nf) > 0) N[++k] = n; close(nf) }
{
  sub(/\r$/, ""); L = $0; len = split(L, C, "")
  for (i = 1; i <= len; i++) {
    c = C[i]
    if (ins) {
      if (c == "\\") i++
      else if (c == "\"") { ins = 0; last = substr(L, si, i - si); pend = 1 }
      continue
    }
    if (c == "\"") { ins = 1; si = i + 1; sl = NR; sd = d; want = 0; continue }
    if (c == " " || c == "\t") continue
    if (c == ":") {
      if (pend) {
        if (sd == 1 && last == sec && !s) { s = sl; want = 1 }
        else if (tgt && sd == tgtd && !(last in F)) F[last] = sl
      }
      pend = 0; continue
    }
    pend = 0
    if (c == "{" || c == "[") { d++; if (want && c == "{") { tgt = 1; tgtd = d }; want = 0; continue }
    if (c == "}" || c == "]") { if (tgt && d == tgtd) tgt = 0; d--; continue }
    want = 0
  }
}
END {
  if (!s) exit
  print "\t" s
  for (j = 1; j <= k; j++) print N[j] "\t" ((N[j] in F) ? F[N[j]] : s)
}
AWK
while IFS="$tab" read -r mf ml mb mn; do
  abs=$raiz/$mf
  case "$mb" in
    package.json)
      grande "$abs" && continue
      redf "$abs"
      for sec in scripts bin; do
        # Sem a seção no topo, o arquivo não é varrido. Nome vazio, com aspas, barra invertida ou
        # controle não se acha na linha: fica de fora.
        jq -e --arg s "$sec" 'has($s)' "$work/r.txt" >/dev/null || continue
        jq -r --arg s "$sec" '.[$s] | if type == "object" then keys_unsorted[] else empty end
          | select(length > 0 and (explode | any(. < 32 or . == 34 or . == 92 or . == 127) | not))' "$work/r.txt" > "$work/keys.txt"
        LC_ALL=C awk -v sec="$sec" -v nf="$work/keys.txt" -f "$work/jsonkeys.awk" "$work/r.txt" > "$work/keys.ln"
        [ -s "$work/keys.ln" ] || continue
        if [ "$sec" = bin ] && jq -e '.bin | type == "string"' "$work/r.txt" >/dev/null; then
          bn=$mn; [ -n "$bn" ] || bn=$(basename "$(dirname "$mf")")
          printf 'bin\t%s\t%s\t%s\n' "$mf" "$(sed -n '1s/^\t//p' "$work/keys.ln")" "$bn" >> "$work/entradas.tsv"
        else
          if [ "$sec" = scripts ]; then t=script; else t=bin; fi
          sed 1d "$work/keys.ln" | LC_ALL=C awk -F"$tab" -v OFS="$tab" -v t="$t" -v f="$mf" '{ print t, f, $2, $1 }' \
            >> "$work/entradas.tsv"
        fi
      done ;;
    pyproject.toml)
      grande "$abs" && continue
      redf "$abs"
      LC_ALL=C awk -v file="$mf" '{ sub(/\r$/, "") }
        /^[ \t]*\[/ { h = $0; sub(/[ \t]*#.*$/, "", h); gsub(/[ \t]/, "", h); sec = (h == "[project.scripts]" || h == "[tool.poetry.scripts]"); next }
        sec && length($0) <= 2000 && match($0, /^[ \t]*["\047]?[A-Za-z0-9_.-]+["\047]?[ \t]*=/) {
          n = substr($0, RSTART, RLENGTH); sub(/[ \t]*=$/, "", n); gsub(/^[ \t]+|["\047]/, "", n)
          print "script\t" file "\t" NR "\t" n }' "$work/r.txt" >> "$work/entradas.tsv" ;;
    Cargo.toml)
      # Binários do pacote: src/main.rs (nome do pacote) e src/bin/<x>.rs, na linha do `fn main`.
      [ -n "$mn" ] || continue
      cdir=$(dirname "$mf"); [ "$cdir" != . ] && cpre=$cdir/ || cpre=""
      LC_ALL=C awk -v p="${cpre}src/" 'index($0, p) == 1 { r = substr($0, length(p) + 1)
        if (r == "main.rs" || (r ~ /^bin\/[^\/]+\.rs$/)) print }' "$work/files.txt" > "$work/rs.txt"
      while IFS= read -r rf; do
        versionado "$rf" || continue
        [ -r "$raiz/$rf" ] || { echo "PULADO leitura-falhou $rf"; exit 3; }
        ln=$(fnline "$rf" '^[ \t]*(pub[ \t]+)?(async[ \t]+)?fn[ \t]+main[ \t]*[(]')
        case "$rf" in */src/main.rs|src/main.rs) bn=$mn ;; *) bn=${rf##*/}; bn=${bn%.rs} ;; esac
        printf 'bin\t%s\t%s\t%s\n' "$rf" "$ln" "$bn" >> "$work/entradas.tsv"
      done < "$work/rs.txt" ;;
  esac
done < "$work/manifests.tsv"
# Go: main.go com `func main(`; o nome é a pasta (na raiz, o módulo do go.mod ou `main`).
LC_ALL=C awk '$0 == "main.go" || $0 ~ /\/main\.go$/' "$work/files.txt" > "$work/go.txt"
while IFS= read -r gf; do
  case "$gf" in node_modules/*|*/node_modules/*|vendor/*|*/vendor/*|docs/architecture/*|'"'*|*"$tab"*) continue ;; esac
  versionado "$gf" || continue
  [ -r "$raiz/$gf" ] || { echo "PULADO leitura-falhou $gf"; exit 3; }
  grande "$raiz/$gf" && continue
  ln=$(LC_ALL=C awk 'length($0) <= 2000 && /^func[ \t]+main[ \t]*[(]/ { print NR; exit }' "$raiz/$gf")
  [ -n "$ln" ] || continue
  gd=$(dirname "$gf"); if [ "$gd" = . ]; then bn=main; else bn=${gd##*/}; fi
  printf 'bin\t%s\t%s\t%s\n' "$gf" "$ln" "$bn" >> "$work/entradas.tsv"
done < "$work/go.txt"
# Executáveis (modo 100755 no git) e Makefile/justfile, só na raiz do recorte.
git -C "$raiz" -c core.quotepath=off ls-files -s > "$work/modes.raw" 2>/dev/null || { echo "PULADO git-falhou"; exit 3; }
LC_ALL=C awk -F"$tab" -v p="${path:+$path/}" '{ split($1, m, " ") }
  m[1] == "100755" && index($2, p) == 1 && index(substr($2, length(p) + 1), "/") == 0 && substr($2, 1, 1) != "\042" { print $2 }' \
  "$work/modes.raw" | LC_ALL=C sort > "$work/exec.txt"
while IFS= read -r xf; do
  versionado "$xf" || continue
  printf 'executavel\t%s\t1\t%s\n' "$xf" "${xf##*/}" >> "$work/entradas.tsv"
done < "$work/exec.txt"
for mk in Makefile makefile GNUmakefile justfile Justfile; do
  mkf=${path:+$path/}$mk
  versionado "$mkf" || continue
  [ -r "$raiz/$mkf" ] || { echo "PULADO leitura-falhou $mkf"; exit 3; }
  grande "$raiz/$mkf" && continue
  case "$mk" in *ake*) re='^[A-Za-z0-9][A-Za-z0-9_.-]*[ \t]*:([^=]|$)' ;; *) re='^@?[A-Za-z0-9][A-Za-z0-9_-]*([ \t][^:=]*)?:([^=]|$)' ;; esac
  LC_ALL=C awk -v re="$re" -v file="$mkf" '{ sub(/\r$/, "") }
    length($0) <= 2000 && $0 ~ re { n = $0; sub(/^@/, "", n); match(n, /^[A-Za-z0-9_.-]+/); print "alvo\t" file "\t" NR "\t" substr(n, 1, RLENGTH) }' \
    "$raiz/$mkf" >> "$work/entradas.tsv"
done
# Nomes e caminhos passam pelo redact, em lote, antes de ir ao JSON (a contagem de linhas confere o
# lote). Caminho que o redact muda não serve de prova: o ponto fica de fora.
cut -f2,4 "$work/entradas.tsv" > "$work/ent.nomes"
REDACT_MAXCOL=1000000 redact < "$work/ent.nomes" > "$work/ent.red" || { echo "PULADO redacao-falhou"; exit 3; }
[ "$(wc -l < "$work/ent.nomes")" -eq "$(wc -l < "$work/ent.red")" ] || { echo "PULADO redacao-falhou"; exit 3; }
paste "$work/entradas.tsv" "$work/ent.red" | LC_ALL=C awk -F"$tab" -v OFS="$tab" '$2 == $5 { print $1, $2, $3, $6 }' > "$work/entradas.r"
mv "$work/entradas.r" "$work/entradas.tsv"

# --- JSON ------------------------------------------------------------------------------------
# tsv2json <arquivo> <expr jq sobre o array de campos>: cada linha vira um objeto.
tsv2json() {
  jq -R -s "split(\"\\n\") | map(select(length > 0) | split(\"\\t\")) | map($2)" "$1"
}
tsv2json "$work/manifests.tsv" '{arquivo: .[0], linha: (.[1] | tonumber), tipo: .[2], nome: (if (.[3] // "") == "" then null else .[3] end)}' > "$work/manifests.json"
tsv2json "$work/lockfiles.tsv" '{arquivo: .[0]}' > "$work/lockfiles.json"
tsv2json "$work/deploy.tsv" '{arquivo: .[0], tipo: .[1]}' > "$work/deploy.json"
tsv2json "$work/env.tsv" '{arquivo: .[0], linha: (.[1] | tonumber), nome: .[2]}' > "$work/env.json"
tsv2json "$work/cortes.tsv" '{pasta: .[0], origem: .[1],
  arquivo: (if .[2] == "" then null else .[2] end), linha: (if .[2] == "" then null else (.[3] | tonumber) end), nome: .[4]}' > "$work/cortes.json"
tsv2json "$work/schema.tsv" '{origem: .[0], arquivo: .[1], linha: (.[2] | tonumber), tabela: (if .[4] == .[3] then .[3] else "mascarada" end)}' > "$work/schema.json"
tsv2json "$work/procfile.tsv" '{arquivo: .[0], linha: (.[1] | tonumber), processo: .[2]}' > "$work/procfile.json"
tsv2json "$work/ci.tsv" '{arquivo: .[1], linha: (.[2] | tonumber), job: (if (.[3] // "") == "" then null else .[3] end)}' > "$work/ci.json"
tsv2json "$work/compose.tsv" '{arquivo: .[1], servico: .[3], linha: (.[2] | tonumber),
  image: (if .[4] == "0" then null else {linha: (.[4] | tonumber), valor: ((.[5] // "")[0:200])} end),
  build: (if .[6] == "0" then null else {linha: (.[6] | tonumber), valor: ((.[7] // "")[0:200])} end)}' > "$work/compose.json"
# Dockerfile: registros F (arquivo), FROM e CMD em ordem; agrupa por arquivo.
jq -R -s '
  split("\n") | map(select(length > 0) | split("\t")) as $r
  | [ $r[] | select(.[0] == "F") | .[1] ] | map(. as $f | {
      arquivo: $f,
      from: [ $r[] | select(.[0] == "FROM" and .[1] == $f) | {linha: (.[2] | tonumber), imagem: ((.[3] // "")[0:200])} ],
      cmd: ([ $r[] | select(.[0] == "CMD" and .[1] == $f) | {linha: (.[2] | tonumber)} ] | last)
    })' "$work/dockerfiles.tsv" > "$work/dockerfiles.json"
tsv2json "$work/entradas.tsv" '{tipo: .[0], arquivo: .[1], linha: (.[2] | tonumber), nome: (.[3] // "")}' > "$work/entradas.lidas.json"

# Pontos de entrada: os lidos acima mais os que o inventário já tem. Dockerfile com CMD (com o nome
# do serviço do Compose que o constrói, se houver), serviço do Compose com build sem Dockerfile com
# CMD no contexto (só `image` é peça de terceiro, não ponto de entrada), processo do Procfile, job de CI.
# Apoio, sinais e palavras: references/contrato.md §Camada flows. Caminho com caractere invisível
# (`temctrl` de lib.jq: controle, C1, bidi) fica de fora; no nome ele vira espaço, e o nome (já
# redigido) vai até 40 caracteres. Id `pe_<slug>`, único; teto de 200, e `entradas_fora` conta o resto.
jq -n -L "$d" --slurpfile lidas "$work/entradas.lidas.json" --slurpfile dockerfiles "$work/dockerfiles.json" \
  --slurpfile compose "$work/compose.json" --slurpfile procfile "$work/procfile.json" --slurpfile ci "$work/ci.json" '
  include "lib";
  def canon: sub("^(\\./)+"; "") | sub("/+$"; "") | if . == "." then "" else . end;
  def dirof: if contains("/") then sub("/[^/]*$"; "") else "" end;
  def ctx: (.arquivo | dirof) as $d | (.build.valor | canon) as $b
    | if $d == "" then $b elif $b == "" then $d else $d + "/" + $b end;
  ($dockerfiles[0] | map(select(.cmd != null) | .arquivo)) as $dcmd
  | ( $lidas[0]
    + [ $dockerfiles[0][] | select(.cmd != null) | .arquivo as $f
        | ([ $compose[0][] | select(.build != null and ($f | test("(^|/)Dockerfile$")) and ctx == ($f | dirof)) | .servico ] | first) as $s
        | {tipo: "dockerfile", arquivo: $f, linha: .cmd.linha, nome: ($s // $f)} ]
    + [ $compose[0][] | select(.build != null) | select((if ctx == "" then "Dockerfile" else ctx + "/Dockerfile" end) | IN($dcmd[]) | not)
        | {tipo: "compose", arquivo, linha, nome: .servico} ]
    + [ $procfile[0][] | {tipo: "procfile", arquivo, linha, nome: .processo} ]
    + [ $ci[0][] | {tipo: "ci", arquivo, linha, nome: (.job // .arquivo)} ] )
  | map(select(.arquivo | temctrl | not) | .nome = (.nome | semctrl | .[0:40]))
  | sort_by(.arquivo, .linha, .tipo, .nome)
  | {entradas: (.[0:200] | map(. + {apoio: (sinal_apoio != null), sinal: sinal_apoio})), fora: ([length - 200, 0] | max)}' > "$work/entradas.json"

# Pontos achados pelo agente da lógica (`achado: true`, gravados pelo render.sh): passam do inventory.json
# salvo para o novo, até 10, porque nenhum sinal os acha de novo. Só o que se lê como achado (arquivo,
# linha inteira, nome e trecho em texto), com o arquivo versionado no recorte e regular, e sem ponto da
# coleta na mesma linha. O inventário salvo é texto do repo: nome e trecho passam pelo redact de novo,
# um por vez, sem caractere invisível, e só então são cortados (40 e 60). Inventário salvo que não se lê
# não traz achado (o guarda de recorte, acima, já parou a coleta que ia gravar sobre ele).
echo '[]' > "$work/achados.json"
if [ -f "$inv_salvo" ] && [ ! -L "$inv_salvo" ] && jq -e 'type == "object"' "$inv_salvo" >/dev/null 2>&1; then
  jq -c -L "$d" --slurpfile ents "$work/entradas.json" '
    include "lib";
    [$ents[0].entradas[] | "\(.arquivo):\(.linha)"] as $ja
    | [ (.entradas | arrays | .[]) | objects
        | select(.achado == true and (.arquivo | type) == "string" and (.nome | type) == "string" and (.trecho | type) == "string"
                 and (.linha | type) == "number" and .linha == (.linha | floor) and .linha >= 1)
        | select((.arquivo | temctrl | not) and ("\(.arquivo):\(.linha)" | IN($ja[]) | not)) ]
    | .[0:10][] | {arquivo, linha, nome: (.nome | semctrl), trecho: (.trecho | semctrl)}' "$inv_salvo" > "$work/achados.raw" 2>/dev/null \
    || { echo "PULADO erro-interno"; exit 3; }
  : > "$work/achados.l"
  while IFS= read -r a1; do
    af=$(jq -r '.arquivo' <<<"$a1")
    versionado "$af" || continue
    an=$(jq -r '.nome' <<<"$a1" | REDACT_MAXCOL=1000000 redact) || { echo "PULADO redacao-falhou"; exit 3; }
    at=$(jq -r '.trecho' <<<"$a1" | REDACT_MAXCOL=1000000 redact) || { echo "PULADO redacao-falhou"; exit 3; }
    jq -c -L "$d" --arg n "$an" --arg t "$at" 'include "lib";
      {tipo: "agente", arquivo, linha, achado: true, nome: ($n | trimmed | .[0:40]), trecho: ($t | trimmed | .[0:60])}
      | . + {apoio: (sinal_apoio != null), sinal: sinal_apoio}' <<<"$a1" >> "$work/achados.l"
  done < "$work/achados.raw"
  jq -s '.' "$work/achados.l" > "$work/achados.json"
fi

sha=$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null || true)

inv=$(jq -S -n \
  --arg sha "$sha" --arg path "$path" --rawfile reservados "$d/reservados.txt" \
  --slurpfile cortes "$work/cortes.json" \
  --slurpfile manifests "$work/manifests.json" --slurpfile lockfiles "$work/lockfiles.json" \
  --slurpfile dockerfiles "$work/dockerfiles.json" --slurpfile compose "$work/compose.json" \
  --slurpfile procfile "$work/procfile.json" --slurpfile ci "$work/ci.json" \
  --slurpfile deploy "$work/deploy.json" --slurpfile env "$work/env.json" \
  --slurpfile schema "$work/schema.json" --slurpfile entradas "$work/entradas.json" --slurpfile achados "$work/achados.json" -L "$d" '
  include "lib";
  # Mesmas palavras reservadas do check.sh, de reservados.txt (case-insensitive): `end` como id quebraria
  # o Mermaid. Ids de uma lista, um por item, na ordem: `ids_res` de lib.jq, o mesmo do render.sh.
  def ids_unicos(f; g): ids_res(f; g; $reservados);
  ( [ $compose[0][] | {base: .servico, origem: "compose", arquivo: .arquivo, linha: .linha} ]
  + [ $procfile[0][] | {base: .processo, origem: "procfile", arquivo: .arquivo, linha: .linha} ]
  + [ $dockerfiles[0][] | select(.cmd != null) | {base: .arquivo, origem: "dockerfile", arquivo: .arquivo, linha: .cmd.linha} ]
  + [ $manifests[0][] | select(.nome != null) | {base: .nome, origem: "manifest", arquivo: .arquivo, linha: .linha} ]
  ) as $cand
  | ($cand | ids_unicos(.base; .)) as $pid
  | ([ range(0; $cand | length) as $i | $cand[$i] | {id: $pid[$i], origem, arquivo, linha} ]) as $pecas
  # Id de ER começa por letra (o check.sh recusa dígito): `_2fa` vira slug `2fa`, que ganha `t_`.
  | ($schema[0] | ids_unicos(.tabela; if test("^[0-9]") then "t_" + . else . end)) as $tid
  | ([ range(0; $schema[0] | length) as $i | $schema[0][$i] + {id: $tid[$i]} ]) as $tabelas
  # Os achados do agente vêm depois dos da coleta, na ordem salva: o render.sh dá o id do achado novo
  # pela mesma régua, sobre a mesma lista.
  | ($entradas[0].entradas + $achados[0]) as $todas
  | ($todas | ids_unicos(.nome; "pe_" + .)) as $eid
  | ([ range(0; $todas | length) as $i | $todas[$i] + {id: $eid[$i]} ]) as $ents
  | { versao: 1, entradas: $ents, entradas_fora: $entradas[0].fora, sha: (if $sha == "" then null else $sha end),
      manifests: $manifests[0], lockfiles: $lockfiles[0], dockerfiles: $dockerfiles[0],
      compose: $compose[0], procfile: $procfile[0], ci: $ci[0], deploy: $deploy[0], env: $env[0],
      cortes: $cortes[0], schema: $tabelas, path: (if $path == "" then null else $path end),
      pecas: $pecas }')
npecas=$(printf '%s\n' "$inv" | jq '.pecas | length')

if [ "$saida" = stdout ]; then printf '%s\n' "$inv"; exit 0; fi

# --- escrita atômica, só dentro da raiz ------------------------------------------------------
dest=$raiz/docs/architecture
mkdir -p "$dest" 2>/dev/null || { echo "PULADO escrita-falhou"; exit 3; }
dreal=$(cd "$dest" && pwd -P) || { echo "PULADO escrita-falhou"; exit 3; }
case "$dreal" in "$raiz"/docs/architecture) ;; *) echo "USO destino-fora-da-raiz"; exit 2 ;; esac
tmpf=$(mktemp "$dest/.inventory.XXXXXX" 2>/dev/null) || { tmpf=""; echo "PULADO escrita-falhou"; exit 3; }
printf '%s\n' "$inv" > "$tmpf" || { echo "PULADO escrita-falhou"; exit 3; }
mv -f "$tmpf" "$dest/inventory.json" 2>/dev/null || { echo "PULADO escrita-falhou"; exit 3; }
tmpf=""
echo "OK docs/architecture/inventory.json pecas=$npecas"
