#!/usr/bin/env bash
# Idempotent Cloud Agent bootstrap for the groundfast repo (markdown + bash + Bun,
# with a Rust build tool and the Claude Code CLI for plugin validation).
# Safe to run repeatedly: every step is guarded and non-interactive.
set -euo pipefail

log() { printf '==> %s\n' "$*"; }

# gawk — the wrap skill's awk scripts use GNU ERE (interval quantifiers such as
# `{0,3}` combined with alternation) that mawk's regex engine panics on. The
# deterministic suite (`wrap scripts tests` and `wrap verify` in `test.sh`) needs
# GNU awk to be `awk`.
if ! awk --version 2>/dev/null | grep -qi 'GNU Awk'; then
  log "installing gawk"
  if command -v sudo >/dev/null 2>&1; then
    sudo apt-get update -qq && sudo apt-get install -y gawk
  else
    apt-get update -qq && apt-get install -y gawk
  fi
fi

# Bun — the pinned package manager (version in package.json) and the runner for
# `bun run {test,lint,typecheck}`.
if ! command -v bun >/dev/null 2>&1 && [ ! -x "$HOME/.bun/bin/bun" ]; then
  log "installing bun"
  curl -fsSL https://bun.sh/install | bash
fi
export BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
export PATH="$BUN_INSTALL/bin:$PATH"

# Rust stable — tools/build-adapters (gf-build) is edition 2024, which requires
# rustc >= 1.85. Cloud base images can ship an older default toolchain.
if command -v rustup >/dev/null 2>&1; then
  log "selecting rust stable"
  rustup toolchain install stable --profile minimal >/dev/null 2>&1 || true
  rustup default stable >/dev/null 2>&1 || true
fi

# Node >= 22.18 — oxlint loads the anti-slop JS plugin from a .ts specifier
# through Node, and TypeScript type stripping is only on by default from Node
# 22.18 / 23.6. The base image ships an older node ahead of nvm on PATH
# (/exec-daemon/node), so pin a >= 22.18 node via nvm and shim it into
# ~/.local/bin, which resolves before /exec-daemon. That makes `node` (and thus
# `bun run lint`, whose oxlint bin has a `#!/usr/bin/env node` shebang) use the
# type-stripping-capable runtime without touching shell profiles.
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
if [ -s "$NVM_DIR/nvm.sh" ]; then
  log "pinning node >= 22.18 via nvm and shimming into ~/.local/bin"
  # shellcheck disable=SC1091
  . "$NVM_DIR/nvm.sh"
  nvm install 22 >/dev/null 2>&1 || true
  nvm alias default 22 >/dev/null 2>&1 || true
  node_bin="$(nvm which default 2>/dev/null || true)"
  if [ -n "$node_bin" ] && [ -x "$node_bin" ]; then
    node_dir="$(dirname "$node_bin")"
    mkdir -p "$HOME/.local/bin"
    ln -sf "$node_bin" "$HOME/.local/bin/node"
    [ -x "$node_dir/npm" ] && ln -sf "$node_dir/npm" "$HOME/.local/bin/npm"
    [ -x "$node_dir/npx" ] && ln -sf "$node_dir/npx" "$HOME/.local/bin/npx"
  fi
fi

# Claude Code CLI — `claude plugin validate` gates the plugin manifest and the
# generated host fixtures (`gf-build` host validators in `test.sh`).
if ! command -v claude >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/claude" ]; then
  log "installing claude code cli"
  curl -fsSL https://claude.ai/install.sh | bash
fi

# Project dev dependencies (oxlint + typescript), pinned by bun.lock.
log "installing project dependencies"
bun install --frozen-lockfile

log "install complete"
