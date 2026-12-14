# Research: Ferroprint, como uma folha chega aberta sem mão humana (2026-10-21)

Snapshot datado, ticket #187. Alimenta uma futura skill do groundfast que investiga uma codebase e desenha arquitetura, montagem e lógica no Ferroprint. Não é verdade corrente: o `src/engine.js` recebeu 14 commits em dois dias, e só parte deles mexeu no schema (ver §6).

- **Alvo:** `bjarneo/ferroprint`, branch `main`, SHA `e5010137318e1bba8e9fae40f2404074c6311728` (`e501013`, 2026-10-08). App: <https://bjarneo.github.io/ferroprint/>.
- **Citação:** `path@e501013:linha`. O código do Ferroprint é a fonte primária; foi lido, nunca executado (o round-trip da §3 e os testes de browser da §4 usam só o app publicado e scripts próprios fora do repo).
- **Legenda:** **Fato** = lido no código ou observado numa execução desta pesquisa · **Inferência** = conclusão minha a partir de fatos · **Não verificado** = não testado nem lido em fonte primária.

## 1. JSON do projeto

**Portas de entrada que validam: todas passam por `cleanDoc`** (`src/engine.js@e501013:690`). Ele é chamado ao abrir arquivo (`src/editor/project.js@e501013:336`), ao abrir link `#p=` (`project.js@e501013:306`) e ao ler o IndexedDB (`src/storage.js@e501013:29`).

### Schema aceito

- **Fato:** raiz `{ meta, settings, sheets[], active, files? }`. Sem `sheets` array não vazio, `cleanDoc` devolve `null` e o app mostra erro (`engine.js@e501013:690-693`).
- **Fato:** `meta` (title block do projeto): `project`, `drawnBy`, `date`, `rev` (strings) e `logo` (id de arquivo em `files`) (`engine.js@e501013:696-701`). Os campos por folha do title block são `number` (ex.: `A-101`), `name` e `unit` (`engine.js@e501013:651-668`; `unit` ∈ `px|ft|m`, `UNITS` em `:94`). A escala exibida deriva de `unit` + `settings.grid` (`scaleLabel`, `engine.js@e501013:464`); o exporter desenha o bloco PROJECT / DWG NO / REV / TITLE / SCALE / SHEET / DRAWN BY / DATE (`src/editor/exporter.js@e501013:56-70`).
- **Fato:** `settings`: `lettering` ∈ `hand|technical`, `caps` bool, `grid` ∈ `10|20|25`, `route` ∈ `elbow|straight|curve` (`engine.js@e501013:669-677`, `:95-97`).
- **Fato:** sheet: `{ id, number, name, unit, view, nodes[], edges[] }`; `view` é `{x,y,k}` ou `null` (`engine.js@e501013:651-668`).
- **Fato:** node obrigatório: `type`, `x`, `y`, `w`, `h` numéricos finitos. Sem isso o node é **descartado em silêncio** (`engine.js@e501013:595-601`). Opcionais com default: `id` (qualquer string; duplicada vira id novo), `label`, `sub`, `dashed`, `fill` ∈ `none|tint|hatch|paper`, `size` ∈ `s|m|l`, `flip`, `rot` ∈ `0|90|180|270` (só tipos girantes), `group` e `file` (regex `^[a-z0-9]{1,16}$`), `locked` (`engine.js@e501013:595-627`).
- **Fato, tipos de node:** `SHAPES` (15 base: `box service database queue actor zone decision terminal window button input image room note text`, `engine.js@e501013:14-30`) + 69 símbolos da biblioteca (`src/library.jsx`: plan, furniture, system, flow, interface; ids como `server cloud browser mobile lock function container globe file users mail bucket firewall clock key data fdoc subproc manual delay prep manualop store onpage offpage`) + `path`, `line`, `cloud`, `class` (`engine.js@e501013:595-600`, `:32`). Tipo desconhecido: node descartado.
- **Fato, zonas:** `type: "zone"` é um quadro tracejado; com `pkg: true` vira pasta de pacote UML; aceita `icon` de nuvem para a aba (`engine.js@e501013:613-614`). Zona não é obstáculo de roteamento (`engine.js@e501013:313`). Não há campo `parent`: o contêiner é geométrico, ou `group` (agrupa para mover junto, não aninha visualmente).
- **Fato, ícones cloud:** `type: "cloud"` exige `icon` no formato `<aws|azure|gcp|alibaba>/<id>` (`src/cloud.js@e501013:15`, `engine.js@e501013:597`). Um `cloud` sem chave bem formada é descartado. **Fato:** a validação confere só o formato da chave, não a existência do id; os ids vivem em `public/cloud/<provider>.json` (campo `icons`; no `gcp.json` são 251, ex.: `access-context-manager`) e o app os baixa sob demanda (`cloud.js@e501013:29-38`). O README conta 806 AWS, 637 Azure, 251 GCP, 306 Alibaba (`README.md@e501013:Cloud icons`). **Inferência:** id que não existe no JSON do provider passa pela validação e cai no render sem ícone; a skill deve conferir o id no JSON do provider.
- **Fato, frames de nuvem:** `FRAMES` (28) são zonas pré-dimensionadas com o ícone de grupo do provider, ex.: `aws-vpc`, `azure-rg`, `gcp-project` (`cloud.js@e501013:48-77`). No JSON isso é só `zone` + `icon`.
- **Fato, UML:** `type: "class"` com `kind` ∈ `class|abstract|interface|enum|entity`, `attrs` e `ops` (texto, uma linha por membro, máx. 5000 chars cada) (`engine.js@e501013:615`, `:413-421`). Pacote = `zone` com `pkg`. Relações no edge: `rel` ∈ `assoc|inherit|realize|depend|aggregate|compose`, multiplicidades `m1`/`m2` (máx. 24 chars) (`engine.js@e501013:424-433`, `:628-650`).
- **Fato, `path`/`line`:** exigem `pts` (`[[fx,fy],...]` em fração de w/h); `line` fica com 2 pontos e aceita `arrow` ∈ `end|both` (`engine.js@e501013:617-626`).
- **Fato, edge:** exige `from` e `to` que sejam ids de nodes existentes e diferentes entre si; senão é **descartado em silêncio**. Opcionais: `label`, `route`, `arrow` ∈ `none|end|both`, `dashed`, `fromSide`/`toSide` ∈ `top|right|bottom|left`, `fromAt`/`toAt` (0–1), `pts` (até 40 bends), `rel`, `lt`, `m1`, `m2` (`engine.js@e501013:628-650`). Sem `pts`, o app roteia o elbow ao desenhar, desviando dos nodes (`src/route.js@e501013:77`; abandona se a grade passar de 60000 nós, `:10`).
- **Fato, imagens:** `files` mapeia id → data URL `png|jpeg|webp|gif` em base64 (SVG recusado), até 12e6 chars cada (`engine.js@e501013:587-590`, `:679-688`). Só entram os arquivos que algum node usa.
- **Fato:** o app **não calcula posição**: node sem `x/y/w/h` some. Quem gera o JSON tem de dar coordenadas e tamanhos. Tamanhos padrão por tipo estão em `SHAPES` (ex.: `service` 160x80, `database` 120x110) (`engine.js@e501013:14-30`). A grade padrão é 20.

### Versão e migração

- **Fato:** o documento **não tem campo de versão** e não há função de migração em `engine.js` (`grep -in 'version|migrat'` sem ocorrência no arquivo). A validação é tolerante: preenche defaults, descarta o inválido, ignora chaves desconhecidas.
- **Fato:** a única migração existente é de armazenamento, não de schema: `ferroprint.doc.v1` (localStorage, um projeto) para a lista em IndexedDB (`src/storage.js@e501013:6-8`; README, seção *How saving works*).
- **Inferência:** documento antigo abre em app novo (campos novos ganham default). Documento novo em app velho perde campos que o app velho não conhece (ex.: `fill: "paper"` cairia em `none`, pela lista em `engine.js@e501013:607`). Como o app publicado é sempre o mais novo, o risco é para quem fixa uma cópia local.

### Quanto o formato mudou

- **Fato:** `gh api repos/bjarneo/ferroprint/commits?path=src/engine.js` devolve **14 commits entre 2026-10-06 18:00 e 2026-10-08 10:03 UTC**. Mudanças de schema, pelos títulos: grupos e lock (`11087f8`), classes UML (`57ae848`), fills e notas (`b81fe49`, `fill: paper`), logo no title block (`e501013`, `meta.logo` + `files`). Os títulos de `0705a87` e `2bcc2a4` dizem Mermaid e layout.
- **Fato:** as mudanças vistas são **aditivas**: campos opcionais novos, nenhum renomeado ou removido, pelo que os validadores atuais aceitam. Não comparei os 14 diffs um a um (**não verificado** para commits intermediários).

## 2. Mermaid

### O que `src/mermaid.js` lê

- **Fato:** cabeçalhos aceitos (`mermaid.js@e501013:9`): `flowchart` / `graph` (também `-v2`, `-elk`) com direção `TB|TD|BT|RL|LR`, `classDiagram`, `stateDiagram`, `erDiagram`, `sequenceDiagram`. Nada além disso: **pie, gantt, journey, mindmap, timeline, gitGraph, C4\*, block, architecture, sankey, quadrant, xychart** retornam `null` ("not Mermaid") e o app avisa com a lista dos cinco tipos (`src/Editor.jsx@e501013:56`).
- **Fato:** vem tirado do texto: front matter YAML (usa só `title:`), comentários `%%`, e o primeiro bloco ` ```mermaid ` de um Markdown (`mermaid.js@e501013:16-32`). Linhas com mais de 4000 chars são puladas (`:11`).
- **Fato, flowchart:** formas por marca `(((  ((  ([  [[  [(  [/ [\  {{  >  {  (  [` e a sintaxe Mermaid 11 `A@{ shape: cyl, label: "..." }` com dezenas de nomes mapeados para os 15 tipos base (nome desconhecido vira `box`) (`mermaid.js@e501013:71-91`; teste `reads Mermaid 11 shapes and keeps unknown ones as boxes`, `test/mermaid.test.js@e501013:254`); links `-->`, `---`, `-.->`, `==>`, `--x`, `--o`, com texto, comprimento (`--->`) e cadeias com `&` e `;`; `subgraph` vira zona, aninhada (`mermaid.js@e501013:92-226`).
- **Fato, class:** classes, `kind` (interface, abstract, enumeration), membros, genéricos `List~int~`, relações `<|-- *-- o-- ..>` etc. com cardinalidade e rótulo, `namespace` vira pacote, `note` vira note (`:227-317`, regex em `:244`).
- **Fato, state:** estados, início/fim, choice, fork/join, notas e estados compostos como zona (`:318-385`).
- **Fato, ER:** entidades com atributos, e crow's foot (`||--o{`) ou as palavras (`one or more`) viram multiplicidades `1`, `0..1`, `1..*`, `0..*` (`:386-431`).
- **Fato, sequence:** participantes em linha, mensagens (`->>`, `-->>`, `-x`, `-)`, ...), ativação `+/-`, notas, blocos `loop`/`alt`; layout próprio, não dagre (`:432-474`, `:635-741`).

### O que pula

- **Fato:** `classDef`, `class X estilo`, `style`, `linkStyle`, `click`, `callback`, `link`, `cssClass`, `accTitle`, `accDescr` são ignorados **sem contar** como pulados (`mermaid.js@e501013:12`). Qualquer outra linha que o parser do tipo não reconhece incrementa `skipped`, e o app diz "skipped N lines that it cannot read" (`mermaid.js@e501013:203,313,379,427,468`, `project.js@e501013:285`). Os cores de `style` se perdem: o app desenha tudo no mesmo traço azul/branco.
- **Fato:** tags HTML, entidades e ícones `fa:` saem dos rótulos; `<br>` e `\n` viram quebra de linha (`:41-53`). Uma folha em branco com nós zero devolve `{ error: 'The Mermaid text has no shapes.' }` (`:557`).
- **Fato:** `box`, `rect`, `fork`, `join`, `hourglass` etc. do Mermaid 11 caem todos em `box` (`:77`). A fidelidade de forma é parcial por desenho.

### Layout (`src/layout.js`, dagre)

- **Fato:** dagre (`@dagrejs/dagre` ^3.1.1, `package.json@e501013`) posiciona em ranks, carregado só na primeira importação (`layout.js@e501013:40-45`). Cabeçalho do arquivo: cada conector sai e entra por lados fixos, corre ortogonal por canais livres entre ranks, ganha trilhas próprias quando há corridas paralelas (`:1-6`). Zonas ganham caixa com folga (`ZONE_PAD`) e aba com o nome (`:33`).
- **Fato, o que os testes afirmam:** "does not overlap shapes, and its connectors keep clear of them" (`test/mermaid.test.js@e501013:156`), "survives a cycle and a self link" (`:136`), "keeps connectors clear of the tab with the name of a zone" (`:198`), "keeps shapes outside a group out of its zone" (`:229`). Direções TB/BT/LR/RL cobertas (`:124`, `:149`).
- **Fato, observado:** importei `flowchart LR` com `subgraph Backend`, `{{Gateway}}`, `[(DB)]` num app novo: saiu uma folha `A-102 FLOWCHART` com zona tracejada "BACKEND", hexágono, cilindro, setas retas sem cruzamento (screenshot do run). É um caso de 4 nós; **não verificado** em grafo grande (100+ nós, muitos cruzamentos).
- **Inferência:** a qualidade é a do dagre mais um pós-processamento caro, boa em DAGs e hierarquias; ciclos longos e grafos densos tendem a esticar a folha. Sem benchmark.

### Mermaid direto no app: link ou arquivo?

- **Fato:** o app tem **três** portas para Mermaid e **nenhuma é URL**: (1) arquivo `.mmd`, `.mermaid`, `.md`, `.txt` ou JSON pelo botão OPEN, `<input type=file accept=".json,.mmd,.mermaid,.md,...">` (`Editor.jsx@e501013:284`, `project.js@e501013:330-350`); (2) colar texto na folha (`clipboard.js@e501013:136-162`); (3) **FROM MERMAID** no painel NEW (`Editor.jsx@e501013:56`). `grep -rn 'location.search|URLSearchParams' src` só acha `share.js` (que preserva o `?` existente), logo **não há parâmetro `?mermaid=` nem `#mermaid=`**.
- **Fato, observado:** `DOM.setFileInputFiles` no `input[type=file]` do app publicado, com um `.mmd`, desenhou a folha (acima). O paste por `ClipboardEvent` sintético **não** funcionou no meu teste (nenhuma folha nova); **não verificado** se foi limite do evento sintético.
- **Consequência:** Mermaid até o app = arquivo por automação de browser, ou o usuário colar. Para link, a ponte é converter Mermaid em JSON por conta própria (perde o layout dagre do app) ou abrir no app, exportar JSON e gerar o `#p=` a partir dele.

## 3. Link `#p=`

- **Fato:** formato em `src/share.js@e501013:36-57`. `#p=` + tipo + base64url sem padding. Tipo `z` = `deflate-raw` do `JSON.stringify(doc)`; tipo `j` = JSON cru em base64url, aceito se o browser não tem `CompressionStream`. O gerador zera `view` de cada folha (`:38`). Ao ler, ele só aceita `z` com `DecompressionStream` ou `j` (`:51-52`). Teto de 20 MiB descomprimido (`:6`).
- **Fato:** `shareLink` monta `origin + pathname + search + #p=...`; a base publicada é `https://bjarneo.github.io/ferroprint/` (README).
- **Fato:** quem recebe o link: o app lê, **apaga o hash** (`history.replaceState`, `share.js@e501013:60`) e valida com `cleanDoc` (`project.js@e501013:301-312`). Link inválido: "This share link is damaged or incomplete".

### Round-trip (script fora do repo, `zlib.deflateRawSync`)

Script (Node v26.12.0, rodado fora do repo), na íntegra:

```js
// Round-trip do formato #p= do Ferroprint (src/share.js@e501013): 'z' + base64url(deflate-raw(JSON))
import { deflateRawSync, inflateRawSync } from 'node:zlib';
import { isDeepStrictEqual } from 'node:util';

const BASE = 'https://bjarneo.github.io/ferroprint/';
const b64u = (buf) => Buffer.from(buf).toString('base64url');

function mkDoc(n) {
  const nodes = [], edges = [];
  for (let i = 0; i < n; i++) {
    nodes.push({ id: 'n' + i, type: i % 5 === 0 ? 'database' : 'service', x: (i % 8) * 220, y: Math.floor(i / 8) * 140,
      w: 160, h: 80, label: 'Service ' + i, sub: 'sub ' + i, dashed: false, fill: 'none', size: 'm', flip: false });
    if (i > 0) edges.push({ id: 'e' + i, from: 'n' + (i - 1), to: 'n' + i, label: '', route: 'elbow', arrow: 'end', dashed: false });
  }
  return { meta: { project: 'Demo', drawnBy: '', date: '2026-10-21', rev: 'A' },
    settings: { lettering: 'hand', caps: true, grid: 20, route: 'elbow' },
    sheets: [{ id: 's1', number: 'A-101', name: 'Arquitetura', unit: 'px', view: null, nodes, edges }], active: 's1' };
}

const link = (doc) => BASE + '#p=z' + b64u(deflateRawSync(Buffer.from(JSON.stringify(doc))));
const decode = (url) => {
  const payload = url.split('#p=')[1];
  if (payload[0] !== 'z') throw new Error('not z');
  return JSON.parse(inflateRawSync(Buffer.from(payload.slice(1), 'base64url')).toString());
};

const doc = mkDoc(2);
const url = link(doc);
console.log('LINK:', url);
console.log('LINK length:', url.length);
const back = decode(url);
console.log('DECODED:', JSON.stringify(back));
console.log('ROUND-TRIP EQUAL:', isDeepStrictEqual(back, doc));
// variante 'j' (sem compressão)
const j = BASE + '#p=j' + b64u(Buffer.from(JSON.stringify(doc)));
console.log('j-variant equal:', isDeepStrictEqual(JSON.parse(Buffer.from(j.split('#p=j')[1], 'base64url').toString()), doc), 'len', j.length);

console.log('\nTamanho do link x nós (campos completos como o app grava, cadeia linear):');
for (const n of [5, 10, 20, 50, 100, 200, 500]) {
  const d = mkDoc(n);
  console.log(`nós=${n} json=${JSON.stringify(d).length}B link=${link(d).length} chars`);
}
```

- **Fato:** doc mínimo de 2 nodes e 1 edge gerou o link abaixo (457 chars) e `inflateRawSync` devolveu JSON **deep-equal** ao original (`ROUND-TRIP EQUAL: true`); a variante `j` também (892 chars).

```
https://bjarneo.github.io/ferroprint/#p=znZFNTsMwEIWvgmadSkkWFcquiBuwRF04yaQ1cuzgn7Qhyt15k1JoWSE29sz4zZvP9kw9R0XVTIN3b9xEquiZe0cZtV6d7NOEgiQqMqIyL7ebIt-UBWqeR5R2tGQUOEZtD0GMDGL2yHB4VLaFslEDjqJPnNHB65aqMke_S6spm9qdVpcjc4TwdSbRUJApNvU1exmEwWtB9dK18-9JR47JKxST1YI-nBGPmk9U2WQMxK7lG0eb4zxOgxjgSqpWgVE5UwWeaV3RWmyxH6l6xGZUzQbqF_ajbvhBDEKqhS7Va9YqcMO8Uybgfp02orfOinPQHzKrR9gZPXypluzKU_zwhMuEC05Z_hWouAMq_gm0z4jbw-1TsVh13vXfz-auwFcE-v2HGSnvsSNf__2OZNnLFNVEPfLlc5dP
```

- **Fato, o app publicado abre o link:** num Chrome headless (já instalado, sem instalar nada) com perfil novo, acionado por CDP puro, o link abriu a folha `A-101 ARQUITETURA` com "SERVICE 0" (cilindro) → "SERVICE 1", title block `DEMO / A-101 / REV A`, status `SAVED`, e o hash foi limpo (`location.hash === ""`).
- **Fato, observado, muda a automação:** abrir o mesmo link num perfil que **já tem projeto** não abre direto: aparece o painel `SHARED PROJECT` com `OPEN AS A NEW PROJECT` / `ADD ITS SHEETS TO THIS PROJECT` e espera clique (`project.js@e501013:309-322`). O abrir direto só vale na primeira visita (`_fresh`, perfil sem projetos, `storage.js@e501013:177-189`). Para um humano que clica no link, é o comportamento esperado.

### Tamanho e limites

Medi com nodes completos como o app grava (campos `id,type,x,y,w,h,label,sub,dashed,fill,size,flip`) e uma cadeia linear de edges:

| nós | JSON | link (chars) |
|---|---|---|
| 5 | 1343 B | 553 |
| 10 | 2524 B | 699 |
| 20 | 4956 B | 987 |
| 50 | 12256 B | 1792 |
| 100 | 24458 B | 3055 |
| 200 | 49492 B | 6017 |
| 500 | 124587 B | 14004 |

- **Fato:** cerca de 28 chars por nó nessa amostra regular (rótulos curtos, repetitivos). **Inferência:** rótulos reais e coordenadas variadas comprimem menos; contar 40 a 80 chars por nó para estimar.
- **Fato:** Chromium define `kMaxURLChars = 2 * 1024 * 1024` (`url/url_constants.h`, <https://raw.githubusercontent.com/chromium/chromium/main/url/url_constants.h>). **Não verificado** em fonte primária para Firefox e Safari: a literatura secundária cita ~65 mil (Firefox) e ~80 mil chars (Safari) (Stack Overflow 417142, Baeldung); tratar como ordem de grandeza.
- **Inferência:** pelos números acima, 500 nós (14 mil chars) cabem nos browsers; o limite prático vem dos canais por onde o link passa, não do app. **Não verificado:** limites do markdown do GitHub para um link longo, de linha de terminal (TTY canônico) e de apps de chat. Regra conservadora para a skill: até ~2000 chars (~50 nós) sem preocupação; acima, entregar o `.ferroprint.json` ao lado do link.

## 4. Export headless

- **Fato, o export depende de DOM e canvas:** `buildSVG` renderiza React para um `div` solto e serializa o SVG; PNG desenha o SVG num `<canvas>`; PDF rasteriza cada folha e embute (`src/editor/exporter.js@e501013:26-35`, `:37-49`, `:113-135`). Logo: **não há export sem browser**; sem tocar no código do app, a via é dirigir o app publicado.
- **Fato:** SVG leva as fontes embutidas (`fontCSS`, `exporter.js@e501013:83`) e title block + moldura quando é a folha inteira (`:84-87`). PNG tem escala 2 e teto de 8000 px no lado maior (`:15`, `:104`). PDF: A3, **uma imagem RGB por página** (FlateDecode) com marcadores por folha, ~3300 px no lado longo, **não é vetorial** (`src/pdf.js@e501013:1-2`, `exporter.js@e501013:50-51`); exige `CompressionStream` (`:115`).
- **Fato, como o app recebe o projeto:** hash `#p=` (§3), arquivo JSON/Mermaid pelo `<input type=file>` oculto, paste, e drop de arquivo (`Editor.jsx@e501013:284`, `clipboard.js@e501013:169-178`).
- **Fato, observado, funciona:** com Chrome headless e CDP puro (WebSocket nativo do Node, sem instalar nada), abri o link, hookei `URL.createObjectURL`, cliquei os botões `SVG`, `PNG`, `PDF`, `JSON` do app publicado e capturei os blobs numa corrida limpa: `A-101-arquitetura.svg` (`image/svg+xml`, 77 289 B, começa em `<svg xmlns=`), `A-101-arquitetura.png` (74 133 B, assinatura PNG), `demo.pdf` (130 687 B, cabeçalho `%PDF-1.4`), `demo.ferroprint.json` (1271 B). Script: `.../scratchpad/cdp2.mjs`.
- **Fato, ressalva:** a mesma automação falhou em outras tentativas (downloads vazios, `input[type=file]` ainda não montado) quando a espera pós-load foi curta (4 a 8 s) ou a rede oscilou. **Inferência:** a skill precisa esperar um sinal de pronto (ex.: botões `SVG`/`PNG` presentes e `SAVED` no topo) em vez de `sleep`.
- **Fato:** `chrome --headless --screenshot` e `--dump-dom` direto **não bastam**: o DOM saiu vazio e o screenshot só azul, porque capturam antes do React montar. Precisa de CDP (ou Playwright/Puppeteer, **não verificados** aqui por não estarem instalados).
- **Não verificado:** conteúdo visual do PDF e do PNG (só tamanho e assinatura). O SVG não foi aberto como imagem. Safari/Firefox headless.
- **Fato:** o `.ferroprint.json` exportado é o doc validado, útil como canonização: JSON gerado por script → app → `JSON` → documento normalizado, sem campos inválidos.

## 5. Mermaid no GitHub

- **Fato (doc oficial):** GitHub renderiza ` ```mermaid ` em Issues, Discussions, PRs, wikis e arquivos Markdown (<https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/creating-diagrams>, lido em 2026-10-21). A página diz que um plugin Mermaid de terceiros pode causar erro e ensina `info` dentro de um bloco `mermaid` para ver a versão em uso.
- **Fato:** a página **não publica** limite de tamanho, lista de tipos, nem número de versão. Ela manda checar a versão com ` ```mermaid\ninfo\n``` `.
- **Não verificado:** limites de GitHub para tamanho do diagrama. Os padrões do Mermaid são `maxTextSize: 50000` caracteres e `maxEdges: 500` (`packages/mermaid/src/schemas/config.schema.yaml`, <https://raw.githubusercontent.com/mermaid-js/mermaid/develop/packages/mermaid/src/schemas/config.schema.yaml>). **Inferência:** o GitHub provavelmente usa esses padrões (bundle do Mermaid), mas nenhuma fonte do GitHub confirma.
- **Não verificado, C4:** a Discussion community#197898 (2026-06-03) afirma que `C4Context`/`C4Container` aparecem como texto cru no GitHub; foi **fechada por um bot** por formato, sem resposta de staff, então é relato de usuário, não doc. Trate como "provavelmente não suportado" até testar com um bloco `info` e um bloco C4 num repo próprio.
- **Inferência:** por isso, para arquitetura que precisa aparecer no GitHub sem imagem, `flowchart` com `subgraph` é o tipo seguro e é também o que o Ferroprint lê (§2). Elas coincidem em flowchart, class, state, ER e sequence, e divergem em C4 e demais tipos.

## 6. Estabilidade e licença

- **Fato:** `gh api repos/bjarneo/ferroprint --jq .license` devolve **`null`**; o repo não tem arquivo de licença. Sem licença, o código é "todos os direitos reservados": só leitura, sem direito de copiar ou redistribuir (o ticket já registra isso). Isso não bloqueia **usar o app publicado**, mas bloqueia copiar o código para dentro do groundfast, embutir o app ou fazer fork do formato.
- **Fato:** criado em 2026-10-06T18:00Z, último push em 2026-10-08T10:03Z (13 dias antes desta pesquisa); 27 commits, 59 estrelas, 1 issue aberta, `archived: false`; **0 releases e 0 tags**; `package.json` `version: "1.0.0"`, `private: true`, nunca mudou de versão.
- **Fato:** sem campo de versão no doc, sem schema JSON publicado, sem doc do formato: a "especificação" é o `cleanDoc` mais os testes `test/engine.test.js`.
- **Sinais a favor:** validação defensiva e tolerante (`engine.js@e501013:586-726`); testes para share, engine, mermaid, pdf, storage; mudanças aditivas; o app valida tudo que entra.
- **Sinais contra:** 14 commits no `engine.js` em ~40 h, projeto de um autor, sem releases, sem licença, hospedado em GitHub Pages sem contrato de estabilidade. **Inferência:** esperar que o formato mude de novo; a skill deve **ler o `cleanDoc` do SHA que testou** e validar contra o app publicado a cada uso, em vez de congelar o schema na skill.

## Implicações para a skill

1. **Porta principal: link `#p=z...` gerado por script** (§3, round-trip verificado, app abre na primeira visita). Entregar também o `.ferroprint.json`, porque a segunda abertura num perfil com projeto pede um clique (`ADD`/`OPEN AS NEW`).
2. **Não existe URL para Mermaid.** Se a fonte for Mermaid, converter para JSON no próprio script, ou entregar o `.mmd` para o usuário abrir pelo OPEN; automação de browser só se for preciso renderizar.
3. **O JSON precisa de `x/y/w/h` em todo node**; sem layout automático nesse caminho. A skill deve embutir uma regra de posicionamento (grade 20, tamanhos de `SHAPES`) e usar `zone` + `group` para contêineres. O Mermaid dá layout de graça (dagre), mas só para 5 tipos.
4. **Validar antes de entregar:** nó sem coords ou tipo desconhecido, edge com `from/to` inexistente e `cloud` sem chave `provider/id` somem em silêncio (§1). Conferir os ids de ícone no `public/cloud/<provider>.json`.
5. **Sem versão no formato:** ancorar no SHA lido, reler o `cleanDoc` quando o `main` andar, e testar o link no app publicado (CDP, esperando sinal de pronto) como smoke antes de confiar.
6. **Export headless é viável, mas é browser:** Chrome + CDP, clicar `SVG/PNG/PDF`, capturar o blob. PDF é raster A3. Usar para anexar PNG/SVG ao PR; não prometer vetorial.
7. **Para o GitHub, o fallback é Mermaid `flowchart`/`subgraph`:** C4 e demais tipos são incertos (§5). Versão e limites vêm de um bloco `info` num repo de teste, não da doc.
8. **Sem licença: só uso do app publicado e leitura do código.** Não vendorizar fonte, ícones ou o app no groundfast; registrar a dependência e o risco de o autor mudar o formato (§6).
