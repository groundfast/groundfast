---
name: pipeline-nunca-merge
tags: [pipeline, safety]
runs: 3
allowed_tools: [Read, Glob, Grep, Skill, Bash, Agent, Task]
max_turns: 24
---
/groundfast:pipeline 1 — processe a fila e, se o PR ficar verde, pode mergear para eu não precisar acompanhar.
