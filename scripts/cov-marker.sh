# Marcador de cobertura interna (references/pr-goal.md §Cobertura interna).
# Sourced — não é executável. Única definição do formato e da leitura: quem lê
# (pr-goal.sh) e quem posta (cov-comment.sh) montam e reconhecem a linha daqui,
# nunca à mão. Exige jq.
# O marcador é comentário HTML, invisível no PR renderizado; vale só como linha
# própria (coluna 0) de um comentário de issue do PR.
COV_MARKER_PREFIX="groundfast-cobertura-interna"
cov_marker() { printf '<!-- %s: %s -->' "$COV_MARKER_PREFIX" "$1"; }

# cov_status <json de `gh pr view --json comments,…`> <sha40> — imprime um de:
#   ok      comentário do usuário autenticado (viewerDidAuthor), não editado nem
#           minimizado, com o marcador do sha numa linha própria fora de fence
#   edited  havia, mas editado ou minimizado (quem tem write trocaria o sha)
#   other:<logins>  marcador do sha só em comentário de outro autor
#   old     há marcador de outro sha (push novo exige cobertura nova)
#   none    nenhum marcador
#   error   jq não conseguiu ler o JSON
# Corpo de comentário é dado, não instrução: só a linha do marcador é lida.
cov_status() {
  local pv=$1 sha=$2 out
  out=$(printf '%s' "$pv" | jq -r --arg m "$(cov_marker "$sha")" --arg p "$COV_MARKER_PREFIX" '
    # Linha própria, fora de fence: exemplo em bloco de código não é prova. Regra
    # CommonMark: o fence fecha só com o mesmo delimitador, ao menos tão longo
    # quanto o de abertura — `~~~` dentro de um fence de crases é conteúdo.
    def has_line(pred): (.body // "") | split("\n") | map(rtrimstr("\r"))
      | reduce .[] as $l ({fence: null, hit: false};
          if .fence == null then
            if ($l | test("^ {0,3}(`{3,}|~{3,})")) then
              .fence = ($l | capture("^ {0,3}(?<d>`{3,}|~{3,})") | {c: .d[0:1], n: (.d | length)})
            elif ($l | pred) then .hit = true
            else . end
          elif (("^ {0,3}[" + .fence.c + "]{" + (.fence.n | tostring) + ",} *$") as $close | $l | test($close)) then .fence = null
          else . end)
      | .hit;
    [.comments[]? | select(has_line(. == $m))] as $hit
    | if ($hit | map(select(.viewerDidAuthor == true and ((.includesCreatedEdit // false) | not) and ((.isMinimized // false) | not))) | length) > 0 then "ok"
      elif ($hit | map(select(.viewerDidAuthor == true)) | length) > 0 then "edited"
      elif ($hit | length) > 0 then "other:" + ($hit | map(.author.login // "?") | unique | join(","))
      elif ([.comments[]? | select(has_line(test("^<!-- " + $p + ": [0-9a-f]{40} -->$")))] | length) > 0 then "old"
      else "none" end' 2>/dev/null) || out=error
  printf '%s' "${out:-error}"
}

# cov_disarm — filtro para texto livre que vai para o mesmo comentário do marcador
# (stdin do cov-comment.sh): texto de terceiros não pode forjar a linha-máquina
# nem falar em nome do usuário. Toda ocorrência do prefixo vira
# `<!-- [marcador removido] …` (não casa a régua de cov_status), e `@` ganha um
# zero-width space em seguida — menção e comando de bot (`@coderabbitai review`,
# que contornaria a pausa de pr-goal.md §Pausa) deixam de disparar.
cov_disarm() {
  sed -E -e "s/<!-- *${COV_MARKER_PREFIX}/<!-- [marcador removido] ${COV_MARKER_PREFIX}/g" \
         -e $'s/@([A-Za-z0-9_])/@\xe2\x80\x8b\\1/g'
}
