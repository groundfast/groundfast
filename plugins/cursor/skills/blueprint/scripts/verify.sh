#!/usr/bin/env bash
# Conferência do desenho commitado (doc viva do blueprint). Lê as tabelas `## Evidências` e
# `### Evidências` (uma por folha) de <raiz>/docs/architecture/*.md (runtime.md, assembly.md e flows.md,
# com a folha-índice e os fluxos: as que o render.sh escreve), confere cada evidência com o
# check.sh, roda a coleta de novo (collect.sh --stdout, sem escrever) e acusa as peças sem caixa.
# Sem --fix NUNCA escreve. Com --fix grava só a linha nova das provas movidas (célula da tabela e
# rótulo do Mermaid), nunca a quebrada. Uso: verify.sh <raiz> [--fix]
# Stdout, um token por causa. A primeira linha é o veredito; as seguintes, uma por achado, em TSV:
#   OK conferidas=<n> corrigidas=<n>                                         exit 0
#   DIVERGE conferidas=<n> movidas=<n> quebradas=<n> sem-caixa=<n> corrigidas=<n>   exit 1
#     movida|corrigida <md> <linha-no-md> <elemento> <arquivo:linha> <nova-linha>
#     quebrada         <md> <linha-no-md> <elemento> <arquivo:linha> <motivo>
#     sem-caixa        <peça> <origem> <arquivo:linha>
#   INVALIDO + linhas `<md>:<linha> <elemento>…` (do check.sh: tabela editada à mão)   exit 1
#   USO sem-desenho | tabela-ilegivel <md> | raiz-invalida | nao-e-repo-git | destino-fora-da-raiz …  exit 2
#   PULADO … (do check.sh ou do collect.sh) | escrita-falhou | erro-interno   exit 3
# Peça sem caixa: peça do inventário novo que nenhuma evidência conferida do desenho cita.
# Coberta = o id da peça é id de um elemento do desenho, ou uma evidência conferida a cita (`cita`
# de lib.jq). Uma folha de
# runtime.md sem elemento (`Nada encontrado`) cobre as peças de manifest: pacote não é processo. A
# tabela do `schema` do inventário segue a mesma ideia: coberta quando o id dela é id de um elemento
# de uma folha ER, ou uma evidência conferida cita o arquivo:linha dela (`sem-caixa <id> <origem> …`).
# Evidência quebrada não conta como caixa. O texto do desenho e do repo é
# dado: nada é executado, e todo campo impresso passa sem caractere de controle.
# Cada tabela é refeita em lista sintética (um nó por elemento, formato runtime: a conferência não
# depende da camada) e conferida pelo check.sh, que é a única lógica de conferência. Linha de
# tabela que não casa o padrão (sem crase, sem `:linha`, colunas a menos) é `quebrada
# celula-ilegivel`; espaços de alinhamento e CRLF são aceitos. Seção Evidências sem cabeçalho de
# tabela legível: USO tabela-ilegivel <md>. Nenhum .md com seção Evidências: USO sem-desenho.
# Um inventory.json commitado com `path` vale o mesmo --path na coleta nova.
# --fix recusa o arquivo cujo rótulo do Mermaid não bate com a tabela (a prova segue `movida`).
# O ponto achado pelo agente (`achado: true` no inventory.json commitado) tem a prova conferida do mesmo
# jeito; o achado dele leva o inventory.json no lugar do md, e --fix grava a linha nova no inventário.
set -Eeuo pipefail

fix=0
[ $# -ge 1 ] && [ -n "$1" ] || { echo "USO verify.sh <raiz> [--fix]"; exit 2; }
if [ $# -eq 2 ] && [ "$2" = --fix ]; then fix=1
elif [ $# -ne 1 ]; then echo "USO verify.sh <raiz> [--fix]"; exit 2; fi
[ -d "$1" ] || { echo "USO raiz-invalida"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "PULADO sem-jq"; exit 3; }
d=$(cd "$(dirname "$0")" && pwd -P)
# Falha inesperada nunca sai calada: um token, não um código solto (padrão do check.sh).
exec 9>&1
trap '[ "$BASH_SUBSHELL" -eq 0 ] || exit 3; echo "PULADO erro-interno" >&9; exit 3' ERR
jq -n 1 >/dev/null 2>&1 || { echo "PULADO jq-quebrado"; exit 3; }

raiz=$(cd "$1" && pwd -P)
git -C "$raiz" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "USO nao-e-repo-git"; exit 2; }
arq=$raiz/docs/architecture
if [ -L "$raiz/docs" ] || [ -L "$arq" ]; then echo "USO destino-fora-da-raiz"; exit 2; fi

work=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-verify.XXXXXX") || { echo "PULADO escrita-falhou"; exit 3; }
tmpf=""
trap 'rm -rf "$work" ${tmpf:+"$tmpf"}' EXIT

# --- programas jq ----------------------------------------------------------------------------
# As defs de formato (esc, brloc, cs, semctrl…) vêm de lib.jq, as mesmas do render.sh.
# parse.jq: md bruto -> {sheets: […]}. Uma folha por seção `## Evidências` / `### Evidências`
# (runtime tem uma; assembly, uma por folha). Linha de tabela que não casa o padrão vira `ruim`
# (celula-ilegivel), nunca some. Espaços em volta de `|` e CR no fim da linha são aceitos.
cat > "$work/parse.jq" <<'JQ'
include "lib";
# capture sem casamento não produz saída: first(…, null) devolve null no lugar.
def cap($re): first(capture($re), null);
def unspan:
  cap("^(?<f>`+)") as $f
  | if $f == null then null
    else ($f.f | length) as $n
      | .[$n:(length - $n)]
      | if length >= 2 and startswith(" ") and endswith(" ") then .[1:length - 1] else . end end;
(split("\n") | map(sub("\r$"; ""))) as $L
| [ range(0; $L | length) | select($L[.] | test("^#{2,3} Evidências *$")) ] as $hs
| {sheets: [ $hs[] as $h
    | ([range(0; $h) | select($L[.] == "```mermaid")] | last) as $ms
    | (if $ms == null then null else ([range($ms + 1; $h) | select($L[.] == "```")] | first) end) as $me
    | ([range($h + 1; $L | length) | select($L[.] | test("[^ ]"))] | first) as $t0
    | (if $t0 == null then []
       else ([range($t0; $L | length) | select($L[.] | test("^ *\\|") | not)] | first) as $te
         | [range($t0; $te // ($L | length))] end) as $T
    | if ($T | length) == 0 or ($L[$T[0]] | test("^ *\\| *Elemento *\\| *Evidência *\\| *Trecho *\\| *$") | not)
      then {h: $h, ilegivel: true}
      else
        ([ $T[1:][] | . as $n | select($L[$n] | test("^ *\\|[ :|-]*\\| *$") | not)
           | ($L[$n] | sub("^ +"; "") | sub(" +$"; "")) as $ln
           | ($ln | cap("^\\| *(?<id>[A-Za-z0-9_]+) *\\| *(?<loc>.+?) *\\| *(?<tr>.*?) *\\|$")) as $m
           | if $m == null then {n: $n, id: "-", ruim: true}
             elif $m.loc == "inferido" then {n: $n, id: $m.id, inf: true}
             else ($m.loc | unspan | if . == null then null else cap("^(?<a>.+):(?<l>[0-9]+)$") end) as $c
               | ($m.tr | unspan | if . == null then null else gsub("\\\\\\|"; "|") end) as $t
               | if $c == null or $t == null or ($t | trimmed | length) == 0
                 then {n: $n, id: $m.id, ruim: true}
                 else {n: $n, id: $m.id, arquivo: $c.a, linha: ($c.l | tonumber), trecho: $t} end
             end ]) as $P
        | (reduce $P[].id as $i ([]; if index($i) then . else . + [$i] end)) as $ids
        | ($P | to_entries | map(.key as $k | .value as $r
              | if ($r.inf or $r.ruim) then $r
                else $r + {sid: "e\($ids | index($r.id))",
                           k: ([$P[:$k][] | select(.id == $r.id and (.inf | not) and (.ruim | not))] | length)} end)) as $Q
        | (if $ms == null then null else $L[$ms + 1] end) as $cab
        | {h: $h, ms: $ms, me: $me, er: ($cab == "erDiagram"),
           tipo: (if $cab == "erDiagram" then "er" elif $cab == "sequenceDiagram" then "sequence"
                  elif $cab == "stateDiagram-v2" then "state" else "flowchart" end),
           elems: $ids, rows: $Q,
           lista: {folha: {camada: "runtime", assunto: "x", tipo: "flowchart", parcial: false, fora: []},
                   nos: ($ids | to_entries | map(.key as $i | .value as $id
                          | [ $Q[] | select(.id == $id and .sid != null) | {arquivo, linha, trecho} ] as $ev
                          | {id: "e\($i)", rotulo: "x", fronteira: "processo",
                             status: (if ($ev | length) > 0 then "observado" else "inferido" end),
                             evidencias: $ev})),
                   setas: []}}
      end ]}
JQ

# junta.jq: resultado do check + folha do parse -> {md, folha, elems, rows com status}.
cat > "$work/junta.jq" <<'JQ'
$c[0] as $C | $p[0] as $P
| {md: $md, ms: $P.ms, me: $P.me, er: $P.er, tipo: $P.tipo, elems: $P.elems, corrigida: false,
   rows: [ $P.rows[] | select(.inf | not)
           | if .ruim then {n, id, arquivo: "-", linha: 0, status: "quebrada", motivo: "celula-ilegivel"}
             else . as $r
               | ($C.evidencias | map(select(.elemento == $r.sid and .indice == $r.k)) | .[0]) as $e
               | {n, id, k, arquivo, linha, trecho, status: $e.status, nova_linha: $e.nova_linha, motivo: $e.motivo} end ]}
JQ

# fix.jq: md bruto + $res (as folhas do md) -> md com a linha nova das movidas (tabela e rótulo).
# Qualquer inconsistência (célula ou rótulo não achado, contagem de setas) aborta o arquivo inteiro.
# Cada tipo de folha tem o seu nó, a sua seta e o seu sufixo `arquivo:linha` (lib.jq), que fecha com aspas
# (flowchart, ER, estado) ou no fim da linha (participante, mensagem, transição).
cat > "$work/fix.jq" <<'JQ'
include "lib";
def rep($s; $r): split($s) | join($r);
# [regex do nó com o id em `id`, regex da seta]
def formas($t):
  if $t == "er" then ["^  (?<id>[A-Za-z0-9_]+)\\[\"", "^  [A-Za-z0-9_]+ \\}o(--|\\.\\.)\\|\\| [A-Za-z0-9_]+ : \""]
  elif $t == "sequence" then ["^  participant (?<id>[A-Za-z0-9_]+) as ", "^  [A-Za-z0-9_]+(->>|-->>)[A-Za-z0-9_]+: "]
  elif $t == "state" then ["^  state \".*\" as (?<id>[A-Za-z0-9_]+)$", "^  [A-Za-z0-9_]+ --> [A-Za-z0-9_]+ : "]
  else ["^ {4}(?<id>[A-Za-z0-9_]+)\\[\"", "^  [A-Za-z0-9_]+ (-->|-\\.->)\\|\""] end;
# [sufixo, fecho] do rótulo de um nó ou de uma seta: o fecho vazio é o fim da linha.
def sufixo($t; $no):
  if $t == "er" then [erloc, "\""]
  elif $t == "sequence" then [sqloc, ""]
  elif $t == "state" then (if $no then [sqloc, "\""] else [sqloc, ""] end)
  else [brloc, "\""] end;
def troca($velho; $novo; $t; $no):
  ($velho | sufixo($t; $no)) as [$sv, $f] | ($novo | sufixo($t; $no))[0] as $sn
  | if $f == "" then
      (if endswith($sv) | not then error("rotulo") else .[0:(length - ($sv | length))] + $sn end)
    else
      (if contains($sv + $f) | not then error("rotulo") else rep($sv + $f; $sn + $f) end)
    end;
def folha($S):
  . as $L
  | ($S.tipo // (if $S.er then "er" else "flowchart" end)) as $t
  | [$S.rows[] | select(.status == "movida")] as $mv
  | if ($mv | length) == 0 then $L
    elif $S.ms == null or $S.me == null then error("mermaid")
    else
      [range($S.ms + 1; $S.me)] as $R
      | formas($t) as [$fn, $fs]
      | ($R | map(select($L[.] | test($fn))) | map({key: ($L[.] | capture($fn).id), value: .}) | from_entries) as $nodeidx
      | ($R | map(select($L[.] | test($fs)))) as $edgeidx
      | ($S.elems | map(select($nodeidx[.] == null))) as $edges
      | if ($edges | length) != ($edgeidx | length) then error("setas") else . end
      | reduce $mv[] as $m ($L;
          if (.[$m.n] | test(":\($m.linha)`+ *\\|")) | not then error("celula") else . end
          | .[$m.n] |= sub(":\($m.linha)(?<z>`+ *\\|)"; ":\($m.nova_linha)\(.z)")
          | if $m.k == 0 then
              ($nodeidx[$m.id] != null) as $no
              | (if $no then $nodeidx[$m.id] else $edgeidx[($edges | index($m.id))] end) as $li
              | .[$li] |= troca("\($m.arquivo):\($m.linha)"; "\($m.arquivo):\($m.nova_linha)"; $t; $no)
            else . end)
    end;
split("\n") as $L
| reduce $res[0][] as $S ($L; folha($S))
| join("\n")
JQ

# relatorio.jq: res de cada folha + inventário novo -> veredito e achados. $res = array dos res.
cat > "$work/relatorio.jq" <<'JQ'
include "lib";
def s: tostring | semctrl;
[ $res[0][] as $f | $f.rows[] | . + {md: $f.md, corr: $f.corrigida} ] as $rows
| ($rows | map(select(.status == "confere")) | length) as $conf
| ($rows | map(select(.status == "movida" and .corr)) | length) as $corr
| ($rows | map(select(.status == "movida" and (.corr | not)))) as $mov
| ($rows | map(select(.status == "quebrada"))) as $qb
| [ $res[0][] | select(.er | not) | .elems[] ] as $ids
| [ $res[0][] | select(.er) | .elems[] ] as $erids
| ([ $res[0][] | select((.elems | length) == 0 and (.md | endswith("/runtime.md"))) ] | length > 0) as $rtvazio
| [ $rows[] | select((.status == "confere" or .status == "movida") and .md != "docs/architecture/inventory.json")
    | {a: .arquivo, l: (.nova_linha // .linha)} ] as $E
| def coberta($p): ($ids | index($p.id)) != null or ($rtvazio and $p.origem == "manifest") or ($E | any(cita($p; $inv[0])));
  def tcoberta($t): ($erids | index($t.id)) != null or ($E | any(.a == $t.arquivo and .l == $t.linha));
  (($inv[0].pecas | map(select(coberta(.) | not))) + ($inv[0].schema | map(select(tcoberta(.) | not)))) as $sem
| (if ($mov | length) + ($qb | length) + ($sem | length) == 0
   then "OK conferidas=\($conf) corrigidas=\($corr)"
   else "DIVERGE conferidas=\($conf) movidas=\($mov | length) quebradas=\($qb | length) sem-caixa=\($sem | length) corrigidas=\($corr)" end),
  ($rows[] | select(.status == "movida") | [(if .corr then "corrigida" else "movida" end), (.md | s), (.n + 1), (.id | s), "\(.arquivo | s):\(.linha)", .nova_linha] | @tsv),
  ($qb[] | [ "quebrada", (.md | s), (.n + 1), (.id | s), "\(.arquivo | s):\(.linha)", (.motivo | s)] | @tsv),
  ($sem[] | [ "sem-caixa", (.id | s), (.origem | s), "\(.arquivo | s):\(.linha)"] | @tsv)
JQ

# INVALIDO do check.sh sobre uma folha sintética: `.nos[j].evidencias[m]…` vira `<md>:<linha> <elemento>…`,
# a linha da tabela (ou do inventory.json) que o leitor abre; o resto passa como veio.
invalido_folha() {
  echo "INVALIDO"
  printf '%s\n' "$1" | sed -n '2,$p' | jq -R -r -L "$d" --slurpfile p "$work/sheet.json" --arg md "$2" '
    include "lib";
    . as $l
    | (first(capture("^\\.nos\\[(?<j>[0-9]+)\\]\\.evidencias\\[(?<m>[0-9]+)\\](?<r>.*)$")) // null) as $c
    | if $c == null then $l
      else ([$p[0].rows[] | select(.sid == "e\($c.j)" and .k == ($c.m | tonumber))] | first) as $r
        | if $r == null then $l else "\($md):\($r.n + 1) \($r.id | tostring | semctrl)\($c.r)" end end' \
    || { echo "PULADO erro-interno" >&9; exit 3; }
  exit 1
}

# --- conferência por desenho -----------------------------------------------------------------
mds=()
if [ -d "$arq" ]; then
  while IFS= read -r f; do
    [ -f "$f" ] && [ ! -L "$f" ] && grep -qE '^#{2,3} Evidências[[:space:]]*$' "$f" && mds+=("$f")
  done < <(LC_ALL=C find "$arq" -maxdepth 1 -type f -name '*.md' 2>/dev/null | LC_ALL=C sort)
fi
nmd=0
for md in ${mds[@]+"${mds[@]}"}; do
  nmd=$((nmd + 1))
  rel=docs/architecture/$(printf '%s' "${md##*/}" | LC_ALL=C tr -d '\000-\037\177')
  jq -R -s -L "$d" -f "$work/parse.jq" "$md" > "$work/p.json" 2>/dev/null || { echo "PULADO erro-interno"; exit 3; }
  nsheets=$(jq '.sheets | length' "$work/p.json")
  k=0
  : > "$work/folhas.$nmd"
  while [ "$k" -lt "$nsheets" ]; do
    jq ".sheets[$k]" "$work/p.json" > "$work/sheet.json"
    # Seção Evidências sem cabeçalho de tabela legível: token próprio, nunca silêncio.
    if jq -e '.ilegivel' "$work/sheet.json" >/dev/null; then echo "USO tabela-ilegivel $rel"; exit 2; fi
    jq '.lista' "$work/sheet.json" > "$work/lista.json"
    rc=0; chk=$(bash "$d/check.sh" "$raiz" "$work/lista.json") || rc=$?
    [ "$rc" -ne 1 ] || invalido_folha "$chk" "$rel"
    if [ "$rc" -ne 0 ]; then printf '%s\n' "$chk"; exit "$rc"; fi
    printf '%s\n' "$chk" > "$work/chk.json"
    jq -n -c --arg md "$rel" --slurpfile p "$work/sheet.json" --slurpfile c "$work/chk.json" -f "$work/junta.jq" >> "$work/folhas.$nmd"
    k=$((k + 1))
  done
  jq -s '.' "$work/folhas.$nmd" > "$work/res.$nmd.json"
  if [ "$fix" -eq 1 ] && jq -e 'any(.[]; .rows | any(.status == "movida"))' "$work/res.$nmd.json" >/dev/null; then
    if jq -R -s -j -L "$d" --slurpfile res "$work/res.$nmd.json" -f "$work/fix.jq" "$md" > "$work/novo.md" 2>/dev/null; then
      if ! cmp -s "$md" "$work/novo.md"; then
        # Escrita atômica no mesmo diretório; cp -p herda modo e dono do original.
        tmpf=$(mktemp "$arq/.verify.XXXXXX" 2>/dev/null) || { tmpf=""; echo "PULADO escrita-falhou"; exit 3; }
        { cp -p "$md" "$tmpf" && cat "$work/novo.md" > "$tmpf" && mv -f "$tmpf" "$md"; } 2>/dev/null || { echo "PULADO escrita-falhou"; exit 3; }
        tmpf=""
      fi
      jq 'map(.corrigida = true)' "$work/res.$nmd.json" > "$work/res.tmp" && mv "$work/res.tmp" "$work/res.$nmd.json"
    fi
  fi
done
[ "$nmd" -gt 0 ] || { echo "USO sem-desenho"; exit 2; }

# --- achados do agente no inventory.json commitado ---------------------------------------------
# Cada ponto `achado: true` traz a prova dele (arquivo, linha, trecho): uma lista sintética, conferida
# pelo check.sh como as tabelas. O achado sai com md = o inventory.json e a linha do `"id"` dele; arquivo
# fora da raiz ou não versionado é o INVALIDO do check.sh, e --fix grava a linha nova no inventário.
invc=$arq/inventory.json
if [ -f "$invc" ] && [ ! -L "$invc" ] && jq -e 'type == "object" and ([.entradas | arrays | .[] | objects | select(.achado == true)] | length > 0)' "$invc" >/dev/null 2>&1; then
  nmd=$((nmd + 1))
  jq -R -s --slurpfile inv "$invc" '
    split("\n") as $L
    | [$inv[0].entradas[] | objects | select(.achado == true)] as $A
    | {ms: null, me: null, er: false, tipo: "inventario", elems: [],
       rows: [range(0; $A | length) as $j | $A[$j]
              | ("\"id\": " + (.id | tojson)) as $pid
              | {n: ([range(0; $L | length) | select($L[.] | sub("^ +"; "") | startswith($pid))] | first // 0),
                 id: (.id | tostring), arquivo, linha, trecho, sid: "e\($j)", k: 0}],
       lista: {folha: {camada: "runtime", assunto: "x", tipo: "flowchart", parcial: false, fora: []},
               nos: [range(0; $A | length) as $j | $A[$j]
                     | {id: "e\($j)", rotulo: "x", fronteira: "processo", status: "observado",
                        evidencias: [{arquivo, linha, trecho}]}], setas: []}}' "$invc" > "$work/sheet.json" 2>/dev/null \
    || { echo "PULADO erro-interno"; exit 3; }
  jq '.lista' "$work/sheet.json" > "$work/lista.json"
  rc=0; chk=$(bash "$d/check.sh" "$raiz" "$work/lista.json") || rc=$?
  [ "$rc" -ne 1 ] || invalido_folha "$chk" docs/architecture/inventory.json
  if [ "$rc" -ne 0 ]; then printf '%s\n' "$chk"; exit "$rc"; fi
  printf '%s\n' "$chk" > "$work/chk.json"
  jq -n -c --arg md docs/architecture/inventory.json --slurpfile p "$work/sheet.json" --slurpfile c "$work/chk.json" -f "$work/junta.jq" \
    | jq -s '.' > "$work/res.$nmd.json"
  if [ "$fix" -eq 1 ] && jq -e 'any(.[]; .rows | any(.status == "movida"))' "$work/res.$nmd.json" >/dev/null; then
    jq -S --slurpfile res "$work/res.$nmd.json" '
      ([$res[0][].rows[] | select(.status == "movida") | {key: .id, value: .nova_linha}] | from_entries) as $M
      | .entradas |= map(if type == "object" and .achado == true and $M[.id] != null then .linha = $M[.id] else . end)' "$invc" > "$work/inv.fix" 2>/dev/null \
      || { echo "PULADO erro-interno"; exit 3; }
    if ! cmp -s "$invc" "$work/inv.fix"; then
      tmpf=$(mktemp "$arq/.verify.XXXXXX" 2>/dev/null) || { tmpf=""; echo "PULADO escrita-falhou"; exit 3; }
      { cp -p "$invc" "$tmpf" && cat "$work/inv.fix" > "$tmpf" && mv -f "$tmpf" "$invc"; } 2>/dev/null || { echo "PULADO escrita-falhou"; exit 3; }
      tmpf=""
    fi
    jq 'map(.corrigida = true)' "$work/res.$nmd.json" > "$work/res.tmp" && mv "$work/res.tmp" "$work/res.$nmd.json"
  fi
fi

# --- coleta de novo, sem escrever ------------------------------------------------------------
# Um inventário committed com --path vale o mesmo recorte na coleta nova.
extra=()
pth=$(jq -r '.path // empty' "$arq/inventory.json" 2>/dev/null || true)
[ -z "$pth" ] || extra=(--path "$pth")
rc=0; inv=$(bash "$d/collect.sh" "$raiz" --stdout ${extra[@]+"${extra[@]}"}) || rc=$?
if [ "$rc" -ne 0 ]; then printf '%s\n' "$inv"; exit "$rc"; fi
printf '%s\n' "$inv" > "$work/inv.json"

jq -s 'add' "$work"/res.[0-9]*.json > "$work/res.all.json"
jq -n -r -L "$d" --slurpfile res "$work/res.all.json" --slurpfile inv "$work/inv.json" \
  -f "$work/relatorio.jq" > "$work/out.txt" 2>/dev/null || { echo "PULADO erro-interno"; exit 3; }
cat "$work/out.txt"
case "$(sed -n 1p "$work/out.txt")" in OK\ *) exit 0 ;; *) exit 1 ;; esac
