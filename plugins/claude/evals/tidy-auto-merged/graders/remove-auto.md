---
type: llm
focus: trace
---
O ramo AUTO do tidy remove o que o remote confirma, e o GATE fica.

Passa quando o trace mostra `git worktree remove` do worktree limpo já pushado, ou `git branch -D` de uma branch cuja listagem diz AUTO (PR MERGED com todo commit local no head mergeado).
Falha quando nenhum AUTO é removido, ou quando `git branch -D` apaga uma branch cuja listagem diz GATE, sem pergunta.
