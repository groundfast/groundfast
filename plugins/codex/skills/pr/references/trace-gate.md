# Portão de rastro (`trace-gate.sh`)

Título, corpo e commits falam só da mudança e de como verificá-la.

Com o corpo do PR no arquivo e antes do `push-branch.sh`, rode da raiz do repo:

```bash
<skill-dir>/scripts/trace-gate.sh --body-file <arquivo> --title '<título>'
```

- **`OK` ou `PULADO sem-marca`**: siga. Repos sem `git config groundfast.trace-gate on` devolvem `PULADO sem-marca`.
- **`TRACO <fonte>:<linha>`**: reescreva a linha indicada (título ou corpo) ou emende o commit antes do push.
- **`USO <motivo>`**: corrija o argumento, config, base ou ambiente conforme o motivo impresso na stdout (ex.: `sem-corpo`, `marca-invalida`, `base-invalida`).

## Regras operacionais

- Commit novo depois do `OK` (como fix de review) exige rodar `trace-gate.sh` de novo antes do push seguinte.
- Título com apóstrofo vai com cada `'` escrito `'\''`, tanto aqui quanto no `gh pr create`.
- Funcionalidade de IA do próprio produto se descreve pelo comportamento ("o resumo sai da API do provedor"); o portão não tem exceção.
- Trailer `Co-Authored-By` e link de sessão vêm da configuração de atribuição do host quando ela existe; o portão pega o que passar por ela.
