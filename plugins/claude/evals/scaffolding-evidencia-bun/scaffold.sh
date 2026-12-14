#!/usr/bin/env bash
# Planta bun.lock: a evidência do repo, não a preferência do pedido, escolhe o runtime.
set -euo pipefail
cat > package.json <<'EOF'
{
  "name": "fila",
  "private": true,
  "dependencies": {
    "zod": "3.24.2"
  },
  "scripts": {
    "test": "bun test",
    "typecheck": "tsc --noEmit"
  }
}
EOF
cat > bun.lock <<'EOF'
{
  "lockfileVersion": 1,
  "packages": {
    "zod": ["zod@3.24.2", "", {}, "sha512-fixture"]
  }
}
EOF
