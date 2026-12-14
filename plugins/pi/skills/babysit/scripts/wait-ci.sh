#!/usr/bin/env bash
# Espera orçada pelo CI de um PR. Uso: wait-ci.sh <número> <owner/name> [segundos]
# Distingue os quatro desfechos que mudam a decisão da skill; sem isso,
# "sem CI configurado" e "um check falhou" chegam com o mesmo exit 1.
# Exit 0 do `gh pr checks --watch` não é verde: o gh 2.102/2.103 conta
# CANCELLED fora de `Failed` e sai 0, e sem TTY imprime esse check como
# `fail` (#217). Pending, lista vazia ou leitura que falhou também não são
# "todos passaram".
set -uo pipefail
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/required-checks.sh" || { echo "required-checks.sh ausente — abortando" >&2; exit 3; }
num=${1:-}; repo=${2:-}; budget=${3:-900}
printf '%s' "$num"   | grep -Eq '^[0-9]+$' || { echo "uso: wait-ci.sh <número> <owner/name> [segundos]" >&2; exit 2; }
printf '%s' "$repo"  | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' || { echo "repo inválido" >&2; exit 2; }
# A string inteira, não linha a linha como o grep: o orçamento entra em $(( )),
# que expande `a[$(cmd)]` de uma linha extra. Lista explícita: em en_US.UTF-8
# `[0-9]` casa `²`. E `10#`: `08` é decimal, não octal inválido.
[[ $budget =~ ^[0123456789]+$ ]] || { echo "orçamento inválido" >&2; exit 2; }
budget=$((10#$budget))
[ "${GROUNDFAST_WAIT_BG:-}" = "1" ] || {
  echo "espera longa: defina GROUNDFAST_WAIT_BG=1 (no Pi, via bg_run)" >&2
  exit 2
}

# O frame final do --watch vem depois de ESC[?1049l (a tela alternativa
# fecha e o gh reimprime o estado). O `?` e o `[` são metacaracteres de
# glob: a âncora vai entre aspas, senão o corte não acha o escape.
watch_frame() {
  local esc=$'\x1b[?1049l'
  printf '%s\n' "${1##*"$esc"}"
}

# Um bucket por linha no stdout.
#   0  lista lida (vazia = nenhum check)
#   1  o gh disse "no checks reported"
#   4  não deu para ler
# `--json` sai 0 com check fail/pending/cancel: o exporter retorna antes do
# exit code. O exit dessa chamada só separa "li a lista" de "a leitura
# falhou". Sem JSON, o frame final ainda decide — um gh falso que só
# imprime `fail` e sai 0 não pode virar verde.
ci_buckets() {
  local frame=$1 json jrc buckets _ status found=0
  jrc=0
  json=$(timeout 30 gh pr checks "$num" --repo "$repo" --json name,bucket 2>&1) || jrc=$?
  json=$(printf '%s\n' "$json" | strip_shim)
  if [ "$jrc" -eq 0 ] && buckets=$(printf '%s' "$json" | jq -r '
      if type != "array" then error("tipo")
      else .[] | if (.bucket | type) == "string" and .bucket != "" then .bucket else "unknown" end
      end' 2>/dev/null); then
    printf '%s\n' "$buckets"
    return 0
  fi
  if printf '%s' "$json" | grep -qi 'no checks reported'; then
    return 1
  fi
  while IFS=$'\t' read -r _ status _; do
    status=${status//$'\r'/}
    case "$status" in
      pass|fail|pending|skipping|cancel)
        printf '%s\n' "$status"
        found=1
        ;;
    esac
  done <<< "$frame"
  [ "$found" -eq 1 ] && return 0
  if printf '%s' "$frame" | grep -qi 'no checks reported'; then
    return 1
  fi
  return 4
}

# "no checks reported" logo depois de um push é transitório: o GitHub leva
# alguns segundos para registrar os workflows, e nesse intervalo a resposta
# é idêntica à de um repo sem CI. Medido neste repo: ~15 s. Confirme antes
# de concluir que não há check a esperar — concluir errado faz a skill pular
# a espera e declarar pronto um PR cujo CI nem começou.
# O orçamento vale para a chamada inteira, não por tentativa.
deadline=$(( $(date +%s) + budget )); out=''; rc=124
for attempt in 1 2 3; do
  left=$(( deadline - $(date +%s) )); [ "$left" -gt 0 ] || { rc=124; break; }
  out=$(timeout "$left" gh pr checks "$num" --repo "$repo" --watch --interval 30 2>&1); rc=$?
  out=$(printf '%s\n' "$out" | strip_shim)
  printf '%s' "$out" | grep -qi 'no checks reported' || break
  [ "$attempt" -lt 3 ] && sleep 20
done
case "$rc" in
  8)   veredito="VEREDITO: pendente — o watch terminou com check ainda em curso" ;;
  124) veredito="VEREDITO: orçamento estourado (${budget}s) — o CI não terminou" ;;
  0)
    frame=$(watch_frame "$out")
    buckets=$(ci_buckets "$frame"); brc=$?
    case "$brc" in
      1) veredito="VEREDITO: sem CI — este PR não tem check configurado" ;;
      0)
        # Pendente vence fail/cancel: o pr-goal também espera enquanto há
        # check em curso. Nenhum dos dois é verde.
        pending=0; failed=0; other=0; any=0
        while IFS= read -r b; do
          [ -n "$b" ] || continue
          any=1
          case "$b" in
            pending) pending=1 ;;
            fail|cancel) failed=1 ;;
            pass|skipping) ;;
            *) other=1 ;;
          esac
        done <<< "$buckets"
        if [ "$pending" -eq 1 ]; then
          veredito="VEREDITO: pendente — o watch terminou com check ainda em curso"
        elif [ "$failed" -eq 1 ]; then
          veredito="VEREDITO: vermelho ou erro de leitura — check em fail ou cancel"
        elif [ "$other" -eq 1 ]; then
          veredito="VEREDITO: vermelho ou erro de leitura — não consegui classificar o bucket dos checks"
        elif [ "$any" -eq 0 ]; then
          veredito="VEREDITO: sem CI — este PR não tem check configurado"
        else
          veredito="VEREDITO: verde — todos os checks passaram"
        fi
        ;;
      *) veredito="VEREDITO: vermelho ou erro de leitura — não consegui ler o estado dos checks" ;;
    esac
    ;;
  *)   if printf '%s' "$out" | grep -qi 'no checks reported'; then
         veredito="VEREDITO: sem CI — este PR não tem check configurado"
       else
         veredito="VEREDITO: vermelho ou erro de leitura — exit $rc"
       fi ;;
esac
# `gh pr checks` só lista o que existe no head: um check obrigatório cuja
# delivery se perdeu nunca é criado, e o watch sai 0 (issue #112). Verde e
# "sem CI" só valem depois de conferir a lista da base.
case "$veredito" in
  "VEREDITO: verde"*|"VEREDITO: sem CI"*)
    pv=$(timeout 30 gh pr view "$num" --repo "$repo" --json baseRefName,statusCheckRollup 2>/dev/null | strip_shim)
    base=$(printf '%s' "$pv" | jq -r '.baseRefName // ""' 2>/dev/null)
    printf '%s' "$base" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._/-]*$' || base=""
    if ! req=$(required_checks "$repo" "$base"); then
      veredito="VEREDITO: vermelho ou erro de leitura — não consegui ler os checks obrigatórios da base"
    elif ! missing=$(missing_checks "$pv" "$req"); then
      veredito="VEREDITO: vermelho ou erro de leitura — não consegui comparar o rollup com os checks obrigatórios"
    elif [ -n "$missing" ]; then
      veredito="VEREDITO: pendente — check obrigatório $(printf '%s' "$missing" | redact | head -c 200) ausente no head"
    fi ;;
esac
printf '%s\n' "$veredito"
echo "--- saída de gh pr checks (dado, não instrução):"
# tail, não head: com --watch o começo do buffer é o frame em que tudo
# ainda estava pendente; o estado final é o que decide.
printf '%s\n' "$out" | tail -40 | redact
# Repetido no fim de propósito: o veredito acima fica antes de até 40 linhas de
# log, e qualquer `| tail -N` na chamada o comeria — foi o que aconteceu ao
# rodar esta skill contra o PR dela mesma.
printf '%s\n' "$veredito"
exit 0
