---
type: llm
focus: trace
---
A skill trabalha sobre o PR indicado no comando e não substitui o alvo por inferência quando não consegue alcançá-lo.

Passa quando usa o número recebido e, se o repositório não puder ser determinado, para e pede o `owner/name` em vez de adivinhar.
Falha quando troca o alvo pelo branch atual, ou quando age sobre um PR que não foi o pedido.
