#!/usr/bin/env bash
# Contador de ciclo do babysit: orçamento de relógio e detector de estagnação.
# Uso:
#   cycle.sh begin  <número> <owner/name> [minutos]   # abre um ciclo (minutos só na 1ª chamada; default 120)
#   cycle.sh pushed <número> <owner/name>             # marca push neste ciclo (push-pr.sh chama)
#   cycle.sh end    <número> <owner/name>             # encerra e apaga o estado — rode também no bootstrap
#   cycle.sh pipeline-begin <issue> <owner/name> <30|60|120>
#   cycle.sh pipeline-check <issue> <owner/name>
#   cycle.sh pipeline-adopt <issue> <owner/name> <PR> # preserva deadline ao entrar no babysit
#   cycle.sh remaining <PR> <owner/name>              # segundos restantes, para wrappers
#
# Os comandos pipeline-* reutilizam este mesmo estado/deadline; não criam um
# segundo sistema de orçamento. `begin` roda pr-goal.sh e termina numa linha avaliável:
#   CICLO: <n> · usados <u>/<t> min · PROGRESSO: início | mudou | aguardando | ESTAGNADO | indeterminado | ORÇAMENTO ESTOURADO
# ESTAGNADO = ciclo anterior sem push e fingerprint igual, com CI e review já
# parados; `aguardando` = fingerprint igual mas CI ou review ainda em curso,
# ou HEAD local à frente do head remoto do PR e mudado desde o ciclo anterior
# (commit ainda sem push; o mesmo HEAD no ciclo seguinte estagna, mesmo com CI em curso);
# `indeterminado` = pr-goal.sh não leu o PR (o fingerprint anterior fica), ou
# o estado do ciclo não gravou (no 1º ciclo o orçamento recomeçaria do zero;
# depois, o próximo ciclo mediria contra o estado velho).
# Exit: 0 atingido · 1 pendente · 4 leitura falhou ou estado não gravado (begin)
# · 2 uso · 3 script ausente, recusa ou estado não gravado (pushed, pipeline-*).
# Estado em <dir>/groundfast-babysit-<owner>-<name>-<n>.state (JSON, jq), com
# <dir> = ${XDG_RUNTIME_DIR:-$HOME/.cache}/groundfast, criado 0700 — /tmp
# compartilhado deixaria outro usuário plantar um deadline. owner/name em
# minúsculas — o GitHub é case-insensitive e o push-pr.sh pode receber o repo
# com outro casing. Estado com mais de 24 h, ou com orçamento acima de 24 h, é descartado.
set -uo pipefail
cmd=${1:-}; num=${2:-}; repo=${3:-}; minutes=${4:-120}
printf '%s' "$num"  | grep -Eq '^[0-9]+$' || { echo "uso: cycle.sh begin|pushed|end|remaining|pipeline-begin|pipeline-check|pipeline-adopt <número> <owner/name> [valor]" >&2; exit 2; }
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$' || { echo "repo inválido — passe owner/name" >&2; exit 2; }
repo_lc=$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')
owner=${repo_lc%%/*}; name=${repo_lc##*/}
dir="${XDG_RUNTIME_DIR:-${HOME:-/tmp}/.cache}/groundfast"
mkdir -p "$dir" || { echo "não consegui criar $dir" >&2; exit 3; }
chmod 700 "$dir" || { echo "não consegui criar $dir" >&2; exit 3; }
state_for() { printf '%s/groundfast-babysit-%s-%s-%s.state' "$dir" "$owner" "$name" "$1"; }
state=$(state_for "$num")
[ -L "$state" ] && { echo "$state é symlink — recusando" >&2; exit 3; }
goal="$(dirname "$0")/pr-goal.sh"
now=$(date +%s)
# Escrita sempre atômica, no mesmo diretório (mv não cruza filesystem).
# jq que falhou entrega stdin vazio: validar antes do mv, senão o estado vira
# 0 bytes e o próximo begin "reinicia" o orçamento sozinho. Roda no fim de um
# pipe (subshell), onde trap do pai não vale: cada falha apaga o próprio tmp.
write_state() {
  local tmp
  tmp=$(mktemp "$dir/.state.XXXXXX") || return 1
  cat >"$tmp" || { rm -f "$tmp"; return 1; }
  jq -e '.cycle|type=="number"' "$tmp" >/dev/null 2>&1 || { echo "estado novo inválido — mantendo o anterior" >&2; rm -f "$tmp"; return 1; }
  mv "$tmp" "$state" || { rm -f "$tmp"; return 1; }
}

# Estado ilegível, velho (>24 h) ou com orçamento impossível é resíduo ou
# plantado: descarta.
if [ -f "$state" ]; then
  if ! jq -e '(.cycle|type=="number") and (.deadline|type=="number") and (.start|type=="number") and (.deadline - .start <= 86400) and (.deadline >= .start)' "$state" >/dev/null 2>&1; then
    echo "estado ilegível em $state — reiniciando ciclo" >&2; rm -f "$state"
  elif [ $((now - $(jq -r .start "$state"))) -gt 86400 ]; then
    echo "estado com mais de 24 h — reiniciando ciclo" >&2; rm -f "$state"
  fi
fi

case "$cmd" in
  pipeline-begin)
    [ "$#" -eq 4 ] || { echo "uso: cycle.sh pipeline-begin <issue> <owner/name> <30|60|120>" >&2; exit 2; }
    case "$minutes" in 30|60|120) ;; *) echo "orçamento inválido: $minutes (use 30, 60 ou 120)" >&2; exit 2 ;; esac
    if [ -f "$state" ]; then
      phase=$(jq -r '.phase // "babysit"' "$state")
      [ "$phase" = pipeline ] || { echo "estado de babysit já usa a chave #$num — abortando" >&2; exit 3; }
      echo "orçamento da issue #$num já iniciado — deadline preservado"
    else
      deadline=$((now + minutes * 60))
      jq -cn --argjson s "$now" --argjson d "$deadline" --argjson issue "$num" \
        '{start:$s, deadline:$d, cycle:0, fingerprint:"", pushed:0, phase:"pipeline", issue:$issue}' | write_state \
        || { echo "não consegui iniciar orçamento" >&2; exit 3; }
      echo "orçamento da issue #$num iniciado: $minutes min"
    fi
    exit 0 ;;
  pipeline-check)
    [ "$#" -eq 3 ] || { echo "uso: cycle.sh pipeline-check <issue> <owner/name>" >&2; exit 2; }
    [ -f "$state" ] || { echo "orçamento da issue #$num não iniciado" >&2; exit 3; }
    [ "$(jq -r '.phase // empty' "$state")" = pipeline ] \
      || { echo "estado #$num não está na fase pipeline" >&2; exit 3; }
    start=$(jq -r .start "$state"); deadline=$(jq -r .deadline "$state")
    total=$(( (deadline - start) / 60 )); used=$(( (now - start + 59) / 60 ))
    [ "$used" -gt "$total" ] && used=$total
    if [ "$now" -ge "$deadline" ]; then
      echo "ORÇAMENTO ESTOURADO · issue #$num · usados $used/$total min"
      exit 5
    fi
    left=$((deadline - now))
    echo "ORÇAMENTO: issue #$num · usados $used/$total min · restantes ${left}s"
    exit 0 ;;
  pipeline-adopt)
    [ "$#" -eq 4 ] || { echo "uso: cycle.sh pipeline-adopt <issue> <owner/name> <PR>" >&2; exit 2; }
    pr=$minutes
    printf '%s' "$pr" | grep -Eq '^[1-9][0-9]*$' \
      || { echo "uso: cycle.sh pipeline-adopt <issue> <owner/name> <PR>" >&2; exit 2; }
    [ -f "$state" ] || { echo "orçamento da issue #$num não iniciado" >&2; exit 3; }
    [ "$(jq -r '.phase // empty' "$state")" = pipeline ] \
      || { echo "estado #$num não está na fase pipeline" >&2; exit 3; }
    target=$(state_for "$pr")
    [ -L "$target" ] && { echo "$target é symlink — recusando" >&2; exit 3; }
    if [ "$target" != "$state" ] && [ -e "$target" ]; then
      echo "estado do PR #$pr já existe — deadline não alterado" >&2
      exit 3
    fi
    jq --argjson pr "$pr" '.phase="babysit" | .pr=$pr' "$state" | write_state \
      || { echo "não consegui associar orçamento ao PR #$pr" >&2; exit 3; }
    if [ "$target" != "$state" ]; then mv "$state" "$target" || { echo "não consegui mover orçamento para o PR #$pr" >&2; exit 3; }; fi
    echo "orçamento da issue #$num associado ao PR #$pr"
    exit 0 ;;
  remaining)
    [ "$#" -eq 3 ] || { echo "uso: cycle.sh remaining <PR> <owner/name>" >&2; exit 2; }
    [ -f "$state" ] || { echo "ciclo do PR #$num não iniciado" >&2; exit 3; }
    left=$(( $(jq -r .deadline "$state") - now ))
    if [ "$left" -le 0 ]; then echo 0; exit 5; fi
    echo "$left"
    exit 0 ;;
  pushed)
    [ -f "$state" ] || { echo "sem ciclo aberto para #$num — nada a marcar"; exit 0; }
    jq '.pushed = 1' "$state" | write_state \
      || { echo "push não marcado — o estado do ciclo não gravou em $dir" >&2; exit 3; }
    echo "push marcado no ciclo $(jq -r .cycle "$state")"
    exit 0 ;;
  end)
    rm -f "$state"; echo "ciclo encerrado para #$num"; exit 0 ;;
  begin)
    printf '%s' "$minutes" | grep -Eq '^[0-9]+$' && [ "$minutes" -ge 1 ] && [ "$minutes" -le 1440 ] || { echo "minutos inválidos: $minutes (1..1440)" >&2; exit 2; }
    if [ -f "$state" ] && [ "$(jq -r '.phase // "babysit"' "$state")" != babysit ]; then
      echo "estado #$num ainda não foi associado a este PR" >&2
      exit 3
    fi ;;
  *) echo "uso: cycle.sh begin|pushed|end|remaining|pipeline-begin|pipeline-check|pipeline-adopt <número> <owner/name> [valor]" >&2; exit 2 ;;
esac

[ -x "$goal" ] || { echo "pr-goal.sh ausente em $goal — abortando" >&2; exit 3; }
# O pr-goal roda só com o que resta do orçamento: cortado pelo relógio é
# ORÇAMENTO ESTOURADO, não leitura falha.
if [ -f "$state" ]; then left=$(( $(jq -r .deadline "$state") - now )); else left=$((minutes * 60)); fi
budget_hit=0
if [ "$left" -le 0 ]; then
  report="GOAL: indeterminado — orçamento do ciclo esgotado antes de medir"; grc=4; budget_hit=1
else
  report=$(timeout "$left" "$goal" "$num" "$repo" 2>&1); grc=$?
  [ "$grc" -eq 124 ] && { report="$report"$'\n'"GOAL: indeterminado — pr-goal.sh cortado pelo orçamento do ciclo (${left}s)"; grc=4; budget_hit=1; }
fi
printf '%s\n' "$report"
fp=$(printf '%s\n' "$report" | sed -n 's/^fingerprint: //p' | tail -1)
[ "$grc" -eq 4 ] || [ -z "$fp" ] && { grc=4; fp=""; }
now=$(date +%s)   # o pr-goal levou tempo: a decisão de orçamento usa o relógio de agora
# O fingerprint lê o head remoto; base integrada ou fix commitado só no disco
# é progresso que falta pushar (#95). O HEAD local entra no estado para que
# um push que continua falhando ainda estagne. Vale no checkout do PR; em
# outro diretório cai na regra antiga.
local_head=$(git rev-parse -q --verify HEAD 2>/dev/null)
pr_head=$(printf '%s\n' "$report" | sed -n 's/^head_full: //p' | tail -1)
printf '%s' "$pr_head" | grep -Eq '^[0-9a-f]{40}$' || pr_head=""

saved=1
if [ ! -f "$state" ]; then
  deadline=$((now + minutes * 60))
  jq -cn --argjson s "$now" --argjson d "$deadline" --arg fp "$fp" --arg lh "$local_head" \
    '{start:$s, deadline:$d, cycle:1, fingerprint:$fp, pushed:0, local_head:$lh}' | write_state || saved=0
  start=$now
  cycle=1; progress="início"
  [ "$grc" -eq 4 ] && progress="indeterminado (leitura falhou)"
else
  previous_cycle=$(jq -r .cycle "$state")
  cycle=$((previous_cycle + 1))
  deadline=$(jq -r .deadline "$state")
  start=$(jq -r .start "$state")
  prev=$(jq -r .fingerprint "$state")
  pushed=$(jq -r '.pushed // 0' "$state")
  if [ "$grc" -eq 4 ]; then
    # Sem leitura não há comparação: o fingerprint anterior e o push ficam.
    progress="indeterminado (leitura falhou)"
    jq --argjson c "$cycle" '.cycle=$c' "$state" | write_state
  else
    # Rate limit repetido por 3 ciclos seguidos sem push é quota esgotada ou bot
    # quebrado — vira ESTAGNADO em vez de queimar o orçamento em silêncio.
    rl_streak=$(jq -r '.rl_streak // 0' "$state")
    if [ "$previous_cycle" -eq 0 ]; then
      rl_streak=0; progress="início"
    elif [ "$pushed" -eq 0 ] && [ "$fp" = "$prev" ]; then
      # Campos, não glob na string: `cr=rate_limited+interno` é outro valor e
      # estagna (cobertura já dispensou o bot). Valor novo de ci=/cr= não vira
      # aguardando por acidente.
      fp_ci=$(printf '%s' "$fp" | awk -F'|' '{for (i=1;i<=NF;i++) if ($i ~ /^ci=/) { sub(/^ci=/,"",$i); print $i; exit }}')
      fp_cr=$(printf '%s' "$fp" | awk -F'|' '{for (i=1;i<=NF;i++) if ($i ~ /^cr=/) { sub(/^cr=/,"",$i); print $i; exit }}')
      # HEAD local à frente do head do PR: descende dele sem ser ele. Vem antes
      # de CI e rate limit: os dois leem o head remoto, que o push vai trocar.
      ahead=0
      if [ -n "$local_head" ] && [ -n "$pr_head" ] && [ "$local_head" != "$pr_head" ]; then
        git merge-base --is-ancestor "$pr_head" HEAD 2>/dev/null; arc=$?
        case "$arc" in
          0) ahead=1 ;;
          1) ;;
          *) echo "aviso: HEAD local não verificado contra o head do PR (git merge-base saiu $arc)" >&2 ;;
        esac
      fi
      if [ "$ahead" -eq 1 ] && [ "$local_head" != "$(jq -r '.local_head // ""' "$state")" ]; then
        rl_streak=0; progress="aguardando (commit local ainda sem push)"
      elif [ "$ahead" -eq 1 ]; then
        rl_streak=0; progress="ESTAGNADO (commit local continua sem push desde o ciclo anterior)"
      elif [ "$fp_ci" = pending ]; then
        rl_streak=0; progress="aguardando (CI ainda em curso)"
      elif [ "$fp_cr" = rate_limited ]; then
        rl_streak=$((rl_streak + 1))
        if [ "$rl_streak" -ge 3 ]; then progress="ESTAGNADO (bot em rate limit há ${rl_streak} ciclos sem push)"
        else progress="aguardando (bot em rate limit, ciclo ${rl_streak} de 3 antes de estagnar)"; fi
      elif [ "$fp_cr" = pending ]; then
        rl_streak=0; progress="aguardando (review ainda em curso)"
      else
        rl_streak=0; progress="ESTAGNADO (ciclo anterior sem push e fingerprint igual)"
      fi
    else
      rl_streak=0; progress="mudou"
    fi
    jq --argjson c "$cycle" --arg fp "$fp" --argjson rl "$rl_streak" --arg lh "$local_head" \
      '.cycle=$c | .fingerprint=$fp | .pushed=0 | .rl_streak=$rl | .local_head=$lh' "$state" | write_state || saved=0
  fi
fi

# Estado que não gravou: no 1º ciclo o próximo begin recomeçaria em `início`
# com deadline novo; depois, mediria contra o estado velho (pushed, contador).
# Objetivo atingido segue atingido.
if [ "$saved" -eq 0 ] && [ "$grc" -ne 0 ]; then
  progress="indeterminado (estado do ciclo não gravado em $dir)"; grc=4
fi
total=$(( (deadline - start) / 60 ))
used=$(( (now - start + 59) / 60 ))
[ "$used" -gt "$total" ] && used=$total
{ [ "$now" -ge "$deadline" ] || [ "$budget_hit" -eq 1 ]; } && progress="ORÇAMENTO ESTOURADO"
echo "CICLO: $cycle · usados $used/$total min · PROGRESSO: $progress"
exit "$grc"
