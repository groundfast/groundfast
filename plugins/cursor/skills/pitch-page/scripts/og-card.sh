#!/usr/bin/env bash
# Gera o HTML 1080×1080 do cartão OG de um convite: rótulo no topo, monograma
# no centro, título e domínio no rodapé. O PNG sai do render (pdf-forge, formato
# social 1:1); este script não usa rede nem renderiza. O render busca a fonte
# Archivo no Google Fonts.
# Uso: og-card.sh <título> <domínio> <monograma> [saída.html]   (sem saída = stdout)
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  echo "uso: og-card.sh <título> <domínio> <monograma> [saída.html]" >&2
  exit 2
fi

# Entrada vem do briefing e do nome do prospect: escapa antes de ir para o HTML.
esc() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' -e "s/'/\\&#39;/g"
}

for v in "$1" "$2" "$3"; do
  [ -n "$(printf '%s' "$v" | tr -d '[:space:]')" ] || { echo "argumento vazio" >&2; exit 2; }
done

title=$(esc "$1")
domain=$(esc "$2")
mono=$(esc "$3")

html=$(cat <<HTML
<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="UTF-8" />
<link href="https://fonts.googleapis.com/css2?family=Archivo:wght@400;800&display=swap" rel="stylesheet" />
<style>
  html, body { margin: 0; padding: 0; background: #fcfcfa; color: #141414; font-family: Archivo, system-ui, sans-serif; }
  .card { width: 1080px; height: 1080px; box-sizing: border-box; padding: 96px; display: flex; flex-direction: column; justify-content: space-between; position: relative; }
  .rule { position: absolute; top: 0; bottom: 0; width: 1px; background: rgba(20, 20, 20, 0.07); }
  .label, .domain { font-size: 24px; text-transform: uppercase; letter-spacing: 0.08em; color: rgba(20, 20, 20, 0.65); margin: 0; }
  .mono { font-size: 520px; font-weight: 800; line-height: 0.85; letter-spacing: -0.06em; align-self: center; margin: 0; }
  .foot { display: flex; align-items: flex-end; justify-content: space-between; border-top: 1px solid rgba(20, 20, 20, 0.1); padding-top: 32px; }
  .title { font-size: 30px; font-weight: 800; letter-spacing: -0.02em; margin: 0; }
</style>
</head>
<body data-social-format="post-1-1">
<div class="card">
  <div class="rule" style="left: 25%"></div>
  <div class="rule" style="left: 75%"></div>
  <p class="label">( convite privado )</p>
  <p class="mono">${mono}</p>
  <div class="foot">
    <p class="title">${title}</p>
    <p class="domain">${domain}</p>
  </div>
</div>
</body>
</html>
HTML
)

if [ "$#" -eq 4 ]; then
  printf '%s\n' "$html" >"$4"
else
  printf '%s\n' "$html"
fi
