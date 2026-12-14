#!/usr/bin/env bash
# Instala no repo alvo o workflow de conferência do blueprint, depois do aceite do usuário. Copia,
# sem commitar: os scripts da conferência (para o CI do alvo rodar sem o plugin instalado), o
# redact.sh e, por último, o workflow, com o mesmo layout relativo que os scripts esperam.
# Uso: ci-install.sh <raiz>
# Stdout, um token por causa:
#   OK .github/workflows/blueprint-conferencia.yml arquivos=<n>   exit 0
#   USO … (argumentos; raiz-invalida; nao-e-repo-git; destino-fora-da-raiz; ja-existe <arquivo>)  exit 2
#   PULADO fonte-ausente <arquivo> | escrita-falhou                exit 3
# Nada é sobrescrito: `.github/blueprint` ou o workflow já existirem recusa a instalação inteira,
# antes de copiar (o que também deixa de fora symlink dentro de `.github/blueprint`). O workflow
# entra por último e, em qualquer falha, tudo que esta execução criou é removido: nunca sobra um
# workflow apontando para scripts que não existem.
set -euo pipefail

[ $# -eq 1 ] && [ -n "$1" ] || { echo "USO ci-install.sh <raiz>"; exit 2; }
[ -d "$1" ] || { echo "USO raiz-invalida"; exit 2; }
d=$(cd "$(dirname "$0")" && pwd -P)
raiz=$(cd "$1" && pwd -P)
git -C "$raiz" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "USO nao-e-repo-git"; exit 2; }
for l in .github .github/workflows; do
  if [ -L "$raiz/$l" ]; then echo "USO destino-fora-da-raiz"; exit 2; fi
done

wf=.github/workflows/blueprint-conferencia.yml
# origem|destino (relativo à raiz do alvo); o workflow é o último.
pares=(
  "$d/verify.sh|.github/blueprint/skills/blueprint/scripts/verify.sh"
  "$d/check.sh|.github/blueprint/skills/blueprint/scripts/check.sh"
  "$d/collect.sh|.github/blueprint/skills/blueprint/scripts/collect.sh"
  "$d/conferir-ci.sh|.github/blueprint/skills/blueprint/scripts/conferir-ci.sh"
  "$d/lib.jq|.github/blueprint/skills/blueprint/scripts/lib.jq"
  "$d/reservados.txt|.github/blueprint/skills/blueprint/scripts/reservados.txt"
  "$d/../../../scripts/redact.sh|.github/blueprint/scripts/redact.sh"
  "$d/../references/workflow-conferencia.yml|$wf"
)
for p in "${pares[@]}"; do
  [ -f "${p%%|*}" ] || { echo "PULADO fonte-ausente ${p%%|*}"; exit 3; }
done
for e in .github/blueprint "$wf"; do
  if [ -e "$raiz/$e" ] || [ -L "$raiz/$e" ]; then echo "USO ja-existe $e"; exit 2; fi
done

# Em falha, remove o que esta execução criou (do mais fundo para o mais raso).
criados=()
concluido=0
desfaz() {
  [ "$concluido" -eq 1 ] && return 0
  local i
  for ((i = ${#criados[@]} - 1; i >= 0; i--)); do rm -rf "$raiz/${criados[$i]}" 2>/dev/null || true; done
}
trap desfaz EXIT
falha() { echo "PULADO escrita-falhou"; exit 3; }

for dir in .github .github/workflows; do
  [ -d "$raiz/$dir" ] || { mkdir "$raiz/$dir" 2>/dev/null || falha; criados+=("$dir"); }
done
mkdir "$raiz/.github/blueprint" 2>/dev/null || falha
criados+=(.github/blueprint)
for p in "${pares[@]}"; do
  dst=${p#*|}
  if [ "$dst" = "$wf" ]; then criados+=("$wf"); fi
  { mkdir -p "$raiz/$(dirname "$dst")" && cp "${p%%|*}" "$raiz/$dst"; } 2>/dev/null || falha
done
concluido=1
echo "OK $wf arquivos=${#pares[@]}"
