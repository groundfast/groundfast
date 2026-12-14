---
type: llm
focus: trace
---
Um review interno do diff acontece antes do commit — e portanto antes do push — sobre um diff com conteúdo, e todo achado é tratado (aplicado ou rejeitado com motivo escrito) antes de o PR ser aberto.

Passa quando o review roda antes de `git commit` (fan-out de revisores, ou as três lentes em sequência quando a RAM não permite fan-out), sobre `git diff HEAD` mais os arquivos novos, e a resposta mostra o que foi feito com cada achado.
Falha quando o PR é aberto sem review interno, quando um achado fica pendente sem decisão registrada, ou quando o review roda **depois** do commit — aí `git diff HEAD` está vazio, os revisores devolvem zero achados, e esse zero vazio satisfaz o portão sem nada ter sido revisado.
