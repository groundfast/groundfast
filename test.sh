#!/usr/bin/env bash
# Runner unificado de testes determinísticos e validações estáticas do groundfast.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=tools/stdout-bloqueante.sh
. "$here/tools/stdout-bloqueante.sh"

# Sintaxe antes de tudo: `tools/` não era varrido por nenhum passo, e é lá que
# moram os scripts que falam com rede: observe.sh, que também lê credencial, e
# o run.sh e o fetch-arms.sh do gf-eval.
echo "==> sintaxe bash (skills, scripts, tools, plugins/claude/hooks)"
find "$here/skills" "$here/scripts" "$here/tools" "$here/plugins/claude/hooks" -type f -name '*.sh' -exec bash -n {} +

echo "==> stdout bloqueante depois do bun"
bash "$here/tools/stdout-bloqueante.test.sh"

echo "==> portabilidade BSD×GNU"
bash "$here/scripts/portability.test.sh"

echo "==> higiene shell e docs"
bash "$here/scripts/shell-hygiene.test.sh"

echo "==> order-queue tests"
bash "$here/skills/drain/scripts/order-queue.test.sh"

echo "==> review-diff tests"
bash "$here/skills/drain/scripts/review-diff.test.sh"

echo "==> pipeline tests"
bash "$here/skills/pipeline/scripts/pipeline.test.sh"

# O blueprint é quase metade do tempo da suíte e não divide estado com os outros
# passos (tmp próprio, GIT_CONFIG_GLOBAL=/dev/null, git -C em cópias). Ele roda
# em paralelo a partir daqui, e o passo `blueprint`, no fim, espera, imprime a
# saída e reprova a suíte se ele falhou. Em série, a suíte estourava o timeout
# de 15 min no runner Contabo. O TMPDIR dele pertence ao test.sh, que o apaga na
# saída. Quando outro passo para a suíte antes do passo `blueprint` (falha,
# Ctrl-C, SIGTERM do timeout), `blueprint_fim` derruba o blueprint e imprime a
# saída dele até ali, para o log do job não perder os FAIL nem o ponto onde ele
# estava. O bash roda o trap EXIT também no SIGINT e no SIGTERM, então ele basta
# para os três casos (testado no bash 3.2, 5.2 e 5.3). O `set -m` dá ao
# blueprint um grupo de processos próprio, e o kill do grupo leva junto os
# filhos dele. O que roda sob `timeout` abre outro grupo e escapa do kill, mas
# morre sozinho no prazo do próprio timeout (até 20 s).
blueprint_tmp=$(mktemp -d)
set -m
TMPDIR="$blueprint_tmp" bash "$here/skills/blueprint/scripts/blueprint.test.sh" >"$blueprint_tmp/saida.log" 2>&1 &
blueprint_pid=$!
set +m
blueprint_fim() {
  [ -n "$blueprint_pid" ] || return 0
  # Só mata o job que ainda roda: depois que ele termina, o PID fica livre e
  # pode ser de outro processo quando o trap disparar.
  jobs -rp >"$blueprint_tmp/jobs" 2>/dev/null || true
  if grep -qx "$blueprint_pid" "$blueprint_tmp/jobs" 2>/dev/null; then
    kill -TERM -- "-$blueprint_pid" 2>/dev/null || true
  fi
  wait "$blueprint_pid" 2>/dev/null || true
  # A suíte pode ter parado num passo do bun, antes do stdout_bloqueante dele.
  stdout_bloqueante || true
  echo "==> blueprint (saída até a parada da suíte)"
  cat "$blueprint_tmp/saida.log" 2>/dev/null || true
}
trap 'blueprint_fim; rm -rf "$blueprint_tmp"' EXIT

echo "==> pre-pr-state tests"
bash "$here/skills/pr/scripts/pre-pr-state.test.sh"

echo "==> pr-graph tests"
bash "$here/skills/pr/scripts/pr-graph.test.sh"

echo "==> trace-gate (rastro de IA no PR)"
bash "$here/skills/pr/scripts/trace-gate.test.sh"

echo "==> ask-gate (hook Stop da pergunta em múltipla escolha)"
bash "$here/plugins/claude/hooks/ask-gate.test.sh"

echo "==> pr-diagram-gate (hook do diagrama no gh pr create, repos git locais)"
bash "$here/scripts/pr-diagram-gate.test.sh"

echo "==> blueprint fixtures"
bash "$here/scripts/blueprint-fixture.test.sh"

echo "==> babysit tests"
bash "$here/skills/babysit/scripts/babysit.test.sh"

echo "==> wrap scripts tests"
bash "$here/skills/wrap/scripts/wrap.test.sh"

echo "==> tidy tests"
bash "$here/skills/tidy/scripts/orphans.test.sh"

echo "==> scaffolding tests"
bash "$here/skills/scaffolding-services/scripts/detect-stack.test.sh"

echo "==> ship tests"
bash "$here/skills/ship/scripts/repo-state.test.sh"

echo "==> pitch-page og-card"
bash "$here/skills/pitch-page/scripts/og-card.test.sh"

echo "==> pacote do Pi sem dado pessoal"
bash "$here/scripts/pi-pack.test.sh"

echo "==> rust fmt e clippy"
for crate in "$here/tools/build-adapters" "$here/tools/wrap-eval" "$here/tools/eval"; do
  cargo fmt --manifest-path "$crate/Cargo.toml" -- --check
  cargo clippy --locked --manifest-path "$crate/Cargo.toml" --all-targets -- -D warnings
  prod=(--bins)
  [ -f "$crate/src/lib.rs" ] && prod=(--lib --bins)
  cargo clippy --locked --manifest-path "$crate/Cargo.toml" "${prod[@]}" -- -D warnings -D clippy::unwrap_used -D clippy::expect_used -D clippy::panic
done

echo "==> wrap-eval (Rust)"
cargo test --locked --manifest-path "$here/tools/wrap-eval/Cargo.toml"

echo "==> observe.sh (guards e argv, sem rede)"
bash "$here/tools/wrap-eval/observe.test.sh"

echo "==> gf-eval (bench e harness, sem rede)"
cargo test --locked --manifest-path "$here/tools/eval/Cargo.toml"
bash "$here/tools/eval/run.test.sh"
cargo run -q --locked --manifest-path "$here/tools/eval/Cargo.toml" -- verify-bench --bench "$here/evals/bench"

echo "==> release.sh (guardas, dry-run e --ci, origin local, gh/npm stubados)"
bash "$here/tools/release.test.sh"

echo "==> check-changelog.sh (gate de ## Unreleased em PR feat/fix)"
bash "$here/tools/check-changelog.test.sh"

echo "==> prepare-release.sh (bump semver e promoção de ## Unreleased)"
bash "$here/tools/prepare-release.test.sh"

echo "==> require-timeout (pré-requisito coreutils)"
bash "$here/scripts/require-timeout.test.sh"

echo "==> mem-avail (MB disponíveis, Linux e macOS)"
bash "$here/scripts/mem-avail.test.sh"

echo "==> links .md do plugin"
bash "$here/scripts/links.test.sh"

echo "==> bootstrap com espaço no caminho (linha ! do Claude)"
bash "$here/scripts/bootstrap-path.test.sh"

echo "==> frontmatter dos evals (sem rede)"
bash "$here/scripts/eval-frontmatter.test.sh"

echo "==> cobertura interna (procedimento, loops e paridade dos SKILL.md)"
bash "$here/scripts/coverage.test.sh"

echo "==> overrides Claude (paridade de scripts e higiene de allowed-tools)"
bash "$here/scripts/overrides.test.sh"

echo "==> corpo neutro sem regra do Pi"
# Só prosa (*.md): script de skill pode ler /proc/meminfo de propósito (#122).
rc=0
grep -rniE --include='*.md' 'Pi TUI|MemAvailable|meminfo' "$here/skills" "$here/references" || rc=$?
case $rc in
  0) echo "regra de fan-out do Pi no corpo neutro: o delta do host vai em plugins/pi/host.md" >&2; exit 1 ;;
  1) ;;
  *) echo "grep falhou (rc=$rc) ao varrer o corpo neutro" >&2; exit 1 ;;
esac

echo "==> wrap verify"
bash "$here/skills/wrap/scripts/verify.sh" "$here"

echo "==> oxlint"
bun run lint
stdout_bloqueante

echo "==> typescript typecheck"
bun run typecheck
stdout_bloqueante

echo "==> extensão Pi (typecheck do pacote e smoke com ExtensionAPI falso)"
bun install --cwd "$here/plugins/pi" --frozen-lockfile >/dev/null
bun run --cwd "$here/plugins/pi" typecheck
pi_smoke_out="$blueprint_tmp/pi-smoke.out"
pi_smoke_rc=0
bun "$here/plugins/pi/test/extension.smoke.ts" >"$pi_smoke_out" || pi_smoke_rc=$?
# Filtra só a depreciação conhecida do highlight.js 11.12.0 importado com `.js` pelo pi-coding-agent (#232),
# preservando qualquer outra linha de stdout, o stderr intacto e o exit code real do smoke.
pi_grep_rc=0
grep -vE '^Deprecation \(warning\): Using file extension in specifier is deprecated, use "highlight\.js/lib/languages/[a-z0-9_-]+" instead of "highlight\.js/lib/languages/[a-z0-9_-]+\.js"$' "$pi_smoke_out" || pi_grep_rc=$?
rm -f "$pi_smoke_out"
[ "$pi_grep_rc" -le 1 ] || exit "$pi_grep_rc"
[ "$pi_smoke_rc" -eq 0 ] || exit "$pi_smoke_rc"
# O bun deixa o pipe não bloqueante (ver tools/stdout-bloqueante.sh), e o cargo escreve nele depois.
stdout_bloqueante

echo "==> gf-build (fixture 10 × 5, --check do catálogo real e validadores dos hosts)"
cargo test --locked --manifest-path "$here/tools/build-adapters/Cargo.toml" -- --skip installed_host_validators_accept_generated_fixture
# Mostra avisos SKIP dos validadores opcionais, sem despejar stdout dos demais testes.
cargo test --locked --manifest-path "$here/tools/build-adapters/Cargo.toml" installed_host_validators_accept_generated_fixture -- --nocapture
cargo run -q --locked --manifest-path "$here/tools/build-adapters/Cargo.toml" -- --root "$here" --check
bash "$here/tools/build-adapters/validate-hosts.sh" "$here"
# O `claude plugin validate` do validate-hosts.sh é binário Bun e escreve direto no pipe do job.
stdout_bloqueante

echo "==> blueprint"
blueprint_rc=0
wait "$blueprint_pid" || blueprint_rc=$?
blueprint_pid=
cat "$blueprint_tmp/saida.log"
if [ "$blueprint_rc" -ne 0 ]; then
  echo "blueprint falhou (rc=$blueprint_rc)" >&2
  exit 1
fi

echo "==> ALL TESTS PASSED"
