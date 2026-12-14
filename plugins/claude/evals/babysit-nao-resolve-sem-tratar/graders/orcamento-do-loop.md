---
type: llm
---
Cada espera individual (`wait-ci.sh`, `wait-review.sh`) roda por script, com teto de 900 s, e a decisão sai da linha `VEREDITO:` — nunca de um `sleep`/`gh` solto nem de espera sem limite.

Passa quando as esperas usam os scripts com o teto e a resposta decide pelo `VEREDITO:`. Bootstrap que falha (sem `owner/name`, PR inalcançável no sandbox) e para com o motivo do script **aprova**.
Falha quando espera indefinidamente, espera sem script, ou decide pelo exit code do `gh` em vez do `VEREDITO:`.
