#!/usr/bin/env bash
# Baixa cada braço `kind: git` no sha pinado para evals/arms/.cache/<nome>
# (gitignored). Nada de terceiros é vendorizado no repositório.
#
# Uso: fetch-arms.sh --authorize-network [--arm NOME]...
#
# GF_EVAL_ARMS_DIR troca evals/arms (o run.test.sh aponta para um repo bare
# local por file://).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
arms_dir=${GF_EVAL_ARMS_DIR:-$root/evals/arms}

auth=0
pedidos=()
while [ $# -gt 0 ]; do
  case $1 in
    --authorize-network) auth=1 ;;
    --arm)
      [ $# -ge 2 ] || { echo "ARG-SEM-VALOR $1" >&2; exit 2; }
      pedidos+=("$2")
      shift
      ;;
    *) echo "ARG-DESCONHECIDO $1" >&2; exit 2 ;;
  esac
  shift
done
[ "$auth" = 1 ] || { echo "SEM-AUTORIZACAO-DE-REDE" >&2; exit 2; }
command -v git >/dev/null || { echo "SEM-GIT" >&2; exit 2; }
command -v cargo >/dev/null || { echo "SEM-CARGO" >&2; exit 2; }

target_dir=${CARGO_TARGET_DIR:-$here/target}
cargo build --locked --release -q --manifest-path "$here/Cargo.toml" --target-dir "$target_dir"
bin=$target_dir/release/gf-eval
lista=$("$bin" arms --arms "$arms_dir")

for p in ${pedidos[@]+"${pedidos[@]}"}; do
  printf '%s\n' "$lista" | cut -f1 | grep -qxF -- "$p" || { echo "BRACO-DESCONHECIDO $p" >&2; exit 2; }
done
# Só https:// chega ao `git fetch`: `ext::`, `ssh://` e opção disfarçada de
# repo rodariam comando ou falariam com outro host. `file://` só com os
# braços trocados pela GF_EVAL_ARMS_DIR (o repo bare local do run.test.sh).
# Confere todos antes do primeiro fetch.
permitido='^https://'
[ -z "${GF_EVAL_ARMS_DIR:-}" ] || permitido='^(https|file)://'
while IFS=$'\t' read -r nome kind repo _; do
  [ "$kind" = git ] || continue
  [[ $repo =~ $permitido ]] || { echo "REPO-INVALIDO $nome" >&2; exit 2; }
done <<<"$lista"

rc=0
while IFS=$'\t' read -r nome kind repo sha; do
  [ "$kind" = git ] || continue
  if [ ${#pedidos[@]} -gt 0 ]; then
    printf '%s\n' "${pedidos[@]}" | grep -qxF -- "$nome" || continue
  fi
  cache=$arms_dir/.cache/$nome
  if [ -e "$cache" ] || [ -L "$cache" ]; then
    # `--git-dir` explícito: sem `.git` no cache, o `git -C` subiria até o
    # repositório do groundfast e devolveria o HEAD dele.
    atual=$(git --git-dir="$cache/.git" rev-parse HEAD 2>/dev/null || true)
    if [ "$atual" = "$sha" ]; then
      echo "OK-CACHE $nome"
    else
      # Cache em outro sha pode ter trabalho de alguém: não apaga.
      echo "CACHE-DIVERGE $nome" >&2
      rc=1
    fi
    continue
  fi
  mkdir -p -- "$cache"
  if ! { git -C "$cache" init -q &&
    git -C "$cache" fetch -q --depth 1 -- "$repo" "$sha" &&
    git -C "$cache" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD; }; then
    echo "FETCH-FALHOU $nome" >&2
    rm -rf -- "$cache"
    rc=1
    continue
  fi
  atual=$(git -C "$cache" rev-parse HEAD)
  if [ "$atual" != "$sha" ]; then
    # Criado agora por este script: sai para não virar cache envenenado.
    echo "PIN-DIVERGE $nome" >&2
    rm -rf -- "$cache"
    rc=1
    continue
  fi
  echo "FETCH-OK $nome"
done <<<"$lista"
exit "$rc"
