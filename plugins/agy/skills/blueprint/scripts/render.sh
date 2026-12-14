#!/usr/bin/env bash
# Gerador do blueprint: o único caminho que escreve Mermaid. Confere a lista com o check.sh e desenha só o
# que ficou conferido, em <raiz>/docs/architecture/<camada>.md (flows: também o achado do agente no
# inventory.json). Uso: render.sh <raiz> <lista.json> [--nomeado <ponto>]. Formas da lista, desenho,
# escolha e tipo dos fluxos e fluxo nomeado: references/contrato.md. Determinístico, sem data.
# Stdout, um token por causa:
#   OK docs/architecture/<camada>.md inferidos=<n elementos> movidas=<n evidências> parciais=<n folhas desta corrida>   exit 0
#   INVALIDO + linhas `caminho-jq: mensagem`                                          exit 1
#   USO destino-fora-da-raiz | fluxo-invalido | nomeado-sem-flows | indice-ilegivel docs/architecture/flows.md |
#       indice-desatualizado docs/architecture/flows.md | … (do check.sh)              exit 2
#   PULADO sem-jq | jq-quebrado | sem-redact | sem-reservados | redacao-falhou | git-falhou |
#          leitura-falhou <arquivo> | inventario-sem-schema | inventario-sem-entradas |
#          escrita-falhou | erro-interno                                               exit 3
set -Eeuo pipefail

# O modo nomeado vem do número de argumentos, nunca do valor: `--nomeado ''` é fluxo-invalido.
nomeado=""; tem_nomeado=0
if [ $# -eq 4 ] && [ "$3" = --nomeado ]; then nomeado=$4; tem_nomeado=1; set -- "$1" "$2"; fi
[ $# -eq 2 ] && [ -n "$1" ] && [ -n "$2" ] || { echo "USO render.sh <raiz> <lista.json> [--nomeado <ponto>]"; exit 2; }
[ "$tem_nomeado" -eq 0 ] || [[ "$nomeado" =~ ^pe_[A-Za-z0-9_]+$ ]] || { echo "USO fluxo-invalido"; exit 2; }
d=$(cd "$(dirname "$0")" && pwd -P)

work=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-render.XXXXXX") || { echo "PULADO escrita-falhou"; exit 3; }
tmpf=""; tinv=""
trap 'rm -rf "$work" ${tmpf:+"$tmpf"} ${tinv:+"$tinv"}' EXIT
# Falha inesperada nunca sai calada: um token, não um código solto. O fd 9 é o stdout original
# (a função com redirecionamento não o engoliria); subshell sai quieto e o pai é quem fala.
exec 9>&1
trap '[ "$BASH_SUBSHELL" -eq 0 ] || exit 3; echo "PULADO erro-interno" >&9; exit 3' ERR

# A lista é copiada uma vez: o check e o desenho leem a mesma cópia (sem troca no meio).
lista=$2
if [ -f "$2" ]; then
  cp "$2" "$work/lista.json" 2>/dev/null || { echo "PULADO leitura-falhou lista"; exit 3; }
  lista=$work/lista.json
fi

rc=0
chk=$(bash "$d/check.sh" "$1" "$lista") || rc=$?
if [ "$rc" -ne 0 ]; then printf '%s\n' "$chk"; exit "$rc"; fi

# O check.sh já garantiu jq e redact.
# shellcheck source=../../../scripts/redact.sh
. "$d/../../../scripts/redact.sh"

raiz=$(cd "$1" && pwd -P)

invalido() { echo "INVALIDO"; echo "$1"; exit 1; }
# Folhas: uma lista (runtime) ou as duas de {"folhas": […]} (assembly; runtime com ER). Cada folha
# ganha seu arquivo de lista e o seu resultado da conferência.
multi=0
listas=()
if jq -e 'has("fluxos")' "$lista" >/dev/null; then
  # Camada flows: a folha-índice e os 3 fluxos escolhidos (bloco flows, abaixo).
  modo=flows; multi=1
elif jq -e 'has("folhas")' "$lista" >/dev/null; then
  [ "$tem_nomeado" -eq 0 ] || { echo "USO nomeado-sem-flows"; exit 2; }
  multi=1
  # O check.sh já recusou qualquer forma que não seja assembly (2 flowchart) ou runtime (peças e ER).
  modo=$(jq -r '.folhas[0].folha.camada' "$lista")
  for i in 0 1; do
    jq ".folhas[$i]" "$lista" > "$work/folha$((i + 1)).json"
    printf '%s\n' "$chk" | jq ".folhas[$i]" > "$work/chk$((i + 1)).json"
    listas+=("$work/folha$((i + 1)).json")
  done
else
  [ "$tem_nomeado" -eq 0 ] || { echo "USO nomeado-sem-flows"; exit 2; }
  # Folha flows solta o check.sh já recusa; o guard abaixo é a 2ª linha de defesa.
  modo=$(jq -r '.folha.camada' "$lista")
  case "$modo" in
    runtime) ;;
    assembly) invalido ".folha: assembly pede o objeto folhas com 2 folhas" ;;
    flows) invalido ".folha: flows pede o objeto fluxos" ;;
    *) invalido ".folha: camada/tipo nao suportado nesta versao" ;;
  esac
  jq -e '.folha.tipo == "flowchart"' "$lista" >/dev/null || invalido ".folha: camada/tipo nao suportado nesta versao"
  cp "$lista" "$work/folha1.json"
  printf '%s\n' "$chk" > "$work/chk1.json"
  listas=("$work/folha1.json")
fi
if [ -L "$raiz/docs" ] || [ -L "$raiz/docs/architecture" ]; then echo "USO destino-fora-da-raiz"; exit 2; fi
# A folha ER existe só com schema: o inventário da mesma coleta decide. Com as duas folhas, inventário
# que não se lê é `leitura-falhou` e o que não tem a chave `schema` é `inventario-sem-schema`, nunca
# "sem schema". Com uma folha só, o inventário que tem schema pede as duas.
if [ "$modo" = runtime ]; then
  invf=$raiz/docs/architecture/inventory.json
  if [ "$multi" -eq 1 ]; then
    { [ -f "$invf" ] && [ ! -L "$invf" ] && [ -r "$invf" ] && jq -e . "$invf" >/dev/null 2>&1; } \
      || { echo "PULADO leitura-falhou docs/architecture/inventory.json"; exit 3; }
    jq -e '.schema | type == "array"' "$invf" >/dev/null || { echo "PULADO inventario-sem-schema"; exit 3; }
    jq -e '.schema | length > 0' "$invf" >/dev/null || invalido ".folhas[1]: folha ER sem schema no inventario"
  elif [ -f "$invf" ] && [ ! -L "$invf" ] && jq -e '(.schema | type == "array") and (.schema | length > 0)' "$invf" >/dev/null 2>&1; then
    invalido ".folha: o inventario tem schema; envie {\"folhas\": [pecas, ER]}"
  fi
fi

sha=$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null || true)
[ -n "$sha" ] || sha=sem-commit

cat > "$work/render.jq" <<'JQ'
include "lib";
def anexa($lines):
  reduce .[] as $e ({i: 0, out: []};
    if $e.final == "observado" then
      .i as $i | ($e.ev | length) as $n
      | .out += [$e + {ev: ([range(0; $n)] | map(. as $k | $e.ev[$k] + {t: ($lines[$i + $k])}))}]
      | .i = $i + $n
    else .out += [$e] end)
  | .out;
def onde: if .final == "observado" then (.ev[0] | loc) else "inferido" end;
# Os lugares onde cada folha olhou, para a folha sem elemento. São os sinais que o collect.sh lê
# e o que o agente da camada abre; texto simples, sem crase (vai também para o rótulo do nó).
def procurou($modo; $idx):
  if $modo == "flows" and $idx == 0 then
    ["Dockerfile (CMD), Compose (build), Procfile e jobs de CI", "scripts e bin do package.json, scripts do pyproject",
     "binários do Cargo (src/main.rs, src/bin) e do Go (main.go)", "executáveis e Makefile/justfile da raiz"]
  elif $modo == "flows" then ["o ponto de entrada do fluxo", "o código que ele chama"]
  elif $modo == "runtime" then
    ["docker-compose.yml e compose.yml (serviços)", "Procfile (processos)", "Dockerfile (CMD e ENTRYPOINT)",
     "manifests (package.json, Cargo.toml, pyproject.toml, go.mod)", "código que sobe processo ou abre conexão (banco, fila, cache, HTTP)"]
  elif $idx == 0 then
    ["workspaces (package.json), go.work e [workspace] do Cargo.toml", "serviços do Compose com build de subpasta",
     "pastas de primeiro nível", "imports e geração entre módulos"]
  else
    ["workflows do GitHub (.github/workflows)", ".gitlab-ci.yml, .circleci/config.yml e Jenkinsfile",
     "Dockerfile e docker-compose.yml", "arquivos de deploy (railway, fly, vercel, netlify, render, app.yaml)"]
  end;

. as $l
| $l.folha.tipo as $tipo
| (elementos($chk[0]) | anexa($red | split("\n"))) as $el
| ($el | map(select(.tipo == "no"))) as $nos
| ($el | map(select(.tipo == "seta"))) as $setas
| (if $modo == "assembly"
   then [ ["modulo", "modulos", "Módulos"], ["etapa", "etapas", "Etapas"], ["destino", "destinos", "Destinos"] ]
   elif $modo == "flows" and $idx == 0 then [ ["produto", "sg_produto", "Produto"], ["apoio", "sg_apoio", "Apoio (rebaixado)"] ]
   elif $modo == "flows" then [ ["passo", "sg_passos", "Passos"], ["estado", "sg_estados", "Estados"],
          ["armazenamento", "armazenamentos", "Armazenamentos"], ["externo", "externos", "Serviços externos"] ]
   else [ ["processo", "processos", "Processos"], ["armazenamento", "armazenamentos", "Armazenamentos"],
          ["externo", "externos", "Serviços externos"] ] end
   | map(. as $g
         # Na folha-índice o grupo é a classe do ponto (os ids de apoio), não a fronteira.
         | ($nos | map(select((if $modo == "flows" and $idx == 0
                               then (if (.id | IN($apoio[0][])) then "apoio" else "produto" end)
                               else .fronteira end) == $g[0]))) as $m
         | if ($m | length) == 0 then []
           else ["  subgraph " + $g[1] + "[\"" + $g[2] + "\"]"]
                + ($m | map("    " + .id + "[\"" + lab(.rotulo; onde) + "\"]"))
                + ["  end"] end)
   | add) as $sub
| ($setas | map("  " + .de + (if .final == "observado" then " -->" else " -.->" end)
                + "|\"" + lab(.rotulo; onde) + "\"| " + .para)) as $edges
| ($nos | map(select(.final == "inferido") | .id)) as $inf
| (procurou($modo; $idx)) as $lugares
| (if ($el | length) == 0 then
     # Folha sem elemento: um nó só, para o renderizador ter o que desenhar (o Ferroprint recusa folha em branco).
     ["flowchart LR", "  vazio[\"" + ((["Nada encontrado", "Procurado em:"] + $lugares) | map(esc) | join("<br/>")) + "\"]"]
   elif $tipo == "sequence" then
     # Um participante por nó, uma mensagem por seta; a inferida sai pontilhada.
     ["sequenceDiagram"]
     + ($nos | map("  participant " + .id + " as " + sqlab(.rotulo; onde)))
     + ($setas | map("  " + .de + (if .final == "observado" then "->>" else "-->>" end) + .para + ": " + sqlab(.rotulo; onde)))
   elif $tipo == "state" then
     ["stateDiagram-v2"]
     + ($nos | map("  state \"" + sqlab(.rotulo; onde) + "\" as " + .id))
     + ($setas | map("  " + .de + " --> " + .para + " : " + stlab(.rotulo; onde)))
     + (if ($inf | length) > 0
        then ["  classDef inferido stroke-dasharray: 5 5", "  class " + ($inf | join(",")) + " inferido"]
        else [] end)
   elif $tipo == "er" then
     ["erDiagram"]
     + ($nos | map("  " + .id + "[\"" + erlab(.rotulo; onde) + "\"]"))
     + ($setas | map("  " + .de + (if .final == "observado" then " }o--|| " else " }o..|| " end) + .para
                     + " : \"" + erlab(.rotulo; onde) + "\""))
   else
     ["flowchart LR"] + $sub + $edges
     + (if ($inf | length) > 0
        then ["  classDef inferido stroke-dasharray: 5 5", "  class " + ($inf | join(",")) + " inferido"]
        else [] end)
   end) as $mm
# Folha parcial: a marca e um item por linha do que ficou de fora, antes do bloco mermaid ($fora: os
# itens já sem invisível, redigidos e cortados, um por linha).
| (if $l.folha.parcial == true
   then marca_parcial + "\n\n" + ($fora | split("\n") | map(select(length > 0)) | map("- " + cs) | join("\n")) + "\n\n"
   else "" end) as $parc
| ($el | map(if .final == "observado"
              then (.id as $id | .ev[] | "| " + $id + " | " + (loc | cs) + " | "
                    + (((.t // "") | semctrl | trimmed | .[0:60]) | cs) + " |")
              else "| " + .id + " | inferido | — |" end)) as $rows
| ("Gerado por `groundfast blueprint` em `" + $sha + "`. Cada elemento aponta `arquivo:linha`; o que não tem evidência conferida sai `inferido` (borda tracejada, seta pontilhada).\n\n") as $gen
| ("```mermaid\n" + ($mm | join("\n")) + "\n```\n\n"
   + (if $multi == 1 then "###" else "##" end) + " Evidências\n\n| Elemento | Evidência | Trecho |\n| :-- | :-- | :-- |"
   + (if ($rows | length) > 0 then "\n" + ($rows | join("\n")) else "" end)) as $corpo
| if $modo == "flows"
  then (if $idx == 0 then "# Lógica\n\n" + $gen else "\n" end) + "## " + $titulo + "\n\n" + $intro + $parc + $corpo
  elif $multi == 1
  then (if $idx == 0 then (if $modo == "assembly" then "# Montagem\n\n" else "# Arquitetura\n\n" end) + $gen else "\n" end)
       + "## " + $l.folha.assunto + "\n\n" + $parc + $corpo
  else "# Arquitetura: " + $l.folha.assunto + "\n\n" + $gen + $parc + $corpo end
JQ

dest=$raiz/docs/architecture
mkdir -p "$dest" 2>/dev/null || { echo "PULADO escrita-falhou"; exit 3; }
dreal=$(cd "$dest" && pwd -P) || { echo "PULADO escrita-falhou"; exit 3; }
case "$dreal" in "$raiz"/docs/architecture) ;; *) echo "USO destino-fora-da-raiz"; exit 2 ;; esac
tmpf=$(mktemp "$dest/.$modo.XXXXXX" 2>/dev/null) || { tmpf=""; echo "PULADO escrita-falhou"; exit 3; }
inferidos=0; movidas=0; parciais=0
# folha <idx> <lista> <resultado do check> <título> <intro>: escreve uma folha no fim de $tmpf e soma os
# inferidos, as movidas e, se ela é parcial, a folha parcial.
folha() {
  local lista=$2 chkf=$3 n
  # Passo A: os trechos que vão à tabela (elementos que ficaram observados), um por linha.
  jq -r -L "$d" --slurpfile chk "$chkf" \
    'include "lib"; elementos($chk[0]) | .[] | select(.final == "observado") | .ev[] | .trecho | trimmed' \
    "$lista" > "$work/trechos.txt"
  # Um redact por trecho: o redact guarda estado entre linhas (bloco PEM), e em lote o cabeçalho de
  # um trecho engoliria o trecho seguinte.
  : > "$work/trechos.red"
  while IFS= read -r tr1; do
    printf '%s\n' "$tr1" | REDACT_MAXCOL=1000000 redact >> "$work/trechos.red" || { echo "PULADO redacao-falhou"; exit 3; }
  done < "$work/trechos.txt"
  # O que ficou de fora da folha parcial é texto do agente: sem invisível (removido, não trocado por
  # espaço, para o segredo partido por um deles casar), um redact por item, e só então aparado e
  # cortado em 120 (a máscara antes do corte).
  jq -r -L "$d" 'include "lib"; .folha.fora // [] | .[] | seminvis' "$lista" > "$work/fora.txt"
  : > "$work/fora.red"
  while IFS= read -r fo1; do
    printf '%s\n' "$fo1" | REDACT_MAXCOL=1000000 redact >> "$work/fora.red" || { echo "PULADO redacao-falhou"; exit 3; }
  done < "$work/fora.txt"
  jq -R -r -L "$d" 'include "lib"; trimmed | .[0:120]' "$work/fora.red" > "$work/fora.cut"
  jq -r -L "$d" --slurpfile chk "$chkf" --rawfile red "$work/trechos.red" --arg sha "$sha" --slurpfile apoio "$work/apoio.json" \
    --arg modo "$modo" --argjson idx "$1" --argjson multi "$multi" --arg titulo "$4" --rawfile intro "$5" \
    --rawfile fora "$work/fora.cut" -f "$work/render.jq" "$lista" >> "$tmpf"
  p=$(jq -r '.folha.parcial == true' "$lista")
  if [ "$p" = true ]; then parciais=$((parciais + 1)); fi
  n=$(jq -L "$d" --slurpfile chk "$chkf" \
    -n -r --slurpfile lst "$lista" 'include "lib"; $lst[0] | elementos($chk[0]) | map(select(.final == "inferido")) | length')
  inferidos=$((inferidos + n))
  movidas=$((movidas + $(jq -r '.resumo.movida' "$chkf")))
}
: > "$work/sem-intro"
echo '[]' > "$work/apoio.json"
if [ "$modo" = flows ]; then
  # --- camada flows: folha-índice + os 3 fluxos escolhidos -------------------------------------
  # O check.sh e o entradas.sh já leram e validaram o inventário.
  invf=$raiz/docs/architecture/inventory.json
  printf '%s\n' "$chk" > "$work/chkfl.json"
  if [ "$tem_nomeado" -eq 1 ]; then
    jq -e --arg n "$nomeado" '(.fluxos | length) == 1 and .fluxos[0].entrada == $n' "$lista" >/dev/null \
      || invalido ".fluxos: o fluxo nomeado pede um fluxo so, com entrada igual ao ponto pedido"
  fi
  # Achados do agente: nome e trecho são texto dele sobre o repo. Sem invisível, um redact por texto (o
  # estado de PEM de um não contamina o seguinte), e só então o corte (40 e 60). O id sai de `ids_res`,
  # sobre as entradas do inventário seguidas dos achados novos: a mesma régua com que a coleta o refaz.
  jq -r -L "$d" 'include "lib"; .fluxos[] | select(has("achado")) | .achado | (.nome | semctrl), (.trecho | semctrl)' "$lista" > "$work/ach.txt"
  : > "$work/ach.red"
  while IFS= read -r a1; do
    printf '%s\n' "$a1" | REDACT_MAXCOL=1000000 redact >> "$work/ach.red" || { echo "PULADO redacao-falhou"; exit 3; }
  done < "$work/ach.txt"
  jq -L "$d" --rawfile res "$d/reservados.txt" --rawfile red "$work/ach.red" --slurpfile lst "$lista" --slurpfile ch "$work/chkfl.json" '
    include "lib";
    ($red | split("\n")) as $R
    | ($ch[0].achados | map({key: (.fluxo | tostring), value: .}) | from_entries) as $A
    | [$lst[0].fluxos | to_entries[] | select(.value | has("achado")) | {i: .key, a: .value.achado}] as $novos
    | [range(0; $novos | length) as $j | $novos[$j]
        | {tipo: "agente", arquivo: .a.arquivo, linha: ($A["\(.i)"].nova_linha // .a.linha), achado: true,
           nome: ($R[2 * $j] | trimmed | .[0:40]), trecho: ($R[2 * $j + 1] | trimmed | .[0:60])}
        | . + {apoio: (sinal_apoio != null), sinal: sinal_apoio}] as $N
    | (.entradas | length) as $n0
    | ((.entradas + $N) | ids_res(.nome; "pe_" + .; $res)) as $ids
    | {inv: (.entradas += [range(0; $N | length) as $j | $N[$j] + {id: $ids[$n0 + $j]}]),
       mapa: ([range(0; $novos | length) as $j | {key: ($novos[$j].i | tostring), value: $ids[$n0 + $j]}] | from_entries),
       novos: ($N | length)}' "$invf" > "$work/ach.json"
  jq -S '.inv' "$work/ach.json" > "$work/inv.new.json"
  novos=$(jq '.novos' "$work/ach.json")
  rc=0; ent=$(bash "$d/entradas.sh" "$raiz" --inventario "$work/inv.new.json") || rc=$?
  if [ "$rc" -ne 0 ]; then printf '%s\n' "$ent"; exit "$rc"; fi
  printf '%s\n' "$ent" > "$work/ent.json"
  jq '[.entradas[] | select(.apoio) | .id]' "$work/ent.json" > "$work/apoio.json"
  jq '[.fluxos[] | del(.entrada, .achado)]' "$lista" > "$work/fl.json"
  # Alcance e tipo de cada fluxo traçado (lib.jq `cita` e `tipo_fluxo`), e a ordem: produto antes de
  # apoio, alcance, churn, ordem do inventário; os 3 primeiros viram folha.
  jq -n -L "$d" --slurpfile fl "$work/fl.json" --slurpfile ch "$work/chkfl.json" --slurpfile inv "$work/inv.new.json" \
    --slurpfile ent "$work/ent.json" --slurpfile lst "$lista" --slurpfile ach "$work/ach.json" '
    include "lib";
    ($ent[0].entradas | map({key: .id, value: .}) | from_entries) as $E
    | [ range(0; $fl[0] | length) as $i
        | ($fl[0][$i] | elementos($ch[0].fluxos[$i]) | map(select(.final == "observado"))) as $obs
        | ([$obs[] | select(.tipo == "no") | .id]) as $ids
        | ([$obs[] | .ev[] | {a: .arquivo, l: .linha}]) as $P
        | $E[$lst[0].fluxos[$i].entrada // $ach[0].mapa["\($i)"]] as $e
        | ([$inv[0].pecas[] | . as $p | select(($ids | index($p.id)) != null or ($P | any(cita($p; $inv[0]))))] | length) as $alc
        | {i: $i, entrada: $e.id, apoio: $e.apoio, churn: $e.churn, ordem: $e.ordem, alcance: $alc, tipo: tipo_fluxo($obs; $alc)} ]
    | sort_by((if .apoio then 1 else 0 end), -.alcance, -.churn, .ordem)
    | to_entries | map(.value + {fluxo: (if .key < 3 then .key + 1 else null end)})' > "$work/rank.json"
  # Fluxo nomeado sobre um flows.md escrito: a folha-índice velha dá o alcance, o fluxo e o tipo dos
  # outros pontos (os que ainda estão no inventário, no mesmo arquivo:linha); o nomeado fica com o número
  # que já tinha, ou o seguinte ao último.
  old=$dest/flows.md; velho=0
  if [ "$tem_nomeado" -eq 1 ] && { [ -e "$old" ] || [ -L "$old" ]; }; then
    { [ -f "$old" ] && [ ! -L "$old" ] && [ -r "$old" ]; } || { echo "PULADO leitura-falhou docs/architecture/flows.md"; exit 3; }
    jq -R -s -L "$d" 'include "lib"; indice_flows' "$old" > "$work/velho.json" 2>/dev/null || { echo "PULADO erro-interno"; exit 3; }
    jq -e '. != null' "$work/velho.json" >/dev/null || { echo "USO indice-ilegivel docs/architecture/flows.md"; exit 2; }
    rc=0; jq -e -L "$d" --slurpfile inv "$work/inv.new.json" 'include "lib"; indice_atual($inv[0])' "$work/velho.json" >/dev/null 2>&1 || rc=$?
    case "$rc" in 0) ;; 1) echo "USO indice-desatualizado docs/architecture/flows.md"; exit 2 ;; *) echo "PULADO erro-interno"; exit 3 ;; esac
    jq --slurpfile v "$work/velho.json" --slurpfile inv "$work/inv.new.json" '
      .[0] as $novo | $v[0] as $V
      | ($inv[0].entradas | map({key: .id, value: "\(.arquivo):\(.linha)"}) | from_entries) as $I
      | ([$V.linhas[] | select(.id == $novo.entrada) | .fluxo | numbers] | first) as $k0
      | ($k0 // (($V.fluxos | max // 0) + 1)) as $k
      | [$V.linhas[] | . as $r
         | select($r.id != $novo.entrada and $r.alcance != null and $I[$r.id] != null
                  and ($V.locs[$r.id] | . == "inferido" or . == $I[$r.id]))
         | {entrada: .id, alcance, fluxo, tipo}]
        + [$novo + {fluxo: $k, nomeado: true}]' "$work/rank.json" > "$work/rank.m.json"
    mv "$work/rank.m.json" "$work/rank.json"
    velho=1
  fi
  # Trecho de cada ponto de entrada: a linha do arquivo, redigida, sem controle, aparada e cortada em 60
  # (a máscara antes do corte). Arquivo fora do repo ou não versionado, symlink ou linha acima de 2000
  # bytes: sem evidência, e o ponto sai inferido. O achado do agente traz a prova dele (o trecho gravado
  # no inventário). O check.sh confere tudo de novo antes do desenho.
  : > "$work/idx.red"
  while IFS="$(printf '\t')" read -r ea el; do
    lt=""
    if [ -n "$ea" ] && [[ "$ea" != *[[:cntrl:]]* ]] && [ -f "$raiz/$ea" ] && [ ! -L "$raiz/$ea" ] \
      && git --literal-pathspecs -C "$raiz" ls-files --error-unmatch -- "$ea" >/dev/null 2>&1; then
      [ -r "$raiz/$ea" ] || { echo "PULADO leitura-falhou $ea"; exit 3; }
      lt=$(LC_ALL=C awk -v n="$el" 'NR == n { if (length($0) <= 2000) print; exit }' "$raiz/$ea") \
        || { echo "PULADO leitura-falhou $ea"; exit 3; }
      lt=$(printf '%s\n' "$lt" | tr -d '\r' | REDACT_MAXCOL=1000000 redact) || { echo "PULADO redacao-falhou"; exit 3; }
    fi
    printf '%s\n' "$lt" >> "$work/idx.red"
  done < <(jq -r '.entradas[] | if .achado then ["", "0"] else [.arquivo, (.linha | tostring)] end | @tsv' "$work/ent.json")
  jq -L "$d" --rawfile red "$work/idx.red" --slurpfile rank "$work/rank.json" '
    include "lib";
    ($red | split("\n")) as $R
    | ($rank[0] | map(select(.fluxo != null) | {key: .entrada, value: .fluxo}) | from_entries) as $F
    | {folha: {camada: "flows", assunto: "indice", tipo: "flowchart", parcial: false, fora: []},
       nos: [ .entradas | to_entries[] | .key as $k | .value as $e
              | (if $e.achado then $e.trecho else ($R[$k] // "" | semctrl | trimmed | .[0:60]) end) as $t
              | {id: $e.id,
                 rotulo: (($e.nome + (if $e.achado then " (agente)" else "" end) + (if $F[$e.id] then " · fluxo \($F[$e.id])" else "" end))[0:60]),
                 fronteira: "passo",
                 status: (if $t == "" then "inferido" else "observado" end),
                 evidencias: (if $t == "" then [] else [{arquivo: $e.arquivo, linha: $e.linha, trecho: $t}] end)} ],
       setas: []}' "$work/ent.json" > "$work/idx.json"
  rc=0; o=$(bash "$d/check.sh" "$raiz" "$work/idx.json" --fluxo) || rc=$?
  if [ "$rc" -ne 0 ]; then printf '%s\n' "$o"; exit "$rc"; fi
  printf '%s\n' "$o" > "$work/idx.res.json"
  # Intro da folha-índice: uma linha do que foi traçado e escolhido, e a tabela de cada ponto.
  jq -j -L "$d" --slurpfile rank "$work/rank.json" '
    include "lib";
    ($rank[0] | map({key: .entrada, value: .}) | from_entries) as $K
    | "Fluxos traçados: \($rank[0] | length) de \(.entradas | length) pontos de entrada; viram folha os 3 de maior **alcance** (peças do inventário que o fluxo alcança), produto antes de **apoio**."
      + (if .fora > 0 then " Mais \(.fora) pontos de entrada ficaram fora da tabela (teto de 200)." else "" end)
      + "\n\n### Pontos de entrada\n\n| Id | Ponto | Classe | Sinal | Alcance | Churn 90d | Fluxo |\n| :-- | :-- | :-- | :-- | --: | --: | :-- |"
      + ([.entradas[] | $K[.id] as $r
          | "\n| `" + .id + "` | " + (.nome | cs) + (if .achado then " (achado pelo agente)" else "" end) + " | "
            + (if .apoio then "apoio" else "produto" end) + " | "
            + (if .sinal then (.sinal | semctrl | cs) else "—" end) + " | "
            + (if $r then ($r.alcance | tostring) else "—" end) + " | " + (.churn | tostring) + " | "
            + (if $r.fluxo then "fluxo \($r.fluxo) (\($r.tipo))" else "—" end) + " |"] | join(""))
      + "\n\n"' "$work/ent.json" > "$work/idx.intro"
  folha 0 "$work/idx.json" "$work/idx.res.json" "Índice: pontos de entrada" "$work/idx.intro"
  # fluxo_folha <i em fl.json> <k>: o fluxo no tipo do rank, conferido de novo já tipado (a 2ª linha de
  # defesa do formato do sequenceDiagram e do stateDiagram-v2), com a linha do ponto e do tipo.
  fluxo_folha() {
    local t e
    t=$(jq -r --argjson i "$1" '.[] | select(.i == $i) | .tipo' "$work/rank.json")
    e=$(jq -r --argjson i "$1" '.[] | select(.i == $i) | .entrada' "$work/rank.json")
    jq --argjson i "$1" --arg t "$t" '.[$i] | .folha.tipo = $t' "$work/fl.json" > "$work/fx$2.json"
    rc=0; o=$(bash "$d/check.sh" "$raiz" "$work/fx$2.json" --fluxo) || rc=$?
    if [ "$rc" -ne 0 ]; then printf '%s\n' "$o"; exit "$rc"; fi
    printf '%s\n' "$o" > "$work/fxchk$2.json"
    printf 'Ponto de entrada: `%s` · tipo `%s`.\n\n' "$e" "$t" > "$work/fxintro$2"
    folha "$2" "$work/fx$2.json" "$work/fxchk$2.json" "Fluxo $2: $(jq -r '.folha.assunto' "$work/fx$2.json")" "$work/fxintro$2"
  }
  if [ "$velho" -eq 1 ]; then
    # Os outros fluxos saem do flows.md velho byte a byte: de um H2 `## Fluxo k:` até o próximo, sem a
    # linha em branco que o separa dele. Um awk dá a faixa [s, e) de cada H2; os números têm de ser os
    # que o indice_flows leu.
    kn=$(jq '.[] | select(.nomeado) | .fluxo' "$work/rank.json")
    LC_ALL=C awk '/^## Fluxo [0-9]+: / { n++; k = $3; sub(/:$/, "", k); K[n] = k; S[n] = NR; if (n > 1) E[n - 1] = NR }
      END { if (n) E[n] = NR + 1; for (i = 1; i <= n; i++) print K[i] "\t" S[i] "\t" E[i] }' "$old" > "$work/h2.tsv"
    [ "$(cut -f1 "$work/h2.tsv" | LC_ALL=C sort -n | paste -sd, -)" = "$(jq -r '.fluxos | sort | map(tostring) | join(",")' "$work/velho.json")" ] \
      || { echo "PULADO erro-interno"; exit 3; }
    total=$(LC_ALL=C wc -l < "$old" | tr -d ' ')
    for k in $( { cut -f1 "$work/h2.tsv"; echo "$kn"; } | LC_ALL=C sort -n -u); do
      if [ "$k" = "$kn" ]; then fluxo_folha 0 "$k"; continue; fi
      IFS="$(printf '\t')" read -r _ cs_ ce_ < <(LC_ALL=C awk -F'\t' -v k="$k" '$1 == k' "$work/h2.tsv")
      { printf '\n'
        LC_ALL=C awk -v s="$cs_" -v e="$ce_" -v t="$total" 'NR >= s && NR < e { b[++n] = $0 }
          END { if (e <= t && n > 0 && b[n] == "") n--; for (i = 1; i <= n; i++) print b[i] }' "$old"; } >> "$tmpf"
    done
  else
    while IFS="$(printf '\t')" read -r fi_ fk; do
      fluxo_folha "$fi_" "$fk"
    done < <(jq -r '.[] | select(.fluxo != null) | [.i, .fluxo] | @tsv' "$work/rank.json")
  fi
else
  i=0
  for lista in "${listas[@]}"; do
    folha "$i" "$lista" "$work/chk$((i + 1)).json" "" "$work/sem-intro"
    i=$((i + 1))
  done
fi
# O achado novo do agente entra no inventory.json (atômico, no mesmo diretório) antes do flows.md.
if [ "$modo" = flows ] && [ "$novos" -gt 0 ]; then
  tinv=$(mktemp "$dest/.inventory.XXXXXX" 2>/dev/null) || { echo "PULADO escrita-falhou"; exit 3; }
  { cat "$work/inv.new.json" > "$tinv" && mv -f "$tinv" "$dest/inventory.json"; } 2>/dev/null || { rm -f "$tinv"; echo "PULADO escrita-falhou"; exit 3; }
fi
mv -f "$tmpf" "$dest/$modo.md" 2>/dev/null || { echo "PULADO escrita-falhou"; exit 3; }
tmpf=""
echo "OK docs/architecture/$modo.md inferidos=$inferidos movidas=$movidas parciais=$parciais"
