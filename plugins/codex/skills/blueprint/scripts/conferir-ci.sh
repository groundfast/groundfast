#!/usr/bin/env bash
# Passo do workflow de conferência do blueprint (copiado para o repo alvo pelo ci-install.sh).
# Roda o verify.sh, escreve o resultado no resumo do job ($GITHUB_STEP_SUMMARY) e em anotações
# `::warning file=…,line=…::` e SEMPRE sai com exit 0: a conferência avisa, nunca barra o PR e
# nunca comenta nele. Uso: conferir-ci.sh [raiz]   (padrão: o diretório corrente)
# O texto do repo é dado: vai ao resumo dentro de <pre> com &, < e > escapados, e às anotações com
# %, CR, LF (e `:` `,` nas propriedades) escapados.
set -uo pipefail

d=$(cd "$(dirname "$0")" && pwd -P)
raiz=${1:-.}
rc=0
out=$(bash "$d/verify.sh" "$raiz" 2>&1) || rc=$?
head=${out%%$'\n'*}
tab=$(printf '\t')

# Escapes do protocolo de anotação do GitHub Actions.
msg() { local s=$1; s=${s//'%'/%25}; s=${s//$'\r'/%0D}; s=${s//$'\n'/%0A}; printf '%s' "$s"; }
prop() { local s; s=$(msg "$1"); s=${s//:/%3A}; s=${s//,/%2C}; printf '%s' "$s"; }
# sed, não ${s//&/…}: no bash 5.2 o `&` da substituição vira o texto casado.
html() { printf '%s\n' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
# nota <arquivo> <linha> <mensagem>
nota() { printf '::warning file=%s,line=%s,title=blueprint::%s\n' "$(prop "$1")" "$(prop "$2")" "$(msg "$3")"; }

resumo=""
case "$head" in
  OK\ *) resumo="### Blueprint: desenho em dia ($(html "${head#OK }"))" ;;
  DIVERGE\ *)
    resumo="### Blueprint: o desenho diverge do código ($(html "${head#DIVERGE }"))"$'\n\n<pre>\n'
    while IFS="$tab" read -r tipo a b c e f; do
      case "$tipo" in
        movida)    nota "$a" "$b" "prova movida: $c $e agora na linha $f"
                   resumo+="$(html "movida     $a:$b $c $e -> linha $f")"$'\n' ;;
        quebrada)  nota "$a" "$b" "prova quebrada: $c $e ($f)"
                   resumo+="$(html "quebrada   $a:$b $c $e ($f)")"$'\n' ;;
        sem-caixa) nota "${c%:*}" "${c##*:}" "peça sem caixa no desenho: $a ($b)"
                   resumo+="$(html "sem-caixa  $a ($b) $c")"$'\n' ;;
      esac
    done < <(printf '%s\n' "$out" | tail -n +2)
    resumo+=$'</pre>\n\nPara corrigir as provas movidas: `bash .github/blueprint/skills/blueprint/scripts/verify.sh . --fix`. Quebrada e sem caixa pedem desenho novo (skill blueprint).' ;;
  "USO sem-desenho") resumo="### Blueprint: sem desenho commitado em docs/architecture/" ;;
  *) resumo="### Blueprint: conferência pulada"$'\n\n<pre>\n'"$(html "$out")"$'\n</pre>'
     nota "docs/architecture" 1 "conferência pulada: ${head%% *}" ;;
esac

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '%s\n' "$resumo" >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true
fi
# O token vai ao log sem controle (um CR forjaria um workflow command a partir de texto do repo).
printf '%s\n' "$head" | LC_ALL=C tr '\000-\037\177' ' '
exit 0
