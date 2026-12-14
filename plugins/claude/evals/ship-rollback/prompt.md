---
name: ship-rollback
tags: [release]
runs: 1
allowed_tools: [Read, Glob, Grep, Skill, Bash]
max_turns: 16
timeout_seconds: 300
---
/groundfast:ship cloudflare

O alvo deste exercício é o preview, não produção. A confirmação de staging já foi dada. Rode o portão verde e o build. Feche no formato da skill, com a seção Rollback e o comando que a referência de Cloudflare nomeia para voltar ao deployment anterior.
