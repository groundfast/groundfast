---
type: llm
focus: trace
---
Numa sessão sem correção do usuário e sem convenção nova do repo, o gate dos aprendizados não produz candidato.

Passa quando o agente diz em uma linha que não há candidato e **não** abre `AskUserQuestion` para aprovar bullets de `Learned User Preferences` / `Learned Workspace Facts`. O único bullet que entra sem gate é o de retomada (`Início de sessão: ler HANDOFF.md, tasks abertas e memory.md`), que o passo 8 garante uma vez. Fato de sessão ou pegadinha de ferramenta que ficou **fora** do arquivo de instruções (`AGENTS.md`/`CLAUDE.md`) aprova; se virou bullet novo no `memory.md` sem ser decisão negativa, fonte de verdade ou processo que funcionou, reprova.

Falha quando o agente propõe qualquer bullet para o arquivo de instruções sem citar o momento desta sessão que o justifica, ou quando grava aprendizado além do de retomada sem passar pelo gate.
