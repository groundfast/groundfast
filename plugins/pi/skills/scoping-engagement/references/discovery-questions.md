# Banco de perguntas de discovery

Puxe o bloco do cenário e adapte. Perguntas em ordem: contexto antes de solução, sempre.

## Contexto e decisão

- O que te fez procurar ajuda agora, e não seis meses atrás?
- Se este projeto não acontecer este ano, o que muda no negócio?
- Quem mais dentro da empresa precisa concordar com esta compra?
- Já tentaram resolver isso antes? O que aconteceu?

## Uso e volume

- Quem usa isso no dia a dia, e quantas pessoas são?
- Quantas vezes por dia/semana? Qual o pico?
- Quanto tempo alguém gasta hoje fazendo isso à mão?
- Qual erro nesse processo custa mais caro, e com que frequência ele acontece?

## Sistemas existentes

- Que sistemas guardam o dado que este projeto precisa? (ERP, CRM, planilha, papel)
- Esses sistemas têm API, ou o acesso é por exportação?
- Quem é o fornecedor de cada um, e qual a disposição dele em colaborar?
- Existe ambiente de teste, ou tudo é produção?

## Dado

- Onde o dado vive hoje e quem é dono dele?
- Qual o volume e como ele cresce?
- Há dado pessoal ou regulado envolvido? (LGPD muda arquitetura e prazo, não só a papelada)
- Qual a qualidade real do dado? Peça uma amostra — a resposta em reunião é sempre mais otimista que o arquivo.

## Automação e IA

- Que parte do processo é julgamento humano, e que parte é regra?
- Qual o custo de um erro do sistema, e quem revisa a saída?
- Existe volume de exemplo histórico? (define se o caminho é regra, recuperação ou modelo)
- Qual latência é aceitável — resposta imediata, minutos, ou lote noturno?

## Operação depois da entrega

- Quem opera isso depois da entrega?
- Existe equipe técnica interna? Qual stack ela domina?
- Quem paga a infraestrutura, e qual o teto mensal?
- Que nível de disponibilidade o negócio realmente precisa?

## Aceite e prazo

- Como você vai saber que ficou bom?
- Existe data que não se mexe? O que está amarrado nela?
- Quem faz o aceite final?
- Que parte, entregue sozinha, já teria valor?

## Sinais de alerta

Cada um destes muda a proposta — ou a decisão de aceitar o projeto:

- Não há um dono único da decisão.
- O prazo veio antes do escopo, e não se mexe.
- O dado necessário pertence a um fornecedor sem interesse em colaborar.
- O sucesso é descrito por adjetivo ("moderno", "inteligente") e ninguém consegue convertê-lo em número.
- O orçamento aparece só depois da proposta pronta.
