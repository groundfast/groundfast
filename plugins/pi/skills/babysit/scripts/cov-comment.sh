#!/usr/bin/env bash
# Posta o comentário de cobertura interna do PR: um por head, idempotente, redigido.
# Uso:  cov-comment.sh <N> <owner/name> <passadas> <real> <nits> <lente,lente,…> [sha revisado] <<'--RESUMO--'
#       o que cada lente olhou, o que foi corrigido, o que ficou (texto livre)
#       --RESUMO--
#
# O 7º argumento é o sha (7 a 40 hex) que as lentes realmente leram. Com ele, um
# push que aconteça entre a passada e a publicação sai 7 sem postar, em vez de
# registrar cobertura para um head que ninguém revisou; sem ele, o script publica
# para o head atual e quem garante que ele foi revisado é o procedimento
# (references/coverage.md §A passada).
#
# A prova que o pr-goal.sh lê (references/pr-goal.md §Cobertura interna) é a
# linha de scripts/cov-marker.sh com o sha completo do head. Ela vai na PRIMEIRA
# linha do corpo, antes do resumo: fence aberto ou citação no texto não a
# esconde. O head vem do GitHub, nunca do disco — cobertura é do que está no PR.
#
# Já existe cobertura válida do usuário autenticado para esse sha → sai 5 sem
# postar, pela mesma régua do pr-goal.sh (`cov_status`): editado, minimizado ou
# de outro autor não conta e recebe outro comentário. "Um por head" vale para o
# fluxo sequencial (babysit e drain tratam um PR por vez): duas
# invocações simultâneas podem ambas ler `none` e postar duas vezes — o critério
# 2 continua passando, e reconciliar exigiria poder de apagar comentário, que
# este wrapper não tem nem deve ter. A leitura enxerga a primeira página (100)
# de comentários, como o pr-goal.sh — a limitação é a de references/pr-goal.md
# §Cobertura interna, e paginar é mudança dos dois lados, não só deste.
#
# Leitura do PR falhou → 4; head diferente do revisado → 7;
# postagem falhou → 6 (depois de reler: `gh` que morreu com o comentário já
# aceito sai 0, então repetir ESTE script é seguro); uso → 2; origin divergente
# ou script sourced ausente → 3. Nada sai em silêncio: decida pela linha
# `COBERTURA:` em coluna 0.
#
# Escreve em superfície pública com a identidade do usuário. O resumo é texto do
# agente sobre texto de terceiros: passa por `cov_disarm` (marcador forjado e
# `@menção`/comando de bot neutralizados), `redact` (segredo) e um teto de
# COV_MAXCHARS (default 16000) — nunca é reinterpretado.
set -uo pipefail
. "$(dirname "$0")/../../../scripts/redact.sh" || { echo "redact.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/strip-shim.sh" || { echo "strip-shim.sh ausente — abortando" >&2; exit 3; }
. "$(dirname "$0")/../../../scripts/cov-marker.sh" || { echo "cov-marker.sh ausente — abortando" >&2; exit 3; }
COV_MAXCHARS=${COV_MAXCHARS:-16000}

usage() { echo "uso: cov-comment.sh <N> <owner/name> <passadas> <real> <nits> <lente,lente,…> [sha revisado]  (resumo pela entrada padrão, heredoc --RESUMO--)" >&2; exit 2; }
num=${1:-}; repo=${2:-}; passadas=${3:-}; real=${4:-}; nits=${5:-}; lentes=${6:-}; revisado=${7:-}
# `[[ =~ ]]` casa a string inteira: `grep -q` casaria linha a linha e deixaria
# um segundo `\n…` passar para o corpo público.
[[ $num =~ ^[0-9]{1,9}$ ]] || usage
[[ $repo =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "repo inválido — passe owner/name" >&2; usage; }
for n in "$passadas" "$real" "$nits"; do
  [[ $n =~ ^[0-9]{1,6}$ ]] || { echo "passadas, REAL e nits são inteiros (até 6 dígitos)" >&2; usage; }
done
[ "$passadas" -ge 1 ] || { echo "cobertura sem passada não existe" >&2; usage; }
[[ $lentes =~ ^[^[:space:],]+(,[^[:space:],]+)*$ ]] || { echo "lentes: nomes separados por vírgula, sem espaço" >&2; usage; }
[ -z "$revisado" ] || [[ $revisado =~ ^[0-9a-f]{7,40}$ ]] || { echo "sha revisado: 7 a 40 hex minúsculos" >&2; usage; }
[ -t 0 ] && { echo "o resumo vem da entrada padrão (heredoc --RESUMO--) — sem ele o script ficaria esperando" >&2; usage; }
raw=$(cat)
# Máscara antes do teto: token partido no limite não casaria mais o padrão.
masked=$(printf '%s' "$raw" | REDACT_MAXCOL=4000 redact)
resumo=${masked:0:$COV_MAXCHARS}
[ "${#masked}" -le "$COV_MAXCHARS" ] || resumo="$resumo"$'\n'"…[truncado em $COV_MAXCHARS caracteres]"
[ -n "$(printf '%s' "$resumo" | tr -d '[:space:]')" ] || { echo "resumo vazio — o corpo vem da entrada padrão" >&2; exit 2; }

assert_origin_is "$repo" || exit 3

# --- head e comentários, do GitHub ------------------------------------------
read_pr() {  # → PV (JSON validado) e HEAD_FULL (40 hex); 1 com o motivo impresso se falhar
  local rc
  PV=$(timeout 30 gh pr view "$num" --repo "$repo" --json headRefOid,comments 2>&1); rc=$?
  PV=$(printf '%s\n' "$PV" | strip_shim)
  if [ "$rc" -ne 0 ] || ! printf '%s' "$PV" | jq -e 'type == "object"' >/dev/null 2>&1; then
    printf '%s\n' "$PV" | redact | head -5
    echo "COBERTURA: não consegui ler o PR #$num (gh saiu $rc) — sem postar às cegas"
    return 1
  fi
  HEAD_FULL=$(printf '%s' "$PV" | jq -r '.headRefOid // ""')
  [[ $HEAD_FULL =~ ^[0-9a-f]{40}$ ]] || { echo "COBERTURA: head do PR #$num ilegível — sem postar às cegas"; return 1; }
}
read_pr || exit 4
head=${HEAD_FULL:0:7}

# Cobertura é do diff que as lentes leram: um push entre a passada e agora deixa
# este head sem review, e o marcador diria o contrário.
if [ -n "$revisado" ] && [ "${HEAD_FULL:0:${#revisado}}" != "$revisado" ]; then
  echo "COBERTURA: head mudou de ${revisado:0:7} para $head desde a passada — refaça as lentes no head atual antes de registrar"
  exit 7
fi

case "$(cov_status "$PV" "$HEAD_FULL")" in
  ok)    echo "COBERTURA: já coberta — comentário válido do usuário autenticado para o head $head; nada a postar"; exit 5 ;;
  error) echo "COBERTURA: leitura dos comentários do PR #$num falhou — sem postar às cegas"; exit 4 ;;
esac

# --- corpo: marcador primeiro, resumo humano depois -------------------------
plural() { [ "$1" -eq 1 ] && printf '%s %s' "$1" "$2" || printf '%s %s' "$1" "$3"; }
body=$(printf '%s\n\n**Cobertura interna** · head `%s` · %s · %s · %s · lentes: %s\n\n%s\n' \
  "$(cov_marker "$HEAD_FULL")" "$head" \
  "$(plural "$passadas" passada passadas)" "$(plural "$real" 'REAL corrigido' 'REAL corrigidos')" "$(plural "$nits" nit nits)" \
  "$(printf '%s' "$lentes" | sed 's/,/, /g')" "$(printf '%s' "$resumo" | cov_disarm)")
# Rede de segurança: nada de segredo indo para um comentário público.
safe=$(printf '%s' "$body" | REDACT_MAXCOL=4000 redact)
{ [ "$safe" = "$body" ] && [ "$masked" = "$raw" ]; } || echo "aviso: algo no resumo foi redigido antes de publicar" >&2

# --- postagem ----------------------------------------------------------------
out=$(timeout 30 gh pr comment "$num" --repo "$repo" --body "$safe" 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then
  printf '%s\n' "$out" | strip_shim | redact | head -5
  # `gh` morto por timeout ou conexão caída depois do POST aceito: o comentário
  # pode existir. Relê antes de mandar repetir — "um por head" é promessa.
  if read_pr >/dev/null && [ "$(cov_status "$PV" "$HEAD_FULL")" = ok ]; then
    echo "COBERTURA: postada para o head $head (gh saiu $rc, mas a releitura já encontra a cobertura)"
    exit 0
  fi
  echo "COBERTURA: falha ao postar no PR #$num (gh saiu $rc) — rode este script de novo; ele só posta se ainda faltar"
  exit 6
fi
echo "COBERTURA: postada para o head $head — $(printf '%s\n' "$out" | strip_shim | tail -n1)"
