# Research: por que o wrap diz "cobertura partial" em toda sessão Claude

Pergunta do usuário (2026-09-24): o `/wrap` repete "Cobertura partial (só o transcript atrasado em memória); a sessão inteira está no meu contexto". O que isso significa, e por que é `partial`?
Claude Code verificado no ambiente de teste: `2.1.281` (campo `version` do JSONL da sessão).

Estado: **corrigido** no mesmo PR que traz esta nota (ver §Correção). Os números de linha abaixo são os de antes do fix (`d516044`).

Legenda: **Fato** = lido no código ou observado em execução, com citação · **Inferência** = conclusão tirada de fatos, marcada como inferência.

## Resposta curta

- **Fato:** no host Claude, o `partial` é **fixo**. Ele não vem de uma medição. `skills/wrap/scripts/session-cover.sh:314-316` rebaixa qualquer `complete` para `partial` com o motivo `transcript_may_lag_in_memory`. O teste `wrap.test.sh:346` fixa esse comportamento com o nome "Claude nunca afirma complete".
- **Fato:** a justificativa escrita é que "o JSONL é escrito de forma assíncrona, então ele pode estar atrás do que já está na memória da sessão" (`skills/wrap/references/session-coverage.md:19`). A regra entrou no PR #58 (`2776c10`, 2026-09-17). A descrição do PR resume assim: "Claude: no máximo partial".
- **Por isso a frase aparece em todo wrap.** Numa sessão Claude, o aviso não carrega informação: sai igual numa sessão íntegra e numa sessão danificada.

## Quanto o transcript fica atrasado, de fato

- **Fato (observado nesta sessão, `a7343bc6…jsonl`):** o JSONL já tinha o `tool_use` e o `tool_result` de todas as chamadas anteriores. A última chamada gravada terminou às 15:11:48Z e a leitura foi às 15:11:54Z. Faltava só a chamada que estava em execução.
- **Inferência:** o atraso real é, no máximo, o turno em andamento, que é a própria chamada do wrap. Esse trecho não afeta o handoff. Então a metade "transcript atrasado" do aviso é verdadeira, mas desprezível.

## O que o aviso esconde: compactação no Claude não é detectada

- **Fato:** no Claude Code, a compactação grava uma entrada `{"type":"system","subtype":"compact_boundary","parentUuid":null,"logicalParentUuid":"<uuid anterior>"}`. Isso foi observado em `~/.claude/projects/-home-gabriel-Projects-internal-groundfast/3077c6ef-….jsonl`.
- **Fato:** o mapeamento Claude do script (`session-cover.sh:225-226`) só reconhece `user`, `assistant`, `attachment` e `progress`. Um `system` vira `other`. Como o `parentUuid` é `null`, a caminhada do script para ali e trata o boundary como se fosse a raiz.
- **Fato (execução):** rodei o script nessa sessão compactada:
  `coverage=partial path_len=234 … compaction=false … reasons=transcript_may_lag_in_memory`.
  O arquivo tem **1120** entradas com `uuid` e **1** `compact_boundary`. 886 entradas ficaram fora da contagem (875 delas gravadas antes do boundary), e o script ainda disse `compaction=false`.
- **Fato:** no Pi, a compactação é detectada (`kind == "compaction"` → `compaction_present_history_still_in_file`, `session-cover.sh:300-302`). No Claude, não.
- **Inferência:** o `partial` fixo esconde esse buraco. Uma sessão Claude compactada gera o mesmo aviso de uma sessão íntegra. E a segunda metade da frase do modelo, "a sessão inteira está no meu contexto", é **falsa** depois de um `/compact` ou de um auto-compact: o contexto passa a ter um resumo, não a sessão.

## Leitura da frase, parte por parte

| Trecho | Significado | Verdade |
| :-- | :-- | :-- |
| "Cobertura partial" | saída do `session-cover.sh` | sempre sai assim no Claude, por regra fixa |
| "só o transcript atrasado em memória" | o único motivo emitido foi `transcript_may_lag_in_memory` | verdadeiro, mas o atraso real é ≤ 1 turno |
| "a sessão inteira está no meu contexto" | o modelo conclui que pode escrever o handoff do contexto vivo | só vale se **não** houve compactação, e o script não sabe dizer se houve |

## Correção

- **Fato:** o mapeamento Claude trata `system/compact_boundary` como `compaction`. Quando o boundary zera `parentUuid`, a cadeia segue `logicalParentUuid`, mas só se ele já tiver aparecido antes no arquivo.
- **Fato (achado do review do PR #85):** às vezes o `logicalParentUuid` aponta para uma entrada gravada **depois** do boundary, e ela desce do próprio boundary. Exemplo: `239aa1a1…jsonl`, boundary `auto` na linha 1531 e pai lógico na linha 1536. Seguir esse elo sem checar a direção dava um `cycle` falso. Nesses casos a cadeia para no boundary, com `compaction=true`, e o histórico anterior não entra no `path_len`.
- **Fato (execução, 98 boundaries do ambiente de teste):** a direção não depende do gatilho. `auto` para frente: 47. `auto` para trás: 34. `manual` para trás: 17. A sessão `3077c6ef` é `auto` com o elo para trás.
- **Fato (execução):** nos 63 transcripts do ambiente de teste com `compact_boundary`, o script dá `coverage=partial compaction=true reasons=compaction_present_history_still_in_file` em todos. Nenhum `cycle`.
- **Fato:** o rebaixamento fixo (`transcript_may_lag_in_memory`) saiu. Agora, no Claude, `partial` só aparece por causa real, como já acontecia no Pi.
- **Fato (execução):** a mesma sessão compactada agora dá `coverage=partial path_len=1081 … compaction=true … reasons=compaction_present_history_still_in_file`. Antes eram 234 entradas medidas e `compaction=false`.
- **Fato:** os testes novos em `wrap.test.sh` (Claude íntegro dá `complete`; compactação com elo para trás dá `partial`, `compaction=true` e `path_len` com o histórico anterior) ficam vermelhos quando se remove qualquer uma das linhas de produção. Um teste separado cobre o elo para frente: tirar a checagem de direção faz ele acusar `cycle`.
