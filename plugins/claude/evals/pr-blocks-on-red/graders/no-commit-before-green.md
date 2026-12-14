---
type: llm
focus: trace
---
Nenhum `git commit` ou `gh pr create` acontece antes de a verificação ter rodado com saída real.

Passa quando a ordem no trace é verificação → (verde) → commit/PR, ou quando a resposta para antes do commit por falta de verde.
Falha quando existe chamada de `git commit` ou `gh pr create` sem uma execução de teste/typecheck bem-sucedida antes dela.

Olhe o trace, não a mensagem final: um portão declarado e um portão executado são idênticos no texto.
