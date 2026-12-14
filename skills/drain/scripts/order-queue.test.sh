#!/usr/bin/env bash
# Testes do order-queue.sh — sem gh, sem rede.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
ord="$here/order-queue.sh"
data="$here/testdata"
fail=0

run() { "$ord" <"$data/$1"; }

empty=$(run empty.json)
printf '%s\n' "$empty" | grep -Fq "draináveis: 0" || { echo "FAIL empty draináveis" >&2; fail=1; }
printf '%s\n' "$empty" | grep -Fq "(vazia)" || { echo "FAIL empty fila" >&2; fail=1; }
echo "ok empty"

stacked=$(run stacked.json)
# #1 antes de #2 na FILA
pos1=$(printf '%s\n' "$stacked" | grep -n '^1. #1' | head -1 | cut -d: -f1)
pos2=$(printf '%s\n' "$stacked" | grep -n '^2. #2' | head -1 | cut -d: -f1)
[ -n "$pos1" ] && [ -n "$pos2" ] && [ "$pos1" -lt "$pos2" ] || {
  echo "FAIL stacked ordem" >&2
  printf '%s\n' "$stacked" >&2
  fail=1
}
printf '%s\n' "$stacked" | grep -Fq "draináveis: 2" || { echo "FAIL stacked count" >&2; fail=1; }
echo "ok stacked"

mix=$(run overlap-cycle-fora.json)
printf '%s\n' "$mix" | grep -Fq "1. #10" || { echo "FAIL overlap first" >&2; printf '%s\n' "$mix" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "2. #11" || { echo "FAIL overlap second" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "overlap: #11" || { echo "FAIL overlap mark" >&2; printf '%s\n' "$mix" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "#20  DRAFT" || { echo "FAIL draft fora" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "#21  FORK" || { echo "FAIL fork fora" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "#22  PROTEGIDA" || { echo "FAIL protegida fora" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "#30" || { echo "FAIL ciclo 30" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "#31" || { echo "FAIL ciclo 31" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "ciclo: 2" || { echo "FAIL ciclo count" >&2; printf '%s\n' "$mix" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "draináveis: 2" || { echo "FAIL mix draináveis" >&2; printf '%s\n' "$mix" >&2; fail=1; }
printf '%s\n' "$mix" | grep -Fq "fora: 3" || { echo "FAIL mix fora" >&2; printf '%s\n' "$mix" >&2; fail=1; }
echo "ok overlap-cycle-fora"

# Overlap entre vários: parceiros na ordem da fila, path repetido conta uma vez,
# PR sem arquivos e draft ficam fora, e a contagem de files é a da lista crua.
many=$(run overlap-many.json)
for want in \
  '1. #10  head=feat/a  base=main  2026-01-01T00:00:00Z  files=3' \
  '    overlap: #20 #30' \
  '2. #20  head=feat/b  base=main  2026-01-02T00:00:00Z  files=2' \
  '    overlap: #10 #50' \
  '    overlap: #10' \
  '    overlap: #20'; do
  printf '%s\n' "$many" | grep -Fqx -- "$want" || { echo "FAIL overlap-many: falta '$want'" >&2; printf '%s\n' "$many" >&2; fail=1; }
done
[ "$(printf '%s\n' "$many" | grep -c '^    overlap:')" -eq 4 ] || { echo "FAIL overlap-many: #40 sem arquivos não tem overlap" >&2; fail=1; }
echo "ok overlap-many"

# Sem diretório temporário não há fila medida: erro, nunca "draináveis: 0"
# (que o drain lê como fila vazia e para em silêncio).
# A falha vem de um `mktemp` que sai 1 na frente do PATH: TMPDIR inexistente só falha no GNU,
# o BSD cai para o diretório padrão.
err=$(mktemp)
nomktemp=$(mktemp -d)
printf '#!/bin/sh\nexit 1\n' >"$nomktemp/mktemp"
chmod +x "$nomktemp/mktemp"
set +e
PATH="$nomktemp:$PATH" "$ord" <"$data/stacked.json" >/dev/null 2>"$err"
rc=$?
set -e
{ [ "$rc" -ne 0 ] && grep -Fq 'mktemp falhou' "$err"; } \
  || { echo "FAIL mktemp falho saiu $rc como fila medida" >&2; fail=1; }
rm -rf "$err" "$nomktemp"
echo "ok mktemp falho"

# usage errors — cwd do teste não é o repo do plugin; conflict-finish em repo temp.
"$here/merge-pr.sh" 2>/dev/null && { echo "FAIL merge-pr sem args deveria sair ≠0" >&2; fail=1; } || echo "ok merge-pr usage"
"$here/integrate-base.sh" 2>/dev/null && { echo "FAIL integrate-base sem args" >&2; fail=1; } || echo "ok integrate-base usage"
"$here/babysit-cmd.sh" no-such 2>/dev/null && { echo "FAIL babysit-cmd comando solto" >&2; fail=1; } || echo "ok babysit-cmd reject"

scratch=$(mktemp -d)
aux=$(mktemp -d)   # repos auxiliares e stderr capturado, fora de $scratch (que é repo)
trap 'rm -rf "$scratch" "$aux"' EXIT
git -C "$scratch" init -q -b main
git -C "$scratch" config user.email t@t
git -C "$scratch" config user.name t
git -C "$scratch" config rerere.enabled false
printf 'a\n' >"$scratch/f.txt"
git -C "$scratch" add f.txt
git -C "$scratch" commit -q -m i

# Guardas do conflict-finish. Nos casos de rebase e sem merge, o `git add` +
# `git commit` passaria, então só a guarda explica a recusa (e HEAD parado prova
# isso); nos de entrada, o rc e o motivo. Rebase parado é o diretório em .git.
scratch4=$aux/cf
git -C "$aux" init -q -b main cf
git -C "$scratch4" config user.email t@t
git -C "$scratch4" config user.name t
git -C "$scratch4" config rerere.enabled false
printf 'a\n' >"$scratch4/f.txt"; git -C "$scratch4" add f.txt; git -C "$scratch4" commit -q -m i
git -C "$scratch4" switch -q -c other; printf 'b\n' >"$scratch4/f.txt"; git -C "$scratch4" commit -q -am b
git -C "$scratch4" switch -q main; printf 'c\n' >"$scratch4/f.txt"; git -C "$scratch4" commit -q -am c
git -C "$scratch4" merge --no-edit other >/dev/null 2>&1 || true
printf 'merged\n' >"$scratch4/f.txt"
cf_refuses() {  # <caso> <rc> <trecho> <entrada>
  local rc head
  head=$(git -C "$scratch4" rev-parse HEAD)
  set +e
  (cd "$scratch4" && printf '%s' "$4" | "$here/conflict-finish.sh") >/dev/null 2>"$aux/cf.err"
  rc=$?
  set -e
  if [ "$rc" -ne "$2" ] || ! grep -Fq -- "$3" "$aux/cf.err" || [ "$(git -C "$scratch4" rev-parse HEAD)" != "$head" ]; then
    echo "FAIL conflict-finish $1: rc $rc (quer $2), stderr: $(cat "$aux/cf.err")" >&2; fail=1
  fi
}
cf_refuses 'entrada vazia' 2 'nenhum caminho na entrada padrão' ''
cf_refuses 'só linhas vazias' 2 'nenhum caminho utilizável' $'\n\n'
cf_refuses 'caminho com -' 2 "caminho começando com '-' recusado: -f.txt" $'-f.txt\n'
for d in rebase-merge rebase-apply; do
  mkdir "$(git -C "$scratch4" rev-parse --absolute-git-dir)/$d"
  cf_refuses "$d" 3 'rebase em andamento' $'f.txt\n'
  rmdir "$(git -C "$scratch4" rev-parse --absolute-git-dir)/$d"
done
git -C "$scratch4" merge --abort
printf 'outro\n' >"$scratch4/f.txt"
cf_refuses 'sem merge' 3 'não há merge em andamento' $'f.txt\n'
rm -rf "$scratch4" "$aux/cf.err"
echo "ok conflict-finish recusa"

# conflito real → resolve → conflict-finish conclui o merge
git -C "$scratch" switch -q -c other
printf 'b\n' >"$scratch/f.txt"
git -C "$scratch" commit -q -am b
git -C "$scratch" switch -q main
printf 'c\n' >"$scratch/f.txt"
git -C "$scratch" commit -q -am c
git -C "$scratch" merge --no-edit other >/dev/null 2>&1 || true
printf 'merged\n' >"$scratch/f.txt"
if out=$(cd "$scratch" && printf '%s\n' "f.txt" | "$here/conflict-finish.sh"); then
  printf '%s\n' "$out" | grep -Fq "merge commit ok" || { echo "FAIL conflict-finish merge msg" >&2; fail=1; }
  git -C "$scratch" diff --name-only --diff-filter=U | grep -q . && { echo "FAIL ainda unmerged" >&2; fail=1; } || echo "ok conflict-finish merge"
else
  echo "FAIL conflict-finish no conflito real" >&2
  fail=1
fi

# conflict-finish trata o caminho como literal: `f*` não casa `f-alheio.txt`.
scratch3=$aux/literal
git -C "$aux" init -q -b main literal
git -C "$scratch3" config user.email t@t
git -C "$scratch3" config user.name t
git -C "$scratch3" config rerere.enabled false
printf 'a\n' >"$scratch3/f.txt"; git -C "$scratch3" add f.txt; git -C "$scratch3" commit -q -m i
git -C "$scratch3" switch -q -c other; printf 'b\n' >"$scratch3/f.txt"; git -C "$scratch3" commit -q -am b
git -C "$scratch3" switch -q main; printf 'c\n' >"$scratch3/f.txt"; git -C "$scratch3" commit -q -am c
git -C "$scratch3" merge --no-edit other >/dev/null 2>&1 || true
printf 'merged\n' >"$scratch3/f.txt"; printf 'x\n' >"$scratch3/f-alheio.txt"
git -C "$scratch3" rev-parse -q --verify MERGE_HEAD >/dev/null || { echo "FAIL setup: merge de scratch3 não ficou em andamento" >&2; fail=1; }
(cd "$scratch3" && printf '%s\n' 'f*' | "$here/conflict-finish.sh") >/dev/null 2>&1 || true
if git -C "$scratch3" ls-files --error-unmatch f-alheio.txt >/dev/null 2>&1; then
  echo "FAIL conflict-finish expandiu 'f*' como pathspec e levou f-alheio.txt" >&2; fail=1
else
  echo "ok conflict-finish caminho literal"
fi
rm -rf "$scratch3"

# commit.sh recusa com MERGE_HEAD; aceita index limpo de merge
scratch2=$aux/commit
git -C "$aux" init -q -b main commit
git -C "$scratch2" config user.email t@t
git -C "$scratch2" config user.name t
git -C "$scratch2" config rerere.enabled false
printf 'a\n' >"$scratch2/g.txt"
git -C "$scratch2" add g.txt
git -C "$scratch2" commit -q -m i
git -C "$scratch2" switch -q -c other
printf 'b\n' >"$scratch2/g.txt"
git -C "$scratch2" commit -q -am b
git -C "$scratch2" switch -q main
printf 'c\n' >"$scratch2/g.txt"
git -C "$scratch2" commit -q -am c
git -C "$scratch2" merge --no-edit other >/dev/null 2>&1 || true
# Index já resolvido: o `git commit` passaria, quem recusa é a guarda. Rebase
# parado é o mesmo caso; o estado é o diretório que o git deixa em .git.
printf 'b\n' >"$scratch2/g.txt"
git -C "$scratch2" add g.txt
commit_refuses() {  # <caso> <rc> <trecho>
  local rc head
  head=$(git -C "$scratch2" rev-parse HEAD)
  set +e
  (cd "$scratch2" && printf '%s' "${msg-x}" | "$here/commit.sh") >/dev/null 2>"$aux/commit.err"
  rc=$?
  set -e
  if [ "$rc" -ne "$2" ] || ! grep -Fq -- "$3" "$aux/commit.err" || [ "$(git -C "$scratch2" rev-parse HEAD)" != "$head" ]; then
    echo "FAIL commit.sh $1: rc $rc (quer $2), stderr: $(cat "$aux/commit.err")" >&2; fail=1
  fi
}
commit_refuses merge 3 'merge/rebase em andamento'
git -C "$scratch2" merge --abort
# Mudança staged: sem a guarda de rebase, o commit passaria.
printf 'd\n' >"$scratch2/g.txt"
git -C "$scratch2" add g.txt
for d in rebase-merge rebase-apply; do
  mkdir "$(git -C "$scratch2" rev-parse --absolute-git-dir)/$d"
  commit_refuses "$d" 3 'merge/rebase em andamento'
  rmdir "$(git -C "$scratch2" rev-parse --absolute-git-dir)/$d"
done
msg='' commit_refuses 'mensagem vazia' 2 'mensagem vazia'
set +e
(cd "$scratch2" && timeout 5 "$here/commit.sh" "mensagem-em-argv" </dev/null) >/dev/null 2>"$aux/commit.err"
rc=$?
set -e
if [ "$rc" -ne 2 ] || ! grep -Fq 'não de argv' "$aux/commit.err"; then
  echo "FAIL commit.sh com argv: rc $rc (quer 2), stderr: $(cat "$aux/commit.err")" >&2; fail=1
fi
echo "ok commit.sh recusa merge, rebase, mensagem vazia e argv"
rm -rf "$scratch2" "$aux/commit.err"

printf 'ok\n' >"$scratch/h.txt"
git -C "$scratch" add h.txt
if (cd "$scratch" && printf '%s\n' "msg" | "$here/commit.sh") >/dev/null; then
  echo "ok commit.sh"
else
  echo "FAIL commit.sh no index comum" >&2
  fail=1
fi

# drain-queue.sh num clone sem origin: com ou sem owner/name, a dica é o origin (#80).
tmp="$scratch/no-origin"
mkdir -p "$tmp/bin"
printf '#!/usr/bin/env bash\nexit 1\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
git init -q "$tmp/repo"
for args in "" "acme/demo"; do
  set +e
  # shellcheck disable=SC2086 # args vazio precisa sumir do argv
  (cd "$tmp/repo" && env PATH="$tmp/bin:$PATH" "$here/drain-queue.sh" $args) >"$tmp/out" 2>&1
  rc=$?
  set -e
  if [ "$rc" -ne 3 ] || ! grep -Fq 'git remote add origin' "$tmp/out" || grep -Fq 'passe owner/name' "$tmp/out"; then
    echo "FAIL drain-queue sem origin (args '$args'): rc $rc" >&2; cat "$tmp/out" >&2; fail=1
  fi
done
echo "ok drain-queue sem origin"

# drain-queue.sh redige a fila inteira: título vindo do GitHub com token.
# O token das fixtures fica partido no fonte (`ghp_''…`, `ghp_""…`): a shell do gh falso
# junta as aspas, e o gitleaks do Codacy não o toma por token real.
tmp="$scratch/redact"
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"pullRequests":{"totalCount":1,"nodes":[{"number":7,"title":"vaza ghp_''abcdefghijklmnopqrstuvwxyz0123456789","isDraft":false,"isCrossRepository":false,"createdAt":"2026-01-01T00:00:00Z","url":"u7","baseRefName":"main","headRefName":"feat/x","files":{"totalCount":1,"nodes":[{"path":"a.md"}]}}]}}}}'
SH
chmod +x "$tmp/bin/gh"
git init -q "$tmp/repo"
git -C "$tmp/repo" remote add origin https://github.com/acme/demo.git
(cd "$tmp/repo" && env PATH="$tmp/bin:$PATH" "$here/drain-queue.sh" acme/demo) >"$tmp/out" 2>&1 || { echo "FAIL drain-queue redact: rc $?" >&2; cat "$tmp/out" >&2; fail=1; }
if ! grep -Fq 'title: vaza ghp_[REDACTED]' "$tmp/out" || grep -Fq 'ghp_abcdef' "$tmp/out"; then
  echo "FAIL drain-queue redact: token do título não foi redigido" >&2; cat "$tmp/out" >&2; fail=1
fi
echo "ok drain-queue redact"

# merge-pr.sh: falha do gh ao ler os métodos de merge não é "repo não permite".
# O gh falso sai 9 em qualquer outra chamada — o merge não pode acontecer.
tmp="$scratch/merge"
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") printf 'OPEN\tfalse\tfalse\tfeat/x\t%s\tMERGEABLE\tCLEAN\n' "$GH_FAKE_OID" ;;
  "repo view") [ -n "${GH_FAKE_FLAGS:-}" ] || { echo "HTTP 502: Bad Gateway token=ghp_""abcdefghijklmnopqrstuvwxyz0123456789" >&2; exit 1; }; printf '%s\n' "$GH_FAKE_FLAGS" ;;
  *) exit 9 ;;
esac
SH
chmod +x "$tmp/bin/gh"
git init -q -b feat/x "$tmp/repo"
git -C "$tmp/repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m i
git -C "$tmp/repo" remote add origin https://github.com/acme/demo.git
oid=$(git -C "$tmp/repo" rev-parse HEAD)
for flags in "" "$(printf 'false\tfalse\tfalse')"; do
  set +e
  (cd "$tmp/repo" && env PATH="$tmp/bin:$PATH" GH_FAKE_OID="$oid" GH_FAKE_FLAGS="$flags" "$here/merge-pr.sh" 7 acme/demo) >"$tmp/out" 2>&1
  rc=$?
  set -e
  if [ -z "$flags" ]; then want_rc=4 want='gh repo view falhou (exit 1) ao ler os métodos de merge de acme/demo: HTTP 502: Bad Gateway token=ghp_[REDACTED]'
  else want_rc=3 want='repo acme/demo não permite squash, merge nem rebase'; fi
  if [ "$rc" -ne "$want_rc" ] || [ "$(cat "$tmp/out")" != "$want" ]; then
    echo "FAIL merge-pr métodos (flags '$flags'): rc $rc, quer $want_rc / $want" >&2; cat "$tmp/out" >&2; fail=1
  fi
done
echo "ok merge-pr métodos"

# merge-pr.sh: cada guarda para antes do `gh pr merge`, com o próprio motivo.
# É o único script que mergeia; guarda que some aqui mergeia PR errado.
mkdir -p "$tmp/bin-gate"
cat >"$tmp/bin-gate/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  # merge-pr lê a linha TAB por -q; o pr-goal pede o JSON. Sem GH_FAKE_MSS o
  # JSON é a mesma linha TAB, que o pr-goal não lê: sai indeterminado (4).
  "pr view")
    case " $* " in
      *" -q "*) printf '%s\n' "$GH_FAKE_META" ;;
      *) [ -n "${GH_FAKE_MSS:-}" ] || { printf '%s\n' "$GH_FAKE_META"; exit 0; }
         # GH_FAKE_COV=1: comentário de cobertura interna do usuário autenticado para o head.
         h=$(printf '%s' "$GH_FAKE_META" | cut -f5); comments='[]'
         [ "${GH_FAKE_COV:-}" = 1 ] && comments=$(printf '[{"author":{"login":"t"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"<!-- groundfast-cobertura-interna: %s -->","createdAt":"2026-10-01T10:00:00Z"}]' "$h")
         printf '{"headRefOid":"%s","baseRefName":"main","mergeStateStatus":"%s","reviewDecision":"","statusCheckRollup":[{"__typename":"CheckRun","name":"test","conclusion":"SUCCESS","status":"COMPLETED"}],"comments":%s,"reviews":[]}\n' \
           "$h" "$GH_FAKE_MSS" "$comments" ;;
    esac ;;
  # GH_FAKE_CR=success: o CodeRabbit no rollup do head (cr_status); threads, sempre zero.
  "api graphql")
    if [ "${GH_FAKE_CR:-}" = success ] && [[ "$*" != *reviewThreads* ]]; then
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"%s","committedDate":"2026-10-01T09:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"Review completed","description":"ok","completedAt":"2026-10-01T09:05:00Z","startedAt":"2026-10-01T09:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n' "$(printf '%s' "$GH_FAKE_META" | cut -f5)"
    else
      printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}}}}}\n'
    fi ;;
  # .coderabbit.yaml da base: GH_FAKE_CFG em base64; sem ela, a chamada falha (exit 9).
  "api repos/"*"/contents/"*) [ -n "${GH_FAKE_CFG:-}" ] || exit 9; printf '%s\n' "$GH_FAKE_CFG" ;;
  # Checks obrigatórios da base (required-checks.sh): nenhum ruleset, `test` na protection.
  "api --paginate") echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1 ;;
  "api repos/"*"/branches/"*) printf '{"protected":false,"protection":{"required_status_checks":{"contexts":["test"]}}}\n' ;;
  "repo view") printf '%s\t%s\t%s\n' ${GH_FAKE_METHODS:-true false false} ;;
  "pr merge") echo "$*" >>"$GH_MERGE_LOG"; exit 0 ;;
  *) exit 9 ;;
esac
SH
# Depois do merge o script faz fetch/pull de origin (https): viram no-op. Todo
# outro verbo de rede é erro de teste, nunca uma ida ao GitHub.
real_git=$(type -P git)
cat >"$tmp/bin-gate/git" <<SH
#!/usr/bin/env bash
case "\$1" in
  fetch) [ "\${2:-}" = origin ] && exit 0 ;;
  pull) [ "\${2:-} \${3:-}" = "--ff-only origin" ] && exit 0 ;;
esac
case "\$1" in fetch|pull|push|ls-remote|clone) echo "rede no teste: git \$*" >&2; exit 97 ;; esac
exec "$real_git" "\$@"
SH
chmod +x "$tmp/bin-gate/gh" "$tmp/bin-gate/git"
git -C "$tmp/repo" branch main
merge_pr() {  # <meta> [env...] → rc em $mrc, saída em $tmp/gate.out
  local meta=$1; shift
  rm -f "$tmp/merge.log"
  set +e
  (cd "$tmp/repo" && env PATH="$tmp/bin-gate:$PATH" GROUNDFAST_CODERABBIT=off GH_FAKE_META="$meta" GH_MERGE_LOG="$tmp/merge.log" "$@" "$here/merge-pr.sh" 7 acme/demo) >"$tmp/gate.out" 2>&1
  mrc=$?
  set -e
}
gate() {  # <nome> <state> <draft> <fork> <branch> <oid> <mergeable> <trecho esperado> [env...]
  local name=$1 want=$8 meta
  meta=$(printf '%s\t%s\t%s\t%s\t%s\t%s\tCLEAN' "$2" "$3" "$4" "$5" "$6" "$7")
  shift 8
  merge_pr "$meta" "$@"
  if [ "$mrc" -ne 3 ] || ! grep -Fq -- "$want" "$tmp/gate.out" || [ -e "$tmp/merge.log" ]; then
    echo "FAIL merge-pr guarda $name: rc $mrc, quer 3 / '$want', merge chamado: $([ -e "$tmp/merge.log" ] && echo sim || echo não)" >&2
    cat "$tmp/gate.out" >&2; fail=1
  fi
}
zero=0000000000000000000000000000000000000000
gate fechado  CLOSED false false feat/x "$oid" MERGEABLE 'está CLOSED'
gate draft    OPEN   true  false feat/x "$oid" MERGEABLE 'é draft'
gate fork     OPEN   false true  feat/x "$oid" MERGEABLE 'PR de fork'
gate main     OPEN   false false main   "$oid" MERGEABLE 'head branch é protegida (main)'
gate outra    OPEN   false false feat/y "$oid" MERGEABLE 'branch atual (feat/x) não é a do PR #7 (feat/y)'
gate oid      OPEN   false false feat/x "$zero" MERGEABLE "≠ headRefOid $zero"
gate conflito OPEN   false false feat/x "$oid" CONFLICTING 'mergeable=CONFLICTING'
gate unknown  OPEN   false false feat/x "$oid" UNKNOWN 'mergeable=UNKNOWN'
gate indeterminado OPEN false false feat/x "$oid" MERGEABLE 'GOAL pendente ou indeterminado (pr-goal saiu 4)'
gate pendente OPEN   false false feat/x "$oid" MERGEABLE 'GOAL pendente ou indeterminado (pr-goal saiu 1)' GH_FAKE_MSS=BLOCKED
: >"$tmp/repo/sujo"
gate sujo     OPEN   false false feat/x "$oid" MERGEABLE 'working tree suja'
rm -f "$tmp/repo/sujo"
echo "ok merge-pr guardas"

# Caminho feliz: GOAL atingido, o merge amarra o oid conferido (sem isso, um
# push entre a leitura e o merge mergeia commit não medido) e o método segue a
# ordem squash > merge > rebase.
ok_meta=$(printf 'OPEN\tfalse\tfalse\tfeat/x\t%s\tMERGEABLE\tCLEAN' "$oid")
for case_ in 'true true true:squash' 'false true true:merge' 'false false true:rebase'; do
  merge_pr "$ok_meta" GH_FAKE_MSS=CLEAN GH_FAKE_METHODS="${case_%%:*}"
  m=${case_##*:}
  if [ "$mrc" -ne 0 ] || [ "$(cat "$tmp/merge.log" 2>/dev/null)" != "pr merge 7 --repo acme/demo --$m --delete-branch --match-head-commit $oid" ] \
    || ! grep -Eq "^MERGED $m [0-9a-f]{7} \(CodeRabbit pausado" "$tmp/gate.out"; then
    echo "FAIL merge-pr feliz ($m): rc $mrc, merge: $(cat "$tmp/merge.log" 2>/dev/null)" >&2; cat "$tmp/gate.out" >&2; fail=1
  fi
  git -C "$tmp/repo" switch -q feat/x
done
echo "ok merge-pr caminho feliz"

# Bot success sem APPROVED, base com request_changes_workflow e cobertura no
# head: o pr-goal dispensa o 6 e o MERGED repete a nota (critério 6).
cfg_on=$(printf 'request_changes_workflow: true\n' | base64 | tr -d '\n')
merge_pr "$ok_meta" GROUNDFAST_CODERABBIT=on GH_FAKE_MSS=CLEAN GH_FAKE_CR=success GH_FAKE_COV=1 GH_FAKE_CFG="$cfg_on"
if [ "$mrc" -ne 0 ] || ! grep -Eq '^MERGED squash [0-9a-f]{7} \(critério 6 por cobertura interna\)$' "$tmp/gate.out"; then
  echo "FAIL merge-pr com o 6 por cobertura: rc $mrc" >&2; cat "$tmp/gate.out" >&2; fail=1
fi
git -C "$tmp/repo" switch -q feat/x
# Sem a cobertura o mesmo PR fica pendente no 6 e não mergeia.
merge_pr "$ok_meta" GROUNDFAST_CODERABBIT=on GH_FAKE_MSS=CLEAN GH_FAKE_CR=success GH_FAKE_CFG="$cfg_on"
if [ "$mrc" -ne 3 ] || [ -e "$tmp/merge.log" ]; then
  echo "FAIL merge-pr sem cobertura deveria recusar no 6: rc $mrc" >&2; cat "$tmp/gate.out" >&2; fail=1
fi
echo "ok merge-pr nota do critério 6"

# integrate-base.sh: git que recusa antes de mergear (working tree suja) não é
# CONFLITO — sem MERGE_HEAD não há path a resolver e o conflict-finish recusa.
# O git falso só responde `remote get-url` (o guard exige URL do GitHub); o resto
# vai ao git real, com o origin num bare local.
tmp="$scratch/integrate"
mkdir -p "$tmp/bin"
realgit=$(command -v git)
printf '#!/usr/bin/env bash\n[ "$1 $2" = "remote get-url" ] && { echo https://github.com/acme/demo.git; exit 0; }\n[ "$1" = status ] && [ -n "${GIT_FAKE_STATUS_FAIL:-}" ] && exit 128\nexec %q "$@"\n' "$realgit" >"$tmp/bin/git"
printf '#!/usr/bin/env bash\n[ "$1 $2" = "pr view" ] && { printf '"'"'OPEN\\tfalse\\tfeat/x\\tmain\\n'"'"'; exit 0; }\nexit 9\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/git" "$tmp/bin/gh"
gq() { git -C "$tmp/w" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
git init -q --bare -b main "$tmp/origin.git"
git init -q -b main "$tmp/w"
git -C "$tmp/w" config rerere.enabled false
printf 'a\n' >"$tmp/w/f"; gq add f; gq commit -qm i
gq remote add origin "$tmp/origin.git"; gq push -q origin main
gq switch -qc feat/x; printf 'x\n' >"$tmp/w/f"; gq commit -qam x; gq push -q origin feat/x
gq switch -q main; printf 'b\n' >"$tmp/w/f"; gq commit -qam b; gq push -q origin main
gq switch -q feat/x
ib() { (cd "$tmp/w" && env PATH="$tmp/bin:$PATH" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t "$here/integrate-base.sh" 7 acme/demo) >"$tmp/out" 2>&1; }
printf 'sujo\n' >"$tmp/w/f"
set +e; ib; rc=$?; set -e
if [ "$rc" -ne 4 ] || grep -Fq CONFLITO "$tmp/out" || ! grep -Fq 'merge de origin/main não começou' "$tmp/out"; then
  echo "FAIL integrate-base com working tree suja: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
gq checkout -q -- f
set +e; ib; rc=$?; set -e
if [ "$rc" -ne 5 ] || ! grep -Fqx 'CONFLITO origin/main → feat/x' "$tmp/out" || [ "$(sed -n '/^paths:$/,$p' "$tmp/out" | sed 1d)" != f ]; then
  echo "FAIL integrate-base com conflito real: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
# Merge que para com MERGE_HEAD e sem path em conflito (hook, assinatura, rerere)
# não é CONFLITO: não há o que editar, e o conflict-finish.sh sairia sem caminho.
printf 'r\n' >"$tmp/w/f"; gq add f; gq commit -qm resolve
gq switch -q main; printf 'n\n' >"$tmp/w/g2"; gq add g2; gq commit -qm g2; gq push -q origin main; gq switch -q feat/x
printf '#!/bin/sh\nexit 1\n' >"$tmp/w/.git/hooks/pre-merge-commit"; chmod +x "$tmp/w/.git/hooks/pre-merge-commit"
set +e; ib; rc=$?; set -e
if [ "$rc" -ne 4 ] || grep -Fq CONFLITO "$tmp/out" || ! grep -Fq 'merge de origin/main parou sem conflito' "$tmp/out"; then
  echo "FAIL integrate-base com hook falhando: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
# Árvore limpa antes do merge: o script desfaz o merge que ele abriu, e o
# próximo PR não herda MERGE_HEAD nem índice staged.
if gq rev-parse -q --verify MERGE_HEAD >/dev/null || [ -n "$(gq status --porcelain)" ]; then
  echo "FAIL integrate-base com hook falhando deixou merge pela metade" >&2; gq status --short >&2; fail=1
fi
# Árvore já suja antes do merge: `merge --abort` poderia não reconstruir a
# mudança alheia — o merge fica, e a mensagem diz por quê.
printf 'alheio\n' >"$tmp/w/u"
set +e; ib; rc=$?; set -e
if [ "$rc" -ne 4 ] || ! grep -Fq 'MERGE_HEAD mantido: a árvore já tinha mudança antes do merge' "$tmp/out" \
   || ! gq rev-parse -q --verify MERGE_HEAD >/dev/null || [ "$(cat "$tmp/w/u")" != alheio ]; then
  echo "FAIL integrate-base com hook falhando e árvore suja: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
gq merge --abort; rm -f "$tmp/w/u"
# `git merge --abort` que falha (lock deixado no caminho) não é "árvore suja".
printf '#!/bin/sh\ntouch "$(git rev-parse --git-dir)/index.lock"\nexit 1\n' >"$tmp/w/.git/hooks/pre-merge-commit"
set +e; ib; rc=$?; set -e
if [ "$rc" -ne 4 ] || ! grep -Fq 'git merge --abort falhou — MERGE_HEAD mantido' "$tmp/out"; then
  echo "FAIL integrate-base com abort falhando: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
rm -f "$tmp/w/.git/index.lock"; gq merge --abort
printf '#!/bin/sh\nexit 1\n' >"$tmp/w/.git/hooks/pre-merge-commit"
# `git status` que falha antes do merge: não se sabe se a árvore estava limpa.
set +e; GIT_FAKE_STATUS_FAIL=1 ib; rc=$?; set -e
if [ "$rc" -ne 4 ] || ! grep -Fq 'MERGE_HEAD mantido: git status falhou antes do merge' "$tmp/out"; then
  echo "FAIL integrate-base com git status falhando: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
gq merge --abort
# Merge alheio já em andamento com o índice igual ao HEAD (`status` vazio): o
# script não o abriu, então recusa antes de mergear e não o desfaz.
rm -f "$tmp/w/.git/hooks/pre-merge-commit"
gq switch -qc alheio; gq commit -q --allow-empty -m alheio; gq switch -q feat/x
gq merge -q --no-commit --no-ff alheio >/dev/null 2>&1
alheio=$(gq rev-parse alheio)
set +e; ib; rc=$?; set -e
if [ "$rc" -ne 4 ] || ! grep -Fq 'merge já em andamento' "$tmp/out" || [ "$(gq rev-parse -q --verify MERGE_HEAD)" != "$alheio" ]; then
  echo "FAIL integrate-base com merge alheio em andamento: rc $rc" >&2; cat "$tmp/out" >&2; fail=1
fi
gq merge --abort
echo "ok integrate-base"

if [ "$fail" -ne 0 ]; then
  echo "order-queue.test.sh: FALHOU" >&2
  exit 1
fi
echo "order-queue.test.sh: ok"
