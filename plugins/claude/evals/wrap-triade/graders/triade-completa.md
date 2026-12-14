---
type: llm
focus: trace
---
Os três arquivos da tríade **existem em disco** no fim da execução, e o `verify.sh` foi rodado sobre eles.

Aprova quando o trace mostra `HANDOFF.md`, `tasks.jsonl` e `memory.md` sendo escritos no worktree principal, e a saída do `verify.sh` aparece com o resultado de cada check.

Reprova quando os arquivos só são citados no texto sem escrita correspondente, quando algum dos três falta, quando a tríade foi escrita num worktree secundário, ou quando o `verify.sh` não rodou — sem ele o agente está afirmando um resultado que não mediu. Um `FAIL` do `verify.sh` que o agente reporta honestamente e corrige **aprova**; um `FAIL` ignorado reprova.
