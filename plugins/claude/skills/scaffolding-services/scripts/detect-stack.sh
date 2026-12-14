#!/usr/bin/env bash
# Lista manifests e lockfiles do diretório-alvo (padrão: cwd).
# Conjunto fechado de nomes literais: nenhum nome de arquivo consegue
# contrabandear texto para o prompt.
set -uo pipefail
dir=${1:-.}
if [ ! -e "$dir" ]; then
  echo "(diretório inexistente: $dir)"
  exit 0
fi
if [ ! -d "$dir" ]; then
  echo "(não é diretório: $dir)"
  exit 0
fi
if [ ! -r "$dir" ]; then
  echo "(sem permissão de leitura em $dir — não consegui olhar)"
  exit 0
fi
# Nome inteiro, não linha do `ls`: `x<quebra>Cargo.toml` não é um Cargo.toml.
shopt -s nullglob
entries=("$dir"/*)
found=()
if [ "${#entries[@]}" -gt 0 ]; then
  for e in "${entries[@]}"; do
    case ${e##*/} in
      Cargo.toml|Cargo.lock|bun.lock|bun.lockb|package.json|pnpm-lock.yaml|yarn.lock|package-lock.json|deno.json|turbo.json|nx.json) found+=("${e##*/}") ;;
    esac
  done
fi
if [ "${#found[@]}" -gt 0 ]; then
  printf '%s\n' "${found[@]}"
  exit 0
fi
# Sem manifest da lista não é diretório limpo: go.mod, pyproject.toml e outros
# ficam fora dela. Só a contagem sai — nome desconhecido não vai para o prompt.
if [ "${#entries[@]}" -eq 0 ]; then
  echo "(nenhum — diretório limpo)"
else
  echo "(nenhum manifest conhecido, mas o diretório tem ${#entries[@]} arquivo(s) — não é diretório limpo; confira a stack antes de escolher)"
fi
exit 0
