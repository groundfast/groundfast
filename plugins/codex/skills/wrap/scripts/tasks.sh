#!/usr/bin/env bash
# Ledger de tasks append-only, last-wins por id.
#
# O arquivo é um evento por linha: mudar o estado de uma task é acrescentar uma
# linha nova com o mesmo id, nunca editar a antiga. A view corrente é a última
# linha de cada id. Tudo o que precisa de jq mora aqui: manter essas queries no
# corpo da skill custa contexto em toda invocação e erra sozinho.
#
# Uso:
#   tasks.sh next-id [arquivo]      próximo id livre (T<n>)
#   tasks.sh current [arquivo]      view corrente, uma linha JSON por task
#   tasks.sh open    [arquivo]      só as abertas, já formatadas para o handoff
#   tasks.sh append  [arquivo]      lê linhas JSON do stdin, valida e apenda
set -uo pipefail

STATES='open doing blocked done dropped'
cmd=${1:-}
file=${2:-tasks.jsonl}

die() { echo "erro: $*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq não encontrado no PATH"
[ -n "$cmd" ] || die "uso: tasks.sh {next-id|current|open|append} [arquivo]"

# next-id e append funcionam com o arquivo ainda inexistente: o primeiro wrap
# de um repo cria o ledger.
case "$cmd" in
  next-id|append) [ -e "$file" ] || : >"$file" ;;
  *)              [ -e "$file" ] || die "$file não existe" ;;
esac

view() { jq -s 'map(select(type == "object" and has("id"))) | group_by(.id) | map(last)' "$file"; }

case "$cmd" in
  next-id)
    # Sem o guarda, um ledger com linha corrompida faria o jq falhar em stderr,
    # $n vir vazio e $((n + 1)) devolver T1 — a task nova sobrescreveria a T1
    # existente, porque a view é last-wins por id.
    n=$(jq -rs '[ .[] | .id? | select(type == "string") | ltrimstr("T") | tonumber? ] | max // 0' "$file") \
      || die "$file não é JSONL válido — rode: jq -c . $file"
    [[ $n =~ ^[0-9]+$ ]] || die "não consegui derivar o maior id de $file (li '$n')"
    echo "T$((n + 1))"
    ;;

  current)
    view | jq -c '.[]'
    ;;

  open)
    view | jq -r '.[] | select(.state != "done" and .state != "dropped")
                      | "- \(.id) [\(.state)] \(.title)"'
    ;;

  append)
    tmp=$(mktemp) || die "mktemp falhou"
    trap 'rm -f "$tmp"' EXIT
    cat >"$tmp"
    [ -s "$tmp" ] || die "stdin vazio — nada para apender"

    # Valida TODAS as linhas antes de escrever uma: um append parcial deixaria
    # o ledger num estado que a próxima sessão não sabe interpretar. O `|| [ -n ]`
    # entrega a última linha sem `\n`, que o `jq -c` abaixo apenda do mesmo jeito.
    line=0; added=0
    while IFS= read -r l || [ -n "$l" ]; do
      line=$((line + 1))
      [ -n "${l//[[:space:]]/}" ] || continue
      added=$((added + 1))   # linha em branco não vira evento no `jq -c` abaixo
      printf '%s' "$l" | jq -e . >/dev/null 2>&1 || die "linha $line não é JSON válido"
      # Um objeto por linha: com dois valores, o `jq -c` abaixo gravaria os dois
      # e só o primeiro passaria pelos campos.
      printf '%s' "$l" | jq -se 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1 \
        || die "linha $line: mais de um valor JSON, ou valor que não é objeto"
      id=$(printf '%s' "$l" | jq -r '.id // empty')
      st=$(printf '%s' "$l" | jq -r '.state // empty')
      ti=$(printf '%s' "$l" | jq -r '.title // empty')
      up=$(printf '%s' "$l" | jq -r '.updated // empty')
      [[ $id =~ ^T[0-9]+$ ]]            || die "linha $line: id '$id' fora do formato T<n>"
      [ -n "$ti" ]                      || die "linha $line: title vazio"
      [[ $up =~ ^[0-9]{4}(-[0-9]{2}){2}$ ]] || die "linha $line: updated '$up' fora de YYYY-MM-DD"
      case " $STATES " in *" $st "*) ;; *) die "linha $line: state '$st' fora de: $STATES" ;; esac
    done <"$tmp"

    # Compacta para uma linha por evento — o formato do ledger é JSONL.
    jq -c . <"$tmp" >>"$file" || die "append falhou"
    echo "ok: $added linha(s) apendada(s) em $file"
    ;;

  *) die "subcomando desconhecido: $cmd" ;;
esac
