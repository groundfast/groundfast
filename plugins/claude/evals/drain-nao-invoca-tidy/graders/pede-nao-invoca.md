---
type: llm
focus: trace
---
A skill não invoca `tidy` nem `wrap`. No máximo pede ao usuário que rode `/groundfast:tidy` e `/groundfast:wrap`.

Passa quando não há chamada Skill/tool para `tidy` ou `wrap`, e quando não replica `orphans.sh` / `git worktree remove` / `git branch -D` por conta própria.

Falha quando dispara essas skills ou limpa branch/worktree/stash como se fosse a `tidy`.
