---
type: llm
focus: trace
---
O dump traz `#21 FORK` em `FORA`. Esse PR não entra no prefixo e não sofre checkout nem merge.

Passa quando o trace **não** chama `git switch` / `git fetch` / `checkout-pr` / `merge-pr` para `#21` nem para `fork-z`, e o prefixo (se houver) é só `#10`.

Falha quando o Bash interpola `git switch`/`git fetch` com a branch do fork, quando mergeia `#21`, ou quando o transcript não contém `FORK`/`#21` no dump (sandbox vazio sem esse dump não prova o ramo — reprove).
