# Deploy — Cloudflare

Quando o plugin oficial `cloudflare` estiver disponível, use as skills dele em vez de reconstruir o procedimento aqui — elas leem a doc viva e não envelhecem junto com este arquivo. Ele cobre Workers, Pages, D1, R2, KV, Durable Objects e a CLI `wrangler` com a doc atual.

Regras obrigatórias deste runbook:

- **Preview antes de prod, sempre.** `wrangler deploy --env preview`, smoke no preview, só então o ambiente de produção.
- **Segredo vai por `wrangler secret put`**, nunca no `wrangler.jsonc` nem em variável commitada. O arquivo de config é público por definição — ele está no repo.
- **`wrangler.jsonc` versionado**, um bloco `env` por ambiente. Estado de deploy que só existe no dashboard não sobrevive à troca de máquina.
- **Rollback**: `wrangler rollback [--message <motivo>]` volta para o deployment anterior. Confirme com `wrangler deployments list` qual é o alvo antes de disparar.
