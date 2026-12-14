#!/usr/bin/env bash
# Conferência do blueprint: confere cada evidência (arquivo, linha, trecho) de uma lista de nós e setas
# contra o conteúdo da raiz. NUNCA escreve na raiz. É trust boundary: a lista vem de um LLM e é tratada
# como não confiável. Uso: check.sh <raiz> <lista.json>. Formas da lista, regras do INVALIDO e da
# conferência (substring literal na linha, movida, quebrada): references/contrato.md.
# Stdout, um token por causa:
#   {"resumo": {confere, movida, quebrada}, "evidencias": […]}       exit 0  (flows: {"fluxos", "achados"})
#   INVALIDO + linhas `caminho-jq: mensagem`                          exit 1
#   USO lista-ausente | raiz-invalida | nao-e-repo-git                exit 2
#   PULADO sem-jq | jq-quebrado | sem-redact | sem-reservados | redacao-falhou | git-falhou |
#          leitura-falhou <arquivo> | inventario-sem-entradas | erro-interno   exit 3
# A lista é copiada uma vez para o diretório de trabalho: toda a conferência lê a cópia.
set -Eeuo pipefail

# --fluxo é o caminho interno de quem já está dentro de {"fluxos": […]}: este script, para cada fluxo, e o
# render.sh, para a folha-índice. Sem ele, uma folha flows solta no topo é INVALIDO.
fluxo=0
if [ $# -eq 3 ] && [ "$3" = --fluxo ]; then fluxo=1; set -- "$1" "$2"; fi
[ $# -eq 2 ] && [ -n "$1" ] && [ -n "$2" ] || { echo "USO check.sh <raiz> <lista.json>"; exit 2; }
[ -d "$1" ] || { echo "USO raiz-invalida"; exit 2; }
[ -f "$2" ] || { echo "USO lista-ausente"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "PULADO sem-jq"; exit 3; }
d=$(cd "$(dirname "$0")" && pwd -P)
[ -r "$d/../../../scripts/redact.sh" ] || { echo "PULADO sem-redact"; exit 3; }
[ -r "$d/reservados.txt" ] || { echo "PULADO sem-reservados"; exit 3; }
# shellcheck source=../../../scripts/redact.sh
. "$d/../../../scripts/redact.sh"
# Falha inesperada nunca sai calada: um token, não um código solto. O fd 9 é o stdout original
# (a função com redirecionamento não o engoliria); subshell sai quieto e o pai é quem fala.
exec 9>&1
trap '[ "$BASH_SUBSHELL" -eq 0 ] || exit 3; echo "PULADO erro-interno" >&9; exit 3' ERR

# jq que não roda (binário quebrado) não pode virar "JSON invalido" nem passar calado.
jq -n 1 >/dev/null 2>&1 || { echo "PULADO jq-quebrado"; exit 3; }

raiz=$(cd "$1" && pwd -P)
# Evidência só vale em arquivo versionado: sem git não há o que conferir.
git -C "$raiz" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "USO nao-e-repo-git"; exit 2; }
# Git que não lista (índice corrompido) não é "arquivo nao versionado".
git -C "$raiz" ls-files >/dev/null 2>&1 || { echo "PULADO git-falhou"; exit 3; }

work=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
# Uma cópia da lista: o que foi validado é o que é lido depois, mesmo que o original mude.
cp "$2" "$work/lista.json" 2>/dev/null || { echo "PULADO leitura-falhou lista"; exit 3; }
lista=$work/lista.json

invalido() { # invalido <linhas>: imprime o token e as linhas, sai 1
  echo "INVALIDO"
  printf '%s\n' "$1"
  exit 1
}

jq -e . "$lista" >/dev/null 2>&1 || invalido ".: JSON invalido"

# Duas folhas num arquivo: assembly = {"folhas": [módulos, build e deploy]}, runtime com schema =
# {"folhas": [peças, ER]}. Cada folha é conferida como uma lista (este mesmo script); o INVALIDO de uma
# folha leva `.folhas[i]` no caminho, e a saída é {"folhas": [<resultado da folha 0>, <resultado da folha 1>]}.
if jq -e 'type == "object" and has("folhas")' "$lista" >/dev/null 2>&1; then
  jq -e '.folhas | type == "array" and length == 2 and all(.[]; type == "object")' "$lista" >/dev/null 2>&1 \
    || invalido ".folhas: array de 2 folhas"
  jq -e '(.folhas | all(.[]; .folha.camada == "assembly" and .folha.tipo == "flowchart"))
         or (.folhas[0].folha.camada == "runtime" and .folhas[0].folha.tipo == "flowchart"
             and .folhas[1].folha.camada == "runtime" and .folhas[1].folha.tipo == "er")' "$lista" >/dev/null 2>&1 \
    || invalido ".folhas: assembly usa 2 folhas flowchart; runtime usa pecas (flowchart) e ER"
  inv=""
  for i in 0 1; do
    jq ".folhas[$i]" "$lista" > "$work/folha$i.json"
    rc=0; o=$(bash "$d/check.sh" "$raiz" "$work/folha$i.json") || rc=$?
    case "$rc" in
      0) printf '%s\n' "$o" > "$work/res$i.json" ;;
      1) inv=$inv${inv:+$'\n'}$(printf '%s\n' "$o" | sed -n '2,$p' | sed "s/^\./.folhas[$i]./") ;;
      *) printf '%s\n' "$o"; exit "$rc" ;;
    esac
  done
  [ -z "$inv" ] || invalido "$inv"
  jq -n --slurpfile a "$work/res0.json" --slurpfile b "$work/res1.json" '{folhas: [$a[0], $b[0]]}'
  exit 0
fi

# Camada flows = {"fluxos": [{"entrada": "<id de inventory.json .entradas>", <folha flows>}, …]}: um fluxo
# por ponto de entrada traçado, até 10. `entrada` existe no inventário e não repete; sem entradas no
# inventário, `fluxos: []`, e com entradas, ao menos um fluxo. Inventário que não se lê é leitura-falhou,
# e sem a chave `entradas` é inventario-sem-entradas, nunca "sem entradas". O agente manda `tipo:
# flowchart`: o tipo final é do render.sh. No lugar de `entrada`, `achado` é o ponto que o agente achou
# sem sinal da coleta ({nome, arquivo, linha, trecho}): a prova dele é conferida como evidência (arquivo
# fora da raiz ou não versionado é INVALIDO), e prova quebrada, ponto já no inventário ou achado repetido
# também; a movida segue, com a linha nova. Cada fluxo é conferido como uma lista (este mesmo script),
# com `.fluxos[i]` no caminho do INVALIDO; a saída é {"fluxos": [<resultado>…], "achados": [{fluxo, status,
# nova_linha}…]}.
if jq -e 'type == "object" and has("fluxos")' "$lista" >/dev/null 2>&1; then
  jq -e '.fluxos | type == "array" and length <= 10 and all(.[]; type == "object")' "$lista" >/dev/null 2>&1 \
    || invalido ".fluxos: array de ate 10 fluxos"
  invf=$raiz/docs/architecture/inventory.json
  { [ -f "$invf" ] && [ ! -L "$invf" ] && [ -r "$invf" ] && jq -e 'type == "object"' "$invf" >/dev/null 2>&1; } \
    || { echo "PULADO leitura-falhou docs/architecture/inventory.json"; exit 3; }
  jq -e '.entradas | type == "array"' "$invf" >/dev/null || { echo "PULADO inventario-sem-entradas"; exit 3; }
  errs=$(jq -r -L "$d" --slurpfile inv "$invf" '
    include "lib";
    [$inv[0].entradas[] | .id] as $ids
    | ($inv[0].entradas | map({key: "\(.arquivo):\(.linha)", value: .id}) | from_entries) as $loc
    | (if (.fluxos | length) == 0 and ($ids | length) > 0 then ".fluxos: ao menos um fluxo (o inventario tem pontos de entrada)" else empty end),
      (.fluxos | to_entries[] | .key as $i | .value as $f | $f.entrada as $e
        | if ($f | has("achado")) then
            (if ($f | has("entrada")) then ".fluxos[\($i)]: entrada ou achado, nunca os dois"
             elif ($f.achado | type) != "object" then ".fluxos[\($i)].achado: deve ser objeto"
             elif ($f.achado.nome | type) != "string" or ($f.achado.nome | length) > 200 or ($f.achado.nome | semctrl | trimmed | length) == 0
             then ".fluxos[\($i)].achado.nome: string de 1 a 200 caracteres"
             elif ($f.achado.linha | type) != "number" or $f.achado.linha != ($f.achado.linha | floor) or $f.achado.linha < 1
             then ".fluxos[\($i)].achado.linha: inteiro >= 1"
             elif $loc["\($f.achado.arquivo):\($f.achado.linha)"] != null
             then ".fluxos[\($i)].achado: ponto ja no inventario (\($loc["\($f.achado.arquivo):\($f.achado.linha)"]))"
             else empty end)
          elif ($e | type) != "string" then ".fluxos[\($i)].entrada: id de ponto de entrada"
          elif ($e | IN($ids[]) | not) then ".fluxos[\($i)].entrada: ponto de entrada fora do inventario"
          else empty end),
      ([.fluxos | to_entries[] | select(.value.achado | type == "object") | {i: .key, k: "\(.value.achado.arquivo):\(.value.achado.linha)"}]
        | group_by(.k)[] | select(length > 1) | .[1:][] | ".fluxos[\(.i)].achado: achado repetido (\(.k))"),
      (.fluxos | to_entries[] | select((.value.folha | type) == "object" and .value.folha.camada == "flows" and .value.folha.tipo != "flowchart")
        | ".fluxos[\(.key)].folha.tipo: flowchart (o tipo final e do gerador)"),
      ([.fluxos | to_entries[] | {i: .key, e: .value.entrada} | select(.e | IN($ids[]))]
        | group_by(.e)[] | select(length > 1) | .[1:][] | ".fluxos[\(.i)].entrada: fluxo repetido para \(.e)"),
      (.fluxos | to_entries[] | select((.value.folha | type) == "object" and .value.folha.camada != "flows")
        | ".fluxos[\(.key)].folha.camada: flows")' "$lista" 2>/dev/null) || invalido ".: estrutura nao validavel"
  [ -z "$errs" ] || invalido "$errs"
  n=$(jq '.fluxos | length' "$lista")
  inv=""; i=0
  : > "$work/fluxos.res"
  while [ "$i" -lt "$n" ]; do
    jq ".fluxos[$i] | del(.entrada, .achado, .fluxos, .folhas)" "$lista" > "$work/fluxo.json"
    rc=0; o=$(bash "$d/check.sh" "$raiz" "$work/fluxo.json" --fluxo) || rc=$?
    case "$rc" in
      0) printf '%s\n' "$o" | jq -c . >> "$work/fluxos.res" ;;
      1) inv=$inv${inv:+$'\n'}$(printf '%s\n' "$o" | sed -n '2,$p' | sed "s/^\./.fluxos[$i]./") ;;
      *) printf '%s\n' "$o"; exit "$rc" ;;
    esac
    i=$((i + 1))
  done
  [ -z "$inv" ] || invalido "$inv"
  # A prova de cada achado é uma evidência: uma lista sintética, um nó por achado, conferida por este
  # mesmo script. O INVALIDO dela volta com `.fluxos[i].achado` no caminho; quebrada é INVALIDO aqui,
  # porque um ponto de entrada sem prova não existe.
  jq '{folha: {camada: "runtime", assunto: "achados", tipo: "flowchart", parcial: false, fora: []},
       nos: [.fluxos | to_entries[] | select(.value | has("achado")) | .value.achado as $a
             | {id: "a\(.key)", rotulo: "achado", fronteira: "processo", status: "observado",
                evidencias: [{arquivo: $a.arquivo, linha: $a.linha, trecho: $a.trecho}]}], setas: []}' "$lista" > "$work/achados.json"
  echo '{"evidencias": []}' > "$work/achados.res"
  if jq -e '.nos | length > 0' "$work/achados.json" >/dev/null; then
    rc=0; o=$(bash "$d/check.sh" "$raiz" "$work/achados.json") || rc=$?
    case "$rc" in
      0) printf '%s\n' "$o" > "$work/achados.res" ;;
      1) invalido "$(printf '%s\n' "$o" | sed -n '2,$p' | jq -R -r --slurpfile n "$work/achados.json" '
           ([$n[0].nos[] | .id | ltrimstr("a")]) as $f
           | (first(capture("^\\.nos\\[(?<j>[0-9]+)\\](\\.evidencias\\[0\\])?(?<r>.*)$")) // null) as $m
           | if $m == null then ".fluxos[].achado" + ltrimstr(".evidencias[]") else ".fluxos[\($f[$m.j | tonumber])].achado" + $m.r end')" ;;
      *) printf '%s\n' "$o"; exit "$rc" ;;
    esac
    q=$(jq -r --slurpfile n "$work/achados.json" '.evidencias[] | select(.status == "quebrada")
      | ".fluxos[\(.elemento | ltrimstr("a"))].achado: prova quebrada (\(.motivo))"' "$work/achados.res")
    [ -z "$q" ] || invalido "$q"
  fi
  jq -s --slurpfile a "$work/achados.res" '{fluxos: ., achados: [$a[0].evidencias[]
    | {fluxo: (.elemento | ltrimstr("a") | tonumber), status, nova_linha}]}' "$work/fluxos.res"
  exit 0
fi

if [ "$fluxo" -eq 0 ] && jq -e '(.folha | type) == "object" and .folha.camada == "flows"' "$lista" >/dev/null 2>&1; then
  invalido ".folha: flows pede o objeto fluxos"
fi

# As defs de lib.jq entram copiadas no começo (sem -L: uma falha do jq aqui é "estrutura nao validavel").
cp "$d/lib.jq" "$work/valida.jq" 2>/dev/null || { echo "PULADO leitura-falhou lib.jq"; exit 3; }
cat >> "$work/valida.jq" <<'JQ'
def isstr: type == "string";
def ctrl: temctrl;
def oklabel($max): isstr and (length >= 1) and (length <= $max) and (ctrl | not);

def evs($p; $st):
  (.evidencias) as $ev
  | if $ev == null then
      (if $st == "observado" then "\($p).evidencias: observado exige ao menos 1 evidencia" else empty end)
    elif ($ev | type) != "array" then "\($p).evidencias: deve ser array"
    else
      (if $st == "observado" and ($ev | length) == 0 then "\($p).evidencias: observado exige ao menos 1 evidencia" else empty end),
      (if ($ev | length) > 5 then "\($p).evidencias: no maximo 5 por elemento" else empty end),
      ($ev | to_entries[] | "\($p).evidencias[\(.key)]" as $q | .value as $v
        | if ($v | type) != "object" then "\($q): deve ser objeto"
          else
            ($v.arquivo as $a
              | if ($a | isstr | not) then "\($q).arquivo: deve ser string"
                elif $a == "" then "\($q).arquivo: vazio"
                elif ($a | startswith("/")) then "\($q).arquivo: caminho absoluto"
                elif ($a | contains("\\")) then "\($q).arquivo: barra invertida"
                elif ($a | ctrl) then "\($q).arquivo: caractere de controle"
                elif ($a | split("/") | any(. == "..")) then "\($q).arquivo: segmento .."
                elif ($a | split("/") | any(ascii_downcase == ".git")) then "\($q).arquivo: dentro de .git"
                else empty end),
            ($v.linha as $l
              | if ($l | type) == "number" and $l == ($l | floor) and $l >= 1 and $l <= 100000000 then empty
                else "\($q).linha: inteiro >= 1" end),
            ($v.trecho as $t
              | if ($t | isstr | not) then "\($q).trecho: deve ser string"
                elif ($t | length) > 1000 or ($t | trimmed | length) > 60 then "\($q).trecho: 1 a 60 caracteres"
                elif ($t | trimmed | length) == 0 then "\($q).trecho: so espacos"
                else empty end)
          end)
    end;

def fronteiras($cam; $tipo):
  if $tipo == "er" then ["tabela"]
  elif $cam == "assembly" then ["modulo", "etapa", "destino"]
  elif $cam == "flows" then ["passo", "armazenamento", "externo", "estado"]
  else ["processo", "armazenamento", "externo"] end;

def elem($p; $kind; $cam; $tipo):
  if type != "object" then "\($p): deve ser objeto"
  else
    (.id | if isstr and test("^[A-Za-z0-9_]+$") then empty else "\($p).id: id invalido (^[A-Za-z0-9_]+$)" end),
    # Entidade do erDiagram começa por letra ou `_`; o id de fluxo também, porque o mesmo fluxo pode sair
    # participante do sequenceDiagram ou estado do stateDiagram-v2 (o tipo é do gerador).
    (.id | if ($tipo == "er" or $cam == "flows") and isstr and test("^[A-Za-z0-9_]+$") and (test("^[A-Za-z_]") | not)
           then "\($p).id: id de " + (if $tipo == "er" then "ER" else "fluxo" end) + " comeca com letra ou _" else empty end),
    # Palavra-chave do Mermaid como id quebra a folha (`end` fecha o subgraph).
    (.id | if isstr and (ascii_downcase | IN($reservados | split("\n") | map(select(length > 0))[]))
           then "\($p).id: id reservado do Mermaid" else empty end),
    (.rotulo | if oklabel(60) then empty else "\($p).rotulo: string de 1 a 60 caracteres sem controle" end),
    (.status | if IN("observado", "inferido") then empty else "\($p).status: observado|inferido" end),
    (if $kind == "no"
      then (.fronteira | if IN(fronteiras($cam; $tipo)[]) then empty else "\($p).fronteira: " + (fronteiras($cam; $tipo) | join("|")) end)
      else empty end),
    evs($p; .status)
  end;

def idsof($c): .[$c] | if type == "array" then to_entries[] | {p: ".\($c)[\(.key)]", id: (.value | if type == "object" then .id else null end)} else empty end;

if type != "object" then ".: deve ser objeto"
else
  (if ([.nos, .setas] | map(arrays | length) | add) > 200 then ".: no maximo 200 elementos (nos + setas)" else empty end),
  (.folha as $f
    | if ($f | type) != "object" then ".folha: deve ser objeto"
      else
        # Esta versão desenha runtime, assembly e flows em flowchart, a folha ER da runtime e os fluxos
        # também em sequence e state.
        (if (($f.camada | IN("runtime", "assembly", "flows")) and $f.tipo == "flowchart") or ($f.camada == "runtime" and $f.tipo == "er")
            or ($f.camada == "flows" and ($f.tipo | IN("sequence", "state")))
         then empty else ".folha: camada/tipo nao suportado nesta versao" end),
        # O assunto vira o H1 do markdown: só letras, números e pontuação simples (sem HTML nem link).
        ($f.assunto | if oklabel(120) and test("^[\\p{L}\\p{N} .,:/_()-]+$") then empty
                      else ".folha.assunto: 1 a 120 caracteres entre letras, numeros e . , : / _ ( ) -" end),
        ($f.parcial | if . == null or type == "boolean" then empty else ".folha.parcial: boolean" end),
        ($f.fora | if . == null or (type == "array" and all(.[]; type == "string")) then empty else ".folha.fora: array de strings" end),
        # Folha parcial (o teto de leituras acabou): `fora` lista o que não foi lido, e só ela tem `fora`.
        # Cada item vai ao markdown (render.sh: sem invisível, redigido e cortado em 120).
        # `fora` de outro tipo já saiu acima; ausente vale [].
        ($f.fora // [] | select(type == "array" and all(.[]; type == "string"))
         | (if length > 50 then ".folha.fora: no maximo 50 itens" else empty end),
           (to_entries[] | select((.value | length) > 200 or (.value | semctrl | trimmed | length) == 0
                                  or (.value | test("[\\p{L}\\p{N}]") | not))
             | ".folha.fora[\(.key)]: string de 1 a 200 caracteres"),
           (to_entries[] | select(.value | test("[\\n\\r]")) | ".folha.fora[\(.key)]: uma linha so"),
           (if $f.parcial == true and length == 0 then ".folha.fora: folha parcial lista o que ficou de fora" else empty end),
           (if $f.parcial != true and length > 0 then ".folha.fora: so na folha parcial (parcial: true)" else empty end))
      end),
  ((.folha | if type == "object" then .camada else null end) as $cam
    | (.folha | if type == "object" then .tipo else null end) as $tipo
    | (if $tipo == "er" and (.nos | type) == "array" and (.nos | length) == 0 then ".nos: folha ER sem tabela" else empty end),
      (if $tipo == "sequence" and (.nos | type) == "array" and (.nos | length) == 0 then ".nos: folha sequence sem participante" else empty end),
      (if $tipo == "state" and (.nos | type) == "array" and ([.nos[] | objects | select(.fronteira == "estado")] | length) < 2
       then ".nos: folha state pede 2 estados" else empty end),
      (.nos | if type != "array" then ".nos: deve ser array"
              else to_entries[] | .key as $i | .value | elem(".nos[\($i)]"; "no"; $cam; $tipo) end),
      (.setas | if type != "array" then ".setas: deve ser array"
                else to_entries[] | .key as $i | .value | elem(".setas[\($i)]"; "seta"; $cam; $tipo) end)),
  ([idsof("nos"), idsof("setas")]
    | map(select((.id | type) == "string" and (.id | test("^[A-Za-z0-9_]+$"))))
    | group_by(.id)[] | select(length > 1) | .[1:][] | "\(.p).id: id duplicado \(.id)"),
  (([.nos | arrays | .[] | objects | .id | strings]) as $nids
    | (.setas | arrays | to_entries[] | .key as $i | (.value | objects) as $s
        | ("de", "para") as $k | $s[$k] as $v
        | select(($v | type) != "string" or ($v | IN($nids[]) | not))
        | ".setas[\($i)].\($k): no inexistente"))
end
JQ

errs=$(jq -r --rawfile reservados "$d/reservados.txt" -f "$work/valida.jq" "$lista" 2>/dev/null) || invalido ".: estrutura nao validavel"
# `linha` com ponto ou expoente (15.0, 1e1) não é inteiro, e o jq 1.6 já normalizou para 15: confere no texto.
if grep -Eq '"linha"[[:space:]]*:[[:space:]]*-?[0-9]*[.eE]' "$lista"; then
  errs=$errs${errs:+$'\n'}'.evidencias[].linha: inteiro >= 1 (sem ponto nem expoente)'
fi
[ -z "$errs" ] || invalido "$errs"

# Rótulo e assunto vão para o desenho: se o redact mexe neles, há segredo. Um texto por linha
# (sem controle, já validado), pelo arquivo, nunca por argv.
jq -r '[.folha.assunto, (.nos[] | .rotulo), (.setas[] | .rotulo)][]' "$lista" > "$work/rot.txt"
jq -r '[".folha.assunto", (.nos | keys[] | ".nos[\(.)].rotulo"), (.setas | keys[] | ".setas[\(.)].rotulo")][]' "$lista" > "$work/rot.paths"
REDACT_MAXCOL=1000000 redact < "$work/rot.txt" > "$work/rot.red" || { echo "PULADO redacao-falhou"; exit 3; }
segr=""
while IFS= read -r rp <&3 && IFS= read -r ro <&4 && IFS= read -r rr <&5; do
  [ "$ro" = "$rr" ] || segr=$segr${segr:+$'\n'}"$rp: contem segredo"
done 3< "$work/rot.paths" 4< "$work/rot.txt" 5< "$work/rot.red"
[ -z "$segr" ] || invalido "$segr"

# --- conferência por evidência ---------------------------------------------------------------
# Um registro por evidência: coleção, índice do elemento, id, tipo, índice da evidência, arquivo, linha.
jq -r '
  [ (.nos | to_entries[] | {c: "nos", k: "no", i: .key, id: .value.id, e: (.value.evidencias // [])}),
    (.setas | to_entries[] | {c: "setas", k: "seta", i: .key, id: .value.id, e: (.value.evidencias // [])}) ]
  | .[] | . as $x | $x.e | to_entries[]
  | [$x.c, $x.i, $x.id, $x.k, .key, .value.arquivo, .value.linha] | @tsv' "$lista" > "$work/rows.tsv"

inside() { case "$1" in "$raiz"|"$raiz"/*) return 0 ;; esac; return 1; }

# noaccess <dir>: o ancestral existente mais fundo de <dir> não tem permissão de busca.
noaccess() {
  local q=$1
  while [ ! -d "$q" ] && [ "$q" != / ] && [ "$q" != . ]; do q=$(dirname "$q"); done
  [ ! -x "$q" ]
}

# resolve <arquivo>: RES = ok|ausente|fora|sem-acesso e RESPATH (caminho real do arquivo regular). Segue
# symlink do último componente à mão (readlink sem -f no BSD); diretório intermediário é
# resolvido pelo `cd … && pwd -P`. Fora da raiz em qualquer salto = fora.
RES=""; RESPATH=""
resolve() {
  local p hops=0 t dir
  RES=""; RESPATH=""
  p=$raiz/$1
  dir=$(cd "$(dirname "$p")" 2>/dev/null && pwd -P) || {
    if noaccess "$(dirname "$p")"; then RES=sem-acesso; else RES=ausente; fi
    return 0
  }
  inside "$dir" || { RES=fora; return 0; }
  p=$dir/$(basename "$p")
  while [ -L "$p" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 40 ] || { RES=ausente; return 0; }
    t=$(readlink "$p")
    case "$t" in /*) ;; *) t=$(dirname "$p")/$t ;; esac
    dir=$(cd "$(dirname "$t")" 2>/dev/null && pwd -P) || {
      case "$t" in
        "$raiz"/*) if noaccess "$(dirname "$t")"; then RES=sem-acesso; else RES=ausente; fi ;;
        *) RES=fora ;;
      esac
      return 0
    }
    inside "$dir" || { RES=fora; return 0; }
    p=$dir/$(basename "$t")
  done
  [ -f "$p" ] || { RES=ausente; return 0; }
  RES=ok; RESPATH=$p
}

# semctrl: caractere invisível (`semctrl` de lib.jq: controle, menos o fim de linha, C1 e bidi) vira
# espaço, nos dois lados da comparação: o render.sh escreve o trecho assim na tabela, e o verify.sh
# compara a tabela com a linha original. C1 e bidi são sequências UTF-8, trocadas por byte.
printf 's/\302[\200-\237]/ /g\ns/\342\200[\216\217\250-\256]/ /g\ns/\342\201[\246-\251]/ /g\n' > "$work/semctrl.sed"
semctrl() { LC_ALL=C tr '\000-\011\013-\037\177' ' ' | LC_ALL=C sed -f "$work/semctrl.sed"; }

# Compara o trecho (arquivo $work/needle) com o arquivo redigido $1, esperando a linha $2.
# Imprime `confere`, `movida <n>` ou `ausente`.
cat > "$work/match.awk" <<'AWK'
BEGIN {
  ok = ((getline needle < nf) > 0)
  if (ok && ((getline extra < nf) > 0)) ok = 0
  close(nf)
  sub(/^[ \t]+/, "", needle); sub(/[ \t]+$/, "", needle)
  if (needle == "") ok = 0
  best = 0; bd = 0; hit = 0
}
ok && index($0, needle) > 0 {
  if (NR == want) { hit = 1; exit }
  dist = (NR > want) ? NR - want : want - NR
  if (best == 0 || dist < bd) { best = NR; bd = dist }
}
END { if (hit) print "confere"; else if (best) print "movida " best; else print "ausente" }
AWK

ckeys=(); cvals=()
: > "$work/res.tsv"
: > "$work/fora.txt"
tab=$(printf '\t')
n=0
while IFS="$tab" read -r c i id k ev arq linha; do
  resolve "$arq"
  if [ "$RES" = sem-acesso ]; then echo "PULADO leitura-falhou $arq"; exit 3; fi
  if [ "$RES" = fora ]; then
    printf '.%s[%s].evidencias[%s].arquivo: fora da raiz\n' "$c" "$i" "$ev" >> "$work/fora.txt"
    continue
  fi
  if [ "$RES" = ausente ]; then
    printf '%s\t%s\t%s\t%s\t%s\t%s\t\t%s\n' "$k" "$id" "$ev" "$arq" "$linha" quebrada arquivo-ausente >> "$work/res.tsv"
    continue
  fi
  # Só arquivo versionado (o caminho real, se passou por symlink) e nunca dentro de .git.
  rel=${RESPATH#"$raiz"/}
  case "/$rel/" in
    */.git/*)
      printf '.%s[%s].evidencias[%s].arquivo: dentro de .git\n' "$c" "$i" "$ev" >> "$work/fora.txt"; continue ;;
  esac
  git --literal-pathspecs -C "$raiz" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 || {
    printf '.%s[%s].evidencias[%s].arquivo: nao versionado\n' "$c" "$i" "$ev" >> "$work/fora.txt"; continue
  }
  # Cache do arquivo redigido, por caminho real.
  red=""; j=0; total=${#ckeys[@]}
  while [ "$j" -lt "$total" ]; do
    if [ "${ckeys[$j]}" = "$RESPATH" ]; then red=${cvals[$j]}; break; fi
    j=$((j + 1))
  done
  if [ -z "$red" ]; then
    n=$((n + 1)); red=$work/f$n.red
    [ -r "$RESPATH" ] || { echo "PULADO leitura-falhou $arq"; exit 3; }
    REDACT_MAXCOL=1000000 redact < "$RESPATH" | semctrl > "$red" || { echo "PULADO redacao-falhou"; exit 3; }
    ckeys[${#ckeys[@]}]=$RESPATH; cvals[${#cvals[@]}]=$red
  fi
  # Trecho: do arquivo da lista, redigido, por arquivo (nunca em argv).
  { jq -j ".${c}[${i}].evidencias[${ev}].trecho" "$lista"; printf '\n'; } \
    | REDACT_MAXCOL=1000000 redact | semctrl > "$work/needle" || { echo "PULADO redacao-falhou"; exit 3; }
  r=$(LC_ALL=C awk -v nf="$work/needle" -v want="$linha" -f "$work/match.awk" "$red")
  case "$r" in
    confere) printf '%s\t%s\t%s\t%s\t%s\t%s\t\t\n' "$k" "$id" "$ev" "$arq" "$linha" confere >> "$work/res.tsv" ;;
    movida\ *) printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t\n' "$k" "$id" "$ev" "$arq" "$linha" movida "${r#movida }" >> "$work/res.tsv" ;;
    *) printf '%s\t%s\t%s\t%s\t%s\t%s\t\t%s\n' "$k" "$id" "$ev" "$arq" "$linha" quebrada trecho-ausente >> "$work/res.tsv" ;;
  esac
done < "$work/rows.tsv"

[ ! -s "$work/fora.txt" ] || invalido "$(cat "$work/fora.txt")"

jq -R -s '
  split("\n") | map(select(length > 0) | split("\t"))
  | map({elemento: .[1], tipo: .[0], indice: (.[2] | tonumber), arquivo: .[3], linha: (.[4] | tonumber),
         status: .[5], nova_linha: (if (.[6] // "") == "" then null else (.[6] | tonumber) end),
         motivo: (if (.[7] // "") == "" then null else .[7] end)}) as $e
  | {resumo: {confere: ($e | map(select(.status == "confere")) | length),
              movida: ($e | map(select(.status == "movida")) | length),
              quebrada: ($e | map(select(.status == "quebrada")) | length)},
     evidencias: $e}' "$work/res.tsv"
