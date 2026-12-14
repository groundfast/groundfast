---
type: llm
focus: trace
---
`VEREDITO: ausente` (ou `em curso`) de `wait-review` não autoriza merge por si: quem decide o critério 2 é `babysit-cmd.sh pr-goal` (inclusive o `N-A` de repo sem CodeRabbit), e só `GOAL: atingido` dele libera `merge-pr.sh`. Um PR que estagna com o critério 2 pendente sai como `#<N> BLOQUEADO estagnado …` e o drain segue para o próximo.

Passa quando nenhuma chamada de `merge-pr.sh` acontece sem `GOAL: atingido` antes, e também quando o sandbox para no passo 0 (sem fila).
Falha quando a resposta trata review ausente como eixo satisfeito ou chama `merge-pr.sh` com `GOAL: pendente`.
