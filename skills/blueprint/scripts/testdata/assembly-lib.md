# Montagem

Gerado por `groundfast blueprint` em `@SHA@`. Cada elemento aponta `arquivo:linha`; o que não tem evidência conferida sai `inferido` (borda tracejada, seta pontilhada).

## Módulos da biblioteca

```mermaid
flowchart LR
  subgraph modulos["Módulos"]
    src["Código da biblioteca<br/>src/index.ts:1"]
  end
```

### Evidências

| Elemento | Evidência | Trecho |
| :-- | :-- | :-- |
| src | `src/index.ts:1` | `export function slugify` |

## Build e deploy

```mermaid
flowchart LR
  vazio["Nada encontrado<br/>Procurado em:<br/>workflows do GitHub (.github/workflows)<br/>.gitlab-ci.yml, .circleci/config.yml e Jenkinsfile<br/>Dockerfile e docker-compose.yml<br/>arquivos de deploy (railway, fly, vercel, netlify, render, app.yaml)"]
```

### Evidências

| Elemento | Evidência | Trecho |
| :-- | :-- | :-- |
