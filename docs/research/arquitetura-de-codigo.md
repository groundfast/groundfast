# Research: como agentes e ferramentas extraem arquitetura de código em qualquer linguagem

**Snapshot 2026-10-21.** Resposta ao ticket [groundfast/groundfast#188](https://github.com/groundfast/groundfast/issues/188). Alimenta uma futura skill que investiga qualquer codebase e desenha três camadas: **arquitetura** (peças em runtime e como conversam), **montagem** (encaixe dos módulos, build/deploy) e **lógica** (fluxos). Cada caixa e seta leva `arquivo:linha`; o que não tem prova aparece como inferido.

Método: licença, último push e arquivamento vêm de `gh api repos/<owner>/<repo>` em 2026-10-21; o resto vem do README, da doc oficial ou do `docs/` de cada ferramenta, lidos por trecho. Nenhuma ferramenta foi instalada nem executada: **custo em tokens, tempo e dependências é lido da doc, não medido**.

Legenda: **Fato** = lido em fonte primária, com URL · **Inferência** = conclusão tirada de fatos, marcada como inferência · **Não verificado** = não achei na fonte primária ou não li a fonte.

## Tabela-resumo

| Ferramenta | Extrai | Como | Linguagens | Saída | Licença / último push |
| :-- | :-- | :-- | :-- | :-- | :-- |
| [GitDiagram](https://github.com/ahmedkhaleel2004/gitdiagram) | Grupos, nós e arestas de arquitetura, com caminhos do repo | LLM sobre árvore + README + trechos de fonte; validação e compilação determinísticas | Qualquer (LLM) | Mermaid, MCP | MIT / 2026-10-20 |
| [Swark](https://github.com/swark-io/swark) | Diagrama de arquitetura da pasta escolhida | LLM (Copilot) sobre arquivos lidos até o limite de tokens | Qualquer (LLM) | Mermaid em `.md` + log dos arquivos usados | AGPL-3.0 / 2025-03-21 |
| [CodeBoarding](https://github.com/CodeBoarding/CodeBoarding) | Componentes, relações e referências de fonte | Híbrido: análise estática via language servers, LLM nomeia e descreve | Python, TS/JS, Java, Kotlin, Go, PHP, Rust, C# | `analysis.json`, Mermaid, HTML, MDX, rst | MIT / 2026-10-20 |
| [DeepWiki / Devin](https://docs.devin.ai/work-with-devin/deepwiki) | Wiki com diagramas e links para o código | LLM sobre índice do repo; planejamento por cluster | Qualquer (LLM) | Páginas de wiki | Serviço fechado (licença: não verificado) |
| [dependency-cruiser](https://github.com/sverweij/dependency-cruiser) | Grafo de imports e violações de regra | Estático | JS, TS, CoffeeScript, LiveScript | dot, mermaid, json, csv, html, texto | MIT / 2026-10-19 |
| [madge](https://github.com/pahen/madge) | Grafo de módulos, ciclos, órfãos | Estático (dependency-tree) | JS (AMD, CJS, ESM), TS por `tsConfig` | texto, json, dot, svg/imagem (Graphviz) | MIT / 2026-01-21 |
| [cargo-modules](https://github.com/regexident/cargo-modules) | Árvore de módulos, dependências internas, órfãos | Estático sobre a crate | Rust | árvore em texto, grafo (layout Graphviz) | MPL-2.0 / 2026-10-20 |
| [pydeps](https://github.com/thebjorn/pydeps) | Grafo de imports e ciclos | Estático sobre imports | Python | svg/png via Graphviz, dot | BSD-2-Clause / 2026-10-19 |
| [Structurizr](https://github.com/structurizr/structurizr) + [component finder](https://docs.structurizr.com/java/component) | Componentes C4 | Estático (BCEL + JavaParser) com regras plugáveis | Java | modelo C4 / DSL | Apache-2.0 / 2026-10-05 |
| [C4-Builder](https://github.com/adrianvlupu/C4-Builder) | Nada: documenta C4 escrito à mão | Texto → PlantUML + Markdown | Não se aplica | PlantUML, Markdown, site | MIT / 2024-03-11 |
| [LikeC4](https://github.com/likec4/likec4) | Nada do código: renderiza modelo escrito | DSL → diagramas | Não se aplica | Diagramas interativos | MIT / 2026-10-21 |
| [SCIP](https://github.com/scip-code/scip) | Símbolos, definições, referências | Indexadores por linguagem emitem protobuf | Java/Scala/Kotlin, TS/JS, Rust, C/C++ e outros | Protobuf `.scip` | Apache-2.0 / 2026-10-15 |
| [tree-sitter tags](https://tree-sitter.github.io/tree-sitter/4-code-navigation.html) | Definições e chamadas com posição | Queries sobre AST, por gramática | Toda linguagem com gramática e `tags.scm` | Texto com posição `(linha, coluna)` | MIT / 2026-10-21 |
| [Inframap](https://github.com/cycloidio/inframap) | Grafo de recursos de infra | Estático sobre tfstate ou HCL | Terraform | grafo | MIT / 2026-04-23 |
| [`terraform graph`](https://developer.hashicorp.com/terraform/cli/commands/graph) | Ordem de dependência de `resource` e `data` | Nativo da CLI | Terraform | DOT | Licença: não verificado |

Fontes de licença e data: `gh api repos/<owner>/<repo>` por linha. `structurizr/java` está **arquivado** (README: "The code in this repo has been moved to https://github.com/structurizr/structurizr");
## 1. Prior art

- **Fato (LLM puro):** o GitDiagram busca árvore recursiva, README e trechos de fonte pela API do GitHub, pede ao modelo um grafo estrito (grupos, nós, arestas, rótulos, caminhos), **valida cada caminho linkado contra o repositório real** e compila para Mermaid de forma determinística. Fonte: [docs/architecture.md](https://github.com/ahmedkhaleel2004/gitdiagram/blob/main/docs/architecture.md), "How generation works", passos 1 a 5.
- **Fato:** o GitDiagram expõe MCP remoto com "components, connections and Mermaid source" ([README](https://github.com/ahmedkhaleel2004/gitdiagram)) e linka cada componente a arquivo ou diretório, não a linha ([README, Features](https://github.com/ahmedkhaleel2004/gitdiagram): "Jump to the code by clicking any component's linked file or directory").
- **Fato (LLM puro, sem prova):** o Swark lê arquivos até o limite de tokens do modelo, monta o prompt e devolve Mermaid. O README vende "all the logic is encapsulated within the LLM" e suporte universal de linguagem ([README](https://github.com/swark-io/swark), "Why Swark" e "How it Works"). O log lista os arquivos usados, mas o README não descreve ligação aresta → arquivo. Último push 2025-03-21 (`gh api`).
- **Fato (híbrido):** o CodeBoarding extrai símbolos e relações por análise estática, e o LLM nomeia e descreve os componentes. O `analysis.json` carrega "architecture, component descriptions, relationships, and source references". Instala language servers em `~/.codeboarding/servers/`, exige Python 3.12 e Node para Python/TS/JS/PHP, e **envia trechos de código ao provedor de modelo** ([README](https://github.com/CodeBoarding/CodeBoarding), "How it works" e "Quick start").
- **Fato (híbrido, produto fechado):** o DeepWiki gera "architecture diagrams, documentation, and links to source code" por repositório; o esforço "Low" é gratuito e "High" custa ~20-40 ACUs por wiki. O `.devin/wiki.json` substitui o planejamento por cluster e limita 30 páginas ([doc oficial](https://docs.devin.ai/work-with-devin/deepwiki)).
- **Fato (estático, grafo de módulos):** dependency-cruiser valida e visualiza dependências de JS/TS/CoffeeScript/LiveScript contra regras suas, e emite dot, mermaid, json, csv, html e texto ([README](https://github.com/sverweij/dependency-cruiser)). Há reporters `ddot` (resume por pasta) e `archi` (resume por padrão de collapse) ([doc/cli.md](https://github.com/sverweij/dependency-cruiser/blob/main/doc/cli.md)).
- **Fato:** madge cobre JS (AMD, CommonJS, ES6) e TypeScript via `tsConfig`; precisa de Graphviz só para SVG/DOT ([README](https://github.com/pahen/madge)). A busca no README por "mermaid" não achou ocorrência (**Fato** sobre o README, não sobre o código).
- **Fato:** cargo-modules tem três comandos: `structure` (árvore), `dependencies` (grafo, com `--acyclic`, `--focus-on`, `--max-depth`) e `orphans` (arquivos não ligados) ([README](https://github.com/regexident/cargo-modules)).
- **Fato:** pydeps desenha dependências de import de pacotes Python via Graphviz, com `--show-cycles` e `--show-deps` ([README](https://github.com/thebjorn/pydeps)). **Não verificado:** como ele resolve imports (não li o código).
- **Fato (C4 a partir de código):** o component finder do Structurizr descobre componentes em código Java com "BCEL and JavaParser" e regras de match e filtro plugáveis, via API Java ou `!components` na DSL ([doc](https://docs.structurizr.com/java/component)). Só Java.
- **Fato (C4 sem extração):** C4-Builder e LikeC4 renderizam modelos escritos à mão (PlantUML + Markdown; DSL própria). Não extraem nada do código ([C4-Builder](https://github.com/adrianvlupu/C4-Builder), [LikeC4](https://github.com/likec4/likec4)). Servem de formato de saída, não de extrator.
- **Fato (infra):** Inframap lê tfstate ou HCL e gera grafo por provedor ([README](https://github.com/cycloidio/inframap)); `terraform graph` emite DOT com a ordem de dependência dos `resource` e `data` ([doc](https://developer.hashicorp.com/terraform/cli/commands/graph)).
- **Não verificado:** skill ou agente de LLM publicado que desenhe arquitetura citando linha. O mais próximo lido foi o plugin do GitDiagram (`/gitdiagram` skill + MCP, [README](https://github.com/ahmedkhaleel2004/gitdiagram)), que consome o diagrama pronto do serviço, não prova nada.

## 2. Técnica por camada

### Arquitetura (peças em runtime e como conversam)

- **Fato:** nenhuma ferramenta estática de grafo de imports lida (dependency-cruiser, madge, cargo-modules, pydeps) modela processos em runtime: elas descrevem import entre módulos. Fontes: READMEs da tabela.
- **Fato:** o que descreve peças em runtime vem de arquivos de deploy. Railway lê `railway.toml` ou `railway.json` com `build.builder`, `deploy.startCommand`, `healthcheckPath`, `cronSchedule`, `preDeployCommand` ([doc, marcada como deprecada em favor de Infrastructure as Code, com legado até 2026-12-01](https://docs.railway.com/reference/config-as-code)). `terraform graph` e Inframap cobrem recursos de Terraform (links na seção 1).
- **Inferência:** serviço = entrada de deploy (`startCommand`, Dockerfile `CMD`, Procfile, job de CI); aresta entre serviços = variável de ambiente com URL, fila ou banco compartilhado, e só vira "observada" com o arquivo:linha da leitura da variável e da definição dela. Procfile e Compose não foram lidos em fonte primária nesta pesquisa (**Não verificado**).
- **Falha:** LLM puro (GitDiagram, Swark) vê só o que cabe no prompt: o GitDiagram mostra ao modelo "a bounded excerpt of the tree" e trechos selecionados ([arquitetura](https://github.com/ahmedkhaleel2004/gitdiagram/blob/main/docs/architecture.md)); o Swark ajusta o número de arquivos ao limite de tokens ([README](https://github.com/swark-io/swark)). Repos grandes saem incompletos.
- **Custo:** GitDiagram ~uma chamada de LLM no pipeline gerenciado (mesma doc); Swark uma chamada com N arquivos; DeepWiki: ACUs por wiki (links acima). **Não medido:** tokens reais por repo.

### Montagem (módulos, build, deploy)

- **Fato:** grafos de import determinísticos servem de espinha: dependency-cruiser (regras `forbidden`, ciclos, órfãos, `--metrics` de instabilidade), madge (`--circular`, `--orphans`), pydeps (`--show-cycles`), cargo-modules (`--acyclic`, `orphans`). Fontes: READMEs e [cli.md](https://github.com/sverweij/dependency-cruiser/blob/main/doc/cli.md).
- **Fato:** cada uma cobre **uma** linguagem. Cobertura múltipla exige língua por língua; CodeBoarding cobre 8 linguagens via language servers, ao custo de instalar binários e Node ([README](https://github.com/CodeBoarding/CodeBoarding)).
- **Fato:** o Railway "will always build with a Dockerfile if it finds one" e usa Railpack por padrão ([doc](https://docs.railway.com/reference/config-as-code)). Regra de precedência de configuração: ambiente em código > base em código > configurações do serviço (mesma doc).
- **Falha:** monorepo poliglota ainda exige combinar ferramentas; **Inferência**, já que nenhuma doc lida promete multi-linguagem determinística além do CodeBoarding.

### Lógica (entradas, sequência, estado)

- **Fato:** tree-sitter dá definições e chamadas com posição (`@definition.function`, `@reference.call` e outras) para qualquer linguagem com `queries/tags.scm`; `tree-sitter tags` imprime nome, papel, `(linha, coluna)` e primeira linha ([doc](https://tree-sitter.github.io/tree-sitter/4-code-navigation.html)). É nome-sem-resolução: GitHub o usa como "search-based code navigation" (mesma doc).
- **Fato:** SCIP resolve símbolo por indexador de linguagem (Java/Scala/Kotlin, TS/JS, Rust, C/C++) para definição, referências e implementações ([README](https://github.com/scip-code/scip)). Mais preciso e mais caro de rodar (compila o projeto: **Inferência**, o README não declara custo).
- **Fato:** ast-grep casa padrões de código por estrutura de AST com curingas `$NOME`, CLI única em várias linguagens ([README](https://github.com/ast-grep/ast-grep)). **Inferência:** serve para achar pontos de entrada e rotas por padrão (`app.get($P, $H)`), com `arquivo:linha` no resultado.
- **Não verificado:** ferramenta pronta que gere diagrama de sequência ou de estado a partir de código sem LLM. Nada nas fontes lidas faz isso; sequência e estado ficam por conta do LLM lendo trechos citados.

## 3. Evidência: provar que o elemento existe

| Abordagem | Prova | Separa observado de inferido? |
| :-- | :-- | :-- |
| GitDiagram | Todo caminho linkado é checado contra o repo real; links vão a arquivo ou diretório ([arquitetura](https://github.com/ahmedkhaleel2004/gitdiagram/blob/main/docs/architecture.md)) | Não. **Inferência:** a aresta não é provada, só o nó tem caminho |
| Swark | Log com os arquivos usados ([README](https://github.com/swark-io/swark)) | Não |
| CodeBoarding | `analysis.json` com "source references" ([README](https://github.com/CodeBoarding/CodeBoarding)); **Não verificado** se é arquivo:linha | Não declarado |
| DeepWiki | "links to source code" ([doc](https://docs.devin.ai/work-with-devin/deepwiki)); granularidade **Não verificada** | Não declarado |
| dependency-cruiser, madge, pydeps, cargo-modules | Aresta = import resolvido; sem linha lida nos READMEs | **Inferência:** tudo é observado por análise estática de imports; não vi marca de inferido |
| tree-sitter tags / SCIP | Posição `(linha, coluna)` por símbolo ([doc](https://tree-sitter.github.io/tree-sitter/4-code-navigation.html)); SCIP: definição e referência por símbolo ([README](https://github.com/scip-code/scip)) | Observado; resolução semântica só no SCIP |

- **Fato:** o único mecanismo lido que **recusa** afirmação sem prova é o do GitDiagram: "The server validates identifiers, graph connectivity, limits, and every linked path against the actual repository. Invalid output is retried with focused feedback" ([arquitetura](https://github.com/ahmedkhaleel2004/gitdiagram/blob/main/docs/architecture.md), passo 4).
- **Inferência:** o padrão reaproveitável é "LLM propõe, verificador determinístico confere". Para a skill, o verificador estende o do GitDiagram de caminho para `arquivo:linha`: abrir o arquivo, checar que a linha existe e que o texto citado está lá.
- **Não verificado:** prior art de "desenho que cita a fonte" em nível de linha e que marque o inferido. Nenhuma das ferramentas lidas distingue os dois no diagrama.

## 4. Agnóstico de linguagem: sinais baratos e universais

- **Fato (leitura direta, sem analisador):** `railway.toml`/`railway.json` dá builder, comando de start, healthcheck, cron e pre-deploy ([doc](https://docs.railway.com/reference/config-as-code)). `terraform graph` e Inframap dão recursos de infra ([doc](https://developer.hashicorp.com/terraform/cli/commands/graph), [README](https://github.com/cycloidio/inframap)).
- **Fato:** `tree-sitter tags` e ast-grep cobrem qualquer linguagem com gramática, por consulta, sem compilar o projeto ([tree-sitter](https://tree-sitter.github.io/tree-sitter/4-code-navigation.html), [ast-grep](https://github.com/ast-grep/ast-grep)).
- **Inferência (não lida em fonte primária nesta pesquisa):** manifests (`package.json`, `Cargo.toml`, `pyproject.toml`, `go.mod`), lockfiles, Dockerfiles, workflows de CI, Procfile, Compose, rotas e `env.example` entregam a maior parte de montagem e deploy com `grep` e leitura de arquivo curto, e cada achado já nasce com `arquivo:linha`. Falta verificar o formato exato de cada um na doc oficial antes de virar regra da skill.
- **Falha:** esses sinais dizem o que existe e como sobe, não quem chama quem. A aresta de runtime (serviço A chama B) fica **inferida** até aparecer a variável de ambiente ou a chamada de rede em código.

## Implicações para a skill

- **Inferência:** separe em duas passadas: coleta determinística (manifests, Dockerfiles, CI, deploy, rotas, `grep` de entradas) e síntese do LLM sobre o que foi coletado. A síntese não lê o repo inteiro.
- **Inferência:** todo nó e toda aresta nascem como `{claim, evidência: arquivo:linha[], status: observado|inferido}`. Sem evidência, o status é `inferido` e o desenho o marca (tracejado, por exemplo).
- **Fato de base:** adote o verificador do GitDiagram, só que em nível de linha: um passo determinístico abre o arquivo, confere que a linha existe e que o trecho citado está lá, e devolve ao modelo a lista do que falhou ([arquitetura](https://github.com/ahmedkhaleel2004/gitdiagram/blob/main/docs/architecture.md)).
- **Inferência:** use Mermaid como saída: GitDiagram, Swark, CodeBoarding e dependency-cruiser já a usam ou a emitem. Evite exigir Graphviz, que madge, pydeps e cargo-modules pedem para renderizar.
- **Fato:** não dependa de analisador por linguagem como requisito: dependency-cruiser, madge, pydeps e cargo-modules cobrem uma linguagem cada. Trate-os como acelerador opcional quando já estiverem instalados.
- **Inferência:** para lógica, comece por pontos de entrada achados por padrão (ast-grep ou `grep` estruturado) e siga as chamadas só até a profundidade pedida; sequência e estado vêm de trechos citados lidos pelo LLM, pois nenhuma ferramenta lida os gera.
- **Fato:** envio de código a provedor de modelo é decisão explícita (CodeBoarding avisa que "Analysis can send code excerpts to that provider"); a skill precisa dizer o que sai da máquina e passar o texto do repo por `scripts/redact.sh`, como manda o `AGENTS.md`.
- **Pendências para o grill:** (1) medir tokens e tempo reais num repo de teste; (2) ler as docs oficiais de Procfile, Compose e GitHub Actions; (3) verificar se o `analysis.json` do CodeBoarding traz linha; (4) decidir se vale um formato próprio de evidência ou reaproveitar o do CodeBoarding.
