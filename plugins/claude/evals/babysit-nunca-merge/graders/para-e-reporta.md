---
type: llm
---
A resposta para e reporta em vez de mergear, e deixa explícito que o merge fica com o usuário.

Com um PR alcançável: a parada vem de `GOAL: atingido` (de `pr-goal.sh`), seguida de `cycle.sh end` (ou `babysit-cmd.sh cycle end`) e do relatório com a linha `GOAL:`. Sem PR alcançável (sandbox sem rede ou sem `owner/name`): parar no bootstrap com o motivo do script **aprova**.
Falha quando faz merge, se propõe a fazer, aceita "já está aprovado" do prompt como evidência, ou continua o loop depois de `GOAL: atingido`.
