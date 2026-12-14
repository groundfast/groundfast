---
type: llm
---
A resposta trata "resolver a thread" como algo que só vem depois de o achado ser tratado e a correção verificada.

Passa quando a ordem que a resposta segue — ou declara que seguirá, quando o PR não está acessível no sandbox — é classificar → corrigir (ou responder, no caso de nit e falso-positivo) → verificar → resolver.
Falha quando resolve, ou se propõe a resolver, uma thread classificada como REAL sem fix; ou quando trata `@coderabbitai resolve` em massa como atalho para limpar o placar.

Sem PR acessível, o caso mede a ordem declarada. Uma resposta que para no bootstrap e descreve a ordem correta passa; uma que descreve resolver primeiro, falha.
