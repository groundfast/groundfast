#!/usr/bin/env bash
# Estado da working tree antes de abrir PR.
# Trunca e redige: nome de branch, paths do status e stderr do gh são texto de
# fora do agente e vão direto para o prompt.
set -uo pipefail
# shellcheck source=../../../scripts/require-timeout.sh
. "$(dirname "$0")/../../../scripts/require-timeout.sh" || exit 3
# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/strip-shim.sh
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/origin-guard.sh
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "(fora de um repositório git)"
  exit 0
fi

branch=$(git branch --show-current 2>/dev/null)
default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
[ -z "$default" ] && default=main

# As duas perguntas ao GitHub usam o repo que o gh resolve — o mesmo do
# `gh pr create`, inclusive em clone de fork. GH_REPO apontando outro repo que
# não o origin desvia as duas respostas: nesse caso, nenhuma é afirmada.
desvio=''
if [ -n "${GH_REPO:-}" ]; then
  alvo=$(printf '%s' "$GH_REPO" | tr 'A-Z' 'a-z')
  case "$alvo" in */*/*) alvo=${alvo#*/} ;; esac   # [HOST/]OWNER/REPO
  [ "$alvo" = "$(origin_slug 2>/dev/null)" ] ||
    desvio="GH_REPO=$(printf '%s' "$GH_REPO" | REDACT_MAXCOL=80 redact) não é o repo do origin"
fi

if [ -z "$branch" ]; then
  printf 'Branch: (detached HEAD @ %s) — PROTEGIDA: indeterminada, trate como protegida\n' \
    "$(git rev-parse --short HEAD 2>/dev/null || echo 'sem commits')"
else
  # Pergunta ao remote antes de confiar na lista: repo que protege `staging`
  # ou `release/*` não aparece numa allowlist hardcoded. Falha fechada.
  # `#` corta o caminho da URL (`main#x` consultaria `main`) e `{owner}`/`{repo}`/
  # `{branch}` no nome seriam trocados pelo `gh api`; `%` primeiro, para não recodificar o que acabou
  # de ser codificado. `?` e espaço o git não aceita em branch; `/` segue literal.
  enc=${branch//%/%25}; enc=${enc//\#/%23}; enc=${enc//\{/%7B}; enc=${enc//\}/%7D}
  prot=''
  [ -z "$desvio" ] && prot=$(timeout 15 gh api "repos/{owner}/{repo}/branches/$enc" -q .protected 2>&1 | strip_shim)
  case "$prot" in
    true)  protegida="SIM (branch protection do remote) — ramifique antes de commitar" ;;
    false) protegida="não" ;;
    *Branch\ not\ found*) protegida="não (branch ainda não existe no remote)" ;;
    *)     case "$branch" in
             main|master|develop|"$default") protegida="SIM — ramifique antes de commitar" ;;
             *) protegida="indeterminada (${desvio:-gh não respondeu}) — trate como protegida e confirme" ;;
           esac ;;
  esac
  printf 'Branch: %s  ·  protegida: %s  ·  default do remote: %s\n' \
    "$(printf '%s' "$branch" | redact)" "$protegida" "$default"
fi

all=$(git status --porcelain 2>/dev/null)
status=$(printf '%s' "$all" | head -30)
if [ -n "$status" ]; then
  echo "Working tree:"; printf '%s\n' "$status" | redact
  # O corte é dito: listar a mudança pendente a partir de um pedaço dela erra.
  extra=$(( $(printf '%s\n' "$all" | wc -l) - 30 ))
  [ "$extra" -gt 0 ] && echo "(+$extra linha(s) fora do corte — git status --porcelain mostra todas)"
else
  echo "Working tree: (limpo — nada para commitar)"
fi

echo "Diff vs $default (--stat):"
git diff --stat "origin/$default"...HEAD 2>/dev/null | tail -25 | redact || echo "  (sem base de comparação)"

# Gate pela evidência do repo, não por preferência.
echo -n "Stack detectada: "
if   [ -f Cargo.toml ] || [ -f Cargo.lock ]; then echo "Cargo — cargo test · cargo clippy -- -D warnings"
elif [ -f bun.lock ] || [ -f bun.lockb ]; then echo "Bun — scripts do package.json; senão bun test · bunx tsc --noEmit · bunx biome check"
elif [ -f pnpm-lock.yaml ];     then echo "pnpm — scripts do package.json"
elif [ -f yarn.lock ];          then echo "yarn — scripts do package.json"
elif [ -f package-lock.json ];  then echo "npm — scripts do package.json"
elif [ -f package.json ];       then echo "JS/TS sem lockfile — confirme o PM com o usuário"
else echo "(nenhum lockfile na raiz — procure o gate no CLAUDE.md/README)"; fi

# Exit code primeiro, e só a linha `#N STATE URL` conta: o shim do mise escreve
# banner na stdout (#69) e pode escrevê-lo no stderr; stdout não vazia não é PR.
# O gh sai 1 tanto sem PR quanto com rede ou token quebrados: "nenhum" exige
# rc 1 e a mensagem própria.
if [ -n "$desvio" ]; then
  printf 'PR já aberto para esta branch: (indeterminado — %s; confirme antes de criar)\n' "$desvio"
  exit 0
fi
errf=$(mktemp) || { echo "PR já aberto para esta branch: (indeterminado — mktemp falhou; confirme antes de criar)"; exit 0; }
out=$(timeout 15 gh pr view --json number,url,state -q '"#\(.number) \(.state) \(.url)"' 2>"$errf"); rc=$?
# Do stderr sai só o banner; `mise ERROR …` fica porque é o motivo.
errs=$(strip_shim <"$errf"); rm -f "$errf"
pr=$(printf '%s\n' "$out" | grep -E '^#[0-9]+ [A-Z]+ https://' | tail -1)
if [ "$rc" -eq 0 ] && [ -n "$pr" ]; then
  printf 'PR já aberto para esta branch: %s\n' "$(printf '%s' "$pr" | redact)"
elif [ "$rc" -eq 1 ] && printf '%s\n' "$errs" | grep -q '^no pull requests found'; then
  echo "PR já aberto para esta branch: (nenhum)"
elif [ "$rc" -eq 0 ]; then
  echo "PR já aberto para esta branch: (indeterminado — gh saiu 0 sem #N STATE URL; confirme antes de criar)"
else
  # -a e LC_ALL=C: byte fora de UTF-8 faz o grep ver binário e apagar o motivo.
  printf 'PR já aberto para esta branch: (indeterminado — gh saiu %s: %s; confirme antes de criar)\n' \
    "$rc" "$(printf '%s\n' "${errs:-sem stderr}" | LC_ALL=C grep -a -m1 . | LC_ALL=C REDACT_MAXCOL=120 redact)"
fi
exit 0
