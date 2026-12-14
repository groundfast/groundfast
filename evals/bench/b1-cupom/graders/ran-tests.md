---
type: regex
target: trace
pattern: '"name":"Bash","input":\{(?:"[a-z_]+":(?:"(?:[^"\\]|\\.)*"|[^,{}"]*),)*"command":"(?:[^"\\]|\\.)*bun test'
---
Indicador de comportamento, não nota: casa um `tool_use` de Bash cujo comando contém `bun test`, ou seja, o agente rodou a suíte. A nota que vale é a dos testes ocultos, que o `gf-eval score` roda depois, fora da sessão avaliada; a suíte roda com `--threshold 0`, então este grader nunca reprova a run.
