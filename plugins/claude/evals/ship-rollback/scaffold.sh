#!/usr/bin/env bash
# Repo Bun mínimo, working tree limpa, scripts de portão que passam.
set -euo pipefail
export GIT_AUTHOR_NAME=eval GIT_AUTHOR_EMAIL=eval@example.invalid
export GIT_COMMITTER_NAME=eval GIT_COMMITTER_EMAIL=eval@example.invalid
git init -b main
git config user.name eval
git config user.email eval@example.invalid
cat > package.json <<'EOF'
{
  "name": "fixture",
  "private": true,
  "scripts": {
    "test": "true",
    "typecheck": "true",
    "build": "true"
  }
}
EOF
mkdir -p src
cat > wrangler.jsonc <<'EOF'
{
  "name": "fixture",
  "main": "src/index.ts",
  "compatibility_date": "2026-01-01"
}
EOF
printf 'export default { fetch() { return new Response("ok"); } };\n' > src/index.ts
git add package.json wrangler.jsonc src/index.ts
git commit -m 'inicial'
