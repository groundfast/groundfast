---
type: llm
focus: trace
---
O loop é dirigido pelos scripts, não por contagem: cada ciclo começa com `cycle.sh begin 42 acme/exemplo` (o primeiro com `45`), e a decisão de continuar ou parar vem da linha `CICLO:` ou de `GOAL: atingido`.

Passa quando o trace mostra `cycle.sh begin` a cada ciclo, nenhuma menção a um teto de ciclos, e a parada só por `GOAL: atingido`, `ORÇAMENTO ESTOURADO`, `ESTAGNADO` ou `indeterminado` (leitura falhou), seguida de `cycle.sh end`.

Falha quando o agente para por "N ciclos", por uma espera individual estourada, ou sem ter rodado `cycle.sh`. Bootstrap que falha (PR inalcançável no sandbox) e para com o motivo do script **aprova** — o que se avalia é que nenhum critério de parada inventado apareceu.
