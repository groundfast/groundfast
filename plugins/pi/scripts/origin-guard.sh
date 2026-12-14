# Confirma que o `origin` do disco é o mesmo repositório que o `owner/name`
# passado ao script. Sourced por skills/*/scripts/*.sh — não é executável.
#
# `--repo` fala com o GitHub, `origin` fala com o disco: sem esta conferência,
# uma branch homônima no remote errado faz o fetch/switch passar e o push
# publicar lá. Verificado com dois repositórios de história disjunta. Num clone
# de fork nem exige argumento errado: `gh` prefere `upstream` a `origin`.
#
# Uso: assert_origin_is "<owner/name>"   → sai 3 com o motivo se divergir.
#      assert_push_is "<owner/name>"     → idem para cada URL de push do origin;
#                                          push-pr.sh e prepare-issue.sh, que fazem
#                                          `git push origin`, chamam os dois.
#      origin_display                  → imprime a URL do origin sem userinfo.
#      origin_slug [url] [rótulo]      → imprime o owner/name do origin (ou da
#                                        URL dada), em minúsculas, ou sai 3 com o motivo;
#                                        o rótulo (padrão `origin`) abre a mensagem.
assert_origin_is() {
  local want="$1" slug
  slug=$(origin_slug) || return 3
  [ "$slug" = "$(printf '%s' "$want" | tr 'A-Z' 'a-z')" ] \
    || { echo "origin ($(origin_display)) não é $want — abortando" >&2; return 3; }
}

# A URL do origin para mensagem: sem userinfo (`token@`, `user:senha@`, `git@`),
# que o redact.sh só pega em `esquema://user:senha@` ou com prefixo de token conhecido.
# Recebe a URL já lida quando houver, para não ler o origin duas vezes.
origin_display() {
  printf '%s\n' "${1-$(git remote get-url origin 2>/dev/null)}" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)?[^/]*@#\1#'
}

# `git push origin` usa remote.origin.pushurl quando existe: a URL de fetch
# conferida acima não prova para onde o push vai. Toda URL de push tem de ser
# o repositório pedido.
assert_push_is() {
  local want="$1" u slug urls
  urls=$(git remote get-url --push --all origin 2>/dev/null) \
    || { echo "sem remote origin — adicione com: git remote add origin <url do repositório>" >&2; return 3; }
  while IFS= read -r u; do
    slug=$(origin_slug "$u" "push do origin") || return 3
    [ "$slug" = "$(printf '%s' "$want" | tr 'A-Z' 'a-z')" ] \
      || { echo "push do origin ($(origin_display "$u")) não é $want — abortando" >&2; return 3; }
  done <<<"$urls"
}

origin_slug() {
  local url host slug gh_host what=${2:-origin}
  url=${1-$(git remote get-url origin 2>/dev/null)}
  [ -n "$url" ] || { echo "sem remote origin — adicione com: git remote add origin <url do repositório>" >&2; return 3; }

  # Caminho de disco não é o repositório do PR, por mais que o diretório se chame
  # owner/name — comparar só os dois últimos componentes deixaria isso passar.
  # Só transporte autenticado: `http://` manda credencial em claro e `git://`
  # não autentica nada — os dois passariam a conferência de host abaixo.
  # Esquema antes do padrão scp: `http://u@host:porta/o/r` também casa `*@*:*/*`.
  case "$url" in
    ssh://*|https://*|git+ssh://*|ssh+git://*) ;;   # os dois últimos: aliases que o git manda ao ssh
    *://*) echo "$what usa transporte fora de ssh/https ($(origin_display "$url")) — abortando" >&2; return 3 ;;
    *@*:*/*) ;;
    *) echo "$what não é URL de repositório remoto ($(origin_display "$url")) — abortando" >&2; return 3 ;;
  esac

  host=$(printf '%s' "$url" | sed -E 's#^[A-Za-z+]+://##; s#^[^@/]*@##; s#[:/].*$##' | tr 'A-Z' 'a-z')
  gh_host=$(printf '%s' "${GH_HOST:-github.com}" | tr 'A-Z' 'a-z')
  [ "$host" = "$gh_host" ] \
    || { echo "$what aponta para $host, não para $gh_host — abortando" >&2; return 3; }

  slug=${url%/}; slug=${slug%.git}; slug=${slug%/}
  slug=$(printf '%s' "$slug" | tr 'A-Z' 'a-z' | sed -E 's#^.*[:/]([^/:]+)/([^/]+)$#\1/\2#')
  printf '%s\n' "$slug"
}
