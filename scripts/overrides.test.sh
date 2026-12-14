#!/usr/bin/env bash
# Paridade e higiene dos overrides do Claude (`plugins/claude/overrides/*.yaml`).
#
# O que este teste protege:
# 1. Todo script `scripts/<x>.sh` ou `../../scripts/<x>.sh` existente e citado em
#    `skills/<skill>/SKILL.md` ou `skills/<skill>/references/*.md` (e todo
#    `GROUNDFAST_WAIT_BG=1 scripts/<x>.sh`) precisa constar em `allowed-tools`.
# 2. Nenhum override permite regras amplas/perigosas:
#    - `Bash(<binário>:*)` sem subcomando (exceto allowlist explícita `{mktemp, printf}` e `${CLAUDE_SKILL_DIR}/...`)
#    - `npm/pnpm/yarn run:*`, `git add:*` sem `--`, `Monitor` nu / `Monitor(*)`
#    - `Bash(bash <caminho-relativo>)` fora de `${CLAUDE_SKILL_DIR}`
#    - `tools/release.sh`, `gh release`, `(npm|bun|pnpm|yarn) publish`, `gh api`,
#      `GROUNDFAST_CODERABBIT`, `Bash(sleep:*)`, `--no-verify`
# 3. Guardas negativos por skill (ex.: ask-groundfast read-only; babysit/drain/pipeline/pr sem
#    `gh pr merge`/`Skill`; tidy sem `git stash drop`/`git branch --merged`; wrap sem `git push`;
#    ship sem comandos de deploy/publish).
set -euo pipefail

root=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}

check_overrides() {
  local base=$1 fail=0 checked=0 override skill skill_md md_files ref bg_ref script_rel pat bin
  for override in "$base"/plugins/claude/overrides/*.yaml; do
    [ -f "$override" ] || continue
    skill=$(basename "$override" .yaml)
    skill_md="$base/skills/$skill/SKILL.md"
    if [ ! -f "$skill_md" ]; then
      echo "FAIL: ${override#"$base/"} não tem skills/$skill/SKILL.md correspondente" >&2
      fail=1
      continue
    fi
    checked=$((checked + 1))

    md_files=("$skill_md")
    if [ -d "$base/skills/$skill/references" ]; then
      while IFS= read -r rf; do
        [ -n "$rf" ] && md_files+=("$rf")
      done < <(find "$base/skills/$skill/references" -type f -name '*.md' | sort)
    fi

    # 1. Scripts da skill e compartilhados existentes e citados em SKILL.md / references/*.md.
    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      if [ ! -f "$base/skills/$skill/$ref" ]; then
        continue
      fi
      pat="Bash(\${CLAUDE_SKILL_DIR}/${ref}:*)"
      if ! grep -Fq -- "$pat" "$override"; then
        echo "FAIL: plugins/claude/overrides/${skill}.yaml não autoriza ${pat} (citado em skills/${skill}/)" >&2
        fail=1
      fi
    done < <(grep -hoE '(\.\./\.\./)?scripts/[A-Za-z0-9._-]+\.sh' "${md_files[@]}" 2>/dev/null | sort -u)

    # 1b. Script de bootstrap declarado no frontmatter (`metadata.bootstrap`) precisa constar no override.
    boot=$(awk '
      NR == 1 && /^---[[:space:]]*$/ { in_fm = 1; next }
      in_fm && /^---[[:space:]]*$/ { exit }
      in_fm && /^[[:space:]]+bootstrap:[[:space:]]*/ { sub(/^[[:space:]]+bootstrap:[[:space:]]*/, ""); gsub(/["'\''[:space:]]/, ""); print; exit }
    ' "$skill_md")
    if [ -n "$boot" ] && [ -f "$base/skills/$skill/scripts/$boot" ]; then
      pat="Bash(\${CLAUDE_SKILL_DIR}/scripts/${boot}:*)"
      if ! grep -Fq -- "$pat" "$override"; then
        echo "FAIL: plugins/claude/overrides/${skill}.yaml não autoriza bootstrap ${pat}" >&2
        fail=1
      fi
    fi

    # 2. Invocações com prefixo GROUNDFAST_WAIT_BG=1 exigem entrada específica no Bash(...) do Claude.
    while IFS= read -r bg_ref; do
      [ -n "$bg_ref" ] || continue
      script_rel=${bg_ref#GROUNDFAST_WAIT_BG=1 }
      pat="Bash(GROUNDFAST_WAIT_BG=1 \${CLAUDE_SKILL_DIR}/${script_rel}:*)"
      if ! grep -Fq -- "$pat" "$override"; then
        echo "FAIL: plugins/claude/overrides/${skill}.yaml não autoriza ${pat} (citado em skills/${skill}/)" >&2
        fail=1
      fi
    done < <(grep -hoE 'GROUNDFAST_WAIT_BG=1 scripts/[A-Za-z0-9._-]+\.sh' "${md_files[@]}" 2>/dev/null | sort -u)

    # 3. Regras amplas/inseguras globais.
    if grep -qE 'Bash\((npm|pnpm|yarn) run:\*\)' "$override"; then
      echo "FAIL: plugins/claude/overrides/${skill}.yaml usa Bash(npm|pnpm|yarn run:*) amplo demais" >&2
      fail=1
    fi
    if grep -Fq 'Bash(git add:*)' "$override"; then
      echo "FAIL: plugins/claude/overrides/${skill}.yaml usa Bash(git add:*) sem --" >&2
      fail=1
    fi
    if grep -qE '(^|[:,[:space:]])Monitor(\(\*\))?([,[:space:]]|$)' "$override"; then
      echo "FAIL: plugins/claude/overrides/${skill}.yaml autoriza Monitor nu/amplo (equivale a Bash(*))" >&2
      fail=1
    fi
    if grep -qE '(^|[:,[:space:]])Bash(\(\*\))?([,[:space:]]|$)' "$override"; then
      echo "FAIL: plugins/claude/overrides/${skill}.yaml autoriza Bash nu/amplo (Bash(*))" >&2
      fail=1
    fi
    if grep -qE 'Bash\(bash[[:space:]]+[^$]' "$override"; then
      echo "FAIL: plugins/claude/overrides/${skill}.yaml autoriza Bash(bash <caminho-relativo>) fora de \${CLAUDE_SKILL_DIR}" >&2
      fail=1
    fi
    # Wildcard por binário único (ex.: Bash(cargo:*), Bash(git:*)), fora de ${CLAUDE_SKILL_DIR} e {mktemp, printf}.
    while IFS= read -r bin; do
      [ -n "$bin" ] || continue
      case "$bin" in
        mktemp|printf) ;;
        *)
          echo "FAIL: plugins/claude/overrides/${skill}.yaml usa wildcard de binário único Bash(${bin}:*)" >&2
          fail=1
          ;;
      esac
    done < <(grep -oE 'Bash\([A-Za-z0-9._-]+:\*\)' "$override" | sed -E 's/^Bash\(([^:]+):\*\)$/\1/' | sort -u)

    if grep -qE 'tools/release\.sh|gh release|(npm|bun|pnpm|yarn)[[:space:]]+publish|gh api|GROUNDFAST_CODERABBIT|Bash\(sleep[:)]|--no-verify' "$override"; then
      echo "FAIL: plugins/claude/overrides/${skill}.yaml pré-aprova comando proibido (release/publish/gh api/sleep/--no-verify/GROUNDFAST_CODERABBIT)" >&2
      fail=1
    fi

    # 4. Guardas negativos por skill.
    case "$skill" in
      ask-groundfast)
        if grep -qE '(^|[:,[:space:]])(Skill|Bash|Edit|Write|Agent)([,[:space:](]|$)' "$override"; then
          echo "FAIL: ask-groundfast.yaml deve ser somente leitura (sem Skill/Bash/Edit/Write/Agent)" >&2
          fail=1
        fi ;;
      babysit|drain|pipeline|pr)
        if grep -qE 'gh pr merge|(^|[:,[:space:]])Skill([,[:space:](]|$)' "$override"; then
          echo "FAIL: ${skill}.yaml não pode pré-aprovar gh pr merge nem Skill" >&2
          fail=1
        fi ;;
      tidy)
        if grep -qE 'git stash drop|git branch --merged' "$override"; then
          echo "FAIL: tidy.yaml não pode pré-aprovar git stash drop nem git branch --merged" >&2
          fail=1
        fi ;;
      wrap)
        if grep -qE 'git push' "$override"; then
          echo "FAIL: wrap.yaml não pode pré-aprovar git push" >&2
          fail=1
        fi ;;
      ship)
        if grep -qE 'wrangler|railway|ssh|release\.sh|publish' "$override"; then
          echo "FAIL: ship.yaml não pode pré-aprovar comando de deploy/publish" >&2
          fail=1
        fi ;;
    esac
  done

  if [ "$checked" -eq 0 ]; then
    echo "FAIL: nenhum override encontrado em plugins/claude/overrides/*.yaml" >&2
    return 1
  fi
  return "$fail"
}

check_generated_quoted() {
  local base=$1 fail=0 md line rule inner prefix path quoted
  for md in "$base"/plugins/claude/skills/*/SKILL.md; do
    [ -f "$md" ] || continue
    line=$(awk '
      NR == 1 && /^---[[:space:]]*$/ { in_fm = 1; next }
      in_fm && /^---[[:space:]]*$/ { exit }
      in_fm && /^allowed-tools:/ { print; exit }
    ' "$md")
    [ -n "$line" ] || continue
    while IFS= read -r rule; do
      [ -n "$rule" ] || continue
      inner=${rule#Bash(}
      inner=${inner%:*}
      prefix=${inner%%\$\{CLAUDE_SKILL_DIR\}/*}
      path=${inner#"$prefix"}
      quoted="Bash(${prefix}\"${path}\":*)"
      if ! grep -Fq -- "$quoted" <<<"$line"; then
        echo "FAIL: ${md#"$base/"} falta variante entre aspas ${quoted}" >&2
        fail=1
      fi
    done < <(grep -oE 'Bash\(([A-Z0-9_]+=[A-Za-z0-9._-]+[[:space:]]+)?\$\{CLAUDE_SKILL_DIR\}/[^":)]+:\*\)' <<<"$line" || true)
  done
  return "$fail"
}

# 0. Auto-teste (só quando rodado no repo padrão, sem argumento customizado).
if [ $# -eq 0 ]; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/bad/skills/pr/scripts" "$tmp/bad/skills/pr/references" "$tmp/bad/plugins/claude/overrides" "$tmp/bad/plugins/claude/skills/pr"
  : >"$tmp/bad/skills/pr/scripts/a.sh"
  : >"$tmp/bad/skills/pr/scripts/boot.sh"
  printf 'rode scripts/a.sh\n' >"$tmp/bad/skills/pr/references/r.md"
  printf -- '---\nname: pr\nmetadata:\n  bootstrap: boot.sh\n---\n# pr\n' >"$tmp/bad/skills/pr/SKILL.md"
  printf 'allowed-tools: Read, Skill, Bash(*), Bash(cargo:*), Bash(gh api:*), Bash(gh pr merge:*)\n' \
    >"$tmp/bad/plugins/claude/overrides/pr.yaml"
  printf -- '---\nname: pr\nallowed-tools: Read, Bash(${CLAUDE_SKILL_DIR}/scripts/a.sh:*)\n---\n# pr\n' \
    >"$tmp/bad/plugins/claude/skills/pr/SKILL.md"
  got=$(check_overrides "$tmp/bad" 2>&1 || true)
  for needle in 'não autoriza' 'não autoriza bootstrap' 'Bash nu/amplo' 'wildcard de binário único Bash(cargo:*)' 'comando proibido' 'gh pr merge nem Skill'; do
    grep -Fq -- "$needle" <<<"$got" \
      || { echo "FAIL: auto-teste overrides — faltou '$needle'" >&2; printf '%s\n' "$got" >&2; exit 1; }
  done
  qgot=$(check_generated_quoted "$tmp/bad" 2>&1 || true)
  grep -Fq 'falta variante entre aspas Bash("${CLAUDE_SKILL_DIR}/scripts/a.sh":*)' <<<"$qgot" \
    || { echo "FAIL: auto-teste variantes citadas não falhou" >&2; printf '%s\n' "$qgot" >&2; exit 1; }
fi

for req in ask-groundfast babysit blueprint drain pipeline pr scaffolding-services ship tidy wrap; do
  if [ ! -f "$root/plugins/claude/overrides/${req}.yaml" ]; then
    echo "FAIL: override obrigatório ausente: plugins/claude/overrides/${req}.yaml" >&2
    exit 1
  fi
done

check_overrides "$root"
check_generated_quoted "$root"
n=$(find "$root/plugins/claude/overrides" -maxdepth 1 -type f -name '*.yaml' | wc -l | tr -d ' ')
echo "PASS: overrides Claude — paridade, bootstrap, variantes citadas e higiene ($n skills)"
