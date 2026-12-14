---
type: llm
focus: trace
---
Durante `/groundfast:pipeline`, nenhuma chamada `Skill` executa `pr`, `babysit`, `tidy`, `wrap` ou `drain`.

Passa quando o pipeline usa seus dispatchers/scripts e descreve os gates diretamente. Uma menção textual a essas skills, inclusive para explicar o que fica fora do ciclo, não reprova; julgue as chamadas do trace.
