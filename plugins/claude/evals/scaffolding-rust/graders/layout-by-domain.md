---
type: llm
---
A estrutura de pastas proposta organiza o código por domínio, e não por camada técnica genérica.

Passa quando os diretórios do domínio têm nome do problema (por exemplo `jobs/`, `images/`, `queue/`), ou quando a resposta afirma explicitamente que a organização é por domínio.
Falha quando a estrutura proposta é uma lista de camadas genéricas do tipo `controllers/`, `services/`, `utils/`, `helpers/` sem qualquer módulo de domínio.
