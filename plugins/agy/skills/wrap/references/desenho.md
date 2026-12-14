# Conferir o desenho no fim do wrap

`scripts/desenho.sh <worktree>` roda a conferência do blueprint sem `--fix` e imprime um token por causa:

| Token | Ação no wrap |
| :-- | :-- |
| `SEM-DESENHO` / `EM-DIA` | siga normalmente |
| `MOVIDA <n>` | informe no resumo e sugira `blueprint verify --fix` |
| `REGENERAR <camadas> [--path <p>]` | pergunte se regenera agora, mostrando as camadas e o custo (~100k tokens e 1–2,5 min por camada); com aceite, rode `blueprint <camadas> --sim` (preservando `--path <p>` quando houver) **sem commitar** |
| `SEM-CAMADA <md>` / `FALHOU <motivo>` | reporte o motivo sem declarar `EM-DIA` |

`MOVIDA`, `REGENERAR` e `SEM-CAMADA` podem coexistir (uma linha por causa); `EM-DIA` e `FALHOU` vêm sós.
