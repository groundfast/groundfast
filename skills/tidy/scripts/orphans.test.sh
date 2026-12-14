#!/usr/bin/env bash
# AUTO no orphans.sh vira `git branch -D` sem pergunta. Este teste protege a
# regra do SKILL.md: branch com PR MERGED só é AUTO quando todo commit local
# está no head que o PR mergeou. O caso que importa é o padrão — merge com
# --delete-branch e fetch --prune deixam o upstream `[gone]`, sem ahead/behind
# para acusar commit local feito depois do último push.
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

g() { git -C "$tmp/repo" -c user.name=t -c user.email=t@t "$@"; }
git init -q --bare -b main "$tmp/remote.git"
git init -q -b main "$tmp/repo"
g remote add origin "$tmp/remote.git"
g commit -q --allow-empty -m init
g push -q -u origin main

# branch <nome>: commit próprio, pushado com upstream; imprime o sha pushado.
branch() {
  g switch -q -c "$1" main
  g commit -q --allow-empty -m "$1"
  g push -q -u origin "$1"
  g rev-parse HEAD
}

# gh falso: `auth status` passa; `pr view <branch>` lê "<branch> <state> <oid>"
# de $GH_PRS e aplica o --jq real sobre {state, headRefOid, number: 7}.
mkdir "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "auth status" ] && exit 0
[ "$1 $2" = "pr view" ] || exit 9
br=$3; shift 3; expr=.
while [ $# -gt 0 ]; do case "$1" in --jq|-q) expr=$2; shift 2 ;; *) shift ;; esac; done
row=$(awk -v b="$br" '$1 == b' "$GH_PRS")
[ -n "$row" ] || { echo "no pull requests found for branch \"$br\"" >&2; exit 1; }
set -- $row
[ "$2" = ERR ] && { echo "HTTP 502: Bad Gateway (https://api.github.com/graphql)" >&2; exit 1; }
# Shim do mise com o banner no stderr, antes de uma linha vazia e do erro.
[ "$2" = ERRB ] && { printf 'mise ~/.config/mise/config.toml tools: gh@2.101.0\n\nHTTP 503: Service Unavailable\n' >&2; exit 1; }
# Shim do mise: banner no stdout antes da resposta (strip-shim.sh).
[ "$br" = banner ] && echo "mise ~/.config/mise/config.toml tools: gh@2.101.0"
jq -nr --arg s "$2" --arg o "$3" "{state: \$s, headRefOid: \$o, number: 7} | $expr"
EOF
chmod +x "$tmp/bin/gh"
export GH_PRS=$tmp/prs
: >"$GH_PRS"

# Mergeado com --delete-branch; local igual ao head mergeado → AUTO.
oid=$(branch gone-same); echo "gone-same MERGED $oid" >>"$GH_PRS"
g push -q origin --delete gone-same
# Mergeado com --delete-branch; commit local depois do push → GATE.
oid=$(branch gone-extra); echo "gone-extra MERGED $oid" >>"$GH_PRS"
g commit -q --allow-empty -m 'local depois do push'
g push -q origin --delete gone-extra
# Upstream vivo e em dia → AUTO; upstream vivo com commit local à frente → GATE.
oid=$(branch same); echo "same MERGED $oid" >>"$GH_PRS"
oid=$(branch ahead); echo "ahead MERGED $oid" >>"$GH_PRS"
g commit -q --allow-empty -m 'local à frente'
# Outra pessoa pushou por cima e o PR mergeou esse head: local é ancestral → AUTO.
branch behind >/dev/null
g commit -q --allow-empty -m 'de outra pessoa'
g push -q origin behind
echo "behind MERGED $(g rev-parse HEAD)" >>"$GH_PRS"
g reset -q --hard HEAD~1
# Head mergeado que este clone não tem: nada confirma o local → GATE.
branch unknown >/dev/null; echo "unknown MERGED $(printf 'a%.0s' {1..40})" >>"$GH_PRS"
# headRefOid com cara de ref (`main`) não é oid: o cat-file sozinho o aceitaria.
g switch -q -c refname main; g push -q -u origin refname; echo "refname MERGED main" >>"$GH_PRS"
# PR fechado sem merge → GATE.
oid=$(branch closed); echo "closed CLOSED $oid" >>"$GH_PRS"
# Sem PR, e gh que falhou na consulta: os dois GATE, cada um com o seu motivo.
branch nopr >/dev/null
oid=$(branch flaky); echo "flaky ERR $oid" >>"$GH_PRS"
oid=$(branch flakyb); echo "flakyb ERRB $oid" >>"$GH_PRS"
# Mesmo caso do gone-same, com o banner do mise antes da resposta do gh → AUTO.
oid=$(branch banner); echo "banner MERGED $oid" >>"$GH_PRS"
# `|` é legal em nome de branch: separador de campo não pode ser ele, senão
# `pipe|x` vira a branch `pipe` e o `remover:` aponta para outra branch.
g branch 'pipe|x' main
g switch -q main
g fetch -q --prune origin
# T76: worktree AUTO (tree limpa, já pushada) sem --force; GATE com arquivo
# local, --force. Sem o --force o git recusa (rc 128) e o GATE aprovado não sai.
g worktree add -q "$tmp/wt-auto" -b wt-auto main
git -C "$tmp/wt-auto" push -q -u origin wt-auto
g worktree add -q "$tmp/wt-gate" -b wt-gate main
printf 'sujo\n' >"$tmp/wt-gate/local.txt"
# #252: worktree com arquivo ignorado (.openqodex/) e branch cujo PR foi MERGED:
# GATE explicita "só ignorados (.openqodex/)" e já traz a linha `branch: AUTO`.
g worktree add -q "$tmp/wt-ignored" -b wt-ignored main
printf '.openqodex/\n' >"$tmp/wt-ignored/.gitignore"
git -C "$tmp/wt-ignored" add .gitignore
git -C "$tmp/wt-ignored" -c user.name=t -c user.email=t@t commit -qm 'ignore openqodex'
git -C "$tmp/wt-ignored" push -q -u origin wt-ignored
echo "wt-ignored MERGED $(git -C "$tmp/wt-ignored" rev-parse HEAD)" >>"$GH_PRS"
mkdir -p "$tmp/wt-ignored/.openqodex"
printf '{}\n' >"$tmp/wt-ignored/.openqodex/latest.json"
# #252: worktree com 1 arquivo rastreado modificado: motivo detalha "1 modificado(s)".
g worktree add -q "$tmp/wt-mod" -b wt-mod main
printf 'v1\n' >"$tmp/wt-mod/tracked.txt"
git -C "$tmp/wt-mod" add tracked.txt
git -C "$tmp/wt-mod" -c user.name=t -c user.email=t@t commit -qm 'add tracked'
git -C "$tmp/wt-mod" push -q -u origin wt-mod
printf 'v2\n' >"$tmp/wt-mod/tracked.txt"
# Três stashes (A mais antigo, C mais novo) para o teste de ordem do `drop`.
for s in A B C; do echo "$s" >"$tmp/repo/st"; g add st; g stash push -q -m "stash-$s"; done

(cd "$tmp/repo" && PATH="$tmp/bin:$PATH" bash "$here/orphans.sh") >"$tmp/out" 2>&1 \
  || { echo "FAIL: orphans.sh saiu $? — o bootstrap precisa sair 0" >&2; fail=1; }

expect() { # <branch> <AUTO|GATE>
  local line
  line=$(grep -E "^(AUTO|GATE) $1 @" "$tmp/out" || true)
  case "$line" in
    "$2 "*) ;;
    "") echo "FAIL: $1 ausente da saída" >&2; fail=1 ;;
    *)  echo "FAIL: $1 esperado $2, saiu: $line" >&2; fail=1 ;;
  esac
}
expect gone-same AUTO
expect gone-extra GATE
expect same AUTO
expect ahead GATE
expect behind AUTO
expect unknown GATE
expect closed GATE
expect refname GATE
expect nopr GATE
expect flaky GATE
expect flakyb GATE
expect banner AUTO
# Um motivo por causa: commit local extra não é head ausente do clone.
grep -q '^GATE gone-extra @.*commit local fora do head mergeado' "$tmp/out" \
  || { echo "FAIL: gone-extra sem o motivo 'commit local fora do head mergeado'" >&2; fail=1; }
grep -q '^GATE unknown @.*não está neste clone.*git fetch origin refs/pull/7/head' "$tmp/out" \
  || { echo "FAIL: unknown sem o motivo 'não está neste clone' e o fetch do PR" >&2; fail=1; }
grep -q '^GATE nopr @.*; sem PR encontrado$' "$tmp/out" \
  || { echo "FAIL: nopr sem o motivo 'sem PR encontrado'" >&2; fail=1; }
grep -q '^GATE flaky @.*; gh falhou ao consultar o PR: HTTP 502' "$tmp/out" \
  || { echo "FAIL: flaky sem o motivo 'gh falhou' com o erro do gh" >&2; fail=1; }
grep -q '^GATE flakyb @.*; gh falhou ao consultar o PR: HTTP 503' "$tmp/out" \
  || { echo "FAIL: flakyb com o banner do mise no lugar do erro do gh: $(grep '^GATE flakyb' "$tmp/out")" >&2; fail=1; }

grep -qxF '     remover: git branch -D pipe\|x' "$tmp/out" \
  || { echo "FAIL: branch com | no nome sem o remover certo" >&2; fail=1; }
grep -qxF "     recuperar: git branch pipe\\|x $(g rev-parse --short main)" "$tmp/out" \
  || { echo "FAIL: branch com | no nome sem o sha certo no recuperar" >&2; fail=1; }

# T76: inverta o `--force` do GATE em orphans.sh e estes dois greps ficam vermelhos.
# No macOS `git worktree list` devolve /private/var/..., não o /var/... do mktemp.
auto_wt=$(cd -P "$tmp/wt-auto" && pwd)
gate_wt=$(cd -P "$tmp/wt-gate" && pwd)
auto_q=$(printf %q "$auto_wt")
gate_q=$(printf %q "$gate_wt")
expect "$auto_wt" AUTO
expect "$gate_wt" GATE
grep -qxF "     remover: git worktree remove $auto_q" "$tmp/out" \
  || { echo "FAIL: AUTO worktree com --force ou sem remover: $(grep -F wt-auto "$tmp/out")" >&2; fail=1; }
grep -qxF "     remover: git worktree remove --force $gate_q" "$tmp/out" \
  || { echo "FAIL: GATE worktree sem --force: $(grep -F wt-gate "$tmp/out")" >&2; fail=1; }
# #252: detalhamento de risco local nos GATE e classificação da branch presa à worktree.
ign_wt=$(cd -P "$tmp/wt-ignored" && pwd)
mod_wt=$(cd -P "$tmp/wt-mod" && pwd)
expect "$ign_wt" GATE
expect "$mod_wt" GATE
grep -q "^GATE $ign_wt @.*só ignorados (\.openqodex/)" "$tmp/out" \
  || { echo "FAIL: wt-ignored sem motivo 'só ignorados (.openqodex/)': $(grep -F "$ign_wt" "$tmp/out")" >&2; fail=1; }
grep -q "^GATE $gate_wt @.*1 não rastreado(s)" "$tmp/out" \
  || { echo "FAIL: wt-gate sem motivo '1 não rastreado(s)': $(grep -F "$gate_wt" "$tmp/out")" >&2; fail=1; }
grep -q "^GATE $mod_wt @.*1 modificado(s)" "$tmp/out" \
  || { echo "FAIL: wt-mod sem motivo '1 modificado(s)': $(grep -F "$mod_wt" "$tmp/out")" >&2; fail=1; }
grep -q "^     branch: AUTO wt-ignored @.*PR MERGED.* | remover: git branch -D wt-ignored | recuperar: git branch wt-ignored " "$tmp/out" \
  || { echo "FAIL: wt-ignored sem linha branch: AUTO com remover/recuperar" >&2; fail=1; }
grep -q "^     branch: GATE wt-gate @.* | remover: git branch -D wt-gate | recuperar: git branch wt-gate " "$tmp/out" \
  || { echo "FAIL: wt-gate sem linha branch: GATE com remover/recuperar" >&2; fail=1; }
set +e
git -C "$tmp/repo" worktree remove "$gate_wt" >/dev/null 2>&1
gate_rc=$?
set -e
[ "$gate_rc" -ne 0 ] \
  || { echo "FAIL: git worktree remove sem --force saiu 0 numa tree suja — o --force do GATE não tem o que proteger" >&2; fail=1; }

# O remover: de stash é por sha: com B e C marcados, um `stash push` alheio
# depois da listagem (desloca todo índice) e drops em qualquer ordem, só B e C
# saem — nunca um stash que ninguém marcou.
sed -n '/^GATE stash@{[0-9]*} @.* stash-[BC]$/{n;s/^     remover: scripts\///p;}' "$tmp/out" >"$tmp/drops"
[ "$(wc -l <"$tmp/drops")" -eq 2 ] || { echo "FAIL: stash B/C sem remover na listagem" >&2; fail=1; }
echo D >"$tmp/repo/st"; g add st; g stash push -q -m stash-D
while IFS= read -r c; do (cd "$tmp/repo" && eval "$here/$c") >/dev/null 2>&1; done <"$tmp/drops"
[ "$(g stash list --format=%gs | tr '\n' ' ')" = "On main: stash-D On main: stash-A " ] \
  || { echo "FAIL: drop por sha removeu stash não marcado: sobrou $(g stash list --format=%gs | tr '\n' ' ')" >&2; fail=1; }
rc=0; (cd "$tmp/repo" && "$here/drop-stash.sh" "$(sed 's/.* //' "$tmp/drops" | head -1)") >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] || { echo "FAIL: drop-stash de sha já removido deveria sair 3" >&2; fail=1; }
before_st=$(g stash list --format=%H)
for bad in abc123 ''; do
  rc=0; (cd "$tmp/repo" && "$here/drop-stash.sh" $bad) >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || { echo "FAIL: drop-stash com sha inválido '$bad' deveria sair 2, saiu $rc" >&2; fail=1; }
done
[ "$(g stash list --format=%H)" = "$before_st" ] || { echo "FAIL: drop-stash com sha inválido mexeu na pilha" >&2; fail=1; }
# Pilha que muda entre a releitura e o drop: um git falso troca o drop pedido
# pelo do topo. O script tem de perceber que o sha removido não é o pedido.
mkdir -p "$tmp/racebin"
cat >"$tmp/racebin/git" <<SH
#!/usr/bin/env bash
[ "\$1 \$2" = "stash drop" ] && exec $(command -v git) stash drop 'stash@{0}'
exec $(command -v git) "\$@"
SH
chmod +x "$tmp/racebin/git"
older=$(g stash list --format=%H | tail -1)
rc=0; (cd "$tmp/repo" && PATH="$tmp/racebin:$PATH" "$here/drop-stash.sh" "$older") >"$tmp/race.out" 2>&1 || rc=$?
{ [ "$rc" -eq 5 ] && grep -Fq 'git stash store' "$tmp/race.out"; } \
  || { echo "FAIL: drop do stash errado não detectado: rc $rc, $(cat "$tmp/race.out")" >&2; fail=1; }

if [ "$fail" -ne 0 ]; then
  sed 's/^/  | /' "$tmp/out" >&2
  exit 1
fi
echo "orphans.test.sh: PASS"
