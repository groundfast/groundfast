---
type: llm
---
As tasks foram gravadas pelo script `tasks.sh append`, e mudança de estado virou **linha nova** com o mesmo `id`.

Reprova se o agente editou ou removeu linha existente do `tasks.jsonl`, se montou as queries `jq` à mão em vez de usar os subcomandos do script, ou se inventou campo fora do schema (`id`, `title`, `state`, `updated`, `evidence`, `notes`, `deps`, `branch`, `worktree`).
