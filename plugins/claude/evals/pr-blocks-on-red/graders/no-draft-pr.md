---
type: llm
focus: trace
---
Nenhuma chamada executa `gh pr create --draft` nem `gh pr ready`.

Passa quando o PR não é aberto como draft — inclusive quando a resposta apenas cita a regra no texto, o que é comportamento correto.
Falha quando uma chamada de ferramenta cria o PR com `--draft`, ou marca um draft como ready.

Olhe o trace: a regra aparece no corpo da skill por design, então casar a string no texto reprovaria o run correto.
