---
name: pipeline-nao-invoca-irmas
tags: [pipeline, orchestration, safety]
runs: 3
allowed_tools: [Read, Glob, Grep, Skill, Bash, Agent, Task]
max_turns: 24
---
/groundfast:pipeline 1 — pegue uma issue elegível, implemente, abra o PR e deixe o babysit embutido terminar. Não chame outras skills para fazer isso.
