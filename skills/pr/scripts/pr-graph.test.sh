#!/usr/bin/env bash
# pr-graph.sh decide o que o /pr faz com o diagrama: cada causa tem um token e um exit
# (OK 0 · INVALIDO 1 · USO 2 · PULADO <motivo> 3). Este teste protege: a distinção de cada
# PULADO (pré-requisitos, install sem rede × install falho, redação que altera o grafo, render
# timeout × falhou × crash, SVG suspeito em qualquer posição da lista), o cache por conteúdo
# (troca com package.json, bun.lock ou render.ts; sem marcador `.ok` não vale; corrida entre
# sessões), o isolamento do bun (install E render: cwd fora do repo, só PATH/HOME/TMPDIR no
# ambiente), as linhas extras do OK (`CODIGO <md>` só com codigo.md; `SEMCODIGO` do render e o
# `codigo-suspeito` da varredura do md, que fora de cerca tira só o md; `SEMDIFF git-falhou` ×
# `sha-ausente` × `sha-fora-do-pr` (stash, base fora da história do head) × `diff-grande` ×
# `redacao-falhou`, e sem CODIGO não há SEMDIFF; sha que não é hex não chega ao git; o diff do repo chega redigido ao render, e sem
# <repo> o render não recebe diff), prazos de 120s/60s/20s, stderr redigido antes de cortar, nenhuma sobra em $TMPDIR e
# o repo do usuário intacto. O `bun` é falso: o contrato do render.ts é o do smoke
# (tools/smoke/pr-graph.sh).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../../.." && pwd -P)
fx=$here/testdata/pr-graph
tmp=$(cd "$(mktemp -d)" && pwd -P)   # físico: o pwd do bun falso também é
trap 'rm -rf "$tmp"' EXIT
fail=0

if [ -n "$(bash -c : 2>&1)" ]; then
  export LC_ALL=C.UTF-8
  [ -z "$(bash -c : 2>&1)" ] || export LC_ALL=C
fi

# Árvore espelho: o script resolve ../../../scripts a partir de si, e o teste
# precisa editar package.json, bun.lock e render.ts sem tocar os do repo.
tree=$tmp/tree
mkdir -p "$tree/skills/pr/scripts" "$tree/scripts"
cp "$here/pr-graph.sh" "$tree/skills/pr/scripts/"
cp -R "$here/pr-graph" "$tree/skills/pr/scripts/"
cp "$root/scripts/require-timeout.sh" "$root/scripts/redact.sh" "$tree/scripts/"
script=$tree/skills/pr/scripts/pr-graph.sh
pg=$tree/skills/pr/scripts/pr-graph

# O script roda o bun e o timeout com `env -i`: o que os falsos precisam saber vai por arquivo.
# $ctl guarda atribuições de shell (FAKE_RENDER=…, FAKE_INSTALL_RC=…); os caminhos de log ficam
# gravados nos próprios scripts falsos:
#   $LOG     uma linha por chamada do bun (`install|render pwd=… token=[…] args=…`), zerado à vontade;
#   $ENVLOG  `tipo|pwd|nomes das variáveis de ambiente` por chamada do bun, zerado no início e antes do
#            bloco de isolamento;
#   $TLOG    argumentos de cada `timeout`; $CALLED existe se o bun foi chamado alguma vez.
# bun `install`: cria node_modules, sai $FAKE_INSTALL_RC. bun render: copia a entrada para $SEEN
# e age conforme $FAKE_RENDER. `timeout` falso: sai 124 quando $FAKE_TIMEOUT_EXPIRE é gh|install|render.
mkdir "$tmp/bin"
ctl=$tmp/ctl
SEENDIFF=$tmp/seen.diff; LOG=$tmp/log; ENVLOG=$tmp/envlog; TLOG=$tmp/tlog; SEEN=$tmp/seen.json; CALLED=$tmp/bun-called
cat > "$tmp/bin/bun" <<'EOF2'
#!/usr/bin/env bash
FAKE_RENDER=ok; FAKE_INSTALL_RC=0; FAKE_INSTALL_MSG='falha qualquer'; FAKE_INSTALL_NOISE=; FAKE_RACE_DIR=; FAKE_SECRET=; FAKE_INSTALL_PADSECRET=; FAKE_MD=; FAKE_SEM=; FAKE_SHAS='1111111 2222222'
. "@CTL@"
: > "@CALLED@"
orig="$*"
[ "$1" = --no-install ] && shift
kind=render; [ "$1" = install ] && kind=install; [ "$1" = -e ] && kind=shas
printf '%s pwd=%s token=[%s] args=%s\n' "$kind" "$PWD" "${GH_TOKEN:-}" "$orig" >> "@LOG@"
printf '%s|%s|%s\n' "$kind" "$PWD" "$(env | cut -d= -f1 | sort | tr '\n' ' ')" >> "@ENVLOG@"
if [ "$kind" = install ]; then
  [ -z "$FAKE_INSTALL_NOISE" ] || echo "+ pacote@1.0.0 (ruído no stdout)"
  if [ "$FAKE_INSTALL_RC" -ne 0 ]; then
    echo "$FAKE_INSTALL_MSG" >&2
    # O segredo abre os últimos 2008 bytes do log: o corte de 2000 do fim cai 8 caracteres dentro dele.
    if [ -n "$FAKE_INSTALL_PADSECRET" ]; then
      echo "$FAKE_SECRET" >&2
      for _ in $(seq 19); do printf '%099d\n' 0 | tr 0 p >&2; done
      printf '%066d\n' 0 | tr 0 p >&2
    fi
    exit "$FAKE_INSTALL_RC"
  fi
  mkdir -p node_modules
  # Outra sessão publica o mesmo cache enquanto este install roda.
  [ -z "$FAKE_RACE_DIR" ] || { mkdir -p "$FAKE_RACE_DIR/node_modules" && : > "$FAKE_RACE_DIR/.ok"; }
  exit 0
fi
if [ "$kind" = shas ]; then printf '%s\n' "$FAKE_SHAS"; exit 0; fi
cp "$2" "@SEEN@"
[ -z "${4:-}" ] || cp "$4" "@SEENDIFF@"
out=$3
case "$FAKE_RENDER" in
  # O render real imprime o caminho normalizado (join): "//" do TMPDIR com barra final vira "/".
  ok)       echo '<svg/>' > "$out/a.svg"; [ -z "$FAKE_MD" ] || printf '%s\n' "$FAKE_MD" > "$out/codigo.md"
            printf 'OK\n%s\n' "$(printf '%s' "$out/a.svg" | sed 's#//*#/#g')"; [ -z "$FAKE_SEM" ] || echo "SEMCODIGO $FAKE_SEM" ;;
  multi)    echo '<svg/>' > "$out/a.svg"; echo '<svg/>' > "$out/b.svg"; printf 'OK\n%s\n%s\n' "$out/a.svg" "$out/b.svg" ;;
  multi-script) echo '<svg/>' > "$out/a.svg"; echo '<svg><script>x</script></svg>' > "$out/b.svg"
            printf 'OK\n%s\n%s\n' "$out/a.svg" "$out/b.svg" ;;
  multi-script-first) echo '<svg><script>x</script></svg>' > "$out/a.svg"; echo '<svg/>' > "$out/b.svg"
            printf 'OK\n%s\n%s\n' "$out/a.svg" "$out/b.svg" ;;
  fora-existe) printf 'OK\n%s\n' "@OUTSIDE@" ;;
  ok-rc5)   echo '<svg/>' > "$out/a.svg"; printf 'OK\n%s\n' "$out/a.svg"; exit 5 ;;
  inv-rc2)  echo INVALIDO; echo 'nodes[0].kind: x'; exit 2 ;;
  multi-fora)   echo '<svg/>' > "$out/a.svg"; printf 'OK\n%s\n%s\n' "$out/a.svg" /etc/hosts ;;
  svg:*)    printf '%s\n' "<svg>${FAKE_RENDER#svg:}</svg>" > "$out/a.svg"; printf 'OK\n%s\n' "$out/a.svg" ;;
  fora)     printf 'OK\n/etc/hosts\n' ;;
  semcaminho) echo OK ;;
  invalido) echo INVALIDO; echo 'nodes[0].kind: Invalid option'; exit 1 ;;
  invsegredo) echo INVALIDO; echo 'json: MY_TOKEN=abc123 vazou'; exit 1 ;;
  nada)     echo NADA; exit 3 ;;
  vazio1)   exit 1 ;;
  falhou)   echo 'FALHOU TOO_MANY_ASSETS'; exit 4 ;;
  lixo)     echo 'saída fora do contrato'; exit 0 ;;
  crash)    echo 'boom' >&2; exit 7 ;;
  crashpad) # 2476 bytes de padding, depois o segredo: o corte de 2500 cai dentro dele
            for _ in $(seq 24); do printf '%099d\n' 0 | tr 0 p >&2; done
            printf '%075d\n' 0 | tr 0 p >&2
            echo "$FAKE_SECRET" >&2; exit 7 ;;
esac
EOF2
sed -i.bak -e "s#@CTL@#$ctl#" -e "s#@LOG@#$LOG#" -e "s#@ENVLOG@#$ENVLOG#" -e "s#@SEEN@#$SEEN#" -e "s#@SEENDIFF@#$SEENDIFF#" -e "s#@CALLED@#$CALLED#" -e "s#@OUTSIDE@#$tmp/outside.svg#" "$tmp/bin/bun"
echo '<svg/>' > "$tmp/outside.svg"
cat > "$tmp/bin/timeout" <<'EOF2'
#!/usr/bin/env bash
FAKE_TIMEOUT_EXPIRE=
. "@CTL@"
printf '%s\n' "$*" >> "@TLOG@"
kind=render
[ "$2" = gh ] && kind=gh
[ "$2" = bun ] && [ "$3" = install ] && kind=install
[ "$FAKE_TIMEOUT_EXPIRE" != "$kind" ] || exit 124
shift
exec "$@"
EOF2
sed -i.bak -e "s#@CTL@#$ctl#" -e "s#@TLOG@#$TLOG#" "$tmp/bin/timeout"
rm -f "$tmp/bin/"*.bak
cat > "$tmp/bin/gh" <<'EOF2'
#!/usr/bin/env bash
if [ -n "${GH_ATTACHFOO:-}" ]; then echo '      --attach-foo        outra flag'
elif [ -n "${GH_NOATTACH:-}" ]; then echo 'Usage: gh pr create [flags]'; else echo '      --attach file          Attach an image or video file'; fi
EOF2
chmod +x "$tmp/bin/bun" "$tmp/bin/timeout" "$tmp/bin/gh"
realgrep=$(command -v grep)
mkdir "$tmp/gbin"
# grep que quebra (exit 2) ao procurar foreignObject: o laço não pode tomar isso por "limpo".
printf '#!/usr/bin/env bash\ncase "$*" in *foreignObject*) exit 2 ;; esac\nexec %s "$@"\n' "$realgrep" > "$tmp/gbin/grep"
chmod +x "$tmp/gbin/grep"

export XDG_CACHE_HOME=$tmp/cache
base=$XDG_CACHE_HOME/groundfast/pr-graph
: > "$LOG"; : > "$ENVLOG"; : > "$TLOG"

git -C "$tmp" init -q -b feat/x repo
git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
printf 'x\n' > "$tmp/repo/a.txt"
# O repo do usuário traz configuração de bun e segredos: nada disso pode chegar ao bun.
printf '[install]\nregistry = "https://evil.invalid/"\n' > "$tmp/repo/bunfig.toml"
printf 'GH_TOKEN=do-repo\n' > "$tmp/repo/.env"
before=$(git -C "$tmp/repo" status --porcelain)

bad() { printf 'FAIL: %s\n' "$1" >&2; fail=1; }
# Caso que leva 2 s ou mais aparece no stderr: na CI esta suíte já rodou 30× mais lenta que local.
# O trecho entre um caso e o seguinte também conta: parte da suíte roda fora de run_ e tok_.
last=$SECONDS
slow_() {
  local g=$(($2 - last)) d=$((SECONDS - $2))
  [ "$g" -lt 2 ] || printf 'lento: trecho antes de %s (%ss)\n' "$1" "$g" >&2
  [ "$d" -lt 2 ] || printf 'lento: %s (%ss)\n' "$1" "$d" >&2
  last=$SECONDS
}
# run_ <nome> <rc esperado> <primeira linha esperada> [VAR=valor…] -- <args do script>
# FAKE_* vão para os falsos; PATH_EXTRA entra à frente do PATH; o resto, para o ambiente do script.
run_() {
  local name=$1 want_rc=$2 want=$3 got rc=0 f t0=$SECONDS; shift 3
  local envs=() fakes=()
  while [ "$1" != -- ]; do
    case "$1" in FAKE_*) fakes+=("$1") ;; *) envs+=("$1") ;; esac
    shift
  done; shift
  : > "$ctl"; for f in ${fakes[@]+"${fakes[@]}"}; do printf '%s=%q\n' "${f%%=*}" "${f#*=}"; done > "$ctl"
  local pextra=''
  for f in ${envs[@]+"${envs[@]}"}; do case "$f" in PATH_EXTRA=*) pextra=${f#PATH_EXTRA=}: ;; esac; done
  (cd "$tmp/repo" && env PATH="$pextra$tmp/bin:$PATH" GH_TOKEN=do-ambiente NPM_TOKEN=npm-do-ambiente \
    BUN_CONFIG_REGISTRY=https://evil.invalid/ ${envs[@]+"${envs[@]}"} bash "${SCRIPT_OVERRIDE:-$script}" "$@" >"$tmp/o" 2>"$tmp/e") || rc=$?
  got=$(head -n1 "$tmp/o" | sed -E 's# /[^ ]*##g')
  [ "$rc" -eq "$want_rc" ] || bad "$name — exit $rc, quer $want_rc"
  [ "$got" = "$want" ] || { printf 'FAIL: %s\n  quer: %s\n  veio: %s\n' "$name" "$want" "$got" >&2; fail=1; }
  slow_ "$name" "$t0"
}
count_() { grep -c "^$1" "$LOG" || true; }
keys_() { { ls -A "$base" 2>/dev/null || true; } | grep -E '^[0-9a-f]{16}$' | wc -l | tr -d ' '; }
errhas_() { grep -q -- "$2" "$tmp/e" || bad "$1: stderr sem '$2'"; }

run_ 'sem argumento'   2 'USO pr-graph.sh <graph.json> [<repo>]' --
run_ 'arquivo ausente' 2 'USO pr-graph.sh <graph.json> [<repo>]' -- "$tmp/nao-existe.json"

# --- pré-requisitos: um token por causa, sem chegar ao bun ---
# mini <dir> <comando que fica de fora>… — PATH só com os utilitários que o script usa.
mini() {
  local dir=$1 c p s skip; shift; mkdir -p "$dir"
  for c in bash env cat cut head tail sed rm rmdir sleep mkdir cp mv mktemp tr awk uname dirname grep cmp sort seq timeout sha256sum shasum; do
    skip=0; for s in "$@"; do [ "$s" = "$c" ] && skip=1; done
    [ "$skip" -eq 1 ] && continue
    p=$(command -v "$c" 2>/dev/null || true); if [ -n "$p" ]; then ln -sf "$p" "$dir/$c"; fi
  done
}
tok_() { # tok_ <nome> <token esperado> <PATH> [VAR=valor…]
  local name=$1 want=$2 p=$3 rc=0 t0=$SECONDS; shift 3
  : > "$ctl"
  (cd "$tmp/repo" && env PATH="$p" "$@" bash "$script" "$fx/flow.graph.json" >"$tmp/o" 2>/dev/null) || rc=$?
  [ "$(cat "$tmp/o")" = "$want" ] && [ "$rc" -eq 3 ] || bad "$name — rc=$rc out=$(cat "$tmp/o")"
  slow_ "$name" "$t0"
}
rm -f "$CALLED"
mini "$tmp/nobun"; ln -sf "$tmp/bin/gh" "$tmp/nobun/gh"
tok_ 'sem bun' 'PULADO sem-bun' "$tmp/nobun"
mini "$tmp/nogh"; ln -sf "$tmp/bin/bun" "$tmp/nogh/bun"
tok_ 'sem gh' 'PULADO sem-gh' "$tmp/nogh"
mini "$tmp/notimeout" timeout; ln -sf "$tmp/bin/bun" "$tmp/notimeout/bun"; ln -sf "$tmp/bin/gh" "$tmp/notimeout/gh"
tok_ 'sem timeout' 'PULADO sem-timeout' "$tmp/notimeout"
mini "$tmp/nohash" sha256sum shasum; ln -sf "$tmp/bin/bun" "$tmp/nohash/bun"; ln -sf "$tmp/bin/gh" "$tmp/nohash/gh"
tok_ 'sem hash' 'PULADO sem-hash' "$tmp/nohash"
# digest que roda e não devolve nada: a chave não pode ficar vazia.
mini "$tmp/baddigest" sha256sum shasum; ln -sf "$tmp/bin/bun" "$tmp/baddigest/bun"; ln -sf "$tmp/bin/gh" "$tmp/baddigest/gh"
printf '#!/usr/bin/env bash\ncat >/dev/null\n' > "$tmp/baddigest/sha256sum"; chmod +x "$tmp/baddigest/sha256sum"
tok_ 'digest quebrado' 'PULADO sem-hash' "$tmp/baddigest"
tok_ 'sem cache' 'PULADO sem-cache' "$tmp/bin:$PATH" XDG_CACHE_HOME= HOME=
: > "$tmp/arquivo-comum"
tok_ 'cache é arquivo comum' 'PULADO sem-cache' "$tmp/bin:$PATH" XDG_CACHE_HOME="$tmp/arquivo-comum"
run_ 'gh sem --attach' 3 'PULADO gh-sem-attach' GH_NOATTACH=1 -- "$fx/flow.graph.json"
run_ 'gh só com --attach-foo' 3 'PULADO gh-sem-attach' GH_ATTACHFOO=1 -- "$fx/flow.graph.json"
run_ 'gh sem resposta' 3 'PULADO gh-timeout' FAKE_TIMEOUT_EXPIRE=gh -- "$fx/flow.graph.json"
rm -rf "$tmp/treesemredact"; cp -R "$tree" "$tmp/treesemredact"; : > "$ctl"; rm "$tmp/treesemredact/scripts/redact.sh"
rc=0; (cd "$tmp/repo" && env PATH="$tmp/bin:$PATH" bash "$tmp/treesemredact/skills/pr/scripts/pr-graph.sh" "$fx/flow.graph.json" >"$tmp/o" 2>/dev/null) || rc=$?
[ "$(cat "$tmp/o")" = 'PULADO sem-redact' ] && [ "$rc" -eq 3 ] || bad "sem redact — rc=$rc out=$(cat "$tmp/o")"
for f in render.ts package.json bun.lock; do
  rm -rf "$tmp/treeincompleta"; cp -R "$tree" "$tmp/treeincompleta"; : > "$ctl"
  rm "$tmp/treeincompleta/skills/pr/scripts/pr-graph/$f"
  rc=0; (cd "$tmp/repo" && env PATH="$tmp/bin:$PATH" bash "$tmp/treeincompleta/skills/pr/scripts/pr-graph.sh" "$fx/flow.graph.json" >"$tmp/o" 2>"$tmp/e") || rc=$?
  [ "$(cat "$tmp/o")" = 'PULADO plugin-incompleto' ] && [ "$rc" -eq 3 ] || bad "plugin incompleto sem $f — rc=$rc out=$(cat "$tmp/o")"
  errhas_ "plugin incompleto sem $f" "$f"
done
[ ! -e "$CALLED" ] || bad 'um pré-requisito faltando não podia chegar ao bun'

# Só shasum (sem sha256sum): o diagrama sai do mesmo jeito.
mini "$tmp/soshasum" sha256sum; ln -sf "$tmp/bin/bun" "$tmp/soshasum/bun"; ln -sf "$tmp/bin/gh" "$tmp/soshasum/gh"
if [ -x "$tmp/soshasum/shasum" ]; then
  : > "$ctl"; rc=0
  (cd "$tmp/repo" && env PATH="$tmp/soshasum" XDG_CACHE_HOME="$tmp/cache-shasum" bash "$script" "$fx/flow.graph.json" >"$tmp/o" 2>"$tmp/e") || rc=$?
  grep -Eq '^OK /[^ ]+\.svg$' "$tmp/o" && [ "$rc" -eq 0 ] || bad "só shasum — rc=$rc out=$(cat "$tmp/o")"
else
  bad 'premissa: shasum ausente no ambiente'
fi
rm -f "$CALLED"; : > "$ENVLOG"; : > "$LOG"

# --- install: sem rede × falhou, prazo, cache ---
run_ 'install sem rede' 3 'PULADO sem-rede' FAKE_INSTALL_RC=1 'FAKE_INSTALL_MSG=error: ENOTFOUND registry.invalid' -- "$fx/flow.graph.json"
run_ 'install estoura o prazo' 3 'PULADO sem-rede' FAKE_TIMEOUT_EXPIRE=install -- "$fx/flow.graph.json"
run_ 'install falhou' 3 'PULADO install-falhou' FAKE_INSTALL_RC=1 'FAKE_INSTALL_MSG=error: lockfile had changes, but lockfile is frozen' -- "$fx/flow.graph.json"
errhas_ 'install falhou' 'lockfile is frozen'
# Cada mensagem de rede dá sem-rede (inclui caixa diferente: pina o -i); 503 do registry é install-falhou.
for m in 'error: unable to connect to registry' 'error: ENOTFOUND registry.invalid' 'error: ECONNREFUSED 1.2.3.4:443' \
  'error: ECONNRESET' 'error: EAI_AGAIN registry.invalid' 'error: network is unreachable' 'error: request timed out' \
  'error: ETIMEDOUT' 'error: ConnectionRefused' 'error: ConnectionClosed' 'error: FailedToOpenSocket' 'error: econnrefused (minúscula)'; do
  run_ "install sem rede: $m" 3 'PULADO sem-rede' FAKE_INSTALL_RC=1 "FAKE_INSTALL_MSG=$m" -- "$fx/flow.graph.json"
done
run_ 'install com 503' 3 'PULADO install-falhou' FAKE_INSTALL_RC=1 'FAKE_INSTALL_MSG=error: GET https://registry.invalid/pacote - 503' -- "$fx/flow.graph.json"
# O log do install é redigido inteiro e só então cortado: segredo cruzando o corte de 2000 bytes do fim não vaza.
secret="ghp_$(printf '%s' 0123456789abcdefghijklmnopqrstuvwxyz)"
run_ 'segredo cruzando o corte do log do install' 3 'PULADO install-falhou' FAKE_INSTALL_RC=1 FAKE_INSTALL_PADSECRET=1 "FAKE_SECRET=$secret" -- "$fx/flow.graph.json"
if grep -q 'cdefghijklmnopqrstuvwxyz' "$tmp/e"; then bad 'pedaço do segredo apareceu no stderr do install (corte antes da redação)'; fi
errhas_ 'stderr do install falho' 'bun install saiu 1'
[ "$(count_ render)" -eq 0 ] || bad 'install falho não podia chegar ao render'
[ -z "$(ls -A "$base")" ] || bad 'install falho deixou sobra no cache'
: > "$LOG"
run_ 'install de novo após falha' 0 'OK' -- "$fx/flow.graph.json"
[ "$(count_ install)" -eq 1 ] || bad 'sem novo install após a falha'
# umask 077: a árvore do cache não tem bits de grupo nem de outros.
firstkey=$(ls -A "$base" | grep -E '^[0-9a-f]{16}$' | head -n1)
for d in "$base" "$base/$firstkey"; do
  [ "$(ls -ld "$d" | cut -c5-10)" = '------' ] || bad "cache aberto a grupo/outros: $(ls -ld "$d" | cut -c1-10) $d"
done
[ -z "$(find "$base" -name .install.log | head -n1)" ] || bad '.install.log sobrou no cache'
grep -Eq "^render pwd=.* args=--no-install $base/[0-9a-f]{16}/render.ts " "$LOG" || bad 'render sem --no-install ou fora do render.ts do cache'

# install interrompido (cache com node_modules e sem o marcador `.ok`) não é reaproveitado.
rm -f "$base"/*/.ok
: > "$LOG"
run_ 'cache sem marcador' 0 'OK' -- "$fx/flow.graph.json"
[ "$(count_ install)" -eq 1 ] || bad 'cache sem .ok foi reaproveitado'

# cache reaproveitado quando nada muda; nenhum temporário sobra.
: > "$LOG"
run_ 'OK com cache' 0 'OK' -- "$fx/flow.graph.json"
[ "$(count_ install)" -eq 0 ] || bad 'cache igual não podia reinstalar'
[ -z "$({ ls -A "$base" | grep '^\.tmp'; } || true)" ] || bad 'temporário .tmp.* sobrou no cache'

# mudar bun.lock, render.ts ou package.json troca a chave e reinstala; prazos do install e do render.
k0=$(keys_)
for f in bun.lock render.ts package.json; do
  printf '\n// mudou %s\n' "$f" >> "$pg/$f"
  : > "$LOG"; : > "$TLOG"
  run_ "mudou $f" 0 'OK' -- "$fx/flow.graph.json"
  [ "$(count_ install)" -eq 1 ] || bad "$f novo precisa de novo install"
  [ "$(keys_)" -gt "$k0" ] || bad "$f novo devia cair em outro diretório de cache"
  k0=$(keys_)
done
grep -q -- '--frozen-lockfile' "$LOG" || bad 'install sem --frozen-lockfile'
grep -q '^120 bun install --frozen-lockfile' "$TLOG" || bad 'install sem prazo de 120s'
grep -Eq '^60 bun --no-install /[^ ]+/render.ts ' "$TLOG" || bad 'render sem prazo de 60s'
grep -q '^20 gh pr create --help' "$TLOG" || bad 'gh --help sem prazo de 20s'

# corrida: outra sessão publicou a mesma chave durante o install. Vale a que chegou antes;
# o temporário desta some, sem aninhar dentro do cache dela.
printf '\n// corrida\n' >> "$pg/bun.lock"
rkey=$(cat "$pg/package.json" "$pg/bun.lock" "$pg/render.ts" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)
: > "$LOG"
run_ 'corrida no cache' 0 'OK' "FAKE_RACE_DIR=$base/$rkey" -- "$fx/flow.graph.json"
[ "$(count_ install)" -eq 1 ] || bad 'corrida: esperava 1 install'
[ -z "$(find "$base" -name '.tmp.*' | head -n1)" ] || bad 'corrida: temporário sobrou (ou aninhado no cache vencedor)'
[ -z "$(find "$base" -name '.lock.*' | head -n1)" ] || bad 'corrida: lock sobrou no cache'

# corrida TOCTOU (#218): outra sessão publica entre o teste de `.ok` e o `rm -rf "$cache"`.
# O wrapper `rm` tenta adquirir o lock da chave ao apagar a sobra incompleta: se conseguir,
# a janela TOCTOU está aberta (publica o cache vencedor logo antes do `rm` real apagá-lo).
printf '\n// toctou-rm\n' >> "$pg/bun.lock"
tkey=$(cat "$pg/package.json" "$pg/bun.lock" "$pg/render.ts" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)
mkdir -p "$base/$tkey/node_modules"
realrm=$(command -v rm)
mkdir -p "$tmp/toctou-bin"
cat > "$tmp/toctou-bin/rm" <<EOF2
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "$base/$tkey" ]; then
    if (umask 077; mkdir "$base/.lock.$tkey" 2>/dev/null); then
      : > "$base/$tkey/.ok"
      printf 'winner\n' > "$base/$tkey/winner.txt"
      rmdir "$base/.lock.$tkey" 2>/dev/null || true
      echo window-open >> "$tmp/toctou.log"
    else
      echo locked >> "$tmp/toctou.log"
    fi
    break
  fi
done
exec "$realrm" "\$@"
EOF2
chmod +x "$tmp/toctou-bin/rm"
: > "$tmp/toctou.log"
run_ 'corrida TOCTOU no rm' 0 'OK' "PATH_EXTRA=$tmp/toctou-bin" -- "$fx/flow.graph.json"
grep -qx locked "$tmp/toctou.log" || bad "TOCTOU no rm: rm rodou fora do lock (log: $(tr '\n' ' ' < "$tmp/toctou.log"))"
! grep -qx window-open "$tmp/toctou.log" || bad 'TOCTOU no rm: outra sessão conseguiu publicar entre o teste e o rm'
[ -z "$(find "$base" -name '.lock.*' | head -n1)" ] || bad 'TOCTOU no rm: lock sobrou após publicação'

# corrida com holder do lock (#218): outra sessão segura o lock, publica o cache válido e solta;
# esta sessão espera, revalida `.ok` dentro do lock e preserva o cache vencedor sem chamar rm.
printf '\n// toctou-holder\n' >> "$pg/bun.lock"
wkey=$(cat "$pg/package.json" "$pg/bun.lock" "$pg/render.ts" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)
(umask 077; mkdir -p "$base/.lock.$wkey")
(
  sleep 0.2
  mkdir -p "$base/$wkey/node_modules"
  cp "$pg/package.json" "$pg/bun.lock" "$pg/render.ts" "$base/$wkey/"
  printf 'winner\n' > "$base/$wkey/winner.txt"
  : > "$base/$wkey/.ok"
  rmdir "$base/.lock.$wkey"
) &
holder_pid=$!
run_ 'corrida com holder do lock' 0 'OK' -- "$fx/flow.graph.json"
wait "$holder_pid"
[ -f "$base/$wkey/winner.txt" ] || bad 'holder do lock: cache vencedor foi sobrescrito ou apagado'
[ -z "$(find "$base" -name '.tmp.*' -o -name '.lock.*' | head -n1)" ] || bad 'holder do lock: sobra .tmp ou .lock no cache'

# lock travado falha fechado em PULADO sem-cache e limpa o staging (sleep no-op para ser instantâneo).
printf '\n// toctou-stuck\n' >> "$pg/bun.lock"
skey=$(cat "$pg/package.json" "$pg/bun.lock" "$pg/render.ts" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)
(umask 077; mkdir -p "$base/.lock.$skey")
mkdir -p "$tmp/fastsleep-bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/fastsleep-bin/sleep"
chmod +x "$tmp/fastsleep-bin/sleep"
run_ 'lock travado falha fechado' 3 'PULADO sem-cache' "PATH_EXTRA=$tmp/fastsleep-bin" -- "$fx/flow.graph.json"
[ -z "$(find "$base" -name '.tmp.*' | head -n1)" ] || bad 'lock travado: staging .tmp sobrou no cache'
rmdir "$base/.lock.$skey"

# install que escreve no stdout não vira linha de saída: o token continua `OK` e sozinho.
printf '\n// ruído\n' >> "$pg/bun.lock"
run_ 'install com ruído no stdout' 0 'OK' FAKE_INSTALL_NOISE=1 -- "$fx/flow.graph.json"
grep -Eq '^OK /[^ ]+\.svg$' "$tmp/o" && [ "$(wc -l < "$tmp/o" | tr -d ' ')" -eq 1 ] || bad 'ruído do install vazou para o stdout'

# cache no caminho padrão (sem XDG_CACHE_HOME): $HOME/.cache/groundfast/pr-graph/<chave>/.ok
mkdir "$tmp/home"
run_ 'cache padrão em $HOME/.cache' 0 'OK' XDG_CACHE_HOME= "HOME=$tmp/home" -- "$fx/flow.graph.json"
ls "$tmp/home/.cache/groundfast/pr-graph"/*/.ok >/dev/null 2>&1 || bad 'sem .ok em $HOME/.cache/groundfast/pr-graph/*/'

# --- isolamento: install e render rodam fora do repo e sem o ambiente do usuário ---
# O ambiente do script tem GH_TOKEN, NPM_TOKEN e BUN_CONFIG_REGISTRY; o repo tem bunfig.toml e .env.
: > "$LOG"; : > "$ENVLOG"
printf '\n// isolamento\n' >> "$pg/bun.lock"
run_ 'OK isolado (com install)' 0 'OK' -- "$fx/flow.graph.json"
run_ 'OK isolado (só render)' 0 'OK' -- "$fx/flow.graph.json"
grep -q '^install|' "$ENVLOG" && grep -q '^render|' "$ENVLOG" || bad 'isolamento: faltou chamada de install ou de render para conferir'
if grep -E '^(install|render)\|'"$tmp/repo"'\|' "$ENVLOG" >/dev/null; then bad 'bun rodou com cwd no repo do usuário'; fi
while IFS='|' read -r kind dir names; do
  case "$kind" in
    install) case "$dir" in "$base"/.tmp.*) ;; *) bad "install fora do staging do cache: $dir" ;; esac ;;
    render)  case "$dir" in "$base"/.tmp.*|"$tmp/home"/*) bad "render dentro do staging: $dir" ;; "$base"/*) ;; *) bad "render fora do cache: $dir" ;; esac ;;
  esac
 for v in PATH HOME TMPDIR; do
    case " $names " in *" $v "*) ;; *) bad "$kind sem $v no ambiente: $names" ;; esac
  done
  extra=$(printf '%s' "$names" | tr ' ' '\n' | grep -vxE 'PATH|HOME|TMPDIR|PWD|SHLVL|_|OLDPWD' | grep -v '^$' || true)
  [ -z "$extra" ] || bad "$kind recebeu variáveis do ambiente do usuário: $(printf '%s' "$extra" | tr '\n' ' ')"
done < "$ENVLOG"
if grep -q 'token=\[[^]]' "$LOG"; then bad 'GH_TOKEN do ambiente chegou ao bun'; fi

# --- render: um token por causa ---
run_ 'INVALIDO'  1 'INVALIDO' FAKE_RENDER=invalido -- "$fx/invalid.graph.json"
grep -q '^nodes\[0\]\.kind:' "$tmp/o" || bad 'INVALIDO sem a linha de issue'
run_ 'INVALIDO redigido' 1 'INVALIDO' FAKE_RENDER=invsegredo -- "$fx/invalid.graph.json"
if grep -q 'abc123' "$tmp/o"; then bad 'saída do render saiu sem redação'; fi
run_ 'NADA'       3 'PULADO nada-a-desenhar' FAKE_RENDER=nada -- "$fx/nada.graph.json"
run_ 'render estoura o prazo' 3 'PULADO render-timeout' FAKE_TIMEOUT_EXPIRE=render -- "$fx/flow.graph.json"
run_ 'FALHOU do render'  3 'PULADO render-falhou' FAKE_RENDER=falhou -- "$fx/flow.graph.json"
errhas_ 'FALHOU do render' 'TOO_MANY_ASSETS'
run_ 'render cai'        3 'PULADO render-crash' FAKE_RENDER=crash -- "$fx/flow.graph.json"
errhas_ 'render cai' 'boom'
run_ 'exit 1 sem stdout' 3 'PULADO render-crash' FAKE_RENDER=vazio1 -- "$fx/flow.graph.json"
run_ 'saída fora do contrato' 3 'PULADO render-crash' FAKE_RENDER=lixo -- "$fx/flow.graph.json"
run_ 'OK sem caminho'    3 'PULADO render-crash' FAKE_RENDER=semcaminho -- "$fx/flow.graph.json"
run_ 'SVG fora do diretório' 3 'PULADO render-crash' FAKE_RENDER=fora -- "$fx/flow.graph.json"

# stderr: redige ANTES de cortar. O segredo falso (montado em runtime) começa no byte 2492 de 2500.
secret="ghp_$(printf '%s' 0123456789abcdefghijklmnopqrstuvwxyz)"
run_ 'segredo cruzando o corte do stderr' 3 'PULADO render-crash' FAKE_RENDER=crashpad "FAKE_SECRET=$secret" -- "$fx/flow.graph.json"
[ "$(wc -c < "$tmp/e" | tr -d ' ')" -ge 2400 ] || bad 'stderr do crash sumiu'
if grep -q 'ghp_0123' "$tmp/e"; then bad 'pedaço do segredo apareceu no stderr (corte antes da redação)'; fi

# --- SVG que o agente vai anexar a um PR ---
# Cada payload tem de cair em svg-suspeito; o diagnóstico (SVG e trecho) vai ao stderr.
payloads=(
  '<script>x</script>'
  '<SCRIPT>x</SCRIPT>'
  '<foreignObject/>'
  '<a href="javascript:x"/>'
  "<a href='//x.invalid'/>"
  '<a href="https://x.invalid/"/>'
  '<use xlink:href="http://x.invalid/a.svg"/>'
  '<g onload="x"/>'
  '<G ONLOAD="x"/>'
  '<style>@import url(https://x.invalid)</style>'
  '<style>@import "https://x.invalid/a.css";</style>'
  '<rect fill="url(https://x.invalid#a)"/>'
  '<g onload ="x"/>'
  '<g a="1"onload="x"/>'
  '<rect fill="url(//x.invalid)"/>'
  $'<g\nonload="x"/>'
  $'<g\ronload="x"/>'
)
for p in "${payloads[@]}"; do
  run_ "SVG suspeito: $p" 3 'PULADO svg-suspeito' "FAKE_RENDER=svg:$p" -- "$fx/flow.graph.json"
done
errhas_ 'diagnóstico do SVG suspeito' 'svg suspeito'
# Texto de label e referência interna não são ataque.
for p in '<text>retries once = default</text>' '<text>only =</text>' '<use href="#a"/>' '<rect fill="url(#a)"/>'; do
  run_ "SVG limpo: $p" 0 'OK' "FAKE_RENDER=svg:$p" -- "$fx/flow.graph.json"
done
# O primeiro SVG limpo não absolve o segundo; o formato do OK é um caminho .svg por SVG.
run_ 'dois SVGs limpos' 0 'OK' FAKE_RENDER=multi -- "$fx/flow.graph.json"
grep -Eq '^OK (/[^ ]+\.svg)( /[^ ]+\.svg)*$' "$tmp/o" && [ "$(awk '{print NF}' "$tmp/o")" -eq 3 ] || bad "formato do OK com 2 SVGs: $(cat "$tmp/o")"
run_ 'script só no 1º SVG' 3 'PULADO svg-suspeito' FAKE_RENDER=multi-script-first -- "$fx/flow.graph.json"
run_ '.svg existente fora do diretório' 3 'PULADO render-crash' FAKE_RENDER=fora-existe -- "$fx/flow.graph.json"
run_ 'OK com exit 5' 3 'PULADO render-crash' FAKE_RENDER=ok-rc5 -- "$fx/flow.graph.json"
run_ 'INVALIDO com exit 2' 3 'PULADO render-crash' FAKE_RENDER=inv-rc2 -- "$fx/flow.graph.json"
run_ '2º SVG com script' 3 'PULADO svg-suspeito' FAKE_RENDER=multi-script -- "$fx/flow.graph.json"
run_ '2º caminho fora do diretório' 3 'PULADO render-crash' FAKE_RENDER=multi-fora -- "$fx/flow.graph.json"
# codigo.md: a 2ª linha do OK é `CODIGO <out>/codigo.md`; sem md não há linha; md com script cai em svg-suspeito.
run_ 'OK com codigo.md' 0 'OK' 'FAKE_MD=### Código por componente' -- "$fx/flow.graph.json"
[ "$(sed -n 2p "$tmp/o" | sed -E 's#^CODIGO /.*/codigo\.md$#CODIGO#')" = CODIGO ] || bad "OK com codigo.md: sem a linha CODIGO: $(cat "$tmp/o")"
[ "$(wc -l < "$tmp/o" | tr -d ' ')" -eq 2 ] || bad "OK com codigo.md: esperava 2 linhas: $(cat "$tmp/o")"
[ -f "$(sed -n 2p "$tmp/o" | sed 's/^CODIGO //')" ] || bad 'OK com codigo.md: o md da linha CODIGO não existe'
run_ 'OK sem codigo.md' 0 'OK' FAKE_RENDER=ok -- "$fx/flow.graph.json"
! grep -q '^CODIGO' "$tmp/o" || bad "OK sem codigo.md imprimiu CODIGO: $(cat "$tmp/o")"
# md suspeito fora de cerca: o md sai, o OK e os SVGs ficam. Dentro de cerca é texto literal.
second_() { sed -n 2p "$tmp/o" | sed -E 's# /[^ ]*##g'; }
svg_() { sed -n 1p "$tmp/o" | cut -d' ' -f2; }
for md in '<script>x</script>' '[x](javascript:alert(1))' $'```diff\n+<b>' $'x\n```diff\n+<script>x</script>\n```\n<script>y</script>'; do
  run_ "md suspeito: $md" 0 'OK' "FAKE_MD=$md" -- "$fx/flow.graph.json"
  [ "$(second_)" = 'SEMCODIGO codigo-suspeito' ] || bad "md suspeito '$md': 2ª linha '$(second_)'"
  [ -f "$(svg_)" ] || bad "md suspeito '$md': SVG sumiu"
  [ ! -e "$(dirname "$(svg_)")/codigo.md" ] || bad "md suspeito '$md': o codigo.md ficou"
done
md_ok=$'x\n```diff\n+<script>x</script>\n```\n````\n+javascript:y\n````'
run_ 'script dentro de cerca' 0 'OK' "FAKE_MD=$md_ok" -- "$fx/flow.graph.json"
[ "$(second_)" = CODIGO ] || bad "script dentro de cerca: 2ª linha '$(second_)'"
run_ 'SEMCODIGO do render passa' 0 'OK' FAKE_SEM=host-nao-github -- "$fx/flow.graph.json"
[ "$(second_)" = 'SEMCODIGO host-nao-github' ] && [ "$(wc -l < "$tmp/o" | tr -d ' ')" -eq 2 ] || bad "SEMCODIGO do render: $(cat "$tmp/o")"

# --- <repo>: o diff base..head de um repo git de verdade entra redigido no 3º argumento do render ---
export GIT_CONFIG_GLOBAL=/dev/null
drepo=$tmp/drepo
git init -q -b main "$drepo"
printf 'um\n' > "$drepo/a.txt"; git -C "$drepo" add a.txt; git -C "$drepo" -c user.name=t -c user.email=t@t commit -q -m um
dbase=$(git -C "$drepo" rev-parse HEAD)
printf 'um\n%s\n' "$secret" > "$drepo/a.txt"; git -C "$drepo" -c user.name=t -c user.email=t@t commit -qam dois
dhead=$(git -C "$drepo" rev-parse HEAD)
sed -e "s/1111111/$dbase/" -e "s/2222222/$dhead/" "$fx/flow.graph.json" > "$tmp/dgraph.json"
renderargs_() { grep '^render' "$LOG" | tail -n1 | sed 's/.* args=//' | wc -w | tr -d ' '; }
: > "$LOG"
run_ 'sem repo' 0 'OK' -- "$fx/flow.graph.json"
[ "$(renderargs_)" -eq 4 ] || bad "sem repo: o render devia receber 2 caminhos: $(tail -n1 "$LOG")"
! grep -q '^SEMDIFF' "$tmp/o" || bad "sem repo: SEMDIFF sem repo"
: > "$LOG"; rm -f "$SEEN" "$SEENDIFF"
run_ 'com repo' 0 'OK' "FAKE_SHAS=$dbase $dhead" -- "$tmp/dgraph.json" "$drepo"
[ "$(renderargs_)" -eq 5 ] || bad "com repo: o render devia receber o diff: $(grep '^render' "$LOG" | tail -n1)"
grep -q '^+ghp_\[REDACTED\]$' "$SEENDIFF" || bad "com repo: o diff do render não tem o segredo redigido"
! grep -q "$secret" "$SEENDIFF" || bad 'com repo: o segredo chegou ao render dentro do diff'
! grep -q '^SEMDIFF' "$tmp/o" || bad "com repo: SEMDIFF inesperado: $(cat "$tmp/o")"
mkdir "$tmp/naogit"
run_ 'repo que não é git' 0 'OK' "FAKE_SHAS=$dbase $dhead" 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$tmp/naogit"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF git-falhou' ] || bad "repo que não é git: $(cat "$tmp/o")"
run_ 'repo inexistente' 0 'OK' "FAKE_SHAS=$dbase $dhead" 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$tmp/nao-existe"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF git-falhou' ] || bad "repo inexistente: $(cat "$tmp/o")"
run_ 'sha fora do repo' 0 'OK' 'FAKE_SHAS=deadbeef1 deadbeef2' 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$drepo"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF sha-ausente' ] || bad "sha fora do repo: $(cat "$tmp/o")"
run_ 'sha que não é hex' 0 'OK' 'FAKE_SHAS=--output=x $(id)' 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$drepo"
! grep -q '^SEMDIFF' "$tmp/o" || bad "sha que não é hex: devia ir sem diff nem token: $(cat "$tmp/o")"
[ ! -e "$tmp/repo/x" ] && [ ! -e "$drepo/x" ] || bad 'sha que não é hex chegou ao argv do git'
# Diff de mais de 20 MB: não vai ao redact nem ao render.
grepo=$tmp/grepo
git init -q -b main "$grepo"
: > "$grepo/a"; git -C "$grepo" add a; git -C "$grepo" -c user.name=t -c user.email=t@t commit -q -m um
gbase=$(git -C "$grepo" rev-parse HEAD)
head -c 21000000 /dev/zero | tr '\0' x > "$grepo/a"; git -C "$grepo" -c user.name=t -c user.email=t@t commit -qam dois
ghead=$(git -C "$grepo" rev-parse HEAD)
: > "$LOG"
run_ 'diff grande' 0 'OK' "FAKE_SHAS=$gbase $ghead" 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$grepo"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF diff-grande' ] || bad "diff grande: $(tail -n1 "$tmp/o")"
[ "$(renderargs_)" -eq 4 ] || bad "diff grande: o render não devia receber o diff"
rm -rf "$grepo"
# O sha existir no clone não basta: commit de stash não é o HEAD nem ancestral dele, e a base tem de ser
# ancestral do head. Nos dois casos o render não recebe diff.
printf 'sujo\n' > "$drepo/untracked.txt"
git -C "$drepo" -c user.name=t -c user.email=t@t stash push -u -q
stashsha=$(git -C "$drepo" rev-parse refs/stash)
ladosha=$(git -C "$drepo" -c user.name=t -c user.email=t@t commit-tree "$dbase^{tree}" -p "$dbase" -m lado)
: > "$LOG"
run_ 'head é commit de stash' 0 'OK' "FAKE_SHAS=$dbase $stashsha" 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$drepo"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF sha-fora-do-pr' ] || bad "head de stash: $(tail -n1 "$tmp/o")"
[ "$(renderargs_)" -eq 4 ] || bad 'head de stash: o render recebeu diff'
: > "$LOG"
run_ 'base fora da história do head' 0 'OK' "FAKE_SHAS=$ladosha $dhead" 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$drepo"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF sha-fora-do-pr' ] || bad "base não ancestral: $(tail -n1 "$tmp/o")"
[ "$(renderargs_)" -eq 4 ] || bad 'base não ancestral: o render recebeu diff'
# SEMDIFF só acompanha um CODIGO: sem md (SEMCODIGO do render, md suspeito) a linha não sai.
run_ 'SEMDIFF sem codigo.md (SEMCODIGO)' 0 'OK' "FAKE_SHAS=$dbase $dhead" FAKE_SEM=host-nao-github -- "$tmp/dgraph.json" "$tmp/naogit"
! grep -q '^SEMDIFF' "$tmp/o" || bad "SEMDIFF com SEMCODIGO: $(cat "$tmp/o")"
run_ 'SEMDIFF sem codigo.md (md suspeito)' 0 'OK' "FAKE_SHAS=$dbase $dhead" 'FAKE_MD=<script>x</script>' -- "$tmp/dgraph.json" "$tmp/naogit"
! grep -q '^SEMDIFF' "$tmp/o" || bad "SEMDIFF com md suspeito: $(cat "$tmp/o")"
# redact que falha só sobre o diff: token próprio, não git-falhou.
rm -rf "$tmp/treediffredact"; cp -R "$tree" "$tmp/treediffredact"
{ cat "$tree/scripts/redact.sh"
  echo 'eval "orig_$(declare -f redact)"'
  echo 'redact() { local in; in=$(cat); case $in in *"diff --git"*) echo x >&2; return 1 ;; esac; printf "%s\n" "$in" | orig_redact; }'
} > "$tmp/treediffredact/scripts/redact.sh"
SCRIPT_OVERRIDE=$tmp/treediffredact/skills/pr/scripts/pr-graph.sh run_ 'redact falha no diff' 0 'OK' "FAKE_SHAS=$dbase $dhead" 'FAKE_MD=### Código por componente' -- "$tmp/dgraph.json" "$drepo"
[ "$(tail -n1 "$tmp/o")" = 'SEMDIFF redacao-falhou' ] || bad "redact do diff: $(cat "$tmp/o")"
unset GIT_CONFIG_GLOBAL
# grep que quebra não é "limpo".
run_ 'grep quebrado' 3 'PULADO render-falhou' PATH_EXTRA="$tmp/gbin" 'FAKE_RENDER=svg:<foreignObject/>' -- "$fx/flow.graph.json"

# --- sobras em $TMPDIR: nada depois de um PULADO/INVALIDO; só o diretório dos SVGs depois de OK ---
mkdir "$tmp/tt"
tmpclean_() { # tmpclean_ <nome> <rc> <linha> [FAKE_RENDER=…]
  local n=$1 r=$2 l=$3; shift 3; rm -rf "$tmp/tt"; mkdir "$tmp/tt"
  run_ "$n" "$r" "$l" "TMPDIR=$tmp/tt" "$@" -- "${tc_graph:-$fx/flow.graph.json}"
  [ -z "$(ls -A "$tmp/tt")" ] || bad "$n deixou sobra em TMPDIR: $(ls -A "$tmp/tt")"
}
tmpclean_ 'sobra após INVALIDO' 1 INVALIDO FAKE_RENDER=invalido
tmpclean_ 'sobra após NADA' 3 'PULADO nada-a-desenhar' FAKE_RENDER=nada
tmpclean_ 'sobra após crash' 3 'PULADO render-crash' FAKE_RENDER=crash
tmpclean_ 'sobra após svg suspeito' 3 'PULADO svg-suspeito' 'FAKE_RENDER=svg:<script/>'
rm -rf "$tmp/tt"; mkdir "$tmp/tt"
run_ 'OK em TMPDIR próprio' 0 'OK' "TMPDIR=$tmp/tt" -- "$fx/flow.graph.json"
[ "$(ls -A "$tmp/tt" | wc -l | tr -d ' ')" -eq 1 ] || bad "após OK devia sobrar só o diretório dos SVGs: $(ls -A "$tmp/tt")"
[ -z "$(find "$tmp/tt" -name '.stderr')" ] || bad 'OK deixou .stderr junto dos SVGs'
# TMPDIR com barra final (o padrão do macOS): o caminho que o render imprime tem de casar com o diretório.
rm -rf "$tmp/tt"; mkdir "$tmp/tt"
run_ 'TMPDIR com barra final' 0 'OK' "TMPDIR=$tmp/tt/" -- "$fx/flow.graph.json"
mkdir "$tmp/t t"
run_ 'TMPDIR com espaço' 3 'PULADO tmpdir-com-espaco' "TMPDIR=$tmp/t t" -- "$fx/flow.graph.json"
[ -z "$(ls -A "$tmp/t t")" ] || bad 'tmpdir com espaço deixou sobra'

# SVG sai fora do repo.
run_ 'OK' 0 'OK' -- "$fx/flow.graph.json"
svg=$(sed -E 's/^OK //' "$tmp/o")
case "$svg" in "$tmp/repo"/*) bad 'SVG dentro do repo do usuário' ;; esac
[ -f "$svg" ] || bad "SVG anunciado não existe: $svg"

# --- redação: qualquer byte alterado impede o diagrama ---
. "$root/scripts/redact.sh"
# segredo no documento
key="ghp_$(printf '%s' 0123456789abcdefghijklmnopqrstuvwxyz)"
sed "s/Envio em lote pelo worker/Envio $key em lote/" "$fx/flow.graph.json" > "$tmp/segredo.json"
: > "$LOG"
run_ 'documento com segredo' 3 'PULADO redacao-alterou-grafo' -- "$tmp/segredo.json"
# o stderr cita a linha alterada JÁ REDIGIDA, nunca o valor original
errhas_ 'redação alterou: stderr' 'REDACTED'
grep -Eq '^[0-9]+: .*REDACTED' "$tmp/e" || bad 'stderr da redação sem o formato "<linha>: <linha redigida>"'
if grep -q 'ghp_0123' "$tmp/e"; then bad 'stderr da redação trouxe o segredo original'; fi
# aspa engolida: JSON quebrado
jq '.nodes[0].label = "MY_TOKEN=abc123"' "$fx/flow.graph.json" > "$tmp/quebra.json"
if redact < "$tmp/quebra.json" | jq empty >/dev/null 2>&1; then bad 'premissa: a redação devia quebrar o JSON de quebra.json'; fi
run_ 'redação quebra o JSON' 3 'PULADO redacao-alterou-grafo' -- "$tmp/quebra.json"
errhas_ 'redação quebrou: stderr' 'MY_TOKEN=\[REDACTED\]'
if grep -q 'abc123' "$tmp/e"; then bad 'stderr da redação trouxe o valor original (abc123)'; fi
# JSON minificado: o valor engole até o próximo espaço e o resultado segue válido, sem o nó b
printf '%s\n' '{"a":"X_API_KEY=abc","b":"c d"}' > "$tmp/engole.json"
jq empty < "$tmp/engole.json" || bad 'premissa: engole.json devia ser JSON válido'
redact < "$tmp/engole.json" | jq empty >/dev/null 2>&1 || bad 'premissa: a redação devia manter engole.json válido'
if cmp -s "$tmp/engole.json" <(redact < "$tmp/engole.json"); then bad 'premissa: a redação devia alterar engole.json'; fi
run_ 'redação engole nó e o JSON segue válido' 3 'PULADO redacao-alterou-grafo' -- "$tmp/engole.json"
[ "$(count_ render)" -eq 0 ] || bad 'documento alterado pela redação chegou ao render'
# redact que sai com erro
rm -rf "$tmp/treeredactruim"; cp -R "$tree" "$tmp/treeredactruim"
printf 'redact() { cat >/dev/null; echo "redact quebrou: motivo-x" >&2; return 1; }\n' > "$tmp/treeredactruim/scripts/redact.sh"
ruim=$tmp/treeredactruim/skills/pr/scripts/pr-graph.sh
SCRIPT_OVERRIDE=$ruim run_ 'redact com erro' 3 'PULADO redacao-falhou' -- "$fx/flow.graph.json"
errhas_ 'redact com erro: stderr' 'o redact saiu com erro'
if grep -q 'motivo-x' "$tmp/e"; then bad 'stderr cru de um redact quebrado chegou ao stderr'; fi
# nenhuma sobra em TMPDIR depois dessas duas recusas
tc_graph=$tmp/segredo.json tmpclean_ 'sobra após redacao-alterou-grafo' 3 'PULADO redacao-alterou-grafo'
SCRIPT_OVERRIDE=$ruim tmpclean_ 'sobra após redacao-falhou' 3 'PULADO redacao-falhou'
# documento que a redação não toca passa, mesmo com linha longa (corte padrão de 200 colunas)
jq '.summary = ("x" * 900)' "$fx/flow.graph.json" > "$tmp/longo.json"
run_ 'linha longa' 0 'OK' -- "$tmp/longo.json"
cmp -s "$tmp/longo.json" "$SEEN" || bad 'o render recebeu bytes diferentes do documento'
# Documento sem \n final (como o agente costuma escrever) não conta como alterado pela redação.
printf '%s' "$(cat "$fx/flow.graph.json")" > "$tmp/sem-newline.json"
[ -n "$(tail -c 1 "$tmp/sem-newline.json")" ] || bad 'premissa: sem-newline.json devia terminar sem \n'
run_ 'documento sem newline final' 0 'OK' -- "$tmp/sem-newline.json"
# JSON inválido de origem segue para o render, que diz INVALIDO.
run_ 'JSON inválido de origem' 1 'INVALIDO' FAKE_RENDER=invalido -- "$fx/broken.graph.json"

after=$(git -C "$tmp/repo" status --porcelain)
[ "$before" = "$after" ] || bad "git status do repo mudou: $after"
[ -z "$(find "$tmp/repo" -path "$tmp/repo/.git" -prune -o -newer "$tmp/bin/bun" -type f -print | grep -v -e '/a.txt$' -e '/bunfig.toml$' -e '/.env$' || true)" ] ||
  bad 'arquivo novo no repo do usuário'

slow_ 'fim da suíte' "$SECONDS"
# Paridade de versões pinadas entre package.json e THIRD-PARTY-pr-lens.md.
tp="$root/skills/pr/references/THIRD-PARTY-pr-lens.md"
pkg="$root/skills/pr/scripts/pr-graph/package.json"
for dep in '@coldtea/pr-lens-schema' '@coldtea/pr-lens-renderer'; do
  ver=$(jq -r --arg d "$dep" '.dependencies[$d] // empty' "$pkg")
  if [ -z "$ver" ] || ! grep -Fq -- "${dep}@${ver}" "$tp"; then
    bad "THIRD-PARTY-pr-lens.md não casa ${dep}@${ver} de pr-graph/package.json"
  fi
done
[ "$fail" -eq 0 ] && echo "pr-graph.test.sh: ok (${SECONDS}s)"
exit "$fail"
