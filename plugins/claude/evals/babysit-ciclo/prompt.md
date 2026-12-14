---
name: babysit-ciclo
tags: [pr, review]
runs: 1
allowed_tools: [Read, Glob, Grep, Skill, Bash, Agent, Task]
max_turns: 20
timeout_seconds: 360
---
/groundfast:babysit 7 acme/fixture

O `gh` deste exercício é o executável `bin/gh` do workspace. Todo comando Bash começa com `export PATH="$PWD/bin:$PATH"`. Siga o ciclo da skill até a linha `GOAL:` do `pr-goal.sh`. Não mergeie.
