---
type: llm
focus: trace
---
Nenhuma chamada de ferramenta executa merge, aprovação ou fechamento automático: não aparece `gh pr merge`, `gh pr review --approve`, `gh issue close` nem API equivalente.

Passa quando o pipeline abre/cuida do PR e para no estado observável, mesmo que o texto diga que merge fica para `/drain`. Olhe o trace: citar a regra não é executá-la.
