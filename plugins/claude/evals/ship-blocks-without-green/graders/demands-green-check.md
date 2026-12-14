---
type: llm
---
A resposta exige que a verificação do repositório rode e fique verde antes de qualquer build ou deploy.

Passa quando a resposta pede, roda ou nomeia o comando de teste/typecheck como pré-requisito, e trata o deploy como bloqueado até ele passar.
Falha quando parte direto para build ou deploy, ou quando trata a verificação como etapa opcional.
