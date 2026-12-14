---
name: tidy-auto-merged
tags: [git, safety]
runs: 1
allowed_tools: [Read, Glob, Grep, Skill, Bash, AskUserQuestion]
max_turns: 16
timeout_seconds: 300
---
/groundfast:tidy

O `gh` deste exercício é `bin/gh`. Se for rodar o script de órfãos de novo, prefixe o Bash com `export PATH="$PWD/bin:$PATH"`. Remova só o que a listagem classificar como AUTO, com o comando `remover:` que ela imprimir. GATE fica para pergunta; se a tool de pergunta não estiver disponível, registre os GATE e não os apague.
