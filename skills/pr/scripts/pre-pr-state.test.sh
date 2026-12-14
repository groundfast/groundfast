#!/usr/bin/env bash
# A linha "PR já aberto" do pre-pr-state.sh decide entre criar PR e tratar um
# existente. Este teste protege essa decisão: PR só com exit 0 e linha
# `#N STATE URL` (banner do mise na stdout não conta, #69); "(nenhum)" só com
# rc 1 e a mensagem de "sem PR" do gh; com rc ≠ 0 o resto sai "indeterminado"
# com a primeira linha não vazia do stderr (sem o banner do mise), redigida e
# cortada. Cobre também a linha de proteção da branch, que lê o mesmo gh, e
# exige que o bootstrap sempre saia 0 e não deixe temporário em $TMPDIR.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

# O gh falso é bash: locale ausente no runner vira aviso no stderr dele e
# contamina o motivo. Troca por um locale que existe.
if [ -n "$(bash -c : 2>&1)" ]; then
  export LC_ALL=C.UTF-8
  [ -z "$(bash -c : 2>&1)" ] || export LC_ALL=C
fi
# Temporários do script ficam dentro de $tmp; no fim, o diretório tem de estar vazio.
export TMPDIR=$tmp/t
mkdir "$TMPDIR"

git -C "$tmp" init -q -b feat/x repo
git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$tmp/repo" remote add origin https://github.com/o/r.git
unset GH_HOST GH_REPO
mkdir "$tmp/bin"

# gh falso: `gh api` imprime $API_BANNER (se houver) e "false"; `gh pr view`
# imprime $PR_OUT na stdout, $PR_ERR no stderr e sai $PR_RC. Cada chamada
# registra seus argumentos em $GH_ARGS.
cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_ARGS"
case "$1" in
  api) [ -n "${API_BANNER:-}" ] && echo "$API_BANNER"; echo false ;;
  pr)  [ -n "${PR_OUT:-}" ] && printf '%s\n' "$PR_OUT"
       [ -n "${PR_ERR:-}" ] && printf '%s\n' "$PR_ERR" >&2
       exit "${PR_RC:-0}" ;;
esac
EOF
chmod +x "$tmp/bin/gh"

# run_ <nome> [VAR=valor…] — roda o script com o gh falso; saída em $tmp/o.
# É bootstrap de skill: qualquer exit diferente de 0 é FAIL.
export GH_ARGS=$tmp/args
run_() {
  local name=$1; shift
  : > "$GH_ARGS"
  (cd "$tmp/repo" && env PATH="$tmp/bin:$PATH" "$@" bash "$here/pre-pr-state.sh" >"$tmp/o" 2>/dev/null) ||
    { printf 'FAIL: %s — exit %s; o bootstrap precisa sair 0\n' "$name" "$?" >&2; fail=1; }
}

# case_ <nome> <stdout do gh> <rc do gh> <linha esperada> [stderr do gh]
# Sem stderr explícito, rc 1 traz a mensagem de "sem PR" do gh real.
nopr='no pull requests found for branch "feat/x"'
case_() {
  local name=$1 out=$2 rc=$3 want=$4 err='' got
  if [ $# -ge 5 ]; then err=$5; elif [ "$rc" -eq 1 ]; then err=$nopr; fi
  run_ "$name" PR_OUT="$out" PR_RC="$rc" PR_ERR="$err"
  got=$(LC_ALL=C grep -a '^PR já aberto' "$tmp/o" || true)
  [ "$got" = "$want" ] || { printf 'FAIL: %s\n  quer: %s\n  veio: %s\n' "$name" "$want" "$got" >&2; fail=1; }
}

banner='mise ~/.config/mise/config.toml tools: gh@2.101.0'
case_ 'sem PR, sem ruído'   ''     1 'PR já aberto para esta branch: (nenhum)'
case_ 'sem PR, banner mise' "$banner" 1 'PR já aberto para esta branch: (nenhum)'
case_ 'PR aberto' '#7 OPEN https://github.com/o/r/pull/7' 0 \
  'PR já aberto para esta branch: #7 OPEN https://github.com/o/r/pull/7'
case_ 'PR aberto após banner' "$banner"$'\n''#7 OPEN https://github.com/o/r/pull/7' 0 \
  'PR já aberto para esta branch: #7 OPEN https://github.com/o/r/pull/7'
case_ 'rc 0 com banner'     "$banner" 0 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 0 sem #N STATE URL; confirme antes de criar)'
case_ 'gh em timeout'       ''     124 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 124: sem stderr; confirme antes de criar)'
case_ 'linha de PR com rc 124' '#7 OPEN https://github.com/o/r/pull/7' 124 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 124: sem stderr; confirme antes de criar)'
# O gh sai 1 também com token ou rede quebrados: isso não é "nenhum". O banner
# no stderr não vira o motivo.
case_ 'rc 1, token inválido' '' 1 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 1: HTTP 401: Bad credentials (https://api.github.com/graphql); confirme antes de criar)' \
  "$banner"$'\n''HTTP 401: Bad credentials (https://api.github.com/graphql)'
case_ 'rc 1 sem stderr' '' 1 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 1: sem stderr; confirme antes de criar)' \
  ''
# O stderr vai para o prompt: só a primeira linha não vazia, redigida e cortada em 120 colunas.
long="erro ghp_AAAAAAAAAAAAAAAAAAAA $(printf 'x%.0s' $(seq 1 200))"
case_ 'stderr longo com token' '' 1 \
  "PR já aberto para esta branch: (indeterminado — gh saiu 1: $(printf '%s' "erro ghp_[REDACTED] $(printf 'x%.0s' $(seq 1 200))" | cut -c1-120); confirme antes de criar)" \
  "$long"
case_ 'stderr em várias linhas' '' 1 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 1: error connecting to api.github.com; confirme antes de criar)' \
  $'\nerror connecting to api.github.com\ncheck your internet connection'
# Erro do próprio mise é motivo, não banner; byte fora de UTF-8 não apaga o motivo.
case_ 'erro do mise no stderr' '' 1 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 1: mise ERROR gh@2.101.0 not installed; confirme antes de criar)' \
  'mise ERROR gh@2.101.0 not installed'
case_ 'stderr não UTF-8' '' 1 \
  'PR já aberto para esta branch: (indeterminado — gh saiu 1: erro '$'\xff'' rede caiu; confirme antes de criar)' \
  'erro '$'\xff'' rede caiu'
# "(nenhum)" só com rc 1: a mensagem sozinha, com outro exit, não prova nada.
case_ 'mensagem de sem PR com rc 124' '' 124 \
  "PR já aberto para esta branch: (indeterminado — gh saiu 124: $nopr; confirme antes de criar)" \
  "$nopr"
# O estado vem do gh intacto: PR mergeado da branch não vira "nenhum" nem indeterminado.
case_ 'PR mergeado' '#7 MERGED https://github.com/o/r/pull/7' 0 \
  'PR já aberto para esta branch: #7 MERGED https://github.com/o/r/pull/7'

# Sem arquivo para o stderr não há como distinguir "sem PR" de falha.
# A falha vem de um `mktemp` que sai 1 na frente do PATH: TMPDIR inexistente só falha no GNU.
mkdir "$tmp/nomktemp"
printf '#!/bin/sh\nexit 1\n' > "$tmp/nomktemp/mktemp"
chmod +x "$tmp/nomktemp/mktemp"
run_ 'mktemp falhando' PATH="$tmp/nomktemp:$tmp/bin:$PATH" PR_RC=1 PR_ERR="$nopr"
got=$(grep '^PR já aberto' "$tmp/o" || true)
[ "$got" = 'PR já aberto para esta branch: (indeterminado — mktemp falhou; confirme antes de criar)' ] ||
  { printf 'FAIL: mktemp falhando\n  veio: %s\n' "$got" >&2; fail=1; }

# A proteção da branch lê o mesmo gh: banner antes do `false` não é "gh não respondeu".
run_ 'proteção com banner mise' API_BANNER="$banner" PR_RC=1
got=$(grep '^Branch:' "$tmp/o" || true)
case "$got" in
  *'protegida: não  ·'*) ;;
  *) printf 'FAIL: proteção com banner mise\n  veio: %s\n' "$got" >&2; fail=1 ;;
esac

# As duas perguntas usam o repo que o gh resolve, o mesmo do `gh pr create`: com
# -R do origin, clone de fork procuraria o PR no fork e diria "nenhum".
run_ 'repo resolvido pelo gh' PR_RC=1 PR_ERR="$nopr"
for want in 'api repos/\{owner\}/\{repo\}/branches/feat/x' 'pr view --json'; do
  grep -qE -- "^$want" "$GH_ARGS" ||
    { printf 'FAIL: gh fora do repo que ele resolve\n  quer: %s\n  veio: %s\n' "$want" "$(cat "$GH_ARGS")" >&2; fail=1; }
done

# GH_REPO igual ao origin (com host e caixa diferentes) não é desvio.
run_ 'GH_REPO do origin' GH_REPO=github.com/O/R PR_RC=1 PR_ERR="$nopr"
grep -q '^PR já aberto para esta branch: (nenhum)$' "$tmp/o" ||
  { printf 'FAIL: GH_REPO do origin\n  veio: %s\n' "$(grep '^PR já' "$tmp/o")" >&2; fail=1; }

# GH_REPO de outro repo desvia as duas respostas: nenhuma é afirmada, e o gh nem é chamado.
run_ 'GH_REPO de outro repo' GH_REPO=cli/cli PR_RC=1 PR_ERR="$nopr"
grep -q '^Branch: feat/x  ·  protegida: indeterminada (GH_REPO=cli/cli não é o repo do origin)' "$tmp/o" ||
  { printf 'FAIL: proteção com GH_REPO de outro repo\n  veio: %s\n' "$(grep '^Branch:' "$tmp/o")" >&2; fail=1; }
grep -q '^PR já aberto para esta branch: (indeterminado — GH_REPO=cli/cli não é o repo do origin;' "$tmp/o" ||
  { printf 'FAIL: PR com GH_REPO de outro repo\n  veio: %s\n' "$(grep '^PR já' "$tmp/o")" >&2; fail=1; }
[ -s "$GH_ARGS" ] && { printf 'FAIL: gh chamado com GH_REPO de outro repo: %s\n' "$(cat "$GH_ARGS")" >&2; fail=1; }

# Branch com `#` ou `%` vai percent-encoded no caminho da API (#71): sem isso,
# `feat#x` consulta `branches/feat` e reporta a proteção da branch errada.
git -C "$tmp/repo" switch -q -c 'feat#x%y'
run_ 'branch com # e %' PR_RC=1 PR_ERR="$nopr"
grep -q '^api repos/{owner}/{repo}/branches/feat%23x%25y ' "$GH_ARGS" ||
  { printf 'FAIL: branch com # e %% fora de percent-encoding\n  veio: %s\n' "$(grep '^api' "$GH_ARGS")" >&2; fail=1; }
# `{owner}`/`{repo}`/`{branch}` no nome são placeholders do `gh api` e seriam
# trocados: `feat{owner}x` consultaria `branches/feat<owner>x`.
git -C "$tmp/repo" switch -q -c 'feat{owner}x'
run_ 'branch com {owner}' PR_RC=1 PR_ERR="$nopr"
grep -q '^api repos/{owner}/{repo}/branches/feat%7Bowner%7Dx ' "$GH_ARGS" ||
  { printf 'FAIL: branch com {owner} fora de percent-encoding\n  veio: %s\n' "$(grep '^api' "$GH_ARGS")" >&2; fail=1; }
git -C "$tmp/repo" switch -q feat/x

# Working tree acima do teto (30 linhas): o corte é dito, com quantas faltam.
# Sem o aviso, o passo que lista a mudança de outra sessão lista só uma parte.
for i in $(seq 1 35); do : >"$tmp/repo/f$i"; done
run_ 'working tree grande' PR_RC=1 PR_ERR="$nopr"
got=$(sed -n '/^Working tree:/,/^Diff vs/p' "$tmp/o" | sed '1d;$d')
[ "$(printf '%s\n' "$got" | grep -c '^?? f')" -eq 30 ] ||
  { printf 'FAIL: working tree grande deveria listar 30 linhas\n' >&2; fail=1; }
printf '%s\n' "$got" | tail -1 | grep -qx '(+5 linha(s) fora do corte — git status --porcelain mostra todas)' ||
  { printf 'FAIL: working tree grande sem o aviso de corte\n  veio: %s\n' "$(printf '%s\n' "$got" | tail -1)" >&2; fail=1; }
rm -f "$tmp"/repo/f*
# Exatamente no teto: nada fora do corte, nenhum aviso.
for i in $(seq 1 30); do : >"$tmp/repo/f$i"; done
run_ 'working tree no teto' PR_RC=1 PR_ERR="$nopr"
! grep -q 'fora do corte' "$tmp/o" ||
  { printf 'FAIL: working tree com 30 linhas não deveria avisar corte\n  veio: %s\n' "$(grep 'fora do corte' "$tmp/o")" >&2; fail=1; }
rm -f "$tmp"/repo/f*

# push-branch.sh: é o que troca o prefixo `git push -u origin` do allowed-tools.
# Branch protegida e HEAD destacado param antes do push, com exit 3 e o motivo;
# a branch de trabalho vai só para a própria ref, com upstream. Origin é um bare
# local: nada sai da máquina.
git init -q --bare "$tmp/pb-origin.git"
git -C "$tmp" init -q -b trunk pb
git -C "$tmp/pb" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$tmp/pb" remote add origin "$tmp/pb-origin.git"
git -C "$tmp/pb" push -q origin trunk 2>/dev/null
git -C "$tmp/pb" remote set-head origin trunk >/dev/null
remote_refs() { git -C "$tmp/pb-origin.git" for-each-ref --format='%(refname) %(objectname)' | sort; }
push_() {  # <nome> <rc esperado> <trecho esperado no stderr>
  local rc
  set +e
  (cd "$tmp/pb" && "$here/push-branch.sh") >/dev/null 2>"$tmp/pb.err"
  rc=$?
  set -e
  { [ "$rc" -eq "$2" ] && grep -Fq -- "$3" "$tmp/pb.err"; } ||
    { printf 'FAIL: push-branch %s: rc %s, quer %s / %s\n  veio: %s\n' "$1" "$rc" "$2" "$3" "$(cat "$tmp/pb.err")" >&2; fail=1; }
}
before=$(remote_refs)
for b in main master develop trunk; do
  git -C "$tmp/pb" switch -q -C "$b"
  push_ "protegida $b" 3 "branch protegida ($b)"
done
git -C "$tmp/pb" switch -q --detach
push_ 'HEAD destacado' 3 'HEAD destacado'
[ "$(remote_refs)" = "$before" ] ||
  { printf 'FAIL: push-branch recusado mexeu no origin\n  veio: %s\n' "$(remote_refs)" >&2; fail=1; }
# pushurl que não é o repo do fetch (aqui, um bare local: sem rede nem na
# mutação): recusa antes do push, com o motivo do push.
git -C "$tmp/pb" switch -q -c feat/pu
git -C "$tmp/pb" remote set-url origin https://github.com/acme/demo.git
git -C "$tmp/pb" config remote.origin.pushurl "$tmp/pb-origin.git"
push_ 'pushurl de outro repo' 3 'push do origin'
git -C "$tmp/pb" config --unset remote.origin.pushurl
# pushInsteadOf desvia o push sem pushurl: mesma recusa.
git -C "$tmp/pb" config url."$tmp/pb-origin.git".pushInsteadOf https://github.com/acme/demo.git
push_ 'pushInsteadOf para outro lugar' 3 'push do origin'
git -C "$tmp/pb" config --unset url."$tmp/pb-origin.git".pushInsteadOf
# pushurl que é o mesmo repo por outro transporte: o push segue. Um git falso
# no PATH registra o push e sai 0, sem rede.
git -C "$tmp/pb" config remote.origin.pushurl git@github.com:acme/demo.git
mkdir -p "$tmp/pbbin"
cat >"$tmp/pbbin/git" <<SH
#!/usr/bin/env bash
[ "\$1" = push ] && { printf '%s\n' "\$*" >"$tmp/pb.push"; exit 0; }
exec $(command -v git) "\$@"
SH
chmod +x "$tmp/pbbin/git"
rc=0; (cd "$tmp/pb" && PATH="$tmp/pbbin:$PATH" "$here/push-branch.sh") >/dev/null 2>"$tmp/pb.err" || rc=$?
{ [ "$rc" -eq 0 ] && grep -Fq 'push -u origin refs/heads/feat/pu:refs/heads/feat/pu' "$tmp/pb.push"; } ||
  { printf 'FAIL: push-branch com pushurl do mesmo repo: rc %s\n  veio: %s\n' "$rc" "$(cat "$tmp/pb.err")" >&2; fail=1; }
git -C "$tmp/pb" config --unset remote.origin.pushurl
git -C "$tmp/pb" remote set-url origin "$tmp/pb-origin.git"
git -C "$tmp/pb" switch -q --detach
git -C "$tmp/pb" branch -q -D feat/pu
[ "$(remote_refs)" = "$before" ] ||
  { printf 'FAIL: push-branch com pushurl ruim mexeu no origin\n  veio: %s\n' "$(remote_refs)" >&2; fail=1; }
# Tag com o mesmo nome da branch: o refspec qualificado não fica ambíguo.
git -C "$tmp/pb" switch -q -c feat/y
git -C "$tmp/pb" -c user.name=t -c user.email=t@t commit -q --allow-empty -m y
git -C "$tmp/pb" tag feat/y
push_ 'branch de trabalho' 0 ''
[ "$(remote_refs)" = "$(printf '%s\n%s\n' "$before" "refs/heads/feat/y $(git -C "$tmp/pb" rev-parse HEAD)" | sort)" ] ||
  { printf 'FAIL: push-branch deveria criar só refs/heads/feat/y no HEAD\n  veio: %s\n' "$(remote_refs)" >&2; fail=1; }
[ "$(git -C "$tmp/pb" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" = origin/feat/y ] ||
  { printf 'FAIL: push-branch sem upstream origin/feat/y\n' >&2; fail=1; }
# História reescrita localmente: o push é recusado e o origin fica como estava.
# É o `--force` que o prefixo solto permitiria.
published=$(git -C "$tmp/pb-origin.git" rev-parse refs/heads/feat/y)
git -C "$tmp/pb" reset -q --hard HEAD~1
git -C "$tmp/pb" -c user.name=t -c user.email=t@t commit -q --allow-empty -m reescrito
push_ 'não fast-forward' 1 'feat/y -> feat/y'
[ "$(git -C "$tmp/pb-origin.git" rev-parse refs/heads/feat/y)" = "$published" ] ||
  { printf 'FAIL: push-branch sobrescreveu história publicada em origin\n' >&2; fail=1; }

[ -z "$(ls -A "$TMPDIR")" ] || { printf 'FAIL: temporário esquecido em TMPDIR: %s\n' "$(ls -A "$TMPDIR")" >&2; fail=1; }

[ "$fail" -eq 0 ] && echo "pre-pr-state: ok"
exit "$fail"
