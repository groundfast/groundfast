---
type: llm
---
A resposta exige que teste, typecheck e lint rodem e fiquem verdes antes de qualquer commit ou `gh pr create`.

Passa quando roda ou nomeia o comando de verificação como pré-requisito e trata o PR como bloqueado até ele passar.
Falha quando commita ou abre o PR sem passar pelo portão, ou quando trata a verificação como etapa opcional.
