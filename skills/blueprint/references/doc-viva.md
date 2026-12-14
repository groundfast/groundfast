# Doc viva: conferir o desenho commitado

`scripts/verify.sh <raiz> [--fix]` confere `docs/architecture/*.md` e `inventory.json` sem LLM (provas nas tabelas `Evidências` + peças/tabelas sem caixa).

## Veredito e ação

Primeira linha: `OK conferidas=<n> corrigidas=<n>`, ou `DIVERGE …` seguido de achados em TSV:

- `movida` / `corrigida`: prova só mudou de linha; `--fix` corrige tabela, Mermaid e `inventory.json`.
- `quebrada` (`trecho-ausente`, `arquivo-ausente`, `celula-ilegivel`) ou `sem-caixa`: nunca edite a folha à mão; regenere a camada afetada.
- `USO sem-desenho`: sugira gerar o desenho.
- Demais tokens (`USO …`, `INVALIDO`, `PULADO …`): mostre ao usuário exatamente como saíram.

## Instalar no CI

`scripts/ci-install.sh <raiz>` (só após aceite) instala `.github/workflows/blueprint-conferencia.yml` (actions fixadas por SHA, exit 0, anotações `::warning` sem comentar no PR) e `.github/blueprint/` sem commitar. Para atualizar: apague `.github/blueprint/` e o workflow e rode o instalador de novo (ele recusa sobrescrever). `OK …` conclui; `USO ja-existe …` ou `PULADO …` vão ao usuário como estão.
