# Contrato da lista estruturada

O agente de camada devolve um objeto JSON e nada mais. `scripts/check.sh` valida a forma e confere cada evidência; `scripts/render.sh` é quem transforma a lista em Mermaid. Uma lista é uma **folha**: a camada `runtime` devolve uma (com schema, um objeto com duas: peças e ER, ver §Folha ER), a `assembly` devolve um objeto com duas (ver §Camada assembly) e a `flows`, um objeto com um fluxo por ponto de entrada traçado (ver §Camada flows).

```json
{
  "folha": { "camada": "runtime", "assunto": "peças em runtime", "tipo": "flowchart", "parcial": false, "fora": [] },
  "nos": [
    { "id": "api", "rotulo": "API HTTP", "fronteira": "processo", "status": "observado",
      "evidencias": [ { "arquivo": "packages/api/src/server.ts", "linha": 15, "trecho": "app.listen(3000);" } ] }
  ],
  "setas": [
    { "id": "api_fila", "de": "api", "para": "fila", "rotulo": "publica pedido", "status": "observado",
      "evidencias": [ { "arquivo": "packages/api/src/server.ts", "linha": 11, "trecho": "await redis.lpush(ORDERS_QUEUE" } ] }
  ]
}
```

## Campos

- `folha.camada`: `runtime`, `assembly` ou `flows`. `folha.tipo`: `flowchart`, ou `er` na folha ER da `runtime`; o fluxo também vai `flowchart`, e o tipo final dele é do gerador (§Camada flows). `parcial` e `fora`: `false` e `[]` na folha completa; na que esgotou o teto, §Teto de leituras.
- `id`: `[A-Za-z0-9_]+` (na folha ER e no fluxo também começa por letra ou `_`), único entre nós e setas, e fora das palavras que a folha já usa (as de `scripts/reservados.txt`, com as do `sequenceDiagram` e do `stateDiagram-v2`, sem diferenciar maiúsculas). `de` e `para` são ids de nós. No máximo 200 elementos e 5 evidências por elemento.
- `rotulo`: 1–60 caracteres, o nome que o leitor reconhece. `folha.assunto`: 1–120 caracteres, só letras, números, espaço e `.,:/_()-`. Nenhum dos dois leva segredo: texto que o `redact.sh` mudaria é recusado.
- `fronteira` (só nó), um `subgraph` por valor usado. Camada `runtime`: `processo` (o que roda: servidor, worker, cron, CLI), `armazenamento` (banco, fila, cache, bucket) ou `externo` (serviço de terceiro fora do repo). Camada `assembly`: `modulo` (pacote, serviço ou pasta de código; também o que é gerado), `etapa` (passo do caminho até o ar: gatilho, job, build) ou `destino` (onde o resultado chega: registry, ambiente, produção). Camada `flows`: `passo` (um passo no código do repo), `estado` (um estado de máquina de estados declarada no código), `armazenamento` ou `externo`. Folha ER: `tabela`.
- `status`: `observado` exige ao menos uma evidência; `inferido` é o elemento que você acredita existir sem uma linha que o prove, e vai com `evidencias: []` (evidência num inferido é validada igual e depois descartada).

## Evidência

- **Uma linha só**, sem faixa; `linha` é inteiro ≥ 1. Peça ou serviço: a linha do manifest, do Compose ou do Dockerfile que o declara, ou a linha do código que o sobe. Seta: a linha da chamada (publicar, consumir, conectar, requisitar) no lado de quem a faz.
- `arquivo`: caminho relativo à raiz do repo, de um arquivo **versionado** no git (fora de `.git/`), sem `..`.
- `trecho`: 1–60 caracteres copiados literalmente daquela linha, sem contar os espaços das pontas. A conferência compara texto exato: parafrasear quebra a prova.
- Segredo na linha: copie o trecho como está; a conferência e a tabela passam tudo pelo `redact.sh`.
- **Conferência** (`check.sh`): o arquivo e o trecho passam pelo `redact.sh`, e o trecho aparado é procurado como substring literal em cada linha: na linha citada é `confere`; só em outra, `movida` (a mais perto; no empate, a menor); em nenhuma, ou arquivo inexistente, `quebrada`. Trecho de várias linhas nunca casa. No desenho (`render.sh`), a movida leva a linha nova, a quebrada sai, e o observado sem evidência conferida vira `inferido` (`<br/>inferido`, borda tracejada, seta pontilhada); cada trecho da tabela é redigido sozinho e só depois cortado em 60, e o rótulo sai com `#`, `"`, `<`, `>` e crase como entidade.

## Teto de leituras

O teto é de **60 leituras por folha**: na `runtime` com schema, as peças e a ER; na `assembly`, cada uma das duas; na `flows`, cada fluxo. Conta a chamada que traz conteúdo do repo (abrir um arquivo ou um trecho dele, uma busca que devolve linhas), na folha para a qual foi feita; listar nomes (arquivos, pastas, `git ls-files`, busca que devolve só caminhos) não conta.

Esgotou o teto antes de terminar a folha: pare de ler para ela e entregue-a com o que já provou, `parcial: true` e, em `fora`, o que ficou sem ler: um item por arquivo, pasta ou símbolo, pelo caminho ou nome (nunca um trecho do conteúdo), até 50 itens de 1 a 200 caracteres. A conferência recusa como `INVALIDO` a folha `parcial: true` sem `fora`, `fora` com itens numa folha sem `parcial: true`, mais de 50 itens, item vazio (ou só invisível, ou sem letra nem número), acima de 200 caracteres ou com quebra de linha.

O `render.sh` escreve a folha parcial com a marca `**Folha parcial**` e a lista do que ficou de fora antes do bloco mermaid (cada item sem invisível, redigido e só então cortado em 120, num code span) e conta as folhas parciais desta corrida no `parciais=` do token. A lista não é evidência: o `verify` não a confere. A folha-índice da `flows` nunca é parcial: sai do inventário, sem agente e sem leitura (o teto dela é o de 200 pontos).

## Camada assembly

Duas folhas `flowchart`, escritas por `render.sh` em `docs/architecture/assembly.md`, nesta ordem. O agente devolve **um** objeto, `{"folhas": [<módulos>, <build e deploy>]}`, e cada elemento é uma lista deste contrato com `folha.camada: assembly`; `check.sh` e `render.sh` leem esse arquivo direto, conferem folha a folha e apontam o problema como `.folhas[i]…`. O `assunto` de cada folha vira o título dela.

1. **Módulos**: quem importa ou gera quem. Nós `modulo`, um por corte do `inventory.json` (`cortes`: o pacote, o serviço ou a pasta), com a evidência na linha que o declara (`arquivo`/`linha` do corte). Seta `importa` ou `gera` na linha do import ou do passo de geração, do lado de quem usa.
2. **Build e deploy**: do commit até produção. Nós `etapa` e `destino`; seta na linha do Dockerfile, do workflow ou do arquivo de deploy que liga uma etapa à seguinte.

O Ferroprint lê só o primeiro bloco Mermaid de um arquivo: do `assembly.md` abre a folha de módulos.

## Camada flows

O agente devolve `{"fluxos": [<fluxo>…]}`, até 10, e cada fluxo é uma lista deste contrato com `folha.camada: flows` e `tipo: flowchart`, mais `entrada`: o `id` de um ponto de `entradas` do `inventory.json`, sem repetir (ou `achado`, abaixo). Inventário sem ponto de entrada: `{"fluxos": []}`; com ponto, ao menos um fluxo. `check.sh` confere fluxo a fluxo e aponta o problema como `.fluxos[i]…`; uma folha `flows` solta, fora de `fluxos`, é `INVALIDO`. O `assunto` vira o título do fluxo.

**Candidatos.** Só os candidatos são traçados: o `scripts/entradas.sh` marca até 6, e o agente traça esses e só esses. O ponto de entrada tem um **nível**: 1 é processo de runtime (CMD de Dockerfile, serviço do Compose, processo do Procfile, binário do Cargo ou do Go, `bin` do package.json, script do pyproject); 2 é script ou alvo (script do package.json, alvo de Makefile e justfile, job de CI, executável). Ordem dos candidatos: produto antes de apoio, depois o nível, o churn e a ordem do inventário; os de apoio só entram quando há menos de 3 de produto. O **churn** de um ponto = commits que tocam o arquivo dele nos 90 dias até a data do commit do HEAD (não do relógio: o mesmo commit dá o mesmo desenho).

**Achado pelo agente.** Um ponto de entrada que nenhum sinal da coleta acha (skill declarada por pasta, rota de framework, handler serverless) vem num fluxo com `achado` no lugar de `entrada`: `{"nome": "<1–200 caracteres>", "arquivo", "linha", "trecho"}`, a linha que declara o ponto, no formato de §Evidência. O `check.sh` confere essa prova como evidência: arquivo fora do repo ou não versionado, prova quebrada, ponto que já está no inventário (o INVALIDO diz o `id` dele, que vai em `entrada`) e achado repetido são `INVALIDO`; a movida segue com a linha nova. O `render.sh` grava o achado no `inventory.json` antes da folha-índice, com `tipo: agente`, `achado: true`, o nome (sem invisível, redigido e cortado em 40) e o trecho (redigido e cortado em 60), e o mesmo reconhecimento de apoio da coleta; o `id` sai como o dos outros pontos (`pe_<slug>`). A coleta seguinte o mantém enquanto o arquivo estiver versionado no recorte, e o `verify` confere a prova dele ([`doc-viva.md`](doc-viva.md) §Veredito).

**Escolha.** Quem escolhe os fluxos desenhados é o `render.sh`, sem LLM. **Alcance** de um fluxo = quantas peças de `pecas` um elemento observado alcança: o `id` do nó é o da peça, ou uma prova conferida a cita (a régua da peça sem caixa, [`doc-viva.md`](doc-viva.md) §Veredito). Ordem: produto antes de apoio, depois alcance, churn e a ordem do inventário; os 3 primeiros viram folha.

**Tipo.** O `render.sh` também escolhe o tipo de cada fluxo desenhado, pela evidência que ficou conferida: `state` quando o fluxo tem 2 nós `estado` observados e uma seta observada entre dois deles (a máquina de estados provada no código), `sequence` quando o alcance é 3 ou mais, `flowchart` nos outros, nesta ordem. Em `sequence`, cada nó é um participante e cada seta uma mensagem (a inferida, pontilhada); em `state`, cada nó é um estado e cada seta uma transição. O rótulo dos dois leva `<br/>arquivo:linha`, com `#`, `"`, `<`, `>`, crase, `;`, `%` e `\` como entidade, e no texto da transição também `:` (o `::` quebra o `stateDiagram-v2`). O fluxo tipado passa de novo pelo `check.sh` (`sequence` pede um participante; `state`, 2 estados) antes de ser escrito.

**Fluxo nomeado.** `render.sh <raiz> <lista> --nomeado <ponto>` (o `flows <ponto>` da skill; `<ponto>` é o `id` da coluna Id da folha-índice): a lista traz só o fluxo desse ponto, que o `scripts/entradas.sh <raiz> --nomeado <ponto>` marcou como o único candidato. Com um `flows.md` escrito, o fluxo entra no lugar do fluxo do mesmo ponto, ou depois do último; a folha-índice é refeita, com o alcance, o fluxo e o tipo dos outros pontos lidos da tabela dela, e os outros fluxos ficam byte a byte. Sem `flows.md`, sai a folha-índice e esse fluxo. Saídas do `entradas.sh` antes do agente, e do `render.sh` de novo: `USO fluxo-invalido` (sem a forma `pe_…`, vazio inclusive), `USO fluxo-inexistente` (fora do inventário), `USO indice-ilegivel docs/architecture/flows.md` (a tabela `Pontos de entrada` não se lê, não bate com os H2 `## Fluxo k:`, um H2 se repete, ou um fluxo tem corpo fora do formato do gerador: título, linha `Ponto de entrada`, um bloco mermaid, tabela Evidências) e `USO indice-desatualizado docs/architecture/flows.md` (um ponto com fluxo sumiu do inventário ou não está mais no `arquivo:linha` da tabela Evidências do índice). Nos dois últimos, rode `flows` sem ponto.

`docs/architecture/flows.md` traz, nesta ordem, a **folha-índice** e os fluxos escolhidos. A folha-índice sai do inventário, sem agente: a linha do que foi traçado e escolhido, a tabela `Pontos de entrada` (id, classe, sinal de apoio, alcance, churn e fluxo com o tipo de cada ponto; o achado pelo agente vem marcado), um nó por ponto (subgraph `Produto` e `Apoio (rebaixado)`, pela classe) e a tabela Evidências com a linha de cada ponto, redigida e conferida como as outras. Linha acima de 2000 bytes sai `inferido`; a prova do achado é o trecho gravado no inventário. Cada fluxo abre com a linha `Ponto de entrada: <id> · tipo <tipo>`. O Ferroprint abre a folha-índice.

Os pontos de entrada e o sinal de apoio são da coleta (`collect.sh`, seção entradas): Dockerfile com CMD, serviço do Compose com build, processo do Procfile, job de CI, scripts e `bin` do package.json, scripts do pyproject, binários do Cargo e do Go, executáveis e alvos de Makefile/justfile da raiz, até 200. **Apoio** é o ponto com uma das palavras `test`, `tests`, `spec`, `specs`, `lint`, `check`, `ci`, `build`, `release`, separada por `- _ .` (e `/` e `:` no nome de script ou alvo). O sinal diz onde ela está, nesta ordem: `ci: <arquivo>` (todo job de CI), `script: <nome>` ou `alvo: <nome>`, `nome: <arquivo>` (o nome do arquivo do ponto), `caminho: <pasta>` (uma pasta do caminho). Caminho com caractere invisível (controle, C1, bidi) fica de fora; no nome, ele vira espaço. A classe chega pronta ao agente, que só traça.

## Folha vazia

`nos: []` e `setas: []`, escritos pelo agente, dizem "li os lugares e não achei nada". O `render.sh` escreve essa folha com um nó `Nada encontrado` que lista onde a skill procurou, e a tabela Evidências sem linhas. Arquivo que o agente não conseguiu ler sai como texto de erro no lugar do JSON; lista que falta, JSON quebrado ou campo ausente é `INVALIDO` (o `check.sh` pede `nos` e `setas` como array): leitura que falhou nunca vira "nada encontrado". Só um `runtime.md` vazio cobre as peças de manifest na conferência (um pacote não é processo); qualquer outra peça do inventário ainda pede caixa.

## Folha ER

Existe só quando o `schema` do `inventory.json` não é vazio (tabelas de migrations `.sql`, `model` do Prisma, `pgTable`/`mysqlTable`/`sqliteTable` do Drizzle, `__tablename__` do SQLAlchemy). Nesse caso a `runtime` devolve `{"folhas": [<peças>, <ER>]}` e `runtime.md` ganha a folha ER depois da de peças; sem schema, devolve a lista única de peças e não há ER (o `render.sh` recusa uma folha ER sem schema no inventário, e uma folha só quando o inventário tem schema). Fora do `schema` ficam: nome de tabela na linha seguinte ao `CREATE TABLE`, nome com espaço, tabela temporária, arquivo acima de 2 MB, linha acima de 2000 bytes e ORM fora dos quatro. `folha.tipo: "er"`, `fronteira: "tabela"`.

- Nó: uma tabela. `id` = o `id` da entrada do `schema` (já seguro para o Mermaid), `rotulo` = o nome da tabela. Evidência: a linha do `CREATE TABLE`, do `model` ou do `__tablename__`/`pgTable` que a declara (é a `linha` da entrada do `schema`).
- Seta: chave estrangeira, de quem a tem (`de`, o lado "muitos") para a tabela referenciada (`para`), desenhada `}o--||`; `rotulo` = a coluna. Evidência: a linha de `REFERENCES`, `@relation`, `ForeignKey` ou `.references(`.
- O rótulo de nó e de relação leva `arquivo:linha` depois de ` @ `; o inferido leva `inferido` no lugar, e a relação inferida é pontilhada (`}o..||`).
