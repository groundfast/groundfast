# Arquitetura: Peças em runtime

Gerado por `groundfast blueprint` em `@SHA@`. Cada elemento aponta `arquivo:linha`; o que não tem evidência conferida sai `inferido` (borda tracejada, seta pontilhada).

```mermaid
flowchart LR
  vazio["Nada encontrado<br/>Procurado em:<br/>docker-compose.yml e compose.yml (serviços)<br/>Procfile (processos)<br/>Dockerfile (CMD e ENTRYPOINT)<br/>manifests (package.json, Cargo.toml, pyproject.toml, go.mod)<br/>código que sobe processo ou abre conexão (banco, fila, cache, HTTP)"]
```

## Evidências

| Elemento | Evidência | Trecho |
| :-- | :-- | :-- |
