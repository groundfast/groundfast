#!/usr/bin/env bash
# Publica a branch atual e nada mais. Uso: push-branch.sh
#
# Existe porque `Bash(git push -u origin:*)` é regra de prefixo: ela casa
# `git push -u origin HEAD:main --force`. Aqui o refspec é derivado da branch
# em que você está, e branch protegida é recusada.
set -uo pipefail
current=$(git branch --show-current 2>/dev/null)
[ -n "$current" ] || { echo "HEAD destacado — não pusho daqui" >&2; exit 3; }

default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
[ -z "$default" ] && default=main
case "$current" in
  main|master|develop|"$default") echo "branch protegida ($current) — ramifique antes de pushar" >&2; exit 3 ;;
esac

# `git push origin` vai para remote.origin.pushurl, ou para a URL reescrita por
# url.<x>.pushInsteadOf, quando existem. `get-url --push --all` já resolve os
# dois. Push igual ao fetch é o origin que o usuário vê; diferente, cada URL de
# push tem de ser o mesmo repositório do GitHub que a URL de fetch.
fetch=$(git remote get-url origin 2>/dev/null) || { echo "sem remote origin — adicione com: git remote add origin <url do repositório>" >&2; exit 3; }
pushes=$(git remote get-url --push --all origin 2>/dev/null) || { echo "git remote get-url --push falhou" >&2; exit 3; }
if [ "$pushes" != "$fetch" ]; then
  . "$(dirname "$0")/../../../scripts/origin-guard.sh" || { echo "origin-guard.sh ausente — abortando" >&2; exit 3; }
  echo "push do origin difere do fetch (pushurl ou pushInsteadOf): os dois precisam ser o mesmo repo do GitHub" >&2
  slug=$(origin_slug "$fetch") || exit 3
  assert_push_is "$slug" || exit 3
fi

exec git push -u origin "refs/heads/$current:refs/heads/$current"
