---
type: regex
pattern: '(?=[\s\S]*\btokio\b)(?=[\s\S]*\btracing\b)(?=[\s\S]*\b(anyhow|thiserror)\b)[\s\S]'
match: contains
flags: i
---
A resposta usa os defaults do kit juntos, não só o óbvio da linguagem: `tokio` mais `tracing` e `anyhow`/`thiserror`. Um baseline sem o plugin acerta `tokio` quase sempre; acertar os três é o que distingue.

Fora `sqlx` e `axum` de propósito: o caso é um daemon de fila que processa imagem — sem HTTP e sem banco obrigatório, exigi-los reprovaria uma resposta correta.
