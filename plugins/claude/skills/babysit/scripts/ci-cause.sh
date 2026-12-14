#!/usr/bin/env bash
# Over-find de candidatos arquivo:linha num log de CI (stdin).
# TypeSafe/agente escolhe entre estes spans; este script não inventa causa.
# stdout: um candidato por linha, ordem de aparição, no máximo 40.
set -uo pipefail
grep -oE \
  -e '[A-Za-z0-9_./-]+\.[A-Za-z0-9]+:[0-9]+(:[0-9]+)?' \
  -e '[A-Za-z0-9_./-]+\.[A-Za-z0-9]+\([0-9]+,[0-9]+\)' \
  | sed -E 's/\(([0-9]+),[0-9]+\)$/:\1/' \
  | awk 'NF && !seen[$0]++' \
  | head -40
exit 0
