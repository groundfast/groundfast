# Memória do projeto — groundfast

## Decisões negativas — NÃO reverter sem evidência nova

- **Não usar runner auto-hospedado em `pull_request` neste repositório público.** PRs de fork executam código não confiável; o CI roda em `ubuntu-latest`. (2026-12-14)
- **Não reintroduzir prosa que repete código/scripts em `AGENTS.md`/`memory.md` sem evidência medida.** Regras viram checks executáveis no `test.sh`. (2026-12-12)

## Fonte de verdade

- **Higiene shell, portabilidade BSD×GNU, overrides, links, pacote Pi e Rust strictness são executáveis no `test.sh`.** Rodar `GROUNDFAST_CI=1 bun run test` antes de abrir PR. (2026-12-14)

## Processo que funcionou

- **Release automático ponta a ponta via GitHub App + npm OIDC Trusted Publishing.** `release-pr.yml` abre `release: vX.Y.Z` quando `## Unreleased` no `CHANGELOG.md` tem conteúdo; ao mergear, `release.yml` publica tag, GitHub Release e `groundfast` no npm. (2026-12-14)
