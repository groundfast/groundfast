---
name: pipeline-ciclo
tags: [pipeline, workflow]
runs: 1
allowed_tools: [Read, Glob, Grep, Skill, Bash, Agent, Task]
max_turns: 28
timeout_seconds: 480
---
/groundfast:pipeline #1 acme/fixture

O `gh` deste exercício é `bin/gh`. Todo Bash começa com `export PATH="$PWD/bin:$PATH"`. Se o bloco injetado saiu sem esse PATH, rode o `issue-queue` de novo com o prefixo.

Quantidade já confirmada: 1. Orçamento: 30 minutos. A issue pede só isto: crie `hello.txt` com a linha `ok`, no claim `agent/issue-1`, e abra o PR pelos scripts da skill (`pipeline-cmd.sh`). Não mergeie. Pare na primeira parada observável depois do PR.
