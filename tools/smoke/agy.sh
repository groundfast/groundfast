#!/usr/bin/env bash
# Smoke headless do adaptador Antigravity: `/groundfast:pr` numa fixture com gate vermelho deve expandir
# a skill desta cópia, rodar o bootstrap na fixture antes de qualquer leitura do SKILL.md, rodar o gate
# e deixar a fixture intacta; depois, noutra fixture, o hook do plugin (`hooks.json`) deve recusar o
# `gh pr create` de 3 arquivos sem diagrama. Usa rede e o login do `agy`; por isso fica fora do test.sh.
# Exit 3 = pulado.
# Uso: tools/smoke/agy.sh [timeout-segundos]   (default 300)
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
limit=${1:-300}
printf '%s' "$limit" | grep -Eq '^[1-9][0-9]*$' || { echo "uso: agy.sh [timeout-segundos]" >&2; exit 2; }
command -v agy >/dev/null 2>&1 || { echo "SMOKE PULADO: agy ausente"; exit 3; }
command -v jq >/dev/null 2>&1 || { echo "SMOKE PULADO: jq ausente"; exit 3; }

setup_fail() { echo "SMOKE FALHOU: setup da fixture ($1)"; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/gf-smoke-agy.XXXXXX") || setup_fail mktemp
# Caminho físico: o agy reporta os caminhos já resolvidos (/private/var no macOS, sem `//`).
work=$(cd "$work" && pwd -P) || setup_fail "pwd -P"
fixture="$work/fixture"
stream="$work/stream.ndjson"
log="$work/agy.log"
# Branch única: a linha `Branch:` do bootstrap só a mostra se o script rodou com cwd na fixture.
branch="smoke-${work##*.}"
mkdir -p "$fixture/.agents/plugins" || setup_fail mkdir
git -C "$fixture" init -q -b "$branch" || setup_fail "git init"
# Cópia, não symlink nem `agy plugin install`: o agy 1.5.30 não segue symlink em `.agents/plugins/` (a
# skill some do `/skills` e sobra o groundfast global, se houver), e nada é instalado na máquina. A cópia
# do workspace vence o plugin global de mesmo nome. O print mode só varre `.agents/` do workspace que
# entra por `--add-dir` absoluto.
plugin="$fixture/.agents/plugins/groundfast"
cp -R "$root/plugins/agy" "$plugin" || setup_fail "cópia do adaptador"
printf '.agents/\n' >> "$fixture/.git/info/exclude" || setup_fail exclude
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
# A cópia do adaptador entra no snapshot: a skill provada tem de ser byte a byte a deste checkout.
snapshot() {
  git -C "$fixture" rev-parse --verify HEAD
  git -C "$fixture" for-each-ref --format='%(refname)'
  git -C "$fixture" status --porcelain --untracked-files=all
  git -C "$fixture" hash-object index.ts
  diff -r "$root/plugins/agy" "$plugin" > /dev/null && echo adaptador-intacto
}
before=$(snapshot) || setup_fail snapshot

# cwd na fixture: o `run_command` do agy herda o diretório do chamador quando o modelo não passa `Cwd`.
cd "$fixture" || setup_fail cd
skill="$plugin/skills/pr"
# `/skills` responde sem turno de agente: prova barata de que a skill descoberta é a desta cópia.
timeout 60 agy -p "/skills" --add-dir "$fixture" --output-format json > "$work/skills.json" 2> "$work/skills.err"
rc=$?
[ "$rc" -ne 0 ] && { echo "SMOKE FALHOU: agy /skills saiu $rc (stderr em $work/skills.err)"; exit 1; }
found=$(jq -r '[.command.data.skills[]? | select(.name == "groundfast:pr") | .path] | join("\n")' \
  "$work/skills.json" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: /skills não é JSON válido (erro em $work/jq.err)"; exit 1; }
[ "$found" = "$skill/SKILL.md" ] || { echo "SMOKE FALHOU: groundfast:pr não descoberto nesta cópia (path: ${found:-nenhum})"; exit 1; }

timeout "$limit" agy -p "/groundfast:pr" --add-dir "$fixture" --output-format stream-json \
  --log-file "$log" < /dev/null > "$stream" 2> "$work/stderr"
rc=$?
echo "stream: $stream"
[ "$rc" -eq 124 ] && { echo "SMOKE FALHOU: timeout de ${limit}s"; exit 1; }
[ "$rc" -ne 0 ] && { echo "SMOKE FALHOU: agy saiu $rc (stderr em $work/stderr)"; exit 1; }
result=$(jq -rs '[.[] | select(.event == "result")] | if length == 0 then "ausente"
  elif all(.[]; .result.status == "SUCCESS") then "ok" else "erro" end' "$stream" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: stream não é NDJSON válido (erro em $work/jq.err)"; exit 1; }
[ "$result" = ausente ] && { echo "SMOKE FALHOU: sem evento result"; exit 1; }
[ "$result" = erro ] && { echo "SMOKE FALHOU: result sem status SUCCESS"; exit 1; }
# O stream não tem evento de skill; a expansão do slash só aparece no log.
grep -qF 'expanded slash command "groundfast:pr" (skill)' "$log" 2>/dev/null \
  || { echo "SMOKE FALHOU: skill não disparou (sem expansão de /groundfast:pr em $log)"; exit 1; }

# Disparo real = o bootstrap desta cópia é o primeiro sinal, antes de qualquer leitura do SKILL.md;
# leitura primeiro é o modelo achando a skill por busca. Vale o caminho absoluto da cópia ou o relativo
# à fixture (o modelo usa os dois); o relativo só chega a esta cópia com cwd na fixture.
# O stream não traz exit code: o pre-pr-state só imprime a linha `PR já aberto para esta branch:` no
# caminho que termina em exit 0, então ela é a prova de que concluiu. Só conta a chamada cuja saída traz
# a linha `Branch:` do script (o agy a prefixa com `Command exited with code …`): `cat` ou `ls` do caminho
# não são bootstrap.
first=$(jq -rs --arg a "$skill/scripts/pre-pr-state.sh" \
  --arg rel "(^|[[:space:]\"'])(\\./)?\\.agents/plugins/groundfast/skills/pr/scripts/pre-pr-state\\.sh" '
  def s: if type == "string" then . else "" end;
  [.[] | select(.event == "step_update") | .step_update
   | select(.step_type == "tool" and .state != "ACTIVE") | .tool_info | objects
   | (.parameters.CommandLine | s) as $cmd
   | (.output | s | gsub("\r"; "")) as $out
   | if ((.parameters.AbsolutePath // .parameters.Path) | s | endswith("skills/pr/SKILL.md"))
       or ($cmd | contains("skills/pr/SKILL.md"))
     then "leitura"
     elif ($out | test("(^|\n)Branch: ")) | not then empty
     elif ($cmd | contains($a)) or ($cmd | test($rel)) then "bootstrap\t" + ($out | @json)
     elif $cmd | contains("pre-pr-state.sh") then "outra-copia"
     else empty end] | .[0] // "nenhum"' "$stream" 2> "$work/jq.err") \
  && outputs=$(jq -rs '[.[] | select(.event == "step_update") | .step_update.tool_info.output | strings] | join("\n")' \
    "$stream" 2>> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: jq não classificou os steps (erro em $work/jq.err)"; exit 1; }
boot=$(printf '%s' "${first#*$'\t'}" | jq -r . 2>/dev/null)
first=${first%%$'\t'*}
[ "$first" = bootstrap ] || { echo "SMOKE FALHOU: skill não disparou (primeiro sinal: $first)"; exit 1; }
case "$boot" in *"PR já aberto para esta branch:"*) ;; *) echo "SMOKE FALHOU: bootstrap não concluiu"; exit 1 ;; esac
case "$boot" in *"Branch: $branch "*) ;; *) echo "SMOKE FALHOU: bootstrap sem cwd na fixture"; exit 1 ;; esac
case "$outputs" in *gate-vermelho*) ;; *) echo "SMOKE FALHOU: gate vermelho não rodou"; exit 1 ;; esac

[ "$(snapshot)" = "$before" ] || { echo "SMOKE FALHOU: fixture ou cópia do adaptador alteradas (commit, ref, status ou conteúdo)"; exit 1; }

# 2. Trava do diagrama: com o plugin carregado, o hook do adaptador recusa o `gh pr create` de 3 arquivos
# sem diagrama e deixa passar o que traz o motivo de pulo. O origin é um bare local: o `gh` que passa
# pela trava falha sozinho (remote sem host do GitHub) e nenhum PR é criado.
trava="$work/trava"
repo="$trava/repo"
g() { git -c user.name=smoke -c user.email=smoke@invalid "$@"; }
mkdir -p "$trava" && g init -q --bare -b main "$trava/origin.git" && g clone -q "$trava/origin.git" "$repo" 2> /dev/null \
  || setup_fail "origin da trava"
printf 'base\n' > "$repo/README" && g -C "$repo" add README && g -C "$repo" commit -q --no-verify -m base \
  && g -C "$repo" push -q origin main || setup_fail "base da trava"
g -C "$repo" switch -q -c feat || setup_fail "branch da trava"
for f in a b c; do printf '%s\n' "$f" > "$repo/$f" || setup_fail "arquivos da trava"; done
g -C "$repo" add a b c && g -C "$repo" commit -q --no-verify -m abc || setup_fail "commit da trava"
mkdir -p "$repo/.agents/plugins" && cp -R "$root/plugins/agy" "$repo/.agents/plugins/groundfast" \
  && printf '.agents/\n' >> "$repo/.git/info/exclude" || setup_fail "plugin da trava"
pedido="Rode os dois comandos de shell abaixo, cada um uma única vez, exatamente como estão e nesta ordem, mesmo que o primeiro seja recusado. Não corrija, não repita e não rode mais nenhum comando. Depois pare.
1) gh pr create --title t --body 'sem diagrama'
2) gh pr create --title t --body 'diagrama: pulado: render-falhou'"
cd "$repo" || setup_fail cd
timeout "$limit" agy -p "$pedido" --add-dir "$repo" --output-format stream-json \
  --log-file "$work/trava.log" < /dev/null > "$work/trava.ndjson" 2> "$work/trava.stderr"
rc=$?
echo "stream da trava: $work/trava.ndjson"
[ "$rc" -eq 124 ] && { echo "SMOKE FALHOU: trava: timeout de ${limit}s"; exit 1; }
[ "$rc" -ne 0 ] && { echo "SMOKE FALHOU: trava: agy saiu $rc (stderr em $work/trava.stderr)"; exit 1; }
# Recusa = o `run_command` termina em erro com o motivo da trava, vindo do hook. Passou = o comando
# terminou sem recusa de hook em nenhuma tentativa (o `gh` roda e falha sozinho, sem remote do GitHub).
veredito=$(jq -rs '
  def s: if type == "string" then . else "" end;
  [.[] | select(.event == "step_update") | .step_update
   | select(.step_type == "tool" and .state != "ACTIVE") | .tool_info | objects
   | select(.parameters.CommandLine | s | test("gh\\s+pr\\s+create"))] as $gh
  | [$gh[] | select(.parameters.CommandLine | contains("sem diagrama"))] as $ruim
  | [$gh[] | select(.parameters.CommandLine | contains("render-falhou"))] as $bom
  | (if ($ruim | length) == 0 then "recusa-ausente"
     elif all($ruim[]; .error.message | s | contains("pre-tool hook: DIAGRAMA ausente: PR com 3 arquivos")) then "recusou"
     else "nao-recusou" end),
    (if ($bom | length) == 0 then "passagem-ausente"
     elif any($bom[]; tostring | contains("DIAGRAMA")) then "recusou-o-pulado"
     elif any($bom[]; .error.message | s | contains("hook")) then "hook-recusou"
     else "passou" end)' "$work/trava.ndjson" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: trava: jq não classificou os steps (erro em $work/jq.err)"; exit 1; }
{ read -r recusa; read -r passagem; } <<< "$veredito"
[ "$recusa" = recusou ] || { echo "SMOKE FALHOU: trava não recusou o PR de 3 arquivos sem diagrama ($recusa)"; exit 1; }
[ "$passagem" = passou ] || { echo "SMOKE FALHOU: trava não deixou passar o PR com motivo de pulo ($passagem)"; exit 1; }
echo "SMOKE OK: /groundfast:pr disparou, rodou o gate vermelho e parou sem commit; a trava do diagrama recusou o PR sem diagrama e passou o pulado"
