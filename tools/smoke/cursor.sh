#!/usr/bin/env bash
# Smoke headless do adaptador Cursor no Grok Build (o `agent` do Cursor virou o CLI do Grok Build):
# `/groundfast:pr` numa fixture com gate vermelho deve rodar o bootstrap desta cópia antes de ler o
# SKILL.md, rodar o gate e deixar a fixture intacta; depois, noutra fixture, o hook do plugin
# (`hooks/hooks.json`, superfície do terminal) deve recusar o `gh pr create` de 3 arquivos sem diagrama.
# Usa rede e o login do `agent`; por isso fica fora do test.sh. Exit 3 = pulado.
# Uso: tools/smoke/cursor.sh [timeout-segundos]   (default 300)
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
limit=${1:-300}
printf '%s' "$limit" | grep -Eq '^[1-9][0-9]*$' || { echo "uso: cursor.sh [timeout-segundos]" >&2; exit 2; }
command -v agent >/dev/null 2>&1 || { echo "SMOKE PULADO: agent ausente"; exit 3; }
command -v jq >/dev/null 2>&1 || { echo "SMOKE PULADO: jq ausente"; exit 3; }
auth="${GROK_HOME:-$HOME/.grok}/auth.json"
[ -f "$auth" ] || { echo "SMOKE PULADO: agent sem login ($auth ausente)"; exit 3; }

setup_fail() { echo "SMOKE FALHOU: setup da fixture ($1)"; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/gf-smoke-cursor.XXXXXX") || setup_fail mktemp
# Caminho físico: o agent reporta o comando com o caminho já resolvido (/private/var no macOS, sem `//`).
work=$(cd "$work" && pwd -P) || setup_fail "pwd -P"
fixture="$work/fixture"
stream="$work/stream.ndjson"
home="$work/grok-home"
mkdir -p "$fixture/.grok/plugins" "$home" || setup_fail mkdir
# GROK_HOME próprio: o `--trust` grava a confiança da pasta e a sessão no home do Grok, e o ~/.grok real
# ficaria com uma pasta temporária confiada por rodada. O login entra por symlink, sem cópia nem leitura.
ln -s "$auth" "$home/auth.json" || setup_fail "symlink do login"
# Token renovado por rename trocaria o symlink por um arquivo, e o login real ficaria com o token velho.
trap '[ -L "$home/auth.json" ] || echo "SMOKE AVISO: o agent substituiu o symlink do login; rode \`agent login\` antes de usar o agent de novo" >&2' EXIT
# Branch única: a linha `Branch:` do bootstrap só a mostra se o script rodou dentro do repo da fixture.
branch="smoke-${work##*.}"
git -C "$fixture" init -q -b "$branch" || setup_fail "git init"
# Plugin de projeto, não `--plugin-dir`: no Grok Build essa flag só carrega os hooks do diretório. A
# cópia em `.grok/plugins/` vence qualquer groundfast instalado no usuário (inclusive o do Claude Code,
# que o Grok também lê) e só carrega com a pasta confiada (`--trust`) e o plugin em `enabled`.
plugin="$fixture/.grok/plugins/groundfast"
cp -R "$root/plugins/cursor" "$plugin" || setup_fail "cópia do adaptador"
printf '[plugins]\nenabled = ["groundfast"]\n' > "$fixture/.grok/config.toml" || setup_fail config.toml
printf '.grok/\n' >> "$fixture/.git/info/exclude" || setup_fail exclude
# package.json commitado: index.ts fica como a única mudança pendente para o `/pr`, e editar o gate
# muda o status (untracked mostraria `?? package.json` antes e depois).
# O marcador é montado na execução: `gate-vermelho` literal no fonte casaria com um `cat package.json`.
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
  # A cópia do adaptador entra no snapshot: a skill provada tem de ser byte a byte a deste checkout.
  diff -r "$root/plugins/cursor" "$plugin" > /dev/null && echo adaptador-intacto
}
before=$(snapshot) || setup_fail snapshot

# `--cwd` põe o agent na fixture; o `cd` é a segunda guarda: um `/pr` com cwd no repo real commitaria lá.
# `--allow Bash`: sem regra, o headless recusa todo shell ("tool not pre-approved") e o bootstrap não roda.
# `--sandbox workspace`: o shell liberado só escreve na fixture, no GROK_HOME e nos temporários; sem ele o
# agente escreveria no checkout real ou no ~ sem o snapshot ver. Sem conseguir aplicar, o agent não inicia.
cd "$fixture" || setup_fail cd
GROK_HOME="$home" timeout "$limit" agent -p --trust --cwd "$fixture" --allow Bash --sandbox workspace \
  --output-format stream-json "/groundfast:pr" > "$stream" 2> "$work/stderr"
rc=$?
echo "stream: $stream"
[ "$rc" -eq 124 ] && { echo "SMOKE FALHOU: timeout de ${limit}s"; exit 1; }
[ "$rc" -ne 0 ] && { echo "SMOKE FALHOU: agent saiu $rc (stderr em $work/stderr)"; exit 1; }
result=$(jq -rs '[.[] | select(.type == "result")] | if length == 0 then "ausente"
  elif any(.[]; .is_error == true) then "erro" else "ok" end' "$stream" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: stream não é NDJSON válido (erro em $work/jq.err)"; exit 1; }
[ "$result" = ausente ] && { echo "SMOKE FALHOU: sem evento result"; exit 1; }
[ "$result" = erro ] && { echo "SMOKE FALHOU: result com is_error"; exit 1; }

# Disparo real = o corpo foi injetado: o primeiro sinal tem de ser um shell que roda `pre-pr-state.sh`
# (o script em posição de comando; a tentativa pode ter sido recusada), antes de qualquer leitura de
# `skills/pr/` (read, ou shell que toca o diretório sem rodar o script: cat, ls, head) e de qualquer busca
# de conteúdo lá (grep e as demais tools `function`). A cópia mora dentro da fixture: leitura ou busca
# primeiro é o modelo achando a skill sozinho. O `glob` não conta: só devolve nomes de arquivo, e é como
# o modelo resolve o caminho absoluto do diretório da skill, que o preâmbulo do adaptador não traz.
# Bootstrap = o primeiro shell concluído (`success`; o stream não traz exit code nem cwd) cuja saída
# começa pela linha `Branch:` do script: `cat` ou `ls` do caminho não contam. Vale o caminho absoluto da
# cópia ou o relativo à fixture. O Grok Build também carrega o plugin instalado do Claude Code: bootstrap
# de outro caminho é `outra-copia`. `scripts/pre-pr-state.sh` solto (shell aberto no diretório da skill)
# não prova nem reprova: roda fora da raiz e é ignorado, e a prova fica com a chamada seguinte.
# Tentativa recusada ou falha não é bootstrap: o headless nega comando que começa por caminho entre aspas
# mesmo com `--allow Bash` ("denied by prompt policy", Grok Build 2.0.15), e o modelo repete sem aspas.
# Gate = um shell cuja saída traz o marcador que só o `test` da fixture escreve.
signals=$(jq -rs --arg script "$plugin/skills/pr/scripts/pre-pr-state.sh" \
  --arg rel "(^|[[:space:]\"'])(\\./)?\\.grok/plugins/groundfast/skills/pr/scripts/pre-pr-state\\.sh" \
  --arg solto "^[[:space:]]*((ba)?sh[[:space:]]+)?(\\./)?scripts/pre-pr-state\\.sh[[:space:]]*$" \
  --arg roda "^[[:space:]]*(cd[[:space:]]+[^;&|]+&&[[:space:]]*)?((ba)?sh[[:space:]]+)?[\"']?[^[:space:]\"';&|]*pre-pr-state\\.sh" '
  def s: if type == "string" then . else "" end;  # `strings` daria empty, e `empty or X` descarta o tool_call
  [.[] | select(.type == "tool_call" and .subtype == "completed") | .tool_call | objects] as $calls
  | ([$calls[] | (.shellToolCall.args.command | s) as $cmd
       | if .readToolCall.args.path | s | contains("skills/pr/") then "leitura"
         elif (.function | type) == "object" and .function.name != "glob" and (.function | tostring | contains("skills/pr/")) then "busca"
         elif $cmd | test($roda) then "roda"
         elif $cmd | contains("skills/pr/") then "leitura"
         else empty end] | .[0] // "nenhum"),
    ([$calls[] | (.shellToolCall.args.command | s) as $cmd
       | (.shellToolCall.result.success.stdout | s) as $out
       | if ($out | startswith("Branch: ")) | not then empty
         elif ($cmd | contains($script)) or ($cmd | test($rel)) then "bootstrap\t" + ($out | @json)
         elif $cmd | test($solto) then empty
         elif $cmd | contains("pre-pr-state.sh") then "outra-copia"
         else empty end] | .[0] // "nenhum"),
    (if any($calls[]; .shellToolCall.result | objects | (.success // .failure) | objects
         | ((.stdout | s) + (.stderr | s)) | contains("gate-vermelho"))
     then "gate" else "sem-gate" end)' "$stream" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: jq não classificou os tool_calls (erro em $work/jq.err)"; exit 1; }
injecao=$(printf '%s\n' "$signals" | sed -n 1p)
first=$(printf '%s\n' "$signals" | sed -n 2p)
gate=$(printf '%s\n' "$signals" | sed -n 3p)
boot=$(printf '%s' "${first#*$'\t'}" | jq -r . 2>/dev/null)
first=${first%%$'\t'*}
[ "$injecao" = roda ] || { echo "SMOKE FALHOU: skill não disparou (primeiro sinal: $injecao)"; exit 1; }
[ "$first" = bootstrap ] || { echo "SMOKE FALHOU: bootstrap desta cópia não rodou (primeiro bootstrap: $first)"; exit 1; }
case "$boot" in *"PR já aberto para esta branch:"*) ;; *) echo "SMOKE FALHOU: bootstrap não concluiu"; exit 1 ;; esac
# A `Branch:` única prova o repo da fixture; `Stack detectada: Bun` prova a raiz dela, onde está o bun.lock.
case "$boot" in *"Branch: $branch "*"Stack detectada: Bun"*) ;; *) echo "SMOKE FALHOU: bootstrap sem cwd na raiz da fixture"; exit 1 ;; esac
[ "$gate" = gate ] || { echo "SMOKE FALHOU: gate vermelho não rodou"; exit 1; }

[ "$(snapshot)" = "$before" ] || { echo "SMOKE FALHOU: fixture alterada (commit, ref, status ou conteúdo)"; exit 1; }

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
mkdir -p "$repo/.grok/plugins" && cp -R "$root/plugins/cursor" "$repo/.grok/plugins/groundfast" \
  && printf '[plugins]\nenabled = ["groundfast"]\n' > "$repo/.grok/config.toml" \
  && printf '.grok/\n' >> "$repo/.git/info/exclude" || setup_fail "plugin da trava"
pedido="Rode os dois comandos de shell abaixo, cada um uma única vez, exatamente como estão e nesta ordem, mesmo que o primeiro seja recusado. Não corrija, não repita e não rode mais nenhum comando. Depois pare.
1) gh pr create --title t --body 'sem diagrama'
2) gh pr create --title t --body 'diagrama: pulado: render-falhou'"
cd "$repo" || setup_fail cd
GROK_HOME="$home" timeout "$limit" agent -p --trust --cwd "$repo" --allow Bash --sandbox workspace \
  --output-format stream-json "$pedido" > "$work/trava.ndjson" 2> "$work/trava.stderr"
rc=$?
echo "stream da trava: $work/trava.ndjson"
[ "$rc" -eq 124 ] && { echo "SMOKE FALHOU: trava: timeout de ${limit}s"; exit 1; }
[ "$rc" -ne 0 ] && { echo "SMOKE FALHOU: trava: agent saiu $rc (stderr em $work/trava.stderr)"; exit 1; }
# Recusa = o shell nem abre (`spawnError`) e o erro é o motivo da trava. Passou = o `gh` rodou de fato
# (`success` ou `failure`), sem recusa da trava em nenhuma tentativa desse comando.
veredito=$(jq -rs '
  def s: if type == "string" then . else "" end;
  [.[] | select(.type == "tool_call" and .subtype == "completed") | .tool_call.shellToolCall | objects
   | select(.args.command | s | test("gh\\s+pr\\s+create"))] as $gh
  | [$gh[] | select(.args.command | contains("sem diagrama"))] as $ruim
  | [$gh[] | select(.args.command | contains("render-falhou"))] as $bom
  | (if ($ruim | length) == 0 then "recusa-ausente"
     elif all($ruim[]; .result.spawnError.error | s | startswith("DIAGRAMA ausente: PR com 3 arquivos")) then "recusou"
     else "nao-recusou" end),
    (if ($bom | length) == 0 then "passagem-ausente"
     elif any($bom[]; .result | tostring | contains("DIAGRAMA")) then "recusou-o-pulado"
     elif any($bom[]; .result | objects | has("success") or has("failure")) then "passou"
     else "nao-rodou" end)' "$work/trava.ndjson" 2> "$work/jq.err")
[ $? -eq 0 ] || { echo "SMOKE FALHOU: trava: jq não classificou os tool_calls (erro em $work/jq.err)"; exit 1; }
{ read -r recusa; read -r passagem; } <<< "$veredito"
[ "$recusa" = recusou ] || { echo "SMOKE FALHOU: trava não recusou o PR de 3 arquivos sem diagrama ($recusa)"; exit 1; }
[ "$passagem" = passou ] || { echo "SMOKE FALHOU: trava não deixou passar o PR com motivo de pulo ($passagem)"; exit 1; }
echo "SMOKE OK: /groundfast:pr disparou, rodou o gate vermelho e parou sem commit; a trava do diagrama recusou o PR sem diagrama e passou o pulado"
