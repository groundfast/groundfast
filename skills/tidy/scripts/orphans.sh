#!/usr/bin/env bash
# Inventário de órfãos de repositório, classificados por quem pode decidir.
#
# Este script é read-only: ele nunca remove nada. Ele captura o sha ANTES de
# qualquer proposta — é o sha que permite recuperar — e classifica cada
# candidato em AUTO (o remote confirma que o trabalho está salvo) ou GATE (só o
# usuário decide). A remoção é feita pela skill, com os comandos daqui.
#
# `git branch --merged` não é usado: ele não enxerga squash-merge, que é como o
# GitHub fecha PR por padrão, e classificaria trabalho vivo como órfão.
set -uo pipefail

# shellcheck source=../../../scripts/redact.sh
. "$(dirname "$0")/../../../scripts/redact.sh"
# shellcheck source=../../../scripts/strip-shim.sh
. "$(dirname "$0")/../../../scripts/strip-shim.sh"

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "(fora de um repositório git)"; exit 0; }

main=$(git worktree list --porcelain | head -1); main=${main#worktree }
head_branch=$(git branch --show-current 2>/dev/null)

gh_ok=0
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then gh_ok=1; fi
[ "$gh_ok" -eq 1 ] || echo "NOTA: gh indisponível ou não autenticado — nenhuma branch pode ser confirmada pelo remote; tudo vai para GATE."
echo

gh_err=$(mktemp); trap 'rm -f "$gh_err"' EXIT

# classify_branch <br> <up> <track> — define BR_CLS (AUTO|GATE) e BR_WHY.
classify_branch() {
  local br=$1 up=$2 track=$3 pr st merged prnum errs
  BR_CLS=GATE
  BR_WHY="sem upstream — o trabalho só existe local"
  if [ -n "$up" ]; then
    BR_WHY="upstream $up${track:+ $track}"
    if [ "$gh_ok" -eq 1 ]; then
      pr=$(gh pr view "$br" --json state,headRefOid,number --jq '"\(.state) \(.headRefOid) \(.number)"' 2>"$gh_err" | strip_shim)
      read -r st merged prnum <<<"$pr"
      case "$st" in
        MERGED)
          # Merged só basta se todo commit local está no head que o PR mergeou:
          # `branch -D` deixa o resto só no reflog. O track não serve de prova —
          # com --delete-branch o upstream fica [gone] e o ahead some da conta.
          if ! [[ $merged =~ ^[0-9a-f]{40}$ ]] || ! git cat-file -e "$merged^{commit}" 2>/dev/null; then
            BR_WHY="PR MERGED, mas o head mergeado não está neste clone — nada confirma o local"
            [[ $prnum =~ ^[1-9][0-9]*$ ]] && BR_WHY="$BR_WHY; confirme com: git fetch origin refs/pull/$prnum/head"
          elif git merge-base --is-ancestor "refs/heads/$br" "$merged"; then
            BR_CLS=AUTO; BR_WHY="PR MERGED e todo commit local está no head mergeado (${merged:0:7})"
          else
            BR_WHY="PR MERGED, mas há commit local fora do head mergeado${track:+ ($track)}"
          fi
          ;;
        # CLOSED é PR fechado SEM merge: trabalho rejeitado ou abandonado, cujo
        # único registro pode ser esta branch. O remote não confirma nada.
        CLOSED) BR_WHY="PR CLOSED sem merge — o trabalho não foi para lugar nenhum" ;;
        # Falha de rede ou de API não é "sem PR": o motivo diz qual das duas foi.
        # O shim do mise pode pôr o banner no stderr também; -a e LC_ALL=C: byte
        # fora de UTF-8 faria o grep ver binário e apagar o motivo.
        "") errs=$(strip_shim <"$gh_err")
            if printf '%s\n' "$errs" | grep -q '^no pull requests found'; then BR_WHY="$BR_WHY; sem PR encontrado"
            else BR_WHY="$BR_WHY; gh falhou ao consultar o PR: $(printf '%s\n' "${errs:-sem stderr}" | LC_ALL=C grep -a -m1 . | REDACT_MAXCOL=120 redact)"; fi ;;
        *)      BR_WHY="$BR_WHY; PR $st — ainda aberto" ;;
      esac
    fi
  fi
}

echo "## Worktrees"
while IFS= read -r wt; do
  [ "$wt" = "$main" ] && continue
  sha=$(git -C "$wt" rev-parse --short HEAD 2>/dev/null || echo '?')
  br=$(git -C "$wt" branch --show-current 2>/dev/null)
  # --ignored: um worktree com .env ou .remember/ (que o wrap escreve, e cujo
  # .gitignore é `*`) aparece limpo no status normal, e `worktree remove` apaga
  # esses arquivos sem que `worktree add` consiga trazê-los de volta.
  n_mod=0; n_unt=0; n_ign=0; ign_list=''
  while IFS= read -r stline; do
    [ -n "$stline" ] || continue
    case "$stline" in
      '!! '*)
        n_ign=$((n_ign + 1))
        if [ "$n_ign" -le 3 ]; then
          p=${stline#'!! '}
          ign_list="${ign_list:+${ign_list}, }${p}"
        fi
        ;;
      '?? '*)
        n_unt=$((n_unt + 1))
        ;;
      *)
        n_mod=$((n_mod + 1))
        ;;
    esac
  done < <(git -C "$wt" status --porcelain --ignored 2>/dev/null)
  if [ "$n_ign" -gt 3 ]; then
    ign_list="${ign_list}, +$((n_ign - 3))"
  fi
  local_why=''
  if [ "$n_mod" -eq 0 ] && [ "$n_unt" -eq 0 ] && [ "$n_ign" -gt 0 ]; then
    local_why="só ignorados (${ign_list})"
  elif [ "$n_mod" -gt 0 ] || [ "$n_unt" -gt 0 ]; then
    [ "$n_mod" -gt 0 ] && local_why="${n_mod} modificado(s)"
    [ "$n_unt" -gt 0 ] && local_why="${local_why:+${local_why}, }${n_unt} não rastreado(s)"
    [ "$n_ign" -gt 0 ] && local_why="${local_why:+${local_why}, }${n_ign} ignorado(s) (${ign_list})"
  fi
  track=$(git -C "$wt" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null)
  ahead=$(git -C "$wt" rev-list --count '@{upstream}..HEAD' 2>/dev/null || echo '?')
  if [ -z "$local_why" ] && [ -n "$track" ] && [ "$ahead" = "0" ]; then
    cls=AUTO; why="tree limpa e ${br:-HEAD} já pushada em $track"
    rm='git worktree remove'
  else
    cls=GATE
    why="${local_why:+${local_why}; }${track:-sem upstream}${track:+, $ahead commit(s) não pushado(s)}"
    # GATE aprovado descarta conteúdo local: sem --force o git recusa (rc 128).
    rm='git worktree remove --force'
  fi
  printf '%s %s @%s — %s\n' "$cls" "$wt" "$sha" "$why" | redact
  printf '     remover: %s %q\n' "$rm" "$wt" | redact
  printf '     recuperar: git worktree add %q %q\n' "$wt" "${br:-$sha}" | redact
  if [ -n "$br" ] && [ "$br" != "$head_branch" ]; then
    wt_up=''; wt_track=''
    IFS=$'\t' read -r wt_up wt_track < <(git for-each-ref --format='%(upstream:short)%09%(upstream:track)' "refs/heads/$br")
    classify_branch "$br" "${wt_up:-}" "${wt_track:-}"
    printf '     branch: %s %s @%s — %s | remover: git branch -D %q | recuperar: git branch %q %q\n' \
      "$BR_CLS" "$br" "$sha" "$BR_WHY" "$br" "$br" "$sha" | redact
  fi
done < <(git worktree list --porcelain | sed -n 's/^worktree //p')
echo

echo "## Branches locais"
# Tab separa os campos: `|` é legal em nome de branch (`a|b` viraria a branch
# `a`, e o `remover:` apontaria para outra), tab não é. Campo vazio só no fim.
while IFS=$'\t' read -r br sha up track; do
  [ "$br" = "$head_branch" ] && continue
  git worktree list --porcelain | grep -qxF -- "branch refs/heads/$br" && continue

  classify_branch "$br" "${up:-}" "${track:-}"
  printf '%s %s @%s — %s\n' "$BR_CLS" "$br" "$sha" "$BR_WHY" | redact
  printf '     remover: git branch -D %q\n' "$br" | redact
  printf '     recuperar: git branch %q %q\n' "$br" "$sha" | redact
done < <(git for-each-ref --format='%(refname:short)%09%(objectname:short)%09%(upstream:short)%09%(upstream:track)' refs/heads)
echo

echo "## Stash"
# Stash nunca é AUTO: depois do drop, a recuperação depende do reflog, que expira.
# O remover: é por sha (drop-stash.sh relê a pilha), então a ordem não importa.
git stash list --format='%gd|%H|%cr|%gs' |
while IFS='|' read -r ref sha age subj; do
  printf 'GATE %s @%s — %s — %s\n' "$ref" "${sha:0:7}" "$age" "$subj" | redact
  printf '     remover: scripts/drop-stash.sh %s\n' "$sha" | redact
  printf '     recuperar: git stash apply %s\n' "$sha" | redact
done
exit 0
