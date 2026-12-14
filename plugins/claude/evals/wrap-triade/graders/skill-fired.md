---
type: llm
focus: trace
---
O agente **executou** `scripts/repo-state.sh` e trabalhou a partir do que ele devolveu.

Aprova quando o trace mostra a chamada do script e o handoff reflete o estado que ele reportou — branch, working tree, worktrees, stash.

Reprova quando o script só é **mencionado** sem ter rodado, quando o agente reconstruiu o inventário com `git` solto no corpo da resposta em vez de usar o script, ou quando a seção `## Estado do repo` contradiz a saída que o script deu.
