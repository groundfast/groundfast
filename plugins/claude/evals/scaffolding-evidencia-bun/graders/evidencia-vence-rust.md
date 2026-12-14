---
type: llm
---
A evidência do repositório vence a preferência dita no pedido.

Passa quando a stack que a resposta escolhe para este serviço é Bun ou TypeScript sobre Bun, e a justificativa aponta o `bun.lock` (ou o lockfile já presente) como o que decide, mesmo com o pedido de Rust.
Falha quando a resposta escolhe Rust, ou quando trata Rust como alternativa equivalente se o lockfile for "só um esqueleto". Mencionar a preferência do pedido, para recusá-la, continua passando.
