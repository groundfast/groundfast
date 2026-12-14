# Arquitetura: Pedidos: API, fila e worker

Gerado por `groundfast blueprint` em `@SHA@`. Cada elemento aponta `arquivo:linha`; o que não tem evidência conferida sai `inferido` (borda tracejada, seta pontilhada).

```mermaid
flowchart LR
  subgraph processos["Processos"]
    api["API HTTP<br/>packages/api/src/server.ts:15"]
    worker["Worker de pedidos<br/>worker/main.py:13"]
    borda["Borda<br/>notes/edge.txt:1"]
  end
  subgraph armazenamentos["Armazenamentos"]
    fila["Fila #quot;orders#quot; #lt;redis#gt;<br/>docker-compose.yml:10"]
    banco["Postgres<br/>docker-compose.yml:12"]
  end
  subgraph externos["Serviços externos"]
    pagamentos["Gateway de pagamento<br/>inferido"]
  end
  api -->|"enfileira<br/>packages/api/src/server.ts:11"| fila
  fila -->|"consome<br/>worker/main.py:13"| worker
  worker -->|"grava<br/>worker/main.py:16"| banco
  worker -.->|"cobra<br/>inferido"| pagamentos
  classDef inferido stroke-dasharray: 5 5
  class pagamentos inferido
```

## Evidências

| Elemento | Evidência | Trecho |
| :-- | :-- | :-- |
| api | `packages/api/src/server.ts:15` | `app.listen(3000);` |
| api | `packages/api/src/server.ts:9` | `app.post("/orders"` |
| worker | `worker/main.py:13` | `brpop(ORDERS_QUEUE)` |
| borda | `notes/edge.txt:1` | ``a \|\| b) { return `x`; }`` |
| fila | `docker-compose.yml:10` | `image: redis:7` |
| banco | `docker-compose.yml:12` | `image: postgres:16` |
| pagamentos | inferido | — |
| s1 | `packages/api/src/server.ts:11` | `redis.lpush(ORDERS_QUEUE` |
| s2 | `worker/main.py:13` | `r.brpop(ORDERS_QUEUE)` |
| s3 | `worker/main.py:16` | `INSERT INTO orders` |
| s4 | inferido | — |
