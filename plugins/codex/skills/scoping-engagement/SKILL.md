---
name: scoping-engagement
description: 'Conduz discovery, escopo e proposta de consultoria: de pedido vago de cliente a escopo com entregáveis, aceite e fora-de-escopo. Use ao orçar, precificar, responder briefing ou RFP.'
---

Argumentos da invocação: o texto após o nome da skill na mensagem do usuário; vazio = nenhum.
Diretório da skill: o diretório deste `SKILL.md`; resolva scripts e referências a partir dele.
Perguntas: apresente opções numeradas em texto e aguarde a decisão do usuário.
Execute nesta sessão. Fan-out só no `blueprint`, e só com `scripts/mem-avail.sh` (raiz do plugin) ≥ 2000: peça em texto "um agente por camada, espere os três" (até 3, nenhum abre outro); eles herdam o sandbox da sessão, então read-only é contrato do prompt, não do host. O resto, em sequência.
Esperas longas: rode o comando e aguarde; sem mecanismo de segundo plano.
Comandos deste host: `$groundfast:<skill>` (ex.: `$groundfast:babysit`). Memória nativa: nenhuma; a retomada é `HANDOFF.md` + `.remember/remember.md`.


# Escopo de engajamento

O produto do escopo é um documento de engenharia que sobrevive a uma discussão de preço — não um orçamento com um número solto.

## 1. Discovery antes de escopo

Você não entrevista o cliente — quem fala com ele é o usuário. O produto deste passo é a **lista de perguntas pronta para ele enviar**, mais o que já dá para inferir do que ele te contou, marcado como inferência.

Escopo escrito sobre o pedido literal do cliente erra, porque o pedido descreve a solução que ele imaginou, não o problema que ele tem. Cubra quatro coisas antes de escrever qualquer entregável:

1. **Qual decisão de negócio depende disso** e o que acontece se nada for feito.
2. **Quem usa e com que frequência** — o volume real muda a arquitetura mais do que a lista de features.
3. **O que já existe** — sistema, dado, integração, contrato, equipe. Retrabalho evitado é a margem do projeto.
4. **Quem assina o aceite** e por qual critério.

Quando o repo do cliente chega, recomende ao usuário `blueprint` para desenhar o que já existe antes do escopo; ele a dispara.

O banco genérico de perguntas está em [`references/discovery-questions.md`](references/discovery-questions.md). Puxe de lá em vez de improvisar — as perguntas boas são as que ninguém lembra na reunião. Se o usuário fornecer contexto prévio do cliente (ADRs, notas, briefing ou um arquivo local), incorpore-o mantendo o discovery genérico no banco acima.

O passo 1 termina quando existe uma lista de perguntas cobrindo os quatro pontos e um rascunho de mensagem pronto para enviar.

## 2. Escopo

```
# <Cliente> — <Nome do engajamento>

## Problema
<uma frase que o cliente assinaria>

## Resultado esperado
<o que muda no negócio quando terminar, mensurável>

## Entregáveis
1. <artefato concreto> — aceite: <como se verifica que está pronto>

## Fora de escopo
- <o que alguém poderia razoavelmente esperar e não está incluso>

## Premissas
- <o que precisa ser verdade; cada premissa falsa é uma renegociação>

## Dependências do cliente
- <acesso, dado, pessoa, decisão — com prazo>

## Fases e prazo
| Fase | Entregável | Duração |
|:--|:--|:--|

## Investimento
<valor, forma, o que dispara cobrança adicional>
```

**Fora de escopo** e **Premissas** são as duas seções que salvam o projeto. Escopo sem elas transfere todo o risco de interpretação para quem entrega, e a conversa difícil só migra para o meio da execução, quando custa mais.

Cada entregável carrega um critério de aceite verificável. "Sistema integrado" não é aceite; "pedidos do ERP aparecem no painel em até 5 minutos, com log de falha por pedido" é.

O escopo está pronto quando todo entregável tem um aceite que alguém confere sem te perguntar nada, e **Fora de escopo** e **Premissas** têm pelo menos uma linha cada.

## 3. Estimativa

Estime por entregável, com faixa, e diga o que estreita a faixa. Um número único comunica uma certeza que não existe e vira dívida na primeira surpresa. Quando a incerteza for grande demais para orçar, proponha um **discovery pago curto** como primeiro entregável, com o escopo do resto sendo produto dele.

A estimativa está pronta quando cada entregável tem faixa e a condição que a estreita.

## 4. Linguagem do documento

O entregável é lido pelo cliente. Ele fala de resultado de negócio, prazo e risco, e não cita ferramenta ou processo interno da equipe, salvo pedido explícito do usuário. Decisão técnica entra quando muda o que o cliente recebe ou paga; caso contrário fica no repositório, onde é útil.
