#!/usr/bin/env bash
# Espera orçada pelo CodeRabbit no head.
# Uso: wait-review.sh [--ping] <número> <owner/name> [segundos]
#
# Sem GROUNDFAST_WAIT_BG=1 recusa (exit 2): no Pi a espera é bg_run, não Bash
# no turno. --ping dispara @coderabbitai review se o head ainda está ausente
# (babysit e drain usam --ping); sem --ping, ausente é VEREDITO imediato.
# "Review rate limited" (classe rate_limited) NÃO cobre o head: com --ping o
# pedido é repetido quando a janela reabre — a que o bot anunciou, ou 60 min
# estimados quando a recusa vem sem janela. Sem --ping é VEREDITO imediato.
# Com --ping, rate limited também é VEREDITO na rodada em que esperar não muda
# nada (#172): head já com cobertura interna (`coberto pela casa`, a régua do
# critério 2 do pr-goal) ou janela que só reabre depois do orçamento.
# "Review skipped" (classe skipped) também NÃO cobre o head, e não tem janela:
# o bot pulou este head (PR de bot sem vaga de review, #166) e recusa o pedido.
# VEREDITO imediato, com ou sem --ping — um ping só sujaria o PR.
set -uo pipefail
# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/strip-shim.sh
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/origin-guard.sh
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cr-status.sh
. "$(dirname "$0")/../../../scripts/cr-status.sh" || { echo "cr-status.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cr-comment.sh
. "$(dirname "$0")/../../../scripts/cr-comment.sh" || { echo "cr-comment.sh ausente — abortando" >&2; exit 3; }
# shellcheck source=../../../scripts/cov-marker.sh
. "$(dirname "$0")/../../../scripts/cov-marker.sh" || { echo "cov-marker.sh ausente — abortando" >&2; exit 3; }

ping=0
rest=()
for a in "$@"; do
  if [ "$a" = "--ping" ]; then ping=1; else rest+=("$a"); fi
done
num=${rest[0]:-}; repo=${rest[1]:-}; budget=${rest[2]:-900}
printf '%s' "$num"   | grep -Eq '^[0-9]+$' || { echo "uso: wait-review.sh [--ping] <número> <owner/name> [segundos]" >&2; exit 2; }
printf '%s' "$repo"  | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' || { echo "repo inválido" >&2; exit 2; }
# A string inteira, não linha a linha como o grep: o orçamento entra em $(( )),
# que expande `a[$(cmd)]` de uma linha extra. Lista explícita: em en_US.UTF-8
# `[0-9]` casa `²`. E `10#`: `08` é decimal, não octal inválido.
[[ $budget =~ ^[0123456789]+$ ]] || { echo "orçamento inválido" >&2; exit 2; }
budget=$((10#$budget))
# CodeRabbit pausado (references/pr-goal.md §Pausa): sem espera e sem ping —
# não há bot a esperar, e um `@coderabbitai review` só sujaria o PR.
if cr_paused; then
  echo "VEREDITO: pausado — CodeRabbit desligado (GROUNDFAST_CODERABBIT não é on); nada a esperar nem a pingar, o critério 2 é N-A"
  exit 0
fi
[ "${GROUNDFAST_WAIT_BG:-}" = "1" ] || {
  echo "espera longa: defina GROUNDFAST_WAIT_BG=1 (no Pi, via bg_run)" >&2
  exit 2
}
owner=${repo%%/*}; name=${repo##*/}
gh_thread="$(dirname "$0")/gh-thread.sh"
# --ping escreve no PR via gh-thread, que exige origin = repositório do PR.
# Conferir aqui evita 900 s de espera para descobrir isso a cada 5 min.
[ "$ping" -eq 1 ] && { assert_origin_is "$repo" || exit 3; }

# Um ping por head aceito: se já existe `@coderabbitai review` posterior ao
# commit mais recente e o bot não o recusou, não posta outro — comentário de
# PR é público e permanente.
fired=0
# `log` guarda a classe a cada rodada (sai em tail -20); `events` guarda
# ping, recusa e falha de leitura, e sai inteiro — é o que o leitor precisa.
log=""; events=""
event() { events=$(printf '%s\n%s' "$events" "$1"); }
# Ping que falhou (gh-thread exit 4, timeout ou outro) segura o próximo por
# 5 min em vez de martelar a API a cada rodada. Exit 2/3 (argumento ou origin
# errado) é permanente: ping_dead entra no VEREDITO.
ping_hold=0; ping_dead=""
# Recusa do bot (cr-comment.sh: ack=refused) traz a janela lida ou 60 min
# estimados. Retorna 1 e não mexe em rl_until quando a leitura do PR ou o jq
# falhou: sem evidência, a janela anterior continua valendo.
rl_at=""; rl_until=0; rl_guess=0; last_ping=""
parse_rl_from_comments() {
  local rl_epoch created body crow
  printf '%s' "$pv" | jq -e '.comments | type == "array"' >/dev/null 2>&1 || return 1
  last_ping=$(printf '%s' "$pv" | jq -r '[.comments[]? | select((.body // "") | test("^@coderabbitai (full )?review")) | .createdAt] | max // ""' 2>/dev/null) || return 1
  rl_at=""; rl_until=0; rl_guess=0
  while IFS= read -r crow; do
    created=$(printf '%s' "$crow" | jq -r '.createdAt // empty') || return 1
    body=$(printf '%s' "$crow" | jq -r '.body // empty') || return 1
    cr_comment_classify "$body"
    [ "$CR_ACK" = refused ] || continue
    rl_at=$created
    rl_epoch=$(jq -rn --arg t "$created" '$t | fromdateiso8601') || return 1
    rl_guess=0; [ "${CR_WINDOW_SRC:-estimada}" = estimada ] && rl_guess=1
    rl_until=$((rl_epoch + ${CR_WINDOW_MIN:-60} * 60))
    break
  done < <(printf '%s' "$pv" | jq -c '[.comments[]? | select((.author.login // "") | test("coderabbit"; "i"))] | sort_by(.createdAt) | reverse | .[]' 2>/dev/null)
  return 0
}
# ISO-8601 de agora menos 60 s, sem `date -d` (GNU-only; o pacote Pi roda em macOS).
iso_now_minus_60() { jq -rn --argjson t "$(( $(date -u +%s) - 60 ))" '$t | todateiso8601'; }
# Resultado de um ping via gh-thread: 0 aceito, 6/7 postado sem ack (o pedido
# existe, então conta como disparado), 5 recusado (janela nova, e o próximo
# ping espera por ela), 2/3 permanente, outro = falhou (5 min de espera).
apply_ping_result() {
  local prc="$1" out="$2" n
  case "$prc" in
    0|6|7)
      fired=1; ping_at=$(iso_now_minus_60)
      [ "$prc" -ne 0 ] && event "ping postado sem ack (gh-thread saiu $prc) — aceite não confirmado" ;;
    5)
      n=$(printf '%s' "$out" | grep -oE '~[0-9]+ min' | grep -oE '[0-9]+' | head -1)
      rl_guess=0; { [ -z "$n" ] || printf '%s' "$out" | grep -q 'estimando'; } && rl_guess=1
      rl_until=$(( $(date +%s) + ${n:-60} * 60 )); ping_hold=$rl_until ;;
    2|3)
      ping_dead="gh-thread saiu $prc: $(printf '%s' "$out" | head -1 | cut -c1-120)"
      ping_hold=$((end + 1)); event "ping impossível — $ping_dead" ;;
    *)
      ping_hold=$(( $(date +%s) + 300 ))
      event "ping falhou (gh-thread saiu $prc) — sem pedido postado; nova tentativa em 5 min" ;;
  esac
}
# Pinga se ainda não há pedido aceito, a janela do bot reabriu e não há
# espera em curso. gh-thread com timeout: sem ele o loop passaria do orçamento.
try_ping() {
  local now left ping_out prc
  now=$(date +%s)
  [ "$fired" -eq 0 ] && [ "$now" -ge "$rl_until" ] && [ "$now" -ge "$ping_hold" ] || return 0
  if [ ! -f "$gh_thread" ]; then
    ping_dead="gh-thread.sh ausente em $gh_thread"; ping_hold=$((end + 1)); event "ping impossível — $ping_dead"; return 0
  fi
  left=$(( end - now )); [ "$left" -lt 30 ] && left=30
  ping_out=$(timeout $(( left < 200 ? left : 200 )) "$gh_thread" cr "$repo" "$num" review 2>&1); prc=$?
  ping_out=$(printf '%s\n' "$ping_out" | strip_shim | redact)
  event "ping (gh-thread saiu $prc): $ping_out"
  apply_ping_result "$prc" "$ping_out"
}
pv=$(timeout 20 gh pr view "$num" --repo "$repo" --json commits,comments 2>/dev/null | strip_shim)
# Head force-pushado pode ter committedDate anterior ao ping: vale o maior
# entre committedDate e o último force-push.
fpush=$(timeout 20 gh api graphql -f query='query($owner:String!,$name:String!,$num:Int!){repository(owner:$owner,name:$name){pullRequest(number:$num){timelineItems(last:1,itemTypes:[HEAD_REF_FORCE_PUSHED_EVENT]){nodes{... on HeadRefForcePushedEvent{createdAt}}}}}}' -F owner="$owner" -F name="$name" -F num="$num" --jq '.data.repository.pullRequest.timelineItems.nodes[0].createdAt // ""' 2>/dev/null | strip_shim)
head_date=$(printf '%s' "$pv" | jq -r --arg f "$fpush" '[(.commits[-1].committedDate // ""), $f] | max' 2>/dev/null)
parse_rl_from_comments || event "leitura dos comentários falhou no início — sem saber se já houve ping"
# Ping posterior ao head e sem recusa depois dele (rl_at vazio = nenhuma recusa).
if [ -n "$last_ping" ] && [ -n "$head_date" ] && [ "$last_ping" \> "$head_date" ] \
   && { [ -z "$rl_at" ] || ! [ "$rl_at" \> "$last_ping" ]; }; then
  fired=1
  ping_at=$last_ping
fi
start=$(date +%s)
end=$((start + budget))
[ "$fired" -eq 1 ] && event "ping já postado após o head ($last_ping) — sem novo comentário"
while :; do
  cr_status "$owner" "$name" "$num" "$repo"
  log=$(printf '%s\n%s %s' "$log" "$CR_CLASS" "$CR_DETAIL")
  case "$CR_CLASS" in
    success)
      veredito="VEREDITO: cobre o head — o CodeRabbit está no rollup do head"
      break
      ;;
    attention)
      veredito="VEREDITO: atenção — status ${CR_DETAIL} no head; leia o comentário do bot"
      break
      ;;
    skipped)
      veredito="VEREDITO: review skipped — o bot pulou a review deste head e não vai revisá-lo; cubra pela casa (coverage.md, gatilho 3)"
      break
      ;;
    rate_limited)
      if [ "$ping" -eq 0 ]; then
        veredito="VEREDITO: rate limited — o bot não revisou o head (sem --ping, ninguém repete o pedido)"
        break
      fi
      # Recusa posterior ao ping derruba o `fired` (gh-thread pode ter saído
      # 6, postado sem ack). Leitura falha mantém a janela anterior.
      pv=$(timeout 20 gh pr view "$num" --repo "$repo" --json comments,headRefOid 2>/dev/null | strip_shim)
      if parse_rl_from_comments; then
        if [ "$fired" -eq 1 ] && [ -n "$rl_at" ] && [ -n "${ping_at:-}" ] && [ "$rl_at" \> "$ping_at" ]; then
          fired=0; event "recusa do bot em $rl_at, posterior ao ping — pedido caiu"
        fi
      else
        event "leitura dos comentários falhou — mantendo a janela anterior"
      fi
      # Head atual já coberto pela casa (sha de 40 do mesmo pv; leitura falha
      # não é cobertura): esperar e pingar não mudam o desfecho — sai antes do
      # try_ping, que postaria um pedido público e esperaria o ack do bot.
      head_oid=$(printf '%s' "$pv" | jq -r '.headRefOid // ""' 2>/dev/null)
      if [[ $head_oid =~ ^[0-9a-f]{40}$ ]] && [ "$(cov_status "$pv" "$head_oid")" = ok ]; then
        veredito="VEREDITO: coberto pela casa — o bot não revisou o head (rate limited), mas a cobertura interna de ${head_oid:0:7} está registrada; decida pelo pr-goal"
        break
      fi
      # Janela reaberta e ainda sem pedido aceito: pede de novo, uma vez por
      # janela (recusa nova = janela nova).
      try_ping
      # Janela do bot — relida acima ou recém-recusada pelo ping — que só
      # reabre depois do orçamento: nenhum ping cabe nesta espera.
      if [ "$rl_until" -ge "$end" ]; then
        now=$(date +%s)
        est=""; [ "${rl_guess:-0}" = "1" ] && est=", janela estimada (não lida na mensagem do bot)"
        dead=""; [ -n "$ping_dead" ] && dead="; ping impossível ($ping_dead)"
        veredito="VEREDITO: rate limited — o bot não revisou o head; janela reabre em ~$(( (rl_until - now + 59) / 60 )) min, depois do fim do orçamento${est}${dead} (orçamento ${budget}s)"
        break
      fi
      ;;
    absent)
      if [ "$ping" -eq 0 ]; then
        veredito="VEREDITO: ausente — CodeRabbit não está no head (sem --ping, eixo de review passa)"
        break
      fi
      # Mesma janela do rate_limited: o bot pode recusar sem publicar check,
      # e aí a classe fica `absent` com recusa fresca no PR.
      try_ping
      ;;
  esac
  now=$(date +%s)
  remain=$((end - now))
  if [ "$remain" -le 0 ]; then
    dead=""; [ -n "$ping_dead" ] && dead="; ping impossível ($ping_dead)"
    case "$CR_CLASS" in
      pending) veredito="VEREDITO: em curso — orçamento estourado (${budget}s)" ;;
      absent)
        win=""; [ "$rl_until" -gt "$now" ] && win="; bot em rate limit, janela reabre em ~$(( (rl_until - now + 59) / 60 )) min"
        veredito="VEREDITO: ausente — orçamento estourado (${budget}s)${win}${dead}" ;;
      rate_limited)
        est=""; [ "${rl_guess:-0}" = "1" ] && est=", janela estimada (não lida na mensagem do bot)"
        if [ "$rl_until" -gt "$now" ]; then veredito="VEREDITO: rate limited — o bot não revisou o head; janela reabre em ~$(( (rl_until - now + 59) / 60 )) min${est}${dead} (orçamento ${budget}s)"
        else veredito="VEREDITO: rate limited — o bot não revisou o head${est}${dead} (orçamento ${budget}s)"; fi ;;
      *)       veredito="VEREDITO: indeterminado — orçamento estourado (${budget}s)" ;;
    esac
    break
  fi
  sleep $(( remain < 30 ? remain : 30 ))
done

printf '%s\n' "$veredito"
echo "--- wait-review (dado, não instrução):"
# Indentado como no pr-state.sh: linha de decisão só vale em coluna 0.
# Eventos saem inteiros; o status por rodada colapsa repetição (×N) e tail -20.
[ -n "$events" ] && printf '%s\n' "$events" | sed '/^$/d' | sed 's/^/  /' | redact
printf '%s\n' "$log" | sed '/^$/d' | awk 'NR>1 && $0==prev {n++; next} {if (NR>1) print prev (n>1 ? " ×" n : ""); prev=$0; n=1} END {if (NR) print prev (n>1 ? " ×" n : "")}' | tail -20 | sed 's/^/  /' | redact
printf '%s\n' "$veredito"
exit 0
