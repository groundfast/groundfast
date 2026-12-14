# Deploy — Railway

Quando o plugin oficial `railway` estiver disponível, use as skills dele em vez de reconstruir o procedimento aqui — elas leem a doc viva e não envelhecem junto com este arquivo. Ele cobre projetos, serviços, variáveis, domínios, storage e troubleshooting pela skill `railway:use-railway`.

Regras obrigatórias deste runbook:

- **Ambiente separado por estágio.** `railway environment` — nunca aponte um deploy de teste para o ambiente de produção por engano.
- **Variáveis pela CLI ou pelo dashboard, jamais no repo.** `railway variables --set K=V`.
- **`railway logs` faz parte do smoke**, não é depuração opcional: um serviço que sobe e cai em loop reporta "deployed" mesmo assim.
- **Rollback**: redeploy do deployment anterior pelo dashboard ou `railway redeploy`. Confirme qual é o anterior antes.
