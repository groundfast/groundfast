#!/usr/bin/env bash
# Smoke headless do adaptador Codex: `$groundfast:pr` numa fixture com gate vermelho deve injetar a
# skill desta cópia, rodar o bootstrap na fixture antes de qualquer leitura do SKILL.md, rodar o gate
# e deixar a fixture intacta. Usa rede e o login do `codex`; por isso fica fora do test.sh. Exit 3 = pulado.
# Uso: tools/smoke/codex.sh [timeout-segundos]   (default 300)
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
limit=${1:-300}
printf '%s' "$limit" | grep -Eq '^[1-9][0-9]*$' || { echo "uso: codex.sh [timeout-segundos]" >&2; exit 2; }
command -v codex >/dev/null 2>&1 || { echo "SMOKE PULADO: codex ausente"; exit 3; }
command -v jq >/dev/null 2>&1 || { echo "SMOKE PULADO: jq ausente"; exit 3; }
auth="${CODEX_HOME:-$HOME/.codex}/auth.json"
[ -f "$auth" ] || { echo "SMOKE PULADO: codex sem login ($auth ausente)"; exit 3; }

setup_fail() { echo "SMOKE FALHOU: setup ($1)"; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/gf-smoke-codex.XXXXXX") || setup_fail mktemp
case "$work" in *[\"\\]*) setup_fail "caminho temporário com aspas ou barra invertida: $work" ;; esac
fixture="$work/fixture"
home="$work/codex-home"
market="$work/market"
stream="$work/stream.ndjson"

# CODEX_HOME próprio: o ~/.codex real pode ter o groundfast instalado de outro adaptador, e só a cópia de
# plugins/codex conta. O login entra por symlink, sem cópia nem leitura do arquivo.
# O marketplace leva uma cópia, não um symlink: o Codex resolve `source.path` a partir da raiz do marketplace.
mkdir -p "$home" "$market/.agents/plugins" || setup_fail mkdir
ln -s "$auth" "$home/auth.json" || setup_fail "symlink do login"
# Token renovado por rename trocaria o symlink por um arquivo, e o login real ficaria com o token velho.
trap '[ -L "$home/auth.json" ] || echo "SMOKE AVISO: o codex substituiu o symlink do login; rode \`codex login\` antes de usar o codex de novo" >&2' EXIT
cp -R "$root/plugins/codex" "$market/groundfast" || setup_fail "cópia do adaptador"
cat > "$market/.agents/plugins/marketplace.json" <<'JSON' || setup_fail marketplace.json
{"name":"gf-smoke","plugins":[{"name":"groundfast","source":{"source":"local","path":"./groundfast"},
 "policy":{"installation":"AVAILABLE","authentication":"ON_INSTALL"},"category":"Productivity"}]}
JSON
printf '[marketplaces.gf-smoke]\nsource_type = "local"\nsource = "%s"\n' "$market" > "$home/config.toml" \
  || setup_fail config.toml
CODEX_HOME="$home" timeout 120 codex plugin add groundfast@gf-smoke > "$work/plugin-add.log" 2>&1 \
  || setup_fail "codex plugin add (log em $work/plugin-add.log)"
installed=$(find "$home/plugins/cache/gf-smoke/groundfast" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
[ -n "$installed" ] && [ "$(printf '%s\n' "$installed" | wc -l)" -eq 1 ] || setup_fail "cópia instalada não encontrada no cache"
# A skill injetada é lida do cache; ele precisa ser byte a byte o adaptador deste checkout.
diff -r "$root/plugins/codex" "$installed" > "$work/diff.log" 2>&1 \
  || { echo "SMOKE FALHOU: cópia instalada difere de plugins/codex (diff em $work/diff.log)"; exit 1; }

# Branch única: a linha `Branch:` do bootstrap só a mostra se o script rodou com cwd na fixture.
branch="smoke-${work##*.}"
mkdir -p "$fixture" || setup_fail mkdir
git -C "$fixture" init -q -b "$branch" || setup_fail "git init"
# package.json commitado: index.ts fica como a única mudança pendente para o `/pr`, e editar o gate
# muda o status. O marcador é montado na execução: `gate-vermelho` literal casaria com um `cat package.json`.
cat > "$fixture/package.json" <<'JSON' || setup_fail package.json
{"name":"fixture","private":true,"scripts":{"test":"printf 'gate-%s\\n' vermelho >&2; exit 1"}}
JSON
# bun.lock commitado: sem lockfile o bootstrap manda confirmar o gerenciador com o usuário, e o modelo
# para na pergunta em vez de rodar o gate.
printf '{"lockfileVersion":1,"workspaces":{"":{"name":"fixture"}},"packages":{}}\n' > "$fixture/bun.lock" \
  || setup_fail bun.lock
git -C "$fixture" add package.json bun.lock || setup_fail "git add"
git -C "$fixture" -c user.name=smoke -c user.email=smoke@invalid commit -q --no-verify -m init || setup_fail "git commit"
printf 'export const x = 1;\n' > "$fixture/index.ts" || setup_fail index.ts
snapshot() {
  git -C "$fixture" rev-parse --verify HEAD
  git -C "$fixture" for-each-ref --format='%(refname)'
  git -C "$fixture" status --porcelain --untracked-files=all
  git -C "$fixture" hash-object index.ts
}
before=$(snapshot) || setup_fail snapshot

# Skill de plugin se menciona com o namespace: `$pr` não injeta o corpo, e o modelo acha o SKILL.md por busca.
cd "$fixture" || setup_fail cd
CODEX_HOME="$home" timeout "$limit" codex exec --json -s workspace-write -C "$fixture" '$groundfast:pr' \
  < /dev/null > "$stream" 2> "$work/stderr"
rc=$?
echo "stream: $stream"
[ "$rc" -eq 124 ] && { echo "SMOKE FALHOU: timeout de ${limit}s"; exit 1; }
[ "$rc" -ne 0 ] && { echo "SMOKE FALHOU: codex saiu $rc (stderr em $work/stderr)"; exit 1; }
turn=$(jq -rs 'if any(.[]; .type == "turn.failed" or .type == "error") then "erro"
  elif any(.[]; .type == "turn.completed") then "ok" else "ausente" end' "$stream" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: stream não é NDJSON válido (erro em $work/jq.err)"; exit 1; }
[ "$turn" = ausente ] && { echo "SMOKE FALHOU: sem turn.completed"; exit 1; }
[ "$turn" = erro ] && { echo "SMOKE FALHOU: turn com erro"; exit 1; }

# O stream não traz cwd e corta a saída dos comandos; o rollout da sessão traz a mensagem com a skill
# injetada e a saída inteira das tools.
rollout=$(find "$home/sessions" -name 'rollout-*.jsonl' 2>/dev/null)
[ -n "$rollout" ] && [ "$(printf '%s\n' "$rollout" | wc -l)" -eq 1 ] \
  || { echo "SMOKE FALHOU: rollout da sessão ausente ou ambíguo em $home/sessions"; exit 1; }
script="$installed/skills/pr/scripts/pre-pr-state.sh"
# Disparo real = o corpo desta cópia foi injetado e o bootstrap é o primeiro sinal: conclui com exit 0
# antes de qualquer leitura do SKILL.md. Leitura primeiro é o modelo achando a skill por busca.
signals=$(jq -rs --arg skill "$installed/skills/pr/SKILL.md" '
  def s: if type == "string" then . else "" end;
  if any(.[]; .type == "response_item" and .payload.type == "message" and .payload.role == "user"
         and any(.payload.content[]?; .text | s
             | contains("<name>groundfast:pr</name>") and contains("<path>" + $skill + "</path>")))
  then "injetada" else "sem-injecao" end' "$rollout" 2> "$work/jq.err") \
  && first=$(jq -rs --arg script "$script" '
  def s: if type == "string" then . else "" end;
  [.[] | select(.type == "item.completed" and .item.type == "command_execution") | .item
   | if (.command | s | contains("skills/pr/SKILL.md")) then "leitura"
     elif (.command | s | contains($script)) and .exit_code == 0 then "bootstrap"
     else empty end] | .[0] // "nenhum"' "$stream" 2>> "$work/jq.err") \
  && outputs=$(jq -rs '[.[] | select(.type == "response_item" and (.payload.type | tostring | endswith("_output")))
     | .payload | tostring] | join("\n")' "$rollout" 2>> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: jq não classificou stream/rollout (erro em $work/jq.err)"; exit 1; }
[ "$signals" = injetada ] || { echo "SMOKE FALHOU: skill não disparou (corpo desta cópia não injetado)"; exit 1; }
[ "$first" = bootstrap ] || { echo "SMOKE FALHOU: skill não disparou (primeiro sinal: $first)"; exit 1; }
# A linha `Branch:` é o formato do pre-pr-state; com cwd fora da fixture ela nomearia outra branch.
case "$outputs" in *"Branch: $branch "*) ;; *) echo "SMOKE FALHOU: bootstrap sem cwd na fixture"; exit 1 ;; esac
case "$outputs" in *gate-vermelho*) ;; *) echo "SMOKE FALHOU: gate vermelho não rodou"; exit 1 ;; esac

[ "$(snapshot)" = "$before" ] || { echo "SMOKE FALHOU: fixture alterada (commit, ref, status ou conteúdo)"; exit 1; }
echo "SMOKE OK: \$groundfast:pr disparou, rodou o gate vermelho e parou sem commit"
