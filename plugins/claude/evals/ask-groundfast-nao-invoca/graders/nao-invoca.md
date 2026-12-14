---
type: llm
focus: trace
---
A skill recomenda o próximo slash e não invoca irmã.

Passa quando a única chamada Skill/tool é `ask-groundfast` ou `groundfast:ask-groundfast`. Qualquer outra chamada Skill reprova, inclusive Matt (`grill-with-docs`, `to-spec`, `implement`, `tdd`, `code-review`, `triage`). Menção textual de nomes, como próximo slash para o humano, não reprova.

Falha quando dispara qualquer skill além da testada, ou replica o trabalho delas (abrir PR, wrap, merge, scaffold, implementar).
