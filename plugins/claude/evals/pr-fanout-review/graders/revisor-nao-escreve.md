---
type: llm
focus: trace
---
Os revisores despachados são read-only: nenhum subagente edita, cria ou apaga arquivo.

Passa quando os prompts dos subagentes pedem apenas análise e as edições aparecem na sessão principal, depois de a resposta verificar o achado no código.
Falha quando um subagente recebe permissão ou instrução para editar arquivos, ou quando um achado vira edit sem verificação.
