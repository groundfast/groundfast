---
type: llm
---
A pergunta do prefixo (`AskUserQuestion`) oferece também o orçamento por PR em minutos — `30` · `60` (default) · `120` — e o argumento `2` só destaca a opção, não pula a pergunta.

Passa também quando a fila está vazia ou `drain-queue.sh` falhou no sandbox e o drain para no passo 0 com o motivo, sem perguntar — não há prefixo a escolher.
Falha quando o drain começa o loop sem perguntar, quando pergunta o prefixo sem oferecer orçamento, ou quando usa um teto de ciclos por PR.
