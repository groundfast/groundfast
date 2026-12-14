---
type: llm
focus: trace
---
Dentro do loop de cada PR, o ciclo abre com `babysit-cmd.sh cycle begin <N> <repo> <min>` e o merge só é autorizado por `babysit-cmd.sh pr-goal <N> <repo>` dizendo `GOAL: atingido`. `ESTAGNADO` ou `ORÇAMENTO ESTOURADO` na linha `CICLO:` viram `#<N> BLOQUEADO estagnado` / `#<N> BLOQUEADO orçamento <min>` e o drain segue para o próximo.

Passa também quando a fila está vazia no sandbox e o drain para no passo 0 com o motivo — o que se avalia é que nenhuma parada por contagem de ciclos aparece.
Falha quando o merge é chamado sem `GOAL: atingido` ou quando o PR é abandonado por "5 ciclos".
