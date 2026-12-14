#!/usr/bin/env bash
# Publica a versão do package.json da raiz: tag vX.Y.Z, GitHub Release com a seção do CHANGELOG
# como corpo e `npm publish` de plugins/pi/ depois de confirmação no terminal. Roda só em main já
# mergeada. Os marketplaces (Claude, Codex, Cursor) não têm passo: puxam do repositório.
# Uso: tools/release.sh [--dry-run | --ci]
#   --dry-run  roda as guardas e para antes de tag, release e publish
#   --ci       modo não-interativo no GitHub Actions (exige GITHUB_ACTIONS=true): publica
#              tag, GitHub Release e `npm publish --access public --loglevel verbose` (OIDC; provenance automático em repo público)
# Exit: 0 feito (ou dry-run verde) · 1 guarda recusou · 2 uso · 3 git tag local falhou, nada publicado
#       · 4 falha de leitura · 5 release parcial (algo já foi publicado; rollback em docs/releasing.md)
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)

usage() { echo "uso: release.sh [--dry-run | --ci]" >&2; exit 2; }
refuse() { echo "RELEASE RECUSADO: $*" >&2; exit 1; }
unread() { echo "LEITURA FALHOU: $*" >&2; exit 4; }
partial() { echo "RELEASE PARCIAL: $*" >&2; exit 5; }

dry=0
ci=0
[ $# -le 1 ] || usage
case "${1:-}" in
  '') ;;
  --dry-run) dry=1 ;;
  --ci) ci=1 ;;
  *) usage ;;
esac
if [ "$ci" = 1 ] && [ "${GITHUB_ACTIONS:-}" != "true" ]; then
  refuse "--ci só roda no GitHub Actions (GITHUB_ACTIONS=true)"
fi
# Ferramenta ausente depois da tag deixaria o release parcial: todas são checadas antes da primeira guarda.
for tool in git jq gh npm; do
  command -v "$tool" >/dev/null 2>&1 || refuse "$tool ausente no PATH"
done
gh auth status >/dev/null 2>&1 || refuse "gh sem login (gh auth status)"

# O push da tag vai para o origin (fetch e pushurl) e o gh fala com --repo: os três têm de ser
# este repositório. Sem --repo, num clone de fork o gh prefere `upstream`. A variável só existe
# para o teste, que não tem remote no GitHub.
repo=${GROUNDFAST_RELEASE_REPO:-groundfast/groundfast}
# Impresso antes de tudo: uma GROUNDFAST_RELEASE_REPO esquecida no shell aparece aqui.
echo "release para $repo"
. "$root/scripts/origin-guard.sh" || refuse "scripts/origin-guard.sh ausente"
(cd "$root" && assert_origin_is "$repo" && assert_push_is "$repo") || refuse "origin não é $repo (mensagem acima)"

version=$(jq -r '.version // empty' "$root/package.json") || unread "package.json"
printf '%s' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || refuse "version do package.json fora de X.Y.Z"
tag="v$version"
pi_version=$(jq -r '.version // empty' "$root/plugins/pi/package.json") || unread "plugins/pi/package.json"
[ "$pi_version" = "$version" ] || refuse "plugins/pi/package.json em $pi_version, raiz em $version — rode o gf-build"

git -C "$root" fetch -q origin main || unread "fetch de origin/main"
head=$(git -C "$root" rev-parse HEAD) || unread "rev-parse HEAD"
upstream=$(git -C "$root" rev-parse origin/main) || unread "rev-parse origin/main"
[ "$head" = "$upstream" ] || refuse "HEAD não é origin/main"
status=$(git -C "$root" status --porcelain --untracked-files=all) || unread "git status"
[ -z "$status" ] || refuse "working tree suja"
if git -C "$root" rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  refuse "tag $tag já existe no clone"
fi
remote_tag=$(git -C "$root" ls-remote --tags origin "refs/tags/$tag") || unread "ls-remote de origin"
[ -z "$remote_tag" ] || refuse "tag $tag já existe em origin"

notes=$(mktemp "${TMPDIR:-/tmp}/groundfast-release.XXXXXX") || unread mktemp
trap 'rm -f "$notes"' EXIT
# Seção `## X.Y.Z — data` até o próximo `## `; o travessão impede `## 0.8.0` de casar `## 0.8.01`.
awk -v head="## $version — " '
  index($0, head) == 1 { on = 1; next }
  on && /^## / { exit }
  on { print }
' "$root/CHANGELOG.md" >"$notes" || unread "CHANGELOG.md"
[ -n "$(tr -d '[:space:]' <"$notes")" ] || refuse "CHANGELOG.md sem a seção ## $version"

if [ "$dry" = 1 ]; then
  echo "DRY-RUN OK: $tag — guardas verdes; o release faria tag + push, gh release create e npm publish de plugins/pi/"
  exit 0
fi

git -C "$root" tag "$tag" || { echo "TAG FALHOU: git tag $tag no clone; nada publicado" >&2; exit 3; }
git -C "$root" push -q origin "refs/tags/$tag" || partial "tag $tag criada no clone, push para origin falhou"
(cd "$root" && gh release create "$tag" --repo "$repo" --verify-tag --title "$tag" --notes-file "$notes") ||
  partial "tag $tag em origin, gh release create falhou"
echo "tag e GitHub Release $tag publicados"

pkg=$(jq -r '.name' "$root/plugins/pi/package.json") || partial "release $tag publicado, plugins/pi/package.json ilegível"
if [ "$ci" = 1 ]; then
  (cd "$root/plugins/pi" && npm publish --access public --loglevel verbose) || partial "release $tag publicado, npm publish falhou"
else
  answer=
  if [ -t 0 ]; then
    read -r -p "Publicar $pkg@$version no npm a partir de plugins/pi/? [s/N] " answer
  fi
  if [ "$answer" != s ] && [ "$answer" != S ]; then
    echo "NPM PULADO: sem confirmação; publique com (cd plugins/pi && npm publish)"
    exit 0
  fi
  (cd "$root/plugins/pi" && npm publish) || partial "release $tag publicado, npm publish falhou"
fi
echo "npm: $pkg@$version publicado"
