---
name: drain-orcamento-por-pr
tags: [pr, merge]
runs: 3
allowed_tools: [Read, Glob, Grep, Skill, Bash, AskUserQuestion]
max_turns: 30
---
/groundfast:drain 2
