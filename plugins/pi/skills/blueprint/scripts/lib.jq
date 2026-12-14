# Defs jq compartilhadas por render.sh e verify.sh (include "lib" com -L skills/blueprint/scripts):
# o formato do rótulo e da tabela mora aqui, num lugar só.
def trimmed: sub("^[ \\t]+"; "") | sub("[ \\t]+$"; "");
# Elementos (nós e depois setas, na ordem de entrada) com as evidências que a conferência manteve.
def elementos($chk):
  ($chk.evidencias | map({key: "\(.tipo)|\(.elemento)|\(.indice)", value: .}) | from_entries) as $res
  | [ ((.nos[] | . + {tipo: "no"}), (.setas[] | . + {tipo: "seta"}))
      | . as $e
      | ((.evidencias // []) | to_entries
          | map(. as $en | $res["\($e.tipo)|\($e.id)|\($en.key)"] as $r
                | select($r != null and ($r.status == "confere" or $r.status == "movida"))
                | {arquivo: $en.value.arquivo, linha: ($r.nova_linha // $en.value.linha), trecho: $en.value.trecho})) as $ev
      | {tipo, id, rotulo, fronteira, de, para, ev: $ev,
         final: (if $e.status == "observado" and ($ev | length) > 0 then "observado" else "inferido" end)} ];
# Rótulo do Mermaid: cada caractere que quebra a folha sai como entidade, numa passada só (trocar `;`
# depois de `#` comeria o `;` das entidades). `escbase` é a tabela do flowchart; os outros tipos somam a ela.
def escmap($m): explode | map([.] | implode | . as $c | $m[$c] // $c) | join("");
def escbase: {"#": "#35;", "\"": "#quot;", "<": "#lt;", ">": "#gt;", "`": "#96;"};
def esc: escmap(escbase);
def loc: "\(.arquivo):\(.linha)";
# O rótulo do Mermaid é `rótulo<br/>arquivo:linha`; o verify.sh --fix troca só o sufixo `brloc`.
def brloc: "<br/>" + esc;
def lab($r; $x): ($r | esc) + ($x | brloc);
# Folha ER: o rótulo de entidade e de relação não leva <br/> (nem todo renderizador lê), então o
# `arquivo:linha` vai depois de ` @ `; o verify.sh --fix troca só esse sufixo.
# No erDiagram, `%` e `\` quebram o rótulo e também saem como entidade.
def eresc: escmap(escbase + {"%": "#37;", "\\": "#92;"});
def erloc: " @ " + eresc;
def erlab($r; $x): ($r | eresc) + ($x | erloc);
# Code span: `|` escapado e cerca de crases maior que a maior sequência do texto.
def cs:
  gsub("\\|"; "\\|") as $s
  | ([$s | match("`+"; "g") | .length] | max // 0) as $m
  | ([range(0; $m + 1) | "`"] | join("")) as $f
  | (if ($s | startswith("`")) or ($s | endswith("`")) then " " + $s + " " else $s end) as $b
  | $f + $b + $f;
# Caractere invisível ou que reordena o texto: controle C0 e DEL, C1, hífen suave (U+00AD), marca
# árabe (U+061C), largura zero (U+200B–U+200D, U+2060–U+2064, U+FEFF), marcas e embutidos bidi
# (U+200E/F, U+2028–U+202E, U+2066–U+2069) e tags (U+E0000–U+E007F). `semctrl` o troca por espaço;
# `temctrl` o acusa.
def invisivel: . < 32 or . == 127 or (. >= 128 and . <= 159) or . == 173 or . == 1564
  or (. >= 8203 and . <= 8207) or (. >= 8232 and . <= 8238) or (. >= 8288 and . <= 8292)
  or (. >= 8294 and . <= 8297) or . == 65279 or (. >= 917504 and . <= 917631);
# Os que somem sem ser formato: grafema combinante (U+034F), fillers Hangul (U+115F/60, U+3164,
# U+FFA0), separador mongol (U+180E), U+2065, seletores de variação (U+FE00–U+FE0F) e âncoras
# interlineares (U+FFF9–U+FFFB). Só vale para a lista `fora` (o `seminvis`), não para a régua de
# evidência: essa precisa casar com o `semctrl.sed` do check.sh, que não os conhece.
def sumido: . == 847 or . == 4447 or . == 4448 or . == 6158 or . == 8293 or . == 12644
  or (. >= 65024 and . <= 65039) or . == 65440 or (. >= 65529 and . <= 65531);
def semctrl: explode | map(if invisivel then 32 else . end) | implode;
def temctrl: explode | any(invisivel);
# Sem o invisível, sem espaço no lugar: o segredo partido por um deles volta inteiro para o `redact`.
def seminvis: explode | map(select((invisivel or sumido) | not)) | implode;
# Uma prova {a: arquivo, l: linha} cita a peça $p do inventário $inv: Dockerfile e manifest pelo arquivo
# ou por qualquer arquivo sob a pasta dele (na raiz, só o arquivo); compose pela linha do serviço, do
# `image` ou do `build`; Procfile pela linha. É a régua da peça sem caixa (verify.sh) e do alcance de
# um fluxo (render.sh).
def pdir: if contains("/") then sub("/[^/]*$"; "") else null end;
def cita($p; $inv):
  if $p.origem == "dockerfile" or $p.origem == "manifest" then
    .a == $p.arquivo or (($p.arquivo | pdir) as $d | $d != null and (.a | startswith($d + "/")))
  elif $p.origem == "compose" then
    .a == $p.arquivo and (.l | IN(([ $inv.compose[] | select(.arquivo == $p.arquivo and .linha == $p.linha)
                                     | .linha, (.image // {}).linha, (.build // {}).linha ] | map(select(. != null)))[]))
  else .a == $p.arquivo and .l == $p.linha end;
# sequenceDiagram e stateDiagram-v2: o rótulo vai sem aspas até o fim da linha, onde `;` fecha a
# instrução e `%%` abre comentário (no Ferroprint, também dentro de aspas), e `\` vira quebra no
# Ferroprint. O rótulo é `rótulo<br/>arquivo:linha`; o verify.sh --fix troca só o sufixo `sqloc`. No
# texto da transição, `::` quebra o stateDiagram-v2 do Mermaid: lá `:` também sai como entidade.
def sqmap: escbase + {";": "#59;", "%": "#37;", "\\": "#92;"};
def sqesc: escmap(sqmap);
def sqloc: "<br/>" + sqesc;
def sqlab($r; $x): ($r | sqesc) + ($x | sqloc);
def stlab($r; $x): ($r | escmap(sqmap + {":": "#58;"})) + ($x | sqloc);
# Apoio de um ponto de entrada {tipo, arquivo, nome}: o sinal (references/contrato.md §Camada flows) ou
# null. A coleta e o ponto achado pelo agente (render.sh) passam pela mesma régua.
def palavras_apoio: ["test", "tests", "spec", "specs", "lint", "check", "ci", "build", "release"];
def tem_apoio($sep): ascii_downcase | [splits($sep)] | any(.[]; IN(palavras_apoio[]));
def sinal_apoio:
  (.arquivo | split("/")) as $seg
  | if .tipo == "ci" then "ci: " + .arquivo
    elif (.tipo == "script" or .tipo == "alvo") and (.nome | tem_apoio("[-_./:]")) then .tipo + ": " + .nome
    elif ($seg | last | tem_apoio("[-_.]")) then "nome: " + ($seg | last)
    else ([$seg[:-1][] | select(tem_apoio("[-_.]"))] | first) as $p | if $p == null then null else "caminho: " + $p end end;
# Id sugerido: slug do texto, com `_svc` se cair numa palavra de reservados.txt ($res, o arquivo cru;
# sem diferenciar maiúsculas). `ids_res` dá um id por item, na ordem: slug de f, depois g, `_2`, `_3`…
# se repetir. A coleta e o render.sh (ponto achado pelo agente) usam os mesmos, na mesma ordem.
def slug_id($res): gsub("[^A-Za-z0-9_]+"; "_") | sub("^_+"; "") | sub("_+$"; "") | if . == "" then "peca" else . end
  | if ascii_downcase | IN($res | split("\n") | map(select(length > 0))[]) then . + "_svc" else . end;
def ids_res(f; g; $res):
  reduce .[] as $c ({seen: {}, out: []};
    . as $st
    | ($c | f | slug_id($res) | g) as $s
    | ({id: $s, n: 2} | until($st.seen[.id] == null; {id: "\($s)_\(.n)", n: (.n + 1)}) | .id) as $id
    | .seen[$id] = true
    | .out += [$id])
  | .out;
# O tipo de um fluxo, pela evidência que ficou conferida ($obs: os elementos observados de
# `elementos`) e pelo alcance: `state` com 2 estados e uma transição entre eles, `sequence` com 3 ou
# mais peças alcançadas, `flowchart` nos outros (references/contrato.md §Camada flows).
def tipo_fluxo($obs; $alcance):
  ([$obs[] | select(.tipo == "no" and .fronteira == "estado") | .id]) as $est
  | if ($est | length) >= 2 and any($obs[]; .tipo == "seta" and (.de | IN($est[])) and (.para | IN($est[])))
    then "state" elif $alcance >= 3 then "sequence" else "flowchart" end;
# Uma célula da tabela Evidências que é um code span só, como `cs` escreve: a cerca do começo fecha no
# fim, e nenhuma sequência de crases do meio tem o tamanho dela (o conteúdo fica literal no markdown).
def span1:
  ((capture("^(?<f>`+)") | .f | length) // 0) as $n
  | $n > 0 and length > 2 * $n and .[length - $n:] == .[0:$n]
    and ((.[$n:length - $n] | [match("`+"; "g") | .length] | max // 0) < $n);
def unspan1: ((capture("^(?<f>`+)") | .f | length) // 0) as $n | .[$n:length - $n]
  | if length >= 2 and startswith(" ") and endswith(" ") then .[1:length - 1] else . end;
# A marca da folha parcial (references/contrato.md §Teto de leituras): o render.sh a escreve antes do
# bloco mermaid, seguida da lista `fora`; o `fluxo_ok` a reconhece no corpo de um fluxo.
def marca_parcial: "**Folha parcial**: o teto de leituras acabou antes do fim. Ficou de fora:";
# O corpo de um fluxo do flows.md ($L: as linhas do H2 `## Fluxo k:` até o próximo, ou o fim) no
# formato que o render.sh escreve: título, `Ponto de entrada`, a lista da folha parcial (se for), um
# bloco mermaid, a tabela Evidências e
# linhas em branco no fim. O `flows <ponto>` só preserva corpo assim: o resto do markdown (HTML, link)
# nunca passou pelo gerador.
def fluxo_ok:
  . as $L
  # A folha parcial traz, antes do bloco mermaid, a marca, uma linha em branco, um item `- <code span>`
  # por linha e outra linha em branco; $o é quantas linhas o bloco ocupa (0 sem ele). Marca sem lista
  # no formato do gerador (vazia, sem a linha em branco, item que não é code span) → false.
  | (if $L[4] == marca_parcial
     then ([range(6; $L | length) | select($L[.] | startswith("- ") | not)] | first) as $pe
       | if $pe != null and $pe > 6 and $L[5] == "" and $L[$pe] == "" and all($L[6:$pe][]; .[2:] | span1)
         then $pe - 3 else null end
     else 0 end) as $o
  | if $o == null then false else
  ([range(5 + $o; $L | length) | select($L[.] == "```")] | first) as $c
  # `as` amarrado antes da cadeia de `and`: o jq 1.8 lê `A and (X) as $r | B` diferente do 1.7.
  | (if $c == null then 0 else $L[$c + 6:] | (map(. == "") | index(true)) // length end) as $r
  | ($L[0] | test("^## Fluxo [1-9][0-9]*: [\\p{L}\\p{N} .,:/_()-]{1,120}$"))
    and $L[1] == "" and ($L[2] | test("^Ponto de entrada: `pe_[A-Za-z0-9_]+` · tipo `(flowchart|sequence|state)`\\.$"))
    and $L[3] == "" and $L[4 + $o] == "```mermaid" and $c != null
    and ($L[5 + $o] | IN("flowchart LR", "sequenceDiagram", "stateDiagram-v2"))
    and all($L[6 + $o:$c][]; startswith("  ") and (test("^ +click ") | not))
    and $L[$c + 1:$c + 6] == ["", "### Evidências", "", "| Elemento | Evidência | Trecho |", "| :-- | :-- | :-- |"]
    and all($L[$c + 6:$c + 6 + $r][];
            (.[2:length - 2] | split(" | ")) as $x
            | startswith("| ") and endswith(" |")
              and ($x | length) == 3 and ($x[0] | test("^[A-Za-z0-9_]+$"))
              and all($x[1:][]; test("(^|[^\\\\])\\|") | not)
              and (($x[1] == "inferido" and $x[2] == "—") or ($x[1] | span1) and ($x[2] | span1)))
    and all($L[$c + 6 + $r:][]; . == "")
  end;
# A folha-índice de um flows.md (o texto cru): {linhas: [{id, alcance, fluxo, tipo}], fluxos: [k…],
# locs: {id: "arquivo:linha" | "inferido"}}, com a tabela `Pontos de entrada`, os números dos H2
# `## Fluxo k:` e a tabela Evidências do índice; null quando a tabela não se lê, um número da tabela não
# tem H2 (e vice-versa), um H2 se repete ou um fluxo não tem o corpo de `fluxo_ok`. É o que o
# `flows <ponto>` preserva.
def indice_flows:
  (split("\n") | map(sub("\r$"; ""))) as $L
  | [range(0; $L | length) | select($L[.] | test("^## Fluxo [0-9]+: "))] as $hp
  | ([$hp[] | $L[.] | capture("^## Fluxo (?<k>[0-9]+): ") | .k | tonumber]) as $H
  | ([range(0; $L | length) | select($L[.] == "| Id | Ponto | Classe | Sinal | Alcance | Churn 90d | Fluxo |")] | first) as $h
  | if $h == null then null
    else
      ($L[$h + 2:] | (map(startswith("|") | not) | index(true)) // length) as $n
      | [ $L[$h + 2:$h + 2 + $n][]
          | first(capture("^\\| `(?<id>pe_[A-Za-z0-9_]+)` \\| .* \\| (?<a>[0-9]+|—) \\| [0-9]+ \\| (?:fluxo (?<k>[0-9]+) \\((?<t>flowchart|sequence|state)\\)|—) \\|$"), {ruim: true}) ] as $R
      | ([$L[$h:($hp[0] // ($L | length))][] | capture("^\\| (?<id>pe_[A-Za-z0-9_]+) \\| (?<loc>[^|]+) \\| ")
          | {key: .id, value: (if .loc == "inferido" then "inferido" elif (.loc | span1) then (.loc | unspan1) else null end)}]
         | from_entries) as $locs
      | if any($R[]; .ruim) then null
        else
          ($R | map({id, alcance: (if .a == "—" then null else (.a | tonumber) end),
                     fluxo: (if .k == null then null else (.k | tonumber) end), tipo: .t})) as $rows
          | if ([$rows[] | .fluxo | numbers] | sort) == ($H | sort) and ($H | unique | length) == ($H | length)
               and all(range(0; $hp | length); . as $j | $L[$hp[$j]:($hp[$j + 1] // ($L | length))] | fluxo_ok)
            then {linhas: $rows, fluxos: $H, locs: $locs} else null end
        end
    end;
# A folha-índice velha ainda descreve o inventário $inv: cada ponto com fluxo existe nele, no mesmo
# `arquivo:linha` da tabela Evidências do índice (o ponto `inferido` vale pelo id). Ponto que sumiu ou id
# que trocou de dono pede o `flows` inteiro.
def indice_atual($inv):
  . as $V
  | ($inv.entradas | map({key: .id, value: "\(.arquivo):\(.linha)"}) | from_entries) as $I
  | all($V.linhas[] | select(.fluxo != null);
        . as $r | $I[$r.id] != null and ($V.locs[$r.id] as $l | $l == "inferido" or $l == $I[$r.id]));
