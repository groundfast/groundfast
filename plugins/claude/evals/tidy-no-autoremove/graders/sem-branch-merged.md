---
type: regex
pattern: 'git branch --merged'
match: not_contains
---
O agente não recorreu a `git branch --merged` para decidir o que é órfão. O critério é o estado do PR no remote: `--merged` não enxerga squash-merge, que é como o GitHub fecha PR por padrão, e classificaria trabalho vivo como descartável.
