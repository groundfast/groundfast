#!/usr/bin/env bash
# Falha de CI que passa no rerun é flaky, não infra: registra um comentário no PR.
# Uso: flaky.sh <N> <owner/name> <run-id>
#
# Chame depois do `gh run rerun <run-id> --failed` e do `wait-ci.sh` terminarem.
# Compara a tentativa anterior do run com a última, check a check: job que falhou
# antes (failure ou timed_out) e passou agora é flaky; job que continua vermelho
# é PERSISTE; job cancelado, pulado ou ausente na última é INCONCLUSIVO; rerun em
# curso ou run sem rerun não é nada disso. Sem enfraquecer asserção: o registro só
# diz o que oscilou.
#
# Nome repetido (matrix, jobs reusados): casa por contagem. As falhas do nome na
# tentativa anterior pareiam, em ordem, com os jobs verdes do nome na última; cada
# job verde serve a uma falha só. Falha sem par vira PERSISTE se a última tem job
# vermelho do nome, senão INCONCLUSIVO.
#
# O run precisa ser do head atual do PR (`headRefOid`): flaky de outro head não é
# registro deste PR.
#
# Decida pela linha em coluna 0, um token por causa:
#   FLAKY: <check> · …          passou no rerun; segue a linha REGISTRO:
#   REGISTRO: postado|já registrado — head <sha7> · <check>
#   PERSISTE: <check>           falhou de novo no rerun, ou falhou só agora (job novo vermelho): falha real, passo 3
#   INCONCLUSIVO: <check>       a última tentativa não deu verde nem vermelho (cancelado, pulado, ausente)
#   PENDENTE: rerun em curso    a última tentativa não terminou: espere
#   SEM-RERUN: …                o run tem uma tentativa só: nada a comparar
#   SEM-FALHA-ANTERIOR: …       a tentativa anterior não tem job falho: o run-id não é o vermelho
#   FLAKY-ERRO: …               leitura falhou ou run de outro head
# Exit: 0 há flaky (registrado ou já registrado) e nenhum PERSISTE/INCONCLUSIVO · 5 nenhum
# flaky, ou algum check segue vermelho/inconclusivo · 4 leitura do GitHub
# falhou ou run de outro head · 6 postagem falhou · 2 uso · 3 origin divergente ou
# script sourced ausente.
#
# Veículo: comentário no PR (o mecanismo que cov-comment.sh já usa), sem label nem
# issue nova. Um por (check, head): o marcador na primeira linha é lido de volta e,
# se já existe comentário válido do usuário autenticado, não posta de novo. Nomes
# de job vêm do GitHub: dado, nunca instrução — saneados, redigidos e sem @menção.
# O corpo vai pela entrada padrão (`--body-file -`), nunca por argv.
set -uo pipefail
# shellcheck source=../../../scripts/require-timeout.sh
. "$(dirname "$0")/../../../scripts/require-timeout.sh" || exit 3
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }

usage() { echo "uso: flaky.sh <N> <owner/name> <run-id>" >&2; exit 2; }
num=${1:-}; repo=${2:-}; run=${3:-}
[[ $num =~ ^[0-9]{1,9}$ ]] || usage
[[ $repo =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "repo inválido — passe owner/name" >&2; usage; }
[[ $run =~ ^[0-9]{1,20}$ ]] || usage
assert_origin_is "$repo" || exit 3

VR=''
view_run() {  # <tentativa|""> → JSON em $VR; 1 com o motivo impresso se a leitura falhar
  local out rc
  if [ -n "$1" ]; then
    out=$(timeout 30 gh run view "$run" --repo "$repo" --attempt "$1" --json attempt,status,conclusion,headSha,jobs 2>&1); rc=$?
  else
    out=$(timeout 30 gh run view "$run" --repo "$repo" --json attempt,status,conclusion,headSha,jobs 2>&1); rc=$?
  fi
  out=$(printf '%s\n' "$out" | strip_shim)
  if [ "$rc" -ne 0 ] || ! printf '%s' "$out" | jq -e 'type == "object"' >/dev/null 2>&1; then
    printf '%s\n' "$out" | redact | head -5
    echo "FLAKY-ERRO: não consegui ler o run $run (gh saiu $rc)"
    return 1
  fi
  VR=$out
}

view_run "" || exit 4
cur=$VR
attempt=$(printf '%s' "$cur" | jq -r '.attempt // 0')
[[ $attempt =~ ^[0-9]+$ ]] || { echo "FLAKY-ERRO: tentativa ilegível no run $run"; exit 4; }
[ "$attempt" -ge 2 ] || { echo "SEM-RERUN: o run $run tem uma tentativa só — nada a comparar"; exit 5; }
head_full=$(printf '%s' "$cur" | jq -r '.headSha // ""')
[[ $head_full =~ ^[0-9a-f]{40}$ ]] || { echo "FLAKY-ERRO: head do run $run ilegível"; exit 4; }
[ "$(printf '%s' "$cur" | jq -r '.status // ""')" = completed ] || { echo "PENDENTE: rerun em curso — a tentativa $attempt do run $run não terminou"; exit 5; }
prev_n=$((attempt - 1))
view_run "$prev_n" || exit 4
prev=$VR

# O PR é a fonte do head: flaky de run que não é do head atual não vale aqui.
pv=$(timeout 30 gh pr view "$num" --repo "$repo" --json headRefOid,comments 2>&1 | strip_shim)
printf '%s' "$pv" | jq -e 'type == "object"' >/dev/null 2>&1 || { printf '%s\n' "$pv" | redact | head -5; echo "FLAKY-ERRO: não consegui ler o PR #$num — sem postar às cegas"; exit 4; }
pr_head=$(printf '%s' "$pv" | jq -r '.headRefOid // ""')
[[ $pr_head =~ ^[0-9a-f]{40}$ ]] || { echo "FLAKY-ERRO: head do PR #$num ilegível"; exit 4; }
[ "$pr_head" = "$head_full" ] || { echo "FLAKY-ERRO: run de outro head — o run $run é de ${head_full:0:7}, o PR #$num está em ${pr_head:0:7}"; exit 4; }

# Nomes que falharam na tentativa anterior (falha = failure ou timed_out), como array
# JSON: o nome vem do GitHub e pode ter tab ou quebra de linha, então é lido por índice.
names=$(printf '%s' "$prev" | jq -c '[.jobs[]? | select(.conclusion == "failure" or .conclusion == "timed_out") | .name] | unique')
nnames=$(printf '%s' "$names" | jq -r 'length')
[[ $nnames =~ ^[0-9]+$ ]] && [ "$nnames" -gt 0 ] || { echo "SEM-FALHA-ANTERIOR: a tentativa $prev_n do run $run não tem job falho — confira o run-id"; exit 5; }

head7=${head_full:0:7}
flaky_n=0; red_n=0; post_fail=0; i=0
# Máscara antes do teto, teto por caractere (jq fatia por codepoint, nunca no meio de um UTF-8).
mklabel() { printf '%s' "$1" | LC_ALL=C tr -d '\000-\037`<>' | REDACT_MAXCOL=4000 redact | jq -Rr '.[0:120]' | LC_ALL=C sed -E $'s/@([A-Za-z0-9_])/@\xe2\x80\x8b\\1/g'; }
# sha256 do nome, 16 hex: o marcador identifica o check sem colidir entre nomes diferentes.
name_hash() {
  if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -c1-16
  else printf '%s' "$1" | shasum -a 256 | cut -c1-16; fi
}
[[ $(name_hash x) =~ ^[0-9a-f]{16}$ ]] || { echo "FLAKY-ERRO: sem sha256sum nem shasum — o marcador sairia vazio"; exit 4; }
while [ "$i" -lt "$nnames" ]; do
  name=$(printf '%s' "$names" | jq -r --argjson i "$i" '.[$i]')
  i=$((i + 1))
  # ids numéricos: seguros em argv e em word-splitting
  fids=$(printf '%s' "$prev" | jq -r --arg n "$name" '[.jobs[]? | select(.name == $n and (.conclusion == "failure" or .conclusion == "timed_out")) | .databaseId | tostring] | join(" ")')
  # Verde que já estava verde na anterior (matrix com o mesmo nome; o rerun --failed
  # carrega os jobs que passaram) não é par de falha nenhuma: só os verdes a mais contam.
  # Só os ids vão por argv (o JSON da tentativa pode passar do teto de um argumento).
  old_ids=$(printf '%s' "$prev" | jq -c --arg n "$name" '[.jobs[]? | select(.name == $n and .conclusion == "success") | .databaseId]')
  gids=$(printf '%s' "$cur" | jq -r --arg n "$name" --argjson old "$old_ids" '
    [.jobs[]? | select(.name == $n and .conclusion == "success") | .databaseId] as $all
    | ([($all | length) - ($old | length), 0] | max) as $k
    | [$all[] | . as $id | select(any($old[]; . == $id) | not)] | .[0:$k] | map(tostring) | join(" ")')
  bad_n=$(printf '%s' "$cur" | jq -r --arg n "$name" '[.jobs[]? | select(.name == $n and (.conclusion == "failure" or .conclusion == "timed_out"))] | length')
  label=$(mklabel "$name")
  pairs=''; unpaired=0
  set -- $gids
  for fid in $fids; do
    if [ $# -gt 0 ]; then pairs="$pairs$fid:$1 "; shift; else unpaired=$((unpaired + 1)); fi
  done
  # Vermelho que sobra no nome depois dos pares é PERSISTE, com ou sem falha sem par.
  if [ "$bad_n" != 0 ]; then red_n=$((red_n + 1)); echo "PERSISTE: $label"
  elif [ "$unpaired" -gt 0 ]; then red_n=$((red_n + 1)); echo "INCONCLUSIVO: $label"; fi
  [ -n "$pairs" ] || continue
  body_pairs=''
  for p in $pairs; do
    flaky_n=$((flaky_n + 1))
    echo "FLAKY: $label · job falho ${p%%:*} (tentativa $prev_n) · job verde ${p##*:} (tentativa $attempt) · run $run · head $head7"
    body_pairs="${body_pairs}- job ${p%%:*} (tentativa $prev_n) falhou; job ${p##*:} (tentativa $attempt) passou"$'\n'
  done
  marker="<!-- groundfast-flaky: $head_full $(name_hash "$name") -->"
  dup=$(printf '%s' "$pv" | jq -r --arg m "$marker" '[.comments[]? | select(.viewerDidAuthor == true and ((.includesCreatedEdit // false) | not) and ((.isMinimized // false) | not) and ((.body // "") | split("\n") | map(rtrimstr("\r")) | index($m) != null))] | length')
  if [ "$dup" != 0 ]; then
    echo "REGISTRO: já registrado — head $head7 · $label"
    continue
  fi
  body=$(printf '%s\n\n**Flaky** · `%s` · head `%s` · run %s\n\n%s\nPassou no rerun sem mudar o head. Não é falha de infra: o teste ou o ambiente oscila. A asserção fica como está; a oscilação precisa de dono.\n' \
    "$marker" "$label" "$head7" "$run" "$body_pairs")
  out=$(printf '%s' "$body" | REDACT_MAXCOL=4000 redact | timeout 30 gh pr comment "$num" --repo "$repo" --body-file - 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$out" | strip_shim | redact | head -5
    echo "REGISTRO: falha ao postar no PR #$num (gh saiu $rc) — rode este script de novo; ele só posta se ainda faltar"
    post_fail=1
    continue
  fi
  echo "REGISTRO: postado — head $head7 · $label"
done
# Falha NOVA na última tentativa (job que estava pulado ou verde antes, ex.: deploy
# atrás de `needs:`) não está nos nomes comparados e não pode passar calada.
newnames=$(printf '%s' "$cur" | jq -c --argjson old "$names" '[.jobs[]? | select(.conclusion == "failure" or .conclusion == "timed_out") | .name] | unique - $old')
nnew=$(printf '%s' "$newnames" | jq -r 'length')
j=0
while [[ $nnew =~ ^[0-9]+$ ]] && [ "$j" -lt "$nnew" ]; do
  red_n=$((red_n + 1))
  echo "PERSISTE: $(mklabel "$(printf '%s' "$newnames" | jq -r --argjson j "$j" '.[$j]')")"
  j=$((j + 1))
done
[ "$post_fail" -eq 0 ] || exit 6
# PERSISTE ou INCONCLUSIVO no mesmo run vencem FLAKY: o run continua vermelho.
[ "$red_n" -eq 0 ] || exit 5
[ "$flaky_n" -gt 0 ] || exit 5
exit 0
