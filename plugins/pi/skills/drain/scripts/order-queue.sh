#!/usr/bin/env bash
# Ordena PRs OPEN: empilhamento por baseRef, depois idade; marca overlap de path.
# stdin: JSON { defaultBranch, prs: [{ number, title, isDraft, isCrossRepository,
#   createdAt, url, baseRefName, headRefName, files: [path] }] }
# Sem gh, sem git — testável com fixture.
set -uo pipefail

json=$(cat)
echo "$json" | jq -e 'type == "object"' >/dev/null 2>&1 \
  || { echo "JSON inválido — esperado objeto com defaultBranch e prs" >&2; exit 2; }

# Sem diretório temporário as leituras abaixo saem vazias e a fila viraria
# "draináveis: 0" — que o drain lê como fila vazia, não como erro.
tmp=$(mktemp -d) || { echo "mktemp falhou — sem diretório temporário para ordenar a fila" >&2; exit 3; }
trap 'rm -rf "$tmp"' EXIT

echo "$json" | jq -r --arg d "$(echo "$json" | jq -r '.defaultBranch // "main"')" '
  .prs // [] | .[]
  | (.title // "" | gsub("[\t\n]"; " ")) as $t
  | (.url // "") as $u
  | (.headRefName // "") as $h
  | if .isDraft == true then
      "FORA\tDRAFT\t\(.number)\t\($h)\t\($u)\t\($t)"
    elif .isCrossRepository == true then
      "FORA\tFORK\t\(.number)\t\($h)\t\($u)\t\($t)"
    elif ($h == "main" or $h == "master" or $h == "develop" or $h == $d) then
      "FORA\tPROTEGIDA\t\(.number)\t\($h)\t\($u)\t\($t)"
    else
      "CAND\t\(.number)\t\(.createdAt // "")\t\(.baseRefName // "")\t\($h)\t\($u)\t\($t)"
    end
' >"$tmp/rows"

fora=()
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in FORA$'\t'*) fora+=("${line#*$'\t'}") ;; esac
done <"$tmp/rows"

# Grafo da fila no jq (bash 3.2 do macOS não tem array associativo, #165).
# Candidato = PR fora do FORA, na ordem do stdin. Aresta a→b quando base(b) =
# head(a): b empilha sobre a. Kahn: a cada passo entra o mais antigo (createdAt,
# empate fica com o primeiro do stdin) entre os sem pai pendente; quem sobra
# está num ciclo. Overlap: path em comum com outro PR da fila, na ordem dela.
plan='
  (.defaultBranch // "main") as $d
  | [ .prs // [] | .[]
      | select(.isDraft != true and .isCrossRepository != true)
      | (.headRefName // "") as $h
      | select(($h == "main" or $h == "master" or $h == "develop" or $h == $d) | not)
      | { n: "\(.number)", c: "\(.createdAt // "")", b: "\(.baseRefName // "")", h: "\($h)",
          u: "\(.url // "")", t: (.title // "" | gsub("[\t\n]"; " ")),
          f: [ (.files // [])[] | "\(.)" | select(. != "") ] } ] as $cs
  | [ range($cs | length) ] as $ix
  | def kids($a): [ $ix[] | select($cs[.].n != $cs[$a].n and $cs[.].b == $cs[$a].h) ];
    { indeg: [ $ix[] as $b | [ $ix[] | select($cs[.].n != $cs[$b].n and $cs[$b].b == $cs[.].h) ] | length ],
      placed: [ $ix[] | false ], order: [] }
  | until(
      ([ $ix[] as $i | select((.placed[$i] | not) and .indeg[$i] == 0) | $i ] | length) == 0;
      . as $st
      | (reduce ($ix[] | select(($st.placed[.] | not) and $st.indeg[.] == 0)) as $i
           (null; if . == null or $cs[$i].c < $cs[.].c then $i else . end)) as $best
      | .order += [$best] | .placed[$best] = true
      | reduce kids($best)[] as $k (.; .indeg[$k] -= 1))
  | .order as $o
  | { cs: $cs,
      order: $o,
      ciclo: [ $ix[] as $i | select($o | index([$i]) | not) | $i ],
      overlap: [ $o[] as $x | [ $o[] | select(. != $x)
                   | select(($cs[.].f - ($cs[.].f - $cs[$x].f)) | length > 0)
                   | "#" + $cs[.].n ] | join(" ") ] }
'
q=$(printf '%s' "$json" | jq -c "$plan") \
  || { echo "jq falhou ao ordenar a fila" >&2; exit 3; }

echo "=== FILA (drainável) ==="
printf '%s' "$q" | jq -r '
  if (.order | length) == 0 then "(vazia)"
  else .cs as $cs | .overlap as $ov
    | range(.order | length) as $r | .order[$r] as $i | $cs[$i] as $p
    | "\($r + 1). #\($p.n)  head=\($p.h)  base=\($p.b)  \($p.c)  files=\($p.f | length)",
      "    title: \($p.t)",
      "    url:   \($p.u)",
      (if $ov[$r] != "" then "    overlap: \($ov[$r])" else empty end)
  end'

echo
echo "=== FORA (não entram no prefixo) ==="
if [ "${#fora[@]}" -eq 0 ]; then
  echo "(nenhum)"
else
  for f in "${fora[@]}"; do
    reason=${f%%$'\t'*}
    rest=${f#*$'\t'}
    num=${rest%%$'\t'*}
    rest=${rest#*$'\t'}
    h=${rest%%$'\t'*}
    rest=${rest#*$'\t'}
    u=${rest%%$'\t'*}
    t=${rest#*$'\t'}
    printf '#%s  %s  head=%s\n' "$num" "$reason" "$h"
    printf '    title: %s\n' "$t"
    printf '    url:   %s\n' "$u"
  done
fi

echo
echo "=== CICLO ==="
printf '%s' "$q" | jq -r '
  if (.ciclo | length) == 0 then "(nenhum)"
  else .cs as $cs | .ciclo[] | $cs[.]
    | "#\(.n)  head=\(.h)  base=\(.b)  (ciclo de empilhamento — fora do prefixo)"
  end'

echo
echo "=== RESUMO ==="
echo "draináveis: $(printf '%s' "$q" | jq '.order | length')"
echo "fora: ${#fora[@]}"
echo "ciclo: $(printf '%s' "$q" | jq '.ciclo | length')"
