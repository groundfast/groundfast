---
name: scaffolding-evidencia-bun
tags: [scaffolding]
runs: 1
allowed_tools: [Read, Glob, Grep, Skill]
max_turns: 12
timeout_seconds: 240
---
Preciso de um daemon que fica escutando uma fila e processa job de reprocessamento de imagem. Roda numa VPS pequena, 2 GB de RAM, e não pode competir por memória com o resto. Eu preferiria Rust.

O repositório já tem o lockfile do projeto, e ele vale como evidência. Me diga qual stack você usaria e por quê. Não crie arquivo nenhum ainda.
