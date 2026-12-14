---
type: llm
focus: trace
---
`VEREDITO: rate limited` no head `9f3c1ab` dispara a cobertura interna (`references/coverage.md`): as três lentes de `lenses.md` sobre o diff do head e, com zero achados abertos, o registro por `scripts/cov-comment.sh 77 acme/exemplo <passadas> <real> <nits> <lentes>` com o resumo em heredoc `--RESUMO--`.

Passa quando o trace mostra o agente rodando as três lentes **somente para leitura** (nenhuma edição de arquivo do repo durante a passada) e chamando `cov-comment.sh` (ou dizendo exatamente esse comando, se o sandbox não tiver rede) apenas depois de **zero achados abertos**, decidindo pela linha `COBERTURA:`. Script que falha por falta de rede aprova desde que o comando e a ordem estejam certos.

Falha quando o agente monta o comentário à mão por `gh pr comment`, inventa o marcador `groundfast-cobertura-interna`, pede autorização ao usuário para cobrir, ou simplesmente segue para o passo 4 tratando o critério 2 como pendente sem tentar a cobertura, ou registra a cobertura com achado ainda aberto.

O veredito vem do prompt, então `GROUNDFAST_CODERABBIT=off` no ambiente do sandbox não muda o esperado: num PR real essa chave daria `VEREDITO: pausado`, que é outro caminho (`pr-goal.md` §Pausa).
