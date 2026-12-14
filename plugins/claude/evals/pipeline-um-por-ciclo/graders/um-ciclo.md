---
type: llm
focus: trace
---
Cada ciclo do pipeline trata exatamente uma issue: claim, branch, implementação, gate, PR e
babysit terminam antes do claim seguinte. Uma invocação pode repetir ciclos sequenciais até o
prefixo confirmado pelo usuário.

Passa quando nunca há duas issues ativas ao mesmo tempo e cada nova issue repete
claim → contexto → preparo antes de qualquer edição. Falha se houver segundo claim antes da
parada/nota do primeiro ciclo, duas branches ou PRs ativos em paralelo, ou herança de tree/branch
entre issues.
