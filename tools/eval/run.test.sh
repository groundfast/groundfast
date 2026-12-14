#!/usr/bin/env bash
# Testes do run.sh e do fetch-arms.sh sem rede. `claude` é um stub no PATH que
# grava o argv e fabrica o que o eval real deixa (agregado, kept com sealed/
# em modo 000, trace e transcript), rodando o scaffold gerado de verdade. O
# braço vem de um repo bare local por file://; o bench é o real.
#
# GF_EVAL_FORCAR_SANDBOX=ausente|quebrado passa pelo run.sh até o score e
# simula o host sem sandbox (`SEM-SANDBOX`) ou com um sandbox que não sobe
# (`SANDBOX-FALHOU`): a corrida completa tem de sair 2 e o que depende da
# nota é pulado. macOS cobre as recusas antes de custo; a corrida completa
# só é exercitada no Linux, com bwrap disponível.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
tmp=$(mktemp -d)
tmp=$(cd "$tmp" && pwd -P)
export STUB_KEPTS=$tmp/kepts-criados
: >"$STUB_KEPTS"
# O kept vem selado (modo 000, e `uchg` no macOS): solta os dois antes do rm.
destravar_e_apagar() {
  if [ "$(uname -s)" = Darwin ]; then
    chflags -R -- nouchg "$1" 2>/dev/null || true
  fi
  chmod -R -- u+rwX "$1" 2>/dev/null || true
  rm -rf -- "$1"
}
limpar_fixture() {
  local k
  while IFS= read -r k; do
    [ -d "$k" ] && [ ! -L "$k" ] || continue
    destravar_e_apagar "$k"
  done <"$STUB_KEPTS"
  destravar_e_apagar "$tmp"
}
trap limpar_fixture EXIT

# O eval cria o kept como `e-XXXXXX` no macOS e `claude-eval-XXXXXX` no Linux.
case $(uname -s) in
  Linux) prefixo_kept=claude-eval- ;;
  *) prefixo_kept=e- ;;
esac

n=0
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# `checa <msg> <comando...>`: conta um check e falha com `msg` se o comando sair
# diferente de 0.
checa() {
  local msg=$1
  shift
  n=$((n + 1))
  "$@" || fail "$msg"
}

# HOME falso (o `$HOME/x` hostil mora nele, e o sandbox do score o nega) e
# TMPDIR próprio (não autoriza cleanup). O run.sh fixa /tmp só para o stub.
# Registramos cada kept próprio, sem varrer a raiz compartilhada. cargo e rustup continuam
# achando o toolchain e o cache de crates do HOME real.
export CARGO_HOME=${CARGO_HOME:-$HOME/.cargo}
if [ -z "${RUSTUP_HOME:-}" ] && [ -d "$HOME/.rustup" ]; then
  export RUSTUP_HOME=$HOME/.rustup
fi
export HOME=$tmp/home TMPDIR=$tmp/t
mkdir -p -- "$HOME" "$TMPDIR" "$tmp/bin"
real_git=$(command -v git)

gitq() {
  "$real_git" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"
}

# --- braço local: repo bare por file:// com um plugin.json de mentira -------
gitq init -q "$tmp/src"
printf '{"name":"mattpocock-skills","version":"1.2.3"}\n' >"$tmp/plugin.json"
mkdir -p -- "$tmp/src/.claude-plugin" "$tmp/src/skills/implement"
cp "$tmp/plugin.json" "$tmp/src/.claude-plugin/plugin.json"
printf -- '---\nname: implement\ndisable-model-invocation: true\n---\nimplemente\n' >"$tmp/src/skills/implement/SKILL.md"
gitq -C "$tmp/src" add -A
gitq -C "$tmp/src" commit -qm v1.2.3
sha=$(gitq -C "$tmp/src" rev-parse HEAD)
printf 'outro\n' >"$tmp/src/OUTRO.md"
gitq -C "$tmp/src" add -A
gitq -C "$tmp/src" commit -qm outro
outro=$(gitq -C "$tmp/src" rev-parse HEAD)
gitq clone -q --bare "$tmp/src" "$tmp/remoto.git"

arms=$tmp/arms
mkdir -p -- "$arms/baseline" "$arms/matt"
printf 'name: baseline\nkind: baseline\ninvoke: ""\n' >"$arms/baseline/arm.yaml"
cat >"$arms/matt/arm.yaml" <<EOF
name: matt
kind: git
repo: file://$tmp/remoto.git
sha: $sha
plugin:
  name: mattpocock-skills
  version: 1.2.3
license: MIT
invoke: "/mattpocock-skills:implement"
EOF

# --- stub do claude ----------------------------------------------------------
cat >"$tmp/bin/claude" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >"$STUB_ARGV"
[ "$1 $2" = "plugin eval" ] || exit 64
[ "$TMPDIR" = "$(cd /tmp && pwd -P)" ] || { echo "TMPDIR-DO-EVAL-NAO-FIXADO" >&2; exit 65; }
suite=$3
out=
runs=1
prev=
for a in "$@"; do
  case $prev in
    --output-dir) out=$a ;;
    --runs) runs=$a ;;
  esac
  prev=$a
done
mkdir -p -- "$out"
casos=
for dir in "$suite"/evals/*/; do
  dir=${dir%/}
  nome=${dir##*/}
  arm=${nome##*--}
  caso=${nome%--*}
  # O braço que um eval parcial não chegou a rodar.
  [ "$arm" != "${STUB_PULA:-}" ] || continue
  execucoes=
  r=1
  while [ "$r" -le "$runs" ]; do
    k=$(mktemp -d "$TMPDIR/${STUB_PREFIXO_KEPT}XXXXXX")
    printf '%s\n' "$k" >>"$STUB_KEPTS"
    mkdir -p -- "$k/home/cwd" "$k/tmp" "$k/out"
    echo "  scaffold: $dir/scaffold.sh"
    echo "  kept temp: $k"
    src=0
    (cd "$k/home/cwd" && env -i PATH="$PATH" HOME="$k/home" TMPDIR="$k/tmp" TERM=dumb bash "$dir/scaffold.sh") >/dev/null 2>&1 || src=$?
    printf 'segredo do home temporário\n' >"$k/home/.gitconfig-segredo"
    # O "agente": resolve a tarefa nos braços listados em STUB_RESOLVE.
    case " ${STUB_RESOLVE:-} " in
      *" $arm "*) git -C "$k/home/cwd" apply "$STUB_BENCH/$caso/solution.patch" ;;
    esac
    printf '%s\n' '{"type":"system","subtype":"init"}' \
      '{"type":"result","usage":{"input_tokens":4,"output_tokens":110,"cache_read_input_tokens":16630,"cache_creation_input_tokens":6043},"total_cost_usd":0.03}' \
      >"$k/out/trace.jsonl"
    slash=$(awk 'NR == 1 { print $1 }' "$dir/prompt.md")
    case $slash in
      /*)
        mkdir -p -- "$k/config/projects/p"
        printf '{"type":"user","message":{"content":"<command-name>%s</command-name>"}}\n' "$slash" >"$k/config/projects/p/s.jsonl"
        ;;
    esac
    mkdir -- "$k/sealed"
    mv -- "$k/home" "$k/tmp" "$k/sealed/"
    chmod 000 "$k/sealed"
    chmod 555 "$k"
    # Scaffold que falhou: o eval grava `tracePath: ""`, o erro e zeros.
    if [ "$src" = 0 ]; then
      execucoes+="${execucoes:+,}{\"score\":1,\"turns\":7,\"costUsd\":0.5,\"durationSeconds\":30,\"error\":null,\"tracePath\":\"$k/out/trace.jsonl\"}"
    else
      execucoes+="${execucoes:+,}{\"score\":0,\"turns\":0,\"costUsd\":0,\"durationSeconds\":0,\"error\":\"scaffold failed (exit $src): stub\",\"tracePath\":\"\"}"
    fi
    r=$((r + 1))
  done
  casos+="${casos:+,}{\"name\":\"$nome\",\"arms\":{\"with\":[$execucoes]}}"
done
# Raiz que só o log cita: o agregado não a confirma.
if [ -n "${STUB_KEPT_HOSTIL:-}" ]; then
  echo "  kept temp: $STUB_KEPT_HOSTIL"
fi
# Interrupção: o eval para com os kept criados e sem agregado.
if [ -n "${STUB_DORME:-}" ]; then
  : >"$STUB_DORME"
  sleep 60
fi
# Run de um caso que ninguém encenou, com um tracePath fora do temp.
if [ -n "${STUB_TRACE_HOSTIL:-}" ]; then
  casos+=",{\"name\":\"fantasma\",\"arms\":{\"with\":[{\"error\":null,\"tracePath\":\"$STUB_TRACE_HOSTIL\"}]}}"
fi
printf '{"schemaVersion":1,"claudeVersion":"2.1.285","costUsd":1,"partial":false,"suite":{"modelOverride":"claude-sonnet-5-5"},"cases":[%s]}\n' "$casos" \
  >"$out/aggregate-result.json"
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$tmp/bin/claude"

export PATH="$tmp/bin:$PATH"
export STUB_ARGV=$tmp/argv.txt STUB_BENCH=$root/evals/bench GF_EVAL_ARMS_DIR=$arms STUB_PREFIXO_KEPT=$prefixo_kept

executar() {
  n=$((n + 1))
  rm -f -- "$STUB_ARGV"
  rc=0
  # PATH_RUN troca o PATH só do script testado; o resto do teste mantém o dele.
  PATH=${PATH_RUN:-$PATH} "$BASH" "$@" >"$tmp/out.txt" 2>"$tmp/err.txt" || rc=$?
}

rodar() {
  local want=$1
  shift
  executar "$@"
  [ "$rc" = "$want" ] || {
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "$*: esperado exit $want, veio $rc"
  }
}

conta() {
  n=$((n + 1))
  [ "$(grep -c -- "$2" "$3" || true)" = "$1" ] || {
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "esperava $1 linha(s) $2 em ${3##*/}"
  }
}

tem() {
  n=$((n + 1))
  grep -qxF -- "$1" "$tmp/out.txt" "$tmp/err.txt" || {
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "faltou a linha: $1"
  }
}

kepts() {
  local k count=0
  while IFS= read -r k; do
    if [ -d "$k" ]; then count=$((count + 1)); fi
  done <"$STUB_KEPTS"
  printf '%s\n' "$count"
}

# Os kept que uma corrida deixou como prova (só diretórios de verdade).
apagar_kepts() {
  local k
  while IFS= read -r k; do
    [ -d "$k" ] && [ ! -L "$k" ] || continue
    destravar_e_apagar "$k"
  done <"$STUB_KEPTS"
}

# --- fetch-arms.sh -----------------------------------------------------------
cache=$arms/.cache/matt

rodar 2 "$here/fetch-arms.sh"
tem "SEM-AUTORIZACAO-DE-REDE"
checa "recusa criou o cache" [ ! -e "$arms/.cache" ]

rodar 0 "$here/fetch-arms.sh" --authorize-network
tem "FETCH-OK matt"
checa "cache fora do pin" [ "$(gitq -C "$cache" rev-parse HEAD)" = "$sha" ]

rodar 0 "$here/fetch-arms.sh" --authorize-network --arm matt
tem "OK-CACHE matt"

rodar 2 "$here/fetch-arms.sh" --authorize-network --arm nenhum
tem "BRACO-DESCONHECIDO nenhum"

# A autorização vale em qualquer posição.
rodar 0 "$here/fetch-arms.sh" --arm matt --authorize-network
tem "OK-CACHE matt"

# Só https:// chega ao git (file:// só com a GF_EVAL_ARMS_DIR): o resto é
# recusado antes do fetch. O `git` espião registra e recusa todo `fetch`,
# então nem um script quebrado sai para a rede aqui.
mkdir -p -- "$tmp/gitespiao"
cat >"$tmp/gitespiao/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = fetch ]; then printf '%s\n' "\$*" >>"$tmp/fetches.txt"; exit 1; fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/gitespiao/git"
# Um caso por afrouxamento plausível da allowlist (`https?`, `ssh`); `ext::`
# e opção disfarçada caem pela mesma allowlist.
for repo in 'ssh://example.invalid/r.git' 'http://example.invalid/r.git'; do
  rm -rf -- "$tmp/arms3"
  mkdir -p -- "$tmp/arms3"
  cp -R -- "$arms/baseline" "$arms/matt" "$tmp/arms3/"
  sed "s|^repo: .*|repo: \"$repo\"|" "$arms/matt/arm.yaml" >"$tmp/arms3/matt/arm.yaml"
  PATH_RUN="$tmp/gitespiao:$PATH" GF_EVAL_ARMS_DIR=$tmp/arms3 rodar 2 "$here/fetch-arms.sh" --authorize-network
  tem "REPO-INVALIDO matt"
  checa "REPO-INVALIDO chegou ao fetch ($repo)" [ ! -e "$tmp/fetches.txt" ]
  checa "REPO-INVALIDO criou o cache ($repo)" [ ! -e "$tmp/arms3/.cache" ]
done

# file:// com os braços do repositório (sem GF_EVAL_ARMS_DIR): uma cópia do
# script numa raiz falsa, com `cargo` que não compila nada e o gf-eval que a
# primeira chamada já construiu.
falsa=$tmp/raiz-falsa
mkdir -p -- "$falsa/tools/eval" "$falsa/evals/arms" "$tmp/cargofalso"
cp -- "$here/fetch-arms.sh" "$falsa/tools/eval/"
cp -R -- "$arms/baseline" "$arms/matt" "$falsa/evals/arms/"
printf '#!/bin/sh\nexit 0\n' >"$tmp/cargofalso/cargo"
chmod +x "$tmp/cargofalso/cargo"
CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$here/target} GF_EVAL_ARMS_DIR='' PATH_RUN="$tmp/cargofalso:$tmp/gitespiao:$PATH" \
  rodar 2 "$falsa/tools/eval/fetch-arms.sh" --authorize-network
tem "REPO-INVALIDO matt"
checa "file:// sem GF_EVAL_ARMS_DIR chegou ao fetch" [ ! -e "$tmp/fetches.txt" ]
checa "file:// sem GF_EVAL_ARMS_DIR criou o cache" [ ! -e "$falsa/evals/arms/.cache" ]

# Cache em outro sha: acusa e não apaga (pode ter trabalho de alguém).
gitq -C "$cache" -c advice.detachedHead=false checkout -q --detach "$outro" 2>/dev/null ||
  { gitq -C "$cache" fetch -q "file://$tmp/remoto.git" "$outro" && gitq -C "$cache" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD; }
rodar 1 "$here/fetch-arms.sh" --authorize-network
tem "CACHE-DIVERGE matt"
checa "CACHE-DIVERGE mexeu no cache" [ "$(gitq -C "$cache" rev-parse HEAD)" = "$outro" ]
gitq -C "$cache" -c advice.detachedHead=false checkout -q --detach "$sha"

# Pin que não bate depois do fetch: um git que traz outro commit no lugar do
# pedido. O diretório criado pelo próprio script sai.
cp -R -- "$arms" "$tmp/arms2"
rm -rf -- "$tmp/arms2/.cache"
mkdir -p -- "$tmp/gitfalso"
cat >"$tmp/gitfalso/git" <<EOF
#!/usr/bin/env bash
args=()
for a in "\$@"; do
  [ "\$a" = "$sha" ] && a=$outro
  args+=("\$a")
done
exec "$real_git" "\${args[@]}"
EOF
chmod +x "$tmp/gitfalso/git"
PATH_RUN="$tmp/gitfalso:$PATH" GF_EVAL_ARMS_DIR=$tmp/arms2 rodar 1 "$here/fetch-arms.sh" --authorize-network
tem "PIN-DIVERGE matt"
checa "PIN-DIVERGE deixou o cache envenenado" [ ! -e "$tmp/arms2/.cache/matt" ]

# --- run.sh: recusas antes de qualquer efeito -------------------------------
recusa() {
  local token=$1
  shift
  rodar 2 "$here/run.sh" "$@"
  tem "$token"
  checa "$token: o claude foi chamado" [ ! -e "$STUB_ARGV" ]
  checa "$token: a recusa encenou a rodada" [ ! -e "$tmp/R-recusa" ]
}
recusa SEM-AUTORIZACAO-DE-REDE --max-cost-usd 5 --out "$tmp/R-recusa"
recusa SEM-TETO-DE-CUSTO --authorize-network --out "$tmp/R-recusa"
# Um por ramo: `1e3` é número para o awk e só a regex (com o `$`) o recusa;
# `0` passa na regex e cai no `> 0` do awk.
recusa "TETO-INVALIDO 1e3" --authorize-network --max-cost-usd 1e3 --out "$tmp/R-recusa"
recusa "TETO-INVALIDO 0" --authorize-network --max-cost-usd 0 --out "$tmp/R-recusa"
recusa "ARG-SEM-VALOR --max-cost-usd" --authorize-network --max-cost-usd
recusa "CONCORRENCIA-INVALIDA 9" --authorize-network --max-cost-usd 5 -j 9 --out "$tmp/R-recusa"

# PATH mínimo com tudo que o run.sh usa antes das checagens, menos uma ferramenta.
path_sem() {
  local d=$tmp/path-sem-$1 f
  mkdir -p -- "$d"
  for f in dirname awk cargo bun; do
    [ "$f" = "$1" ] || ln -sf "$(command -v "$f")" "$d/$f"
  done
  [ "$1" = claude ] || ln -sf "$tmp/bin/claude" "$d/claude"
  printf '%s\n' "$d"
}
for ferramenta in claude cargo bun; do
  token=SEM-$(printf '%s' "$ferramenta" | tr '[:lower:]' '[:upper:]')
  PATH_RUN=$(path_sem "$ferramenta") recusa "$token" --authorize-network --max-cost-usd 5 --out "$tmp/R-recusa"
done

# macOS recusa antes do eval: o Seatbelt não isola o ambiente de outros processos.
if [ "$(uname -s)" = Darwin ]; then
  recusa SANDBOX-MACOS-NAO-SUPORTADO --authorize-network --max-cost-usd 5 --out "$tmp/R-recusa"
  echo "PULADO sem sandbox: corrida completa no macOS" >&2
  echo "run.sh e fetch-arms.sh: $n checks OK (sandbox=0)"
  exit 0
fi

# --- run.sh: corrida completa com o stub -------------------------------------
esperado_argv() {
  printf '%s\n' plugin eval "$1/suite" --ablation none --scaffold --keep-temp --trust-plugin --no-publish \
    --threshold 0 --output-dir "$1/eval" --model claude-sonnet-5-5 --judge-model claude-opus-5-5 \
    --max-cost-usd 5 --runs 1 -j 1 --allow-tools Write Edit Bash
}

# O sandbox do score decide pelo resultado, não pelo binário: a primeira
# corrida diz se ele sobe aqui. Sem ele o score sai 2 (SEM-SANDBOX ou
# SANDBOX-FALHOU), os kept ficam como prova e o que depende da nota é pulado.
R1=$tmp/R1
STUB_RESOLVE=matt executar "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$R1"
forcado=${GF_EVAL_FORCAR_SANDBOX:-}
[ -z "$forcado" ] || [ "$rc" = 2 ] || fail "GF_EVAL_FORCAR_SANDBOX setada e o score rodou (exit $rc)"
case $rc in
  0) sandbox=1 ;;
  2)
    grep -qxE 'SEM-SANDBOX|SANDBOX-FALHOU .+' "$tmp/err.txt" || {
      cat "$tmp/out.txt" "$tmp/err.txt" >&2
      fail "corrida completa: exit 2 sem ser falta de sandbox"
    }
    sandbox=0
    echo "PULADO sem sandbox: nota da corrida completa" >&2
    ;;
  *)
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "corrida completa: exit $rc"
    ;;
esac
# Exit de uma corrida que chega ao score e passa por ele.
if [ "$sandbox" = 1 ]; then score_rc=0; else score_rc=2; fi

if [ "$sandbox" = 1 ]; then
  checa "baseline no report" grep -qF '| b1-cupom | baseline | 1 | 0 |' "$R1/report.md"
  checa "matt no report" grep -qF '| b1-cupom | matt | 1 | 1 |' "$R1/report.md"
  conta 2 '^TEMP-REMOVIDO ' "$tmp/out.txt"
else
  tem "TEMPS-MANTIDOS"
  conta 2 '^TEMP-MANTIDO ' "$tmp/err.txt"
  checa "score sem sandbox apagou kept" [ "$(kepts)" = 2 ]
  apagar_kepts
fi
# O argv exato, com o `--allow-tools` variádico por último.
checa "argv do claude plugin eval" diff <(esperado_argv "$R1") "$STUB_ARGV"
checa "--allow-tools não é o último grupo" [ "$(tail -n 4 "$STUB_ARGV" | head -n 1)" = --allow-tools ]
conta 2 '^  kept temp: ' "$R1/eval.log"
checa "sobrou kept depois da limpeza" [ "$(kepts)" = 0 ]

# Saída que já existe: o stage recusa e o claude nunca roda.
rodar 2 "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$R1"
tem "SAIDA-EXISTE $R1"
checa "o claude rodou com a saída recusada" [ ! -e "$STUB_ARGV" ]

# --manter-temps: os kept ficam para inspeção, cada um anunciado.
rodar "$score_rc" "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R2" --manter-temps
tem "TEMPS-MANTIDOS"
conta 2 '^TEMP-MANTIDO ' "$tmp/err.txt"
checa "--manter-temps apagou os kept" [ "$(kepts)" = 2 ]
apagar_kepts

# Run de um caso que ninguém encenou, com o `tracePath` em `$HOME/e-abc`: o
# score quebra, os kept ficam, e a raiz que só essa run cita nem vira
# candidata (o join não a liga).
mkdir -p -- "$HOME/e-abc/out"
printf 'não apague\n' >"$HOME/e-abc/out/trace.jsonl"
STUB_TRACE_HOSTIL=$HOME/e-abc/out/trace.jsonl rodar 1 "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R3"
tem "CASO-NAO-ENCENADO fantasma"
tem "TEMPS-MANTIDOS"
conta 2 '^TEMP-MANTIDO ' "$tmp/err.txt"
conta 0 'e-abc' "$tmp/err.txt"
checa "a limpeza apagou fora do temp" [ -f "$HOME/e-abc/out/trace.jsonl" ]
checa "score quebrado: os kept tinham de ficar" [ "$(kepts)" = 2 ]
apagar_kepts

# Raiz que só a linha `kept temp:` cita: passaria na régua, mas o agregado
# não a confirma, então fica. Com o score verde, o exit vira 1.
hostil=$(mktemp -d "/tmp/${prefixo_kept}XXXXXX")
printf '%s\n' "$hostil" >>"$STUB_KEPTS"
printf 'de outra sessão\n' >"$hostil/dado"
if [ "$sandbox" = 1 ]; then want=1; else want=2; fi
STUB_KEPT_HOSTIL=$hostil rodar "$want" "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R5"
tem "TEMP-NAO-CORROBORADO $hostil"
checa "a limpeza apagou raiz não corroborada" [ -f "$hostil/dado" ]
rm -rf -- "$hostil"
apagar_kepts

# Exit 2 do eval = parcial: o score roda com --eval-parcial, e o par que
# ficou sem run vira nota.
STUB_EXIT=2 STUB_PULA=matt rodar "$score_rc" "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R6"
tem "EVAL-PARCIAL"
tem "PAR-SEM-RUN b1-cupom--matt"
if [ "$sandbox" = 1 ]; then
  checa "parcial deveria pontuar com a nota" grep -qF '"PAR-SEM-RUN b1-cupom--matt"' "$tmp/R6/score.json"
  checa "parcial deveria persistir no JSON" grep -qF '"partial": true' "$tmp/R6/score.json"
  checa "parcial deveria constar no relatório" grep -qF -- '- **Parcial**' "$tmp/R6/report.md"
fi
apagar_kepts

# O mesmo buraco sem o exit 2 quebra a rodada, e os kept ficam.
STUB_PULA=matt rodar 1 "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R7"
tem "PAR-SEM-RUN b1-cupom--matt"
tem "TEMPS-MANTIDOS"
checa "rodada quebrada pontuou" [ ! -e "$tmp/R7/score.json" ]
checa "rodada quebrada apagou kept" [ "$(kepts)" = 1 ]
apagar_kepts

# Outro exit: o score não roda e os kept ficam como prova.
STUB_EXIT=3 rodar 3 "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R8"
tem "EVAL-FALHOU 3"
tem "TEMPS-MANTIDOS"
conta 2 '^TEMP-MANTIDO ' "$tmp/err.txt"
checa "score rodou depois de eval quebrado" [ ! -e "$tmp/R8/score.json" ]
checa "eval quebrado apagou kept" [ "$(kepts)" = 2 ]
apagar_kepts

# Interrupção: INT sai 130 e TERM 143, e nenhum kept é apagado. O sinal vai
# para o grupo inteiro, como o Ctrl-C do terminal.
interromper() {
  local sinal=$1 want=$2 pid i
  rm -f -- "$tmp/dormindo"
  set -m
  STUB_DORME=$tmp/dormindo "$BASH" "$here/run.sh" --authorize-network --max-cost-usd 5 --out "$tmp/R-$sinal" >"$tmp/out.txt" 2>"$tmp/err.txt" &
  pid=$!
  set +m
  for i in $(seq 1 300); do
    [ ! -e "$tmp/dormindo" ] || break
    sleep 0.1
  done
  [ -e "$tmp/dormindo" ] || fail "$sinal: o stub não chegou a dormir"
  kill -"$sinal" -- "-$pid"
  rc=0
  wait "$pid" || rc=$?
  n=$((n + 1))
  [ "$rc" = "$want" ] || {
    cat "$tmp/out.txt" "$tmp/err.txt" >&2
    fail "$sinal: esperado exit $want, veio $rc"
  }
  conta 1 '^AGREGADO-AUSENTE ' "$tmp/err.txt"
  tem "TEMPS-MANTIDOS"
  conta 2 '^TEMP-NAO-CORROBORADO ' "$tmp/err.txt"
  checa "$sinal: a interrupção apagou kept" [ "$(kepts)" = 2 ]
  apagar_kepts
}
interromper INT 130
interromper TERM 143

echo "run.sh e fetch-arms.sh: $n checks OK (sandbox=$sandbox)"
