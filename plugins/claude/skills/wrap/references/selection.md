# Seleção por destino

O wrap **escreve** a tríade; esta régua decide o que entra em cada destino. Nada além do agente escreve a tríade: um overlay de julgamento, se houver, só observa ou pede revisão — não grava, não apaga e não substitui o gate humano de Learned.

## Destinos

| Destino | Entra quando | Não entra quando |
| :-- | :-- | :-- |
| Handoff | Informação corrente, com evidência, para retomar: resultado, decisão, verificação, bloqueio, risco, próxima ação. Escopo desta tarefa vale aqui. | Preferência permanente, palpite, comando só sugerido. |
| `memory.md` | Decisão (sobretudo negativa) com motivo; fonte de verdade; processo que **já** funcionou. Fundir duplicata. | Status transitório, cache de código/config, experimento ainda não feito. |
| Memória nativa do host | Ponteiro do projeto (onde a tríade mora, qual é a próxima ação) e fato **cross-repo e não-derivável**: preferência do usuário, cliente, prazo. Data absoluta. | O que o repo já registra; o que só vale neste repo (isso é Learned); host sem memória nativa. |
| Learned Preferences | Correção explícita do usuário **nesta sessão** sobre comportamento **deste repo**. | Pedido, aprovação, permissão, escopo de tarefa, preferência global. |
| Learned Facts | Convenção **deste repo** **e** momento desta sessão em que a ausência causou erro/retrabalho repetível. | Descoberta isolada, dica genérica de ferramenta. |
| Task | Trabalho acionável, bloqueio, ou `done` com evidência de comando **executado**. | Comando apenas proposto. Baixa utilidade não fecha pendência. |
| Espelho | Cópia derivada do handoff. | Segunda seleção independente. |

Estrutura de docs (README, Mapa, Verificar) atualiza-se no passo de docs vivas, no lugar onde já vive. Não vira Learned por ser importante.

## Protegidos

Decisão negativa, pendência aberta, bloqueio e próxima ação **não** são omitidos por score baixo. Dúvida vira revisão, não descarte.

## Cobertura da sessão

Fonte explícita, nunca o arquivo mais recente: [`session-coverage.md`](session-coverage.md). Sem fonte, declare cobertura indisponível e escreva só o que a sessão ainda contém.
