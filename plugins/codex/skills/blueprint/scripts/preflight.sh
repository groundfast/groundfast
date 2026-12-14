#!/usr/bin/env bash
# Bootstrap do blueprint: o que dá para saber do repo em volta sem ler conteúdo. Só leitura,
# roda no cwd, sempre exit 0. Saída: linhas `chave: valor`.
#   Repo:                 toplevel do git, ou `nao-git`
#   Arquivos versionados: contagem do `git ls-files`, ou `desconhecido` se o git falha
#   Tamanho:              soma dos blobs de HEAD em KiB, `sem-commit`, ou `desconhecido`
#   Manifests:            contagem por tipo (mesma lista de nomes do collect.sh), `nenhum`, ou
#                         `desconhecido` se o git falha
#   Desenho existente:    `docs/architecture/` se algum .md dela tem seção Evidências (o que o
#                         render.sh escreve), senão `ausente`: ADR ou doc à mão não conta
set -euo pipefail

top=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [ -z "$top" ]; then
  echo "Repo: nao-git"
  echo "Arquivos versionados: 0"
  echo "Tamanho: sem-commit"
  echo "Manifests: nenhum"
  if grep -lE '^#{2,3} Evidências[[:space:]]*$' docs/architecture/*.md >/dev/null 2>&1; then echo "Desenho existente: docs/architecture/"; else echo "Desenho existente: ausente"; fi
  exit 0
fi

echo "Repo: $top"
# `desconhecido` quando o git falha (índice corrompido): nunca um 0 que pareça repo vazio.
if nfiles=$(git -C "$top" ls-files 2>/dev/null | wc -l | tr -d ' '); then echo "Arquivos versionados: $nfiles"
else echo "Arquivos versionados: desconhecido"; fi

if git -C "$top" rev-parse -q --verify HEAD >/dev/null 2>&1; then
  # `ls-tree -l`: modo tipo sha tamanho<TAB>caminho; submódulo traz `-` no tamanho.
  if kib=$(git -C "$top" ls-tree -r -l HEAD 2>/dev/null \
    | awk '$4 ~ /^[0-9]+$/ { s += $4 } END { printf "%d", int((s + 1023) / 1024) }'); then echo "Tamanho: $kib KiB"
  else echo "Tamanho: desconhecido"; fi
else
  echo "Tamanho: sem-commit"
fi

# Mesma lista de nomes e mesmas exclusões de diretório do collect.sh (node_modules/, vendor/,
# docs/architecture/); o collect ainda descarta symlink e nome com aspas/tab, que aqui contam.
names="package.json Cargo.toml pyproject.toml go.mod requirements.txt Gemfile composer.json pom.xml build.gradle"
if base=$(git -C "$top" ls-files 2>/dev/null \
  | awk '/(^|\/)(node_modules|vendor)\// || /^docs\/architecture\// { next } { n = split($0, p, "/"); print p[n] }'); then
  out=""
  for n in $names; do
    c=$(printf '%s\n' "$base" | grep -cxF -- "$n" || true)
    if [ "${c:-0}" -gt 0 ]; then out="$out${out:+ }$n=$c"; fi
  done
  echo "Manifests: ${out:-nenhum}"
else
  echo "Manifests: desconhecido"
fi

if grep -lE '^#{2,3} Evidências[[:space:]]*$' "$top"/docs/architecture/*.md >/dev/null 2>&1; then echo "Desenho existente: docs/architecture/"; else echo "Desenho existente: ausente"; fi
exit 0
