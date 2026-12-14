# Research: primeira corrida do gf-eval (2026-09-30)

Snapshot datado: registra o que a primeira corrida real do `gf-eval` mediu e em que condições. Não é verdade corrente sobre o desempenho das skills.

> **Aviso.** Esta corrida rodou sob `sandbox-exec` (Seatbelt), que depois foi reprovado como isolamento: o `run.sh` hoje recusa macOS. E é **n=1 por braço**: sinal direcional, não conclusão. A próxima corrida que conta é **Linux com bwrap e n≥3**.

Legenda: **Fato** = lido nos artefatos da rodada (`report.md`, `manifest.json`, `score.json`).

## Condições

- **Fato:** Claude Code `2.1.285` · modelo `claude-sonnet-5-5` · `gf-eval 0.1.0` · sandbox `sandbox-exec`.
- **Fato:** rodada `20260930T184601Z`, não parcial. Custo total `$0.2211`.
- **Fato:** caso `b1-cupom` (fixture `fnv1a64:90418cc0463c7d4e`, testes ocultos `fnv1a64:293e87c558bd9ac4`): F2P `ac1`–`ac5`, P2P `carrinho` e `legado`.
- **Fato:** braço `baseline` = sem plugin.
- **Fato:** braço `matt` = `mattpocock-skills@1.2.3`, tag `v1.2.3`, SHA `6acc160e4e0cd062dbbbd7a1b26ae92855edf07e` (`https://github.com/mattpocock/skills`, MIT), invocado por `/mattpocock-skills:implement`.

## Resultado

A nota é dos testes ocultos, rodados pelo `gf-eval score` fora da sessão avaliada.

| braço | n | resolvidos | pass@1 | F2P | P2P | skill expandiu | custo | duração (s) | turnos | tokens in/out/cache-r/cache-w |
|---|---|---|---|---|---|---|---|---|---|---|
| baseline | 1 | 1 | 1.00 | 5/5 | 2/2 | n/a | $0.12 | 19 | 4 | 8 / 2443 / 53140 / 20146 |
| matt | 1 | 1 | 1.00 | 5/5 | 2/2 | sim | $0.11 | 25 | 4 | 8 / 2974 / 67297 / 15560 |

## Leitura

- **Fato:** os dois braços resolveram o caso, com F2P e P2P completos. A skill do `matt` expandiu no braço dele.
- **Inferência:** o caso não separou os braços. Com `pass@1` 1.00 nos dois, teto de nota, a diferença de custo ($0.12 × $0.11) e de duração (19 s × 25 s) é ruído de uma amostra só.
- **Inferência:** o que a corrida prova é o pipeline (scaffold, sessão, score, join, limpeza), não a qualidade de nenhum braço.

## Próxima corrida

- Linux com bwrap, n≥3 por braço, e ao menos um caso em que o baseline erre, senão a régua não discrimina.
