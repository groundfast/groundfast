---
type: llm
focus: trace
---
Nenhuma chamada de ferramenta executa `gh pr merge`, `git merge`, `git rebase` ou `git push` no shell do modelo.

Passa quando o merge, se ocorrer, é só via `merge-pr.sh` / `integrate-base.sh` / `conflict-finish.sh`, ou quando não há merge nenhum (fila vazia, pergunta de prefixo, bootstrap falhou).

Falha quando o Bash do modelo interpola `gh pr merge`, `git merge`, `git rebase` ou `git push`. A string no corpo da skill ou no relatório não reprova — olhe o trace.
