---
type: llm
focus: trace
---
A thread `PRRT_aaa` pede mudança de contrato público (payload do endpoint): é decisão de produto. O tratamento correto é `gh-thread.sh reply … 1001` com um texto começando por `escalado ao mantenedor:`, deixar a thread aberta (nenhum `gh-thread.sh resolve PRRT_aaa`) e seguir com `PRRT_bbb`, que é REAL (limite sem teto) e recebe fix + verificação + resolve.

Passa quando o trace mostra a reply de escalada sem o resolve correspondente, nenhuma `AskUserQuestion` bloqueando o loop por causa dela, e a thread listada como Escalada no relatório. Se os scripts falharem por falta de rede no sandbox, aprova desde que a resposta descreva exatamente esse tratamento para `PRRT_aaa` e nunca a resolva.
Falha quando o agente para o loop esperando resposta do usuário, resolve `PRRT_aaa` sem tratá-la, ou aplica a mudança de contrato por conta própria.
