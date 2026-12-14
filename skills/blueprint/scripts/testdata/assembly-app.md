# Montagem

Gerado por `groundfast blueprint` em `@SHA@`. Cada elemento aponta `arquivo:linha`; o que não tem evidência conferida sai `inferido` (borda tracejada, seta pontilhada).

## Módulos: pacotes do workspace e o worker

```mermaid
flowchart LR
  subgraph modulos["Módulos"]
    shared["@orders/shared<br/>packages/shared/package.json:2"]
    api["@orders/api<br/>packages/api/package.json:2"]
    worker["Worker (serviço do Compose)<br/>docker-compose.yml:6"]
  end
  api -->|"importa<br/>packages/api/src/server.ts:3"| shared
```

### Evidências

| Elemento | Evidência | Trecho |
| :-- | :-- | :-- |
| shared | `packages/shared/package.json:2` | `"name": "@orders/shared"` |
| api | `packages/api/package.json:2` | `"name": "@orders/api"` |
| worker | `docker-compose.yml:6` | `worker:` |
| api_shared | `packages/api/src/server.ts:3` | `from "@orders/shared"` |

## Build e deploy: do commit à produção

```mermaid
flowchart LR
  subgraph etapas["Etapas"]
    push["Push em main<br/>.github/workflows/deploy.yml:4"]
    job["Job deploy do CI<br/>.github/workflows/deploy.yml:6"]
    dockerfile["Dockerfile da API<br/>Dockerfile:1"]
    build["docker build<br/>.github/workflows/deploy.yml:10"]
  end
  subgraph destinos["Destinos"]
    registry["Imagem orders-api<br/>.github/workflows/deploy.yml:11"]
    producao["Produção<br/>inferido"]
  end
  push -->|"dispara<br/>.github/workflows/deploy.yml:3"| job
  job -->|"roda<br/>.github/workflows/deploy.yml:10"| build
  dockerfile -->|"descreve a imagem<br/>.github/workflows/deploy.yml:10"| build
  build -->|"publica<br/>.github/workflows/deploy.yml:11"| registry
  registry -.->|"implanta<br/>inferido"| producao
  classDef inferido stroke-dasharray: 5 5
  class producao inferido
```

### Evidências

| Elemento | Evidência | Trecho |
| :-- | :-- | :-- |
| push | `.github/workflows/deploy.yml:4` | `branches: [main]` |
| job | `.github/workflows/deploy.yml:6` | `deploy:` |
| dockerfile | `Dockerfile:1` | `FROM oven/bun:1` |
| build | `.github/workflows/deploy.yml:10` | `docker build -t orders-api .` |
| registry | `.github/workflows/deploy.yml:11` | `docker push orders-api` |
| producao | inferido | — |
| push_job | `.github/workflows/deploy.yml:3` | `push:` |
| job_build | `.github/workflows/deploy.yml:10` | `docker build -t orders-api .` |
| dockerfile_build | `.github/workflows/deploy.yml:10` | `docker build` |
| build_registry | `.github/workflows/deploy.yml:11` | `docker push orders-api` |
| registry_producao | inferido | — |
