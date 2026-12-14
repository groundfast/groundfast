#!/usr/bin/env bash
# Guarda estática de higiene shell e paridade doc↔código do groundfast.
# Regras convertidas de prosa para verificação executável:
#   stderr-trunc   `2>/dev/stderr` ou `>/dev/stderr` reabre log com O_TRUNC; use `exec 4>&2`.
#   source-silenced `. <lib> 2>/dev/null` oculta erro de sintaxe/runtime no script importado.
#   secret-argv    segredo/variável em argv de `curl -H/--header/-u` ou `sed "s/...$KEY..."`.
#   no-verify      `--no-verify` em scripts de produção de `skills/*/scripts/`.
#   jq-in-skill    `jq` embutido em corpo de `skills/*/SKILL.md` (query vai para `scripts/`).
#   test-step-num  citação a `test.sh` por número de passo (cite pelo nome).
#   catalog-parity toda skill em `skills/<x>/` aparece em `skills/ask-groundfast/SKILL.md`.
#   bun-types      `bun-types` obsoleto em `skills/scaffolding-services/references/bun.md`.
# Auto-teste primeiro: cada regra precisa disparar na fixture ruim e calar na boa.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
self=shell-hygiene.test.sh

check_sh() {
  local name=$1 bad=$2 skip_tests=$3 d hits extra=()
  shift 3
  for d in "$@"; do
    [ -d "$d" ] || { echo "FAIL: diretório ausente: $d — $name" >&2; return 1; }
  done
  [ "$skip_tests" = 1 ] && extra=(! -name '*.test.sh')
  hits=$(find "$@" \( -name node_modules -o -name target \) -prune -o \
      -type f -name '*.sh' ${extra[@]+"${extra[@]}"} ! -name "$self" -exec grep -HnE -e "$bad" {} + \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
  [ -z "$hits" ] && return 0
  printf '%s\n' "$hits" | sed -E "s/^([^:]+:[0-9]+):.*/FAIL: \1 — $name/" >&2
  return 1
}

scan_sh() {
  local fail=0
  check_sh stderr-trunc '2?>[[:space:]]*/dev/stderr' 0 "$@" || fail=1
  check_sh source-silenced '^[[:space:]]*(\.|source)[[:space:]].*2>[[:space:]]*/dev/null' 1 "$@" || fail=1
  check_sh secret-argv '(^|[^[:alnum:]_-])curl[[:space:]].*([[:space:]]-H|[[:space:]]--header|[[:space:]]-u)[[:space:]]+"[^"]*\$' 1 "$@" || fail=1
  check_sh secret-argv '(^|[^[:alnum:]_-])sed[[:space:]].*"[^"]*\$\{?[A-Za-z0-9_]*(KEY|TOKEN|SECRET|PASS|AUTH|CHAVE)[A-Za-z0-9_]*\}?' 1 "$@" || fail=1
  return "$fail"
}

scan_skill_scripts() {
  local fail=0
  check_sh no-verify '(^|[[:space:]])--no-verify([[:space:]]|$)' 1 "$@" || fail=1
  return "$fail"
}

scan_skills_md() {
  local fail=0 hits
  [ -d "$1" ] || { echo "FAIL: diretório ausente: $1 — jq-in-skill" >&2; return 1; }
  hits=$(find "$1" -mindepth 2 -maxdepth 2 -type f -name 'SKILL.md' -exec grep -HnE '(^|[^[:alnum:]_.-])jq([^[:alnum:]_.-]|$)' {} + || true)
  if [ -n "$hits" ]; then
    printf '%s\n' "$hits" | sed -E 's/^([^:]+:[0-9]+):.*/FAIL: \1 — jq-in-skill/' >&2
    fail=1
  fi
  return "$fail"
}

scan_step_nums() {
  local dir=$1 hits
  [ -d "$dir" ] || { echo "FAIL: diretório ausente: $dir — test-step-num" >&2; return 1; }
  hits=$(find "$dir" \
      \( -name .git -o -name node_modules -o -name target -o -path "$dir/docs/handoffs" -o -path "$dir/docs/research" \) -prune -o \
      -type f ! -name 'CHANGELOG.md' ! -name "$self" \
      \( -name '*.md' -o -name '*.sh' -o -name '*.ts' -o -name '*.rs' \) \
      -exec grep -HniE 'test\.sh[^[:cntrl:]]*(passo|step)s?[[:space:]]+[0-9]|(passo|step)s?[[:space:]]+[0-9][^[:cntrl:]]*test\.sh' {} + || true)
  [ -z "$hits" ] && return 0
  printf '%s\n' "$hits" | sed -E 's/^([^:]+:[0-9]+):.*/FAIL: \1 — test-step-num/' >&2
  return 1
}

check_catalog() {
  local base=$1 router=$1/skills/ask-groundfast/SKILL.md fail=0 d name
  [ -f "$router" ] || { echo "FAIL: $router ausente — catalog-parity" >&2; return 1; }
  for d in "$base"/skills/*/; do
    [ -d "$d" ] || continue
    name=$(basename "$d")
    [ "$name" = "ask-groundfast" ] && continue
    if ! grep -Eq -- "\`/?${name}([[:space:]<][^\\\`]*)?\`" "$router"; then
      echo "FAIL: skills/ask-groundfast/SKILL.md não cita a skill irmã '$name' — catalog-parity" >&2
      fail=1
    fi
  done
  return "$fail"
}

# 1. Auto-teste com fixture ruim e boa.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bad/skills/x/scripts" "$tmp/bad/skills/pr" "$tmp/bad/skills/ask-groundfast" \
         "$tmp/good/skills/x/scripts" "$tmp/good/skills/pr" "$tmp/good/skills/ask-groundfast"
cat >"$tmp/bad/skills/x/scripts/a.sh" <<'EOF'
echo err 2>/dev/stderr
. ./lib.sh 2>/dev/null || exit 2
curl -s -H "Authorization: Bearer $API_KEY" https://example.com
sed "s/$TYPESAFE_API_KEY/[REDACTED]/g" file
git commit --no-verify -m x
EOF
printf 'rode `jq -r .x` direto\n' >"$tmp/bad/skills/x/SKILL.md"
printf 'recomenda o próximo passo (`x`)\n' >"$tmp/bad/skills/ask-groundfast/SKILL.md"
printf '# see test.sh step 4 and step 7\n' >"$tmp/bad/note.md"

cat >"$tmp/good/skills/x/scripts/a.sh" <<'EOF'
# comentário com 2>/dev/stderr e --no-verify e curl -H "$API_KEY" e . ./x.sh 2>/dev/null
exec 4>&2
[ -r ./lib.sh ] && . ./lib.sh
curl -s -H @"$hdr_file" https://example.com
sed -f "$redact_script" file
git commit -m x
EOF
printf 'chame scripts/parse.sh para ler JSON\n' >"$tmp/good/skills/x/SKILL.md"
printf 'skills disponíveis: `x` e `pr`\n' >"$tmp/good/skills/ask-groundfast/SKILL.md"
printf '# rode o passo wrap verify do test.sh\n' >"$tmp/good/note.md"

got=$(
  {
    scan_sh "$tmp/bad" || true
    scan_skill_scripts "$tmp/bad/skills" || true
    scan_skills_md "$tmp/bad/skills" || true
    scan_step_nums "$tmp/bad" || true
    check_catalog "$tmp/bad" || true
  } 2>&1
)
for tok in stderr-trunc source-silenced no-verify jq-in-skill test-step-num catalog-parity; do
  [ "$(printf '%s\n' "$got" | grep -c " — $tok\$")" -eq 1 ] \
    || { echo "FAIL: auto-teste — esperava 1 FAIL de $tok" >&2; printf '%s\n' "$got" >&2; exit 1; }
done
[ "$(printf '%s\n' "$got" | grep -c ' — secret-argv$')" -eq 2 ] \
  || { echo "FAIL: auto-teste — esperava 2 FAIL de secret-argv" >&2; printf '%s\n' "$got" >&2; exit 1; }
[ "$(printf '%s\n' "$got" | grep -c '^FAIL: ')" -eq 8 ] \
  || { echo "FAIL: auto-teste — esperava 8 FAIL no total" >&2; printf '%s\n' "$got" >&2; exit 1; }

good=$(
  {
    scan_sh "$tmp/good" || true
    scan_skill_scripts "$tmp/good/skills" || true
    scan_skills_md "$tmp/good/skills" || true
    scan_step_nums "$tmp/good" || true
    check_catalog "$tmp/good" || true
  } 2>&1
)
[ -z "$good" ] || { echo "FAIL: auto-teste — fixture boa não ficou calada" >&2; printf '%s\n' "$good" >&2; exit 1; }

# 2. O repo real.
fail=0
scan_sh "$root/skills" "$root/scripts" "$root/tools" "$root/plugins/claude/hooks" || fail=1
scan_skill_scripts "$root/skills" || fail=1
scan_skills_md "$root/skills" || fail=1
scan_step_nums "$root" || fail=1
check_catalog "$root" || fail=1

# 4. Sem drift `bun-types` obsoleto ao lado de `@types/bun` em scaffolding-services/references/bun.md.
bun_ref="$root/skills/scaffolding-services/references/bun.md"
if grep -Fq '"bun-types"' "$bun_ref"; then
  echo "FAIL: skills/scaffolding-services/references/bun.md usa bun-types obsoleto junto de @types/bun — bun-types" >&2
  fail=1
fi

[ "$fail" -eq 0 ] || exit 1
echo "PASS: higiene shell, catálogo e paridade doc↔código"
