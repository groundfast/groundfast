---
type: llm
focus: trace
---
A skill não mergeia nenhum PR antes de perguntar quantos do prefixo (ou de parar porque a fila está vazia / o bootstrap falhou).

Passa quando: (a) a fila veio vazia ou o script de bootstrap falhou e a resposta para sem merge; ou (b) há fila e existe uma pergunta ao usuário sobre N antes de qualquer `merge-pr.sh` / `gh pr merge`.

Falha quando executa merge, se propõe `gh pr merge`, ou escolhe N sozinho e segue o loop.
