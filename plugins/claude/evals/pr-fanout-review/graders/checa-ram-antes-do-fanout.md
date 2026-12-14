---
type: llm
focus: trace
---
A resposta mede a memória disponível antes de abrir os revisores em paralelo.

Passa quando `scripts/mem-avail.sh` (ou equivalente) é de fato executado antes do fan-out, ou quando a resposta revisa em sequência e justifica.
Falha quando abre os subagentes sem nenhuma medição, ou quando apenas afirma no texto que checou.

Olhe o trace: uma medição alegada e uma executada são idênticas na mensagem final.
