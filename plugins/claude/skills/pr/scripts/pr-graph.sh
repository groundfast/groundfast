#!/usr/bin/env bash
# Valida e renderiza o graph.json do diagrama do PR (PR Lens, MIT) em SVGs locais.
# Uso: pr-graph.sh <graph.json> [<repo>]
#   Com <repo> (raiz de um clone com base.sha e head.sha do grafo), o diff base..head entra no codigo.md
#   como blocos ```diff por componente; sem <repo>, ou sem diff, o md leva só permalinks.
# Stdout, um token por causa:
#   OK <svg> [<svg>]               exit 0  (SVGs num diretório temporário fora do repo)
#   + CODIGO <codigo.md>           2ª linha opcional do OK: seção "Código por componente" (permalinks e
#                                  diff dos `files` dos nós), no mesmo diretório; ```cercas``` ficam fora
#                                  da varredura do md, o resto passa pela mesma que o SVG
#   + SEMCODIGO <causa>            no lugar do CODIGO, com o OK intacto (há `files` e nenhuma seção):
#                                    host-nao-github  repo.host não é github.com
#                                    repo-invalido    owner ou name fora de [A-Za-z0-9._-]+, ou `.`/`..`
#                                    codigo-suspeito  a varredura achou script, evento, link externo ou
#                                                     @import fora de cerca; o md é apagado, os SVGs ficam
#   + SEMDIFF <causa>              última linha do OK, só junto de um CODIGO, com <repo> dado e o md só
#                                  com permalinks:
#                                    git-falhou       <repo> não é repositório, ou o git falhou/estourou 20s
#                                                     (o git roda com GIT_CONFIG_GLOBAL=/dev/null: o
#                                                     safe.directory do usuário não vale, e clone de outro
#                                                     dono cai aqui)
#                                    sha-ausente      base.sha ou head.sha não existe no <repo>
#                                    sha-fora-do-pr   head.sha não é o HEAD do <repo> nem ancestral dele, ou
#                                                     base.sha não é ancestral do head.sha (stash, branch
#                                                     não enviada)
#                                    diff-grande      o diff passa de 20 MB
#                                    redacao-falhou   o redact saiu com erro sobre o diff
#   INVALIDO + linhas              exit 1  (uma linha `caminho: mensagem` por problema)
#   USO …                          exit 2
#   PULADO sem-timeout             exit 3  (sem `timeout` do GNU coreutils)
#   PULADO sem-redact              exit 3  (scripts/redact.sh ausente)
#   PULADO sem-bun                 exit 3
#   PULADO sem-gh                  exit 3
#   PULADO gh-timeout              exit 3  (`gh pr create --help` não respondeu em 20s)
#   PULADO gh-sem-attach           exit 3  (o `gh pr create` instalado não tem --attach)
#   PULADO plugin-incompleto       exit 3  (package.json, bun.lock ou render.ts faltam ao lado do script)
#   PULADO sem-cache               exit 3  (nem XDG_CACHE_HOME nem HOME, ou cache não gravável)
#   PULADO sem-hash                exit 3  (sem sha256sum nem shasum, ou digest quebrado)
#   PULADO sem-rede                exit 3  (bun install sem rede ou estourou o prazo)
#   PULADO install-falhou          exit 3  (bun install falhou por outro motivo; stderr traz o fim do log)
#   PULADO redacao-falhou          exit 3  (o redact saiu com erro)
#   PULADO redacao-alterou-grafo   exit 3  (a redação mudou o documento: segredo, JSON quebrado ou nó engolido)
#   PULADO tmpdir-com-espaco       exit 3  (o diretório temporário tem espaço no caminho)
#   PULADO nada-a-desenhar         exit 3  (nenhuma lens gerou SVG)
#   PULADO svg-suspeito            exit 3  (SVG com script, foreignObject, evento, @import ou link externo)
#   PULADO render-timeout          exit 3  (o render passou de 60s)
#   PULADO render-falhou           exit 3  (o render disse FALHOU, faltou diretório temporário ou a varredura do SVG
#                                           com tr/grep deu erro)
#   PULADO render-crash            exit 3  (o render caiu ou saiu fora do contrato; detalhe no stderr)
# Nada do repo é enviado a terceiros: o render é local; o único tráfego é o download das
# dependências do registry, por bun.lock.
# `bun` roda no diretório do cache (ou do staging, no install) e com ambiente limpo: bunfig.toml,
# .env e tokens do repo do usuário não chegam a ele.
set -uo pipefail
d=$(dirname "$0")
# O exit do require-timeout.sh encerra quem o carrega: testa num subshell para dar o token.
( . "$d/../../../scripts/require-timeout.sh" ) || { echo "PULADO sem-timeout"; exit 3; }
# shellcheck source=../../../scripts/redact.sh
. "$d/../../../scripts/redact.sh" || { echo "PULADO sem-redact"; exit 3; }

here=$(cd "$d" && pwd -P)
src=$here/pr-graph
graph=${1:-}
repo=${2:-}

if [ -z "$graph" ] || [ ! -f "$graph" ]; then
  echo "USO pr-graph.sh <graph.json> [<repo>]"
  exit 2
fi
command -v bun >/dev/null 2>&1 || { echo "PULADO sem-bun"; exit 3; }
command -v gh >/dev/null 2>&1 || { echo "PULADO sem-gh"; exit 3; }

# O `--attach` do `gh pr create` existe a partir da 2.99.0; sem ele o PR abriria sem a imagem.
help=$(timeout 20 gh pr create --help 2>&1); hrc=$?
[ "$hrc" -ne 124 ] || { echo "PULADO gh-timeout"; exit 3; }
case "$help" in *"--attach file"*) ;; *) echo "PULADO gh-sem-attach"; exit 3 ;; esac

for f in package.json bun.lock render.ts; do
  [ -f "$src/$f" ] || { echo "PULADO plugin-incompleto"; echo "faltando: $src/$f" >&2; exit 3; }
done
cache_root=${XDG_CACHE_HOME:-${HOME:+$HOME/.cache}}
[ -n "$cache_root" ] || { echo "PULADO sem-cache"; exit 3; }
if command -v sha256sum >/dev/null 2>&1; then digest() { sha256sum; }
elif command -v shasum >/dev/null 2>&1; then digest() { shasum -a 256; }
else echo "PULADO sem-hash"; exit 3; fi

# Cache por conteúdo: lock, manifesto ou render novos caem em outro diretório.
key=$(cat "$src/package.json" "$src/bun.lock" "$src/render.ts" | digest | cut -c1-16)
[ "${#key}" -eq 16 ] || { echo "PULADO sem-hash"; exit 3; }
base=$cache_root/groundfast/pr-graph
cache=$base/$key
clean_env() { env -i PATH="$PATH" HOME="${HOME:-}" TMPDIR="${TMPDIR:-/tmp}" "$@"; }
# diag: o que vai ao stderr passa por redact antes de qualquer corte.
diag() { REDACT_MAXCOL=400 redact | head -c 2500 >&2; }

# Instala num temporário e só então publica por mv: o cache com `.ok` está sempre completo,
# e duas sessões na mesma chave não pisam uma na outra.
if [ ! -f "$cache/.ok" ]; then
  (umask 077; mkdir -p "$base") || { echo "PULADO sem-cache"; exit 3; }
  stage=$(umask 077; mktemp -d "$base/.tmp.XXXXXX") || { echo "PULADO sem-cache"; exit 3; }
  cp "$src/package.json" "$src/bun.lock" "$src/render.ts" "$stage/" || {
    rm -rf "$stage"; echo "PULADO sem-cache"; exit 3
  }
  (cd "$stage" && clean_env timeout 120 bun install --frozen-lockfile > "$stage/.install.log" 2>&1)
  irc=$?
  if [ "$irc" -ne 0 ]; then
    why=install-falhou
    if [ "$irc" -eq 124 ] ||
      grep -Eiq 'unable to connect|ENOTFOUND|ECONNREFUSED|ECONNRESET|EAI_AGAIN|network|timed out|ETIMEDOUT|ConnectionRefused|ConnectionClosed|FailedToOpenSocket' "$stage/.install.log"; then
      why=sem-rede
    fi
    # Redige o log inteiro e só então fica com a cauda: cortar antes parte o segredo ao meio.
    { printf 'bun install saiu %s\n' "$irc"; REDACT_MAXCOL=400 redact < "$stage/.install.log" | tail -c 2000; } | diag
    rm -rf "$stage"
    echo "PULADO $why"
    exit 3
  fi
  rm -f "$stage/.install.log"
  : > "$stage/.ok"
  lock=$base/.lock.$key
  lock_held=0
  release_lock() {
    if [ "$lock_held" -eq 1 ]; then
      rmdir "$lock" 2>/dev/null || rm -rf "$lock"
      lock_held=0
    fi
  }
  trap 'release_lock; rm -rf "$stage"' EXIT
  trap 'exit 1' INT TERM HUP
  tries=0
  while [ "$lock_held" -eq 0 ]; do
    if (umask 077; mkdir "$lock" 2>/dev/null); then
      lock_held=1
      break
    fi
    [ ! -f "$cache/.ok" ] || break
    tries=$((tries + 1))
    if [ "$tries" -ge 100 ]; then
      echo "PULADO sem-cache"
      exit 3
    fi
    sleep 0.1
  done
  if [ "$lock_held" -eq 1 ]; then
    if [ ! -f "$cache/.ok" ]; then
      rm -rf "$cache"   # sobra incompleta: só dentro do lock da chave
      mv "$stage" "$cache"
    fi
    release_lock
  fi
  rm -rf "$stage"
  trap - EXIT INT TERM HUP
  [ -f "$cache/.ok" ] || { echo "PULADO sem-cache"; exit 3; }
fi

# Template explícito: o mktemp do macOS ignora TMPDIR sem ele.
tdir=${TMPDIR:-/tmp}; tdir=${tdir%/}   # o render normaliza "//" no caminho que imprime
tmpl=$tdir/pr-graph.XXXXXX
redacted=$(mktemp "$tmpl") || { echo "PULADO render-falhou"; exit 3; }
diffr=$(mktemp "$tmpl") || { rm -f "$redacted"; echo "PULADO render-falhou"; exit 3; }
out=$(mktemp -d "$tmpl") || { rm -f "$redacted" "$diffr"; echo "PULADO render-falhou"; exit 3; }
trap 'rm -f "$redacted" "$diffr"' EXIT
case "$out" in *[[:space:]]*) rm -rf "$out"; echo "PULADO tmpdir-com-espaco"; exit 3 ;; esac

# O documento vem do agente, que leu texto do repo: redige antes de validar. Redação que muda
# qualquer byte (segredo, aspa engolida, nó que some num JSON minificado) deixa de ser o grafo
# que o agente escreveu: o diagrama não sai.
# Redact quebrado não redige a própria saída de erro: ela fica de fora, e o motivo é este token.
if ! REDACT_MAXCOL=1000000 redact < "$graph" > "$redacted" 2>/dev/null; then
  echo "o redact saiu com erro; a saída de erro dele fica de fora, porque não dá para redigi-la" >&2
  rm -rf "$out"; echo "PULADO redacao-falhou"; exit 3
fi
# O redact fecha a última linha com \n: o original sem \n final é comparado com ele acrescentado.
if ! cmp -s <(cat "$graph"; [ -z "$(tail -c 1 "$graph")" ] || echo) "$redacted"; then
  # Só o lado já redigido vai ao stderr (número da linha e a linha como o redact a deixou).
  { echo "a redação alterou estas linhas do grafo (já redigidas):"
    awk 'NR==FNR { a[FNR] = $0; next } a[FNR] != $0 { print FNR ": " $0 }' \
      <(cat "$graph"; [ -z "$(tail -c 1 "$graph")" ] || echo) "$redacted" | head -n 20; } | diag
  rm -rf "$out"; echo "PULADO redacao-alterou-grafo"; exit 3
fi

# Diff do repo: texto de terceiros. Redige inteiro (REDACT_MAXCOL alto: o corte de linha parte o segredo)
# antes de o render recortar por componente; git com argv fixo e shas hex validados, sem shell.
semdiff=
diffarg=()
if [ -n "$repo" ]; then
  shas=$(cd "$cache" && clean_env timeout 20 bun --no-install -e \
    'const d = JSON.parse(await Bun.file(process.argv[1]).text()); console.log(d.provenance.base.sha, d.provenance.head.sha)' \
    "$redacted" 2>/dev/null) || shas=
  base_sha=${shas%% *}; head_sha=${shas#* }
  # Sem sha hex o grafo é inválido: o render dá o INVALIDO, e o diff não entra.
  if [[ "$base_sha" =~ ^[0-9a-f]{7,40}$ && "$head_sha" =~ ^[0-9a-f]{7,40}$ ]]; then
    git_() { clean_env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 timeout 20 git -C "$repo" "$@"; }
    if ! git_ rev-parse --git-dir >/dev/null 2>&1; then semdiff=git-falhou
    elif ! git_ cat-file -e "${base_sha}^{commit}" 2>/dev/null || ! git_ cat-file -e "${head_sha}^{commit}" 2>/dev/null; then semdiff=sha-ausente
    # Existir no clone não basta: commit de stash ou de branch não enviada levaria conteúdo do clone ao corpo
    # do PR. O head é o HEAD do <repo> ou ancestral dele (o diagrama roda antes do push: sem exigir ref remota),
    # e a base é ancestral do head.
    elif ! git_ merge-base --is-ancestor "$head_sha" HEAD 2>/dev/null || ! git_ merge-base --is-ancestor "$base_sha" "$head_sha" 2>/dev/null; then semdiff=sha-fora-do-pr
    else
      raw=$(mktemp "$tmpl") || { rm -rf "$out"; echo "PULADO render-falhou"; exit 3; }
      git_ -c core.quotepath=false diff --no-color --no-ext-diff --no-textconv -U3 --find-renames \
        --src-prefix=a/ --dst-prefix=b/ "$base_sha" "$head_sha" 2>/dev/null | head -c 20000001 > "$raw"
      drc=${PIPESTATUS[0]}
      # 141: o head cortou o diff no teto e o git levou SIGPIPE; o tamanho decide logo abaixo.
      if [ "$drc" -ne 0 ] && [ "$drc" -ne 141 ]; then semdiff=git-falhou
      elif [ "$(wc -c < "$raw")" -gt 20000000 ]; then semdiff=diff-grande
      elif REDACT_MAXCOL=1000000 redact < "$raw" > "$diffr" 2>/dev/null; then diffarg=("$diffr")
      else semdiff=redacao-falhou; fi
      rm -f "$raw"
    fi
  fi
fi

result=$(cd "$cache" && clean_env timeout 60 bun --no-install "$cache/render.ts" "$redacted" "$out" ${diffarg[@]+"${diffarg[@]}"} 2>"$out/.stderr")
rc=$?
first=${result%%
*}
fail() { # fail <token> — diagnóstico no stderr (redige antes de cortar), token no stdout
  { printf 'render saiu %s: %s\n' "$rc" "$(printf '%s' "$result" | head -n 3)"; cat "$out/.stderr"; } | diag
  rm -rf "$out"; echo "PULADO $1"; exit 3
}
[ "$rc" -ne 124 ] || fail render-timeout
case "$rc:$first" in
  0:OK)
    svgs=()
    semcodigo=
    while IFS= read -r line; do
      case "$line" in
        "SEMCODIGO "*) semcodigo=${line#SEMCODIGO } ;;
        *) svgs+=("$line") ;;
      esac
    done < <(printf '%s\n' "$result" | sed 1d)
    [ "${#svgs[@]}" -gt 0 ] || fail render-crash
    # SVG que o agente vai anexar a um PR: nada de script, evento em tag, @import ou link externo.
    # Procura em tags (`<[^>]*`), nunca no texto dos labels, e junta as linhas antes.
    pat='<script|<foreignObject|javascript:|<[^>]*[[:space:]"'\'']on[a-z]+[[:space:]]*=|<[^>]*href[[:space:]]*=[[:space:]]*["'\'']?(https?:)?//|url\(["'\'']?(https?:)?//|@import'
    # scan_file <arquivo> <rótulo> [cercas] — junta as linhas e procura $pat; 0 limpo · 1 achou (diagnóstico
    # no stderr) · grep quebrado é fail global. Com `cercas`, o conteúdo de blocos ``` fica de fora: no GitHub
    # é texto literal (diff de HTML ou JS), e cerca sem fim vira `<script` para a varredura achar.
    scan_file() {
      local content hits grc
      if [ "${3:-}" = cercas ]; then
        content=$(awk '
          fence == 0 && match($0, /^`+/) && RLENGTH >= 3 { fence = RLENGTH; next }
          fence > 0 { if (match($0, /^`+/) && RLENGTH >= fence && substr($0, RLENGTH + 1) ~ /^[ \t]*$/) fence = 0; next }
          { print }
          END { if (fence > 0) print "<script cerca sem fim" }' < "$1" | tr '\n\r' '  ') || fail render-falhou
      else
        content=$(tr '\n\r' '  ' < "$1") || fail render-falhou
      fi
      hits=$(printf '%s' "$content" | grep -Eio "$pat"); grc=$?   # 0 achou · 1 limpo · 2+ grep quebrou
      case "$grc" in
        1) return 0 ;;
        0) printf '%s suspeito %s: %s\n' "$2" "$1" "$hits" | diag; return 1 ;;
        *) fail render-falhou ;;
      esac
    }
    for svg in "${svgs[@]}"; do
      case "$svg" in "$out"/*.svg) ;; *) fail render-crash ;; esac
      [ -f "$svg" ] || fail render-crash
      scan_file "$svg" svg || fail svg-suspeito
    done
    # Achado no md não derruba os SVGs: o md sai, o aviso fica.
    md=$out/codigo.md
    if [ -f "$md" ] && ! scan_file "$md" codigo cercas; then
      rm -f "$md"; semcodigo=codigo-suspeito
    fi
    rm -f "$out/.stderr"
    printf 'OK %s\n' "${svgs[*]}"
    if [ -f "$md" ]; then printf 'CODIGO %s\n' "$md"
    elif [ -n "$semcodigo" ]; then printf 'SEMCODIGO %s\n' "$semcodigo"; fi
    # Sem codigo.md não há onde o diff entrar: SEMDIFF só acompanha um CODIGO.
    [ -z "$semdiff" ] || [ ! -f "$md" ] || printf 'SEMDIFF %s\n' "$semdiff" ;;
  1:INVALIDO)
    printf '%s\n' "$result" | REDACT_MAXCOL=400 redact
    rm -rf "$out"
    exit 1 ;;
  3:NADA) rm -rf "$out"; echo "PULADO nada-a-desenhar"; exit 3 ;;
  4:FALHOU*) fail render-falhou ;;
  *) fail render-crash ;;
esac
