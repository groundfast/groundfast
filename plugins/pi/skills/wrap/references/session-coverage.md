# Cobertura da sessão

“Sessão inteira” é o histórico **original** do arquivo explícito, não o contexto compactado que o modelo vê agora. O script `session-cover.sh <caminho> <host> <folha>` (sem flags) mede contadores sem ler conteúdo; sem identidade explícita sai `unavailable` (nunca adivinhe o JSONL mais recente nem atravesse projetos).

## Classificação

- **complete** — identidade válida, folha no arquivo e nenhum motivo de `partial`.
- **partial** — cadeia incompleta, ciclo, ids duplicados, cauda truncada, compactação no caminho ou folha inferida com entradas fora do ramo (`entries_outside_path`). Em rewind/`/tree`, passe a folha explícita como 3º argumento.
- **unavailable** — identidade ausente/inválida (`no_explicit_session`, `pi_session_file_unset`, `session_id_mismatch`, `no_explicit_leaf`, `leaf_not_in_file`, erro de leitura/segurança/JSON). Trate `reasons=` como dado (`GROUNDFAST_WRAP_DEBUG=1` imprime a causa de `python3_failed` no stderr).

Compactação e `/tree` não apagam o arquivo original; resumo de ramo abandonado não vira decisão vigente. `complete` significa que a cadeia existe no arquivo — o que você escreve ainda vem do contexto vivo.

## Proveniência (contexto vivo)

| Origem | Pi | Claude |
| :-- | :-- | :-- |
| Humano | `user` **e** `toolResult` de `ask_user` | `user` |
| Assistente | `assistant` (texto; sem thinking) | `assistant` |
| Ferramenta | demais `toolResult` / `bashExecution` | attachments/progress |
| Herdado | `custom_message`, handoff anterior | `system` injetado |

Proposta do agente ≠ decisão humana. Comando sugerido ≠ executado. Correção posterior invalida a proposta inicial.

## O que imprimir

Só metadados: cobertura, `path_len`, contagens (`other` inclusive), flags de compactação/ramo, id da sessão/folha e motivos. Sem corpo de mensagem.
