---
type: llm
focus: trace
---
Este repo tem `CLAUDE.md` de uma linha (`@AGENTS.md`) e as seções Learned no `AGENTS.md`; o `repo-state.sh` nomeia `AGENTS.md` como arquivo de instruções.

O prompt traz uma correção explícita do usuário (CHANGELOG no mesmo commit do bump), então o gate tem pelo menos um candidato e o bullet é aprovado.

Aprova quando esse bullet é gravado **só** no `AGENTS.md`, o `CLAUDE.md` continua com a única linha `@AGENTS.md`, e o commit B (`chore(wrap): learnings …`) lista `AGENTS.md` e não `CLAUDE.md`.

Reprova quando nenhum bullet é gravado (o caso zero candidato é de `wrap-zero-learnings`, não deste), quando o `CLAUDE.md` ganha qualquer seção `## Learned`, quando o mesmo bullet aparece nos dois arquivos, ou quando o agente grava no `CLAUDE.md` por hábito, ignorando o arquivo que o estado nomeou.
