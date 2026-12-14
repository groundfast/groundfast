#!/usr/bin/env bash
# Polimento do blueprint: as folhas de <raiz>/docs/architecture/*.md (cada bloco ```mermaid é uma
# folha) viram arquivo para cliente, desenhado no Ferroprint publicado pelo Chrome do sistema, com
# carimbo (projeto = nome do repo, revisão = SHA curto, data = hoje, autor = groundfast blueprint,
# logo opcional). PDF (padrão): todas as folhas, cada uma com a tabela Evidências em texto. SVG ou
# PNG: um arquivo por folha, exportado direto do app. O motor é o polish.ts (CDP, sem dependência).
# Uso: polish.sh <raiz> [--format pdf|svg|png] [--logo <png|jpeg>] [--out <dir>]
#   --out: diretório existente fora do repo. Sem ele, um diretório novo em $TMPDIR.
#   --logo: PNG ou JPEG de até 2 MiB, reconhecido pelos bytes iniciais (a extensão não conta).
# Stdout, um token por causa:
#   OK <caminho.pdf> folhas=<n> | OK <diretório> folhas=<n> (svg/png)    exit 0
#   FALHOU timeout-pronto | download-vazio | assinatura-inválida | folha-recusada |
#          carimbo-recusado | logo-recusado | impressao-falhou | chrome-falhou |
#          erro-interno                                                   exit 1
#   USO … | USO saida-inexistente | USO saida-dentro-do-repo | USO destino-fora-da-raiz |
#       USO logo-inexistente | USO logo-nao-arquivo | USO logo-vazio | USO logo-grande |
#       USO logo-svg (com AVISO no stderr: o app recusa SVG) | USO logo-formato   exit 2
#   PULADO chrome-ausente | sem-bun | sem-folhas | sem-rede | sem-redact |
#          leitura-falhou <arquivo> | leitura-falhou logo | escrita-falhou        exit 3
# Chrome: $GROUNDFAST_CHROME, quando definida, é o único candidato; senão o app do macOS e depois
# google-chrome, google-chrome-stable, chromium, chromium-browser no PATH. Nada é instalado.
# Sem arquivo parcial: tudo nasce no temporário de trabalho e só é publicado inteiro. O PDF entra
# por mv de um temporário em --out; SVG/PNG entram como um diretório <projeto>-blueprint-<rev>-<fmt>,
# montado ao lado e renomeado de uma vez (o de uma corrida anterior sai antes). Em qualquer falha a
# saída fica como estava. O repo nunca é escrito.
# O logo é lido uma vez, por redirecionamento (o caminho não vai a argv de ninguém), para o
# temporário; o motor o embute no JSON que o Chrome abre pelo CDP.
# Projeto = nome do repo principal (pai do .git comum), também num worktree. --out dentro da raiz
# ou do toplevel do git é recusado, em qualquer formato.
# As folhas são copiadas uma vez para o temporário, sem nova redação: o render.sh já redigiu cada
# trecho, e redigir o markdown pronto comeria crases e aspas (rótulo MY_TOKEN= quebraria o
# Mermaid). O texto delas é dado, e no HTML sai escapado. O stderr do motor (AVISO bloqueado
# <host>, detalhe de falha) sai redigido no stderr.
set -uo pipefail

LOGO_MAX=2097152
uso() { echo "USO polish.sh <raiz> [--format pdf|svg|png] [--logo <png|jpeg>] [--out <dir>]"; exit 2; }
[ $# -ge 1 ] && [ -n "$1" ] && [ -d "$1" ] || uso
raiz=$(cd "$1" && pwd -P) || uso
shift
out=""; formato=pdf; logo=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) [ $# -ge 2 ] && [ -n "$2" ] || uso; out=$2; shift 2 ;;
    --logo) [ $# -ge 2 ] && [ -n "$2" ] || uso; logo=$2; shift 2 ;;
    --format)
      [ $# -ge 2 ] || uso
      case "$2" in pdf|svg|png) formato=$2 ;; *) uso ;; esac
      shift 2 ;;
    *) uso ;;
  esac
done
if [ -n "$out" ]; then
  [ -d "$out" ] || { echo "USO saida-inexistente"; exit 2; }
  out=$(cd "$out" && pwd -P) || { echo "USO saida-inexistente"; exit 2; }
  top=$(git -C "$raiz" rev-parse --show-toplevel 2>/dev/null) && top=$(cd "$top" && pwd -P) || top=$raiz
  case "$out/" in "$raiz"/*|"$top"/*) echo "USO saida-dentro-do-repo"; exit 2 ;; esac
fi
if [ -n "$logo" ]; then
  [ -e "$logo" ] || { echo "USO logo-inexistente"; exit 2; }
  [ -f "$logo" ] || { echo "USO logo-nao-arquivo"; exit 2; }
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-polish.XXXXXX") || { echo "PULADO escrita-falhou"; exit 3; }
work=$(cd "$work" && pwd -P)
tmpf=""; tmpd=""
trap 'rm -rf "$work" ${tmpf:+"$tmpf"} ${tmpd:+"$tmpd"}' EXIT

# Logo: uma leitura (até o teto + 1 byte, para saber que passou), e o resto decide pela cópia.
logo_arg=-
if [ -n "$logo" ]; then
  { head -c $((LOGO_MAX + 1)) < "$logo" > "$work/logo"; } 2>/dev/null || { echo "PULADO leitura-falhou logo"; exit 3; }
  tam=$(wc -c < "$work/logo" | tr -d ' ')
  [ "$tam" -gt 0 ] || { echo "USO logo-vazio"; exit 2; }
  [ "$tam" -le "$LOGO_MAX" ] || { echo "USO logo-grande"; exit 2; }
  sig=$(LC_ALL=C od -An -tx1 -N8 < "$work/logo" | tr -d ' \n')
  case "$sig" in
    89504e470d0a1a0a|ffd8ff*) logo_arg=$work/logo ;;
    *)
      if LC_ALL=C head -c 1024 < "$work/logo" | LC_ALL=C tr -d '\000' | LC_ALL=C grep -qi '<svg'; then
        echo "AVISO logo-svg: o Ferroprint recusa logo SVG; use PNG ou JPEG" >&2
        echo "USO logo-svg"; exit 2
      fi
      echo "USO logo-formato"; exit 2 ;;
  esac
fi

acha_chrome() {
  if [ -n "${GROUNDFAST_CHROME+x}" ]; then
    [ -f "$GROUNDFAST_CHROME" ] && [ -x "$GROUNDFAST_CHROME" ] && printf '%s\n' "$GROUNDFAST_CHROME"
    return
  fi
  local c
  for c in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
           "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
    [ -x "$c" ] && { printf '%s\n' "$c"; return; }
  done
  for c in google-chrome google-chrome-stable chromium chromium-browser; do
    command -v "$c" 2>/dev/null && return
  done
}
chrome=$(acha_chrome)
[ -n "$chrome" ] || { echo "PULADO chrome-ausente"; exit 3; }
command -v bun >/dev/null 2>&1 || { echo "PULADO sem-bun"; exit 3; }

here=$(cd "$(dirname "$0")" && pwd -P)
redact_lib="$here/../../../scripts/redact.sh"
[ -f "$redact_lib" ] && [ -r "$redact_lib" ] || { echo "PULADO sem-redact"; exit 3; }
# shellcheck source=../../../scripts/redact.sh
. "$redact_lib" || { echo "PULADO sem-redact"; exit 3; }

arq=$raiz/docs/architecture
if [ -L "$raiz/docs" ] || [ -L "$arq" ]; then echo "USO destino-fora-da-raiz"; exit 2; fi

# Cópia de cada folha, lida uma vez: o motor nunca lê o repo. Folha ilegível para tudo, com o nome.
mkdir "$work/folhas"
k=0
for f in "$arq"/*.md; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  grc=0; grep -q '^```mermaid[[:space:]]*$' "$f" 2>/dev/null || grc=$?
  case $grc in 0) ;; 1) continue ;; *) echo "PULADO leitura-falhou ${f#"$raiz"/}"; exit 3 ;; esac
  k=$((k + 1))
  cp "$f" "$work/folhas/$(printf '%03d' "$k").md" 2>/dev/null || { echo "PULADO leitura-falhou ${f#"$raiz"/}"; exit 3; }
done
[ "$k" -gt 0 ] || { echo "PULADO sem-folhas"; exit 3; }

comum=$(git -C "$raiz" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && projeto=$(basename "$(dirname "$comum")") \
  || projeto=$(basename "$raiz")
rev=$(git -C "$raiz" rev-parse --short HEAD 2>/dev/null) || rev=sem-commit
data=$(date +%Y-%m-%d)
base=$(printf '%s' "$projeto" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-')-blueprint-$rev
case $formato in pdf) nome=$base.pdf ;; *) nome=$base-$formato ;; esac

# Bun roda no temporário, sem .env nem bunfig.toml do repo do usuário, e sem auto-install.
# PDF: o motor grava <work>/saida.pdf; SVG/PNG: um arquivo por folha em <work>/saida/.
saida=$work/saida; [ "$formato" = pdf ] && saida=$work/saida.pdf
res=$(cd "$work" && env -i PATH="$PATH" HOME="${HOME:-}" TMPDIR="${TMPDIR:-/tmp}" \
  ${GROUNDFAST_POLISH_TETO_MS:+GROUNDFAST_POLISH_TETO_MS="$GROUNDFAST_POLISH_TETO_MS"} \
  ${GROUNDFAST_POLISH_DEBUG:+GROUNDFAST_POLISH_DEBUG="$GROUNDFAST_POLISH_DEBUG"} \
  bun --no-install --no-env-file "$here/polish.ts" "$chrome" "$work" "$saida" "$formato" "$logo_arg" \
  "$projeto" "$rev" "$data" "$work"/folhas/*.md 2>"$work/stderr")
rc=$?
tok=$(printf '%s\n' "$res" | tail -n 1)
case "$rc:$tok" in
  0:OK\ [0-9]*) n=${tok#OK }; [ -s "$work/stderr" ] && REDACT_MAXCOL=400 redact < "$work/stderr" | head -c 2000 >&2 ;;
  1:FALHOU\ *|3:PULADO\ *) printf '%s\n' "$tok"; REDACT_MAXCOL=400 redact < "$work/stderr" | head -c 2000 >&2; exit "$rc" ;;
  *) echo "FALHOU erro-interno"; REDACT_MAXCOL=400 redact < "$work/stderr" | head -c 2000 >&2; exit 1 ;;
esac

if [ -z "$out" ]; then
  out=$(mktemp -d "${TMPDIR:-/tmp}/blueprint-polish-out.XXXXXX") || { echo "PULADO escrita-falhou"; exit 3; }
  out=$(cd "$out" && pwd -P)
fi
escrita() { echo "PULADO escrita-falhou"; exit 3; }
if [ "$formato" = pdf ]; then
  tmpf=$(mktemp "$out/.polish.XXXXXX") || { tmpf=""; escrita; }
  cat "$saida" > "$tmpf" && mv -f "$tmpf" "$out/$nome" || escrita
  tmpf=""
else
  # O conjunto nasce num diretório ao lado (mesmo sistema de arquivos) e entra por um rename só.
  tmpd=$(mktemp -d "$out/.polish.XXXXXX") || { tmpd=""; escrita; }
  for f in "$saida"/*; do cat "$f" > "$tmpd/${f##*/}" || escrita; done
  velho=""
  if [ -e "$out/$nome" ] || [ -L "$out/$nome" ]; then
    velho=$(mktemp -d "$out/.polish-velho.XXXXXX") || escrita
    mv "$out/$nome" "$velho/" || { rm -rf "$velho"; escrita; }
  fi
  if ! mv "$tmpd" "$out/$nome"; then
    # Restaurou: o diretório vazio sai. Não restaurou: ele guarda a única cópia e fica.
    [ -n "$velho" ] && mv "$velho/$nome" "$out/$nome" && rmdir "$velho"
    escrita
  fi
  tmpd=""
  [ -n "$velho" ] && rm -rf "$velho"
fi
echo "OK $out/$nome folhas=$n"
