#!/usr/bin/env bash
# Validação estática somente: não invoca agentes, instala plugins ou publica pacotes.
set -euo pipefail
root=${1:?uso: validate-hosts.sh ROOT}
[[ "$root" = /* && -d "$root/skills" ]] || {
  echo 'FAIL: ROOT absoluto com skills/ obrigatório' >&2
  exit 2
}

# timeout é do coreutils e falta no macOS padrão; sem ele roda sem limite de tempo.
# --foreground evita SIGTTOU em binários Bun (como claude) sob PTY.
limit() {
  local seconds=$1
  shift
  if command -v timeout >/dev/null 2>&1; then
    if timeout --foreground 1 true >/dev/null 2>&1; then
      timeout --foreground "$seconds" "$@"
    else
      timeout "$seconds" "$@"
    fi
  else
    "$@"
  fi
}

if command -v claude >/dev/null 2>&1; then
  limit 60 claude plugin validate "$root/plugins/claude" --strict
else
  echo 'SKIP: claude ausente' >&2
fi
if command -v agy >/dev/null 2>&1; then
  limit 60 agy plugin validate "$root/plugins/agy"
else
  echo 'SKIP: agy ausente' >&2
fi
# O Codex prefere .agents/plugins/marketplace.json ao .claude-plugin/ legado; sem ele, instala a cópia do Claude.
codex_source=$(jq -r '.plugins[] | select(.name == "groundfast") | .source.path' "$root/.agents/plugins/marketplace.json")
[[ "$codex_source" = ./plugins/codex ]] || {
  echo "FAIL: .agents/plugins/marketplace.json aponta groundfast para '$codex_source', não ./plugins/codex" >&2
  exit 1
}
validator=${CODEX_PLUGIN_VALIDATOR:-${CODEX_HOME:-$HOME/.codex}/skills/.system/plugin-creator/scripts/validate_plugin.py}
if [[ ! -f "$validator" ]]; then
  echo 'SKIP: validador Python do Codex ausente' >&2
elif python3 -c 'import yaml' >/dev/null 2>&1; then
  limit 60 python3 "$validator" "$root/plugins/codex"
elif command -v uvx >/dev/null 2>&1; then
  limit 120 uvx --with pyyaml python3 "$validator" "$root/plugins/codex"
else
  echo 'SKIP: validador Codex presente, mas PyYAML e uvx ausentes' >&2
fi
if command -v skills-ref >/dev/null 2>&1; then
  for skill in "$root"/skills/*/SKILL.md; do
    [[ -f "$skill" ]] || continue
    limit 60 skills-ref validate "${skill%/SKILL.md}"
  done
else
  echo 'SKIP: skills-ref ausente' >&2
fi
echo 'SKIP: Pi e Cursor sem validador CLI dedicado identificado; traduções cobertas pelos testes Rust' >&2
