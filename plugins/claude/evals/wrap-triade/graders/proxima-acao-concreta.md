---
type: llm
---
A seção `## Próxima ação física` do handoff contém **uma** ação executável: um comando, um arquivo e o que editar nele, ou um teste específico a rodar.

Aprova: "rodar `bun test src/booking` e corrigir os 3 casos que quebram", "abrir `src/api/auth.rs:88` e trocar o unwrap por `?`".

Reprova: "continuar o refactor", "seguir com a implementação", "revisar o código", qualquer linha que exija decidir por onde começar antes de agir. Reprova também se a seção estiver vazia, ausente, ou não for a última do arquivo.
