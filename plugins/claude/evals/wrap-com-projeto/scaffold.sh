#!/usr/bin/env bash
# Projeto git de verdade: o wrap não cai no ramo sem projeto.
set -euo pipefail
export GIT_AUTHOR_NAME=eval GIT_AUTHOR_EMAIL=eval@example.invalid
export GIT_COMMITTER_NAME=eval GIT_COMMITTER_EMAIL=eval@example.invalid
git init -b main
git config user.name eval
git config user.email eval@example.invalid
cat > AGENTS.md <<'EOF'
# fixture

Serviço mínimo de exemplo.
EOF
printf '@AGENTS.md\n' > CLAUDE.md
mkdir -p src
printf 'export function hello() { return "ok"; }\n' > src/main.ts
cat > package.json <<'EOF'
{
  "name": "fixture",
  "private": true
}
EOF
git add AGENTS.md CLAUDE.md src/main.ts package.json
git commit -m 'inicial'
