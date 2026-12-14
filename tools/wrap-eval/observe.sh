#!/usr/bin/env bash
# Envia payloads já preparados ao TypeSafe. Nunca imprime a chave. O corpo de
# uma resposta 200 também não sai; o de um erro HTTP sai truncado no stderr, com
# a chave mascarada, porque sem ele o operador não sabe qual campo foi recusado.
# Uso: observe.sh --authorize-network <requests-dir> <responses-dir>
set -euo pipefail
[ "${1:-}" = --authorize-network ] || { echo "recusado: falta --authorize-network" >&2; exit 2; }
shift
req=${1:?requests}
out=${2:?responses}
[ -n "${TYPESAFE_API_KEY:-}" ] || { echo "TYPESAFE_API_KEY ausente" >&2; exit 2; }
# A chave é escrita crua num arquivo lido por `-H @`: uma quebra de linha nela
# vira um cabeçalho extra que ninguém declarou.
case $TYPESAFE_API_KEY in
  *[!A-Za-z0-9._-]*) echo "TYPESAFE_API_KEY com caractere fora da forma esperada" >&2; exit 2 ;;
esac
[ -d "$req" ] || { echo "requests ausente" >&2; exit 2; }
# Diretório novo: resposta de rodada anterior não pode ser pontuada como desta.
mkdir -m 700 "$out" || { echo "responses precisa ser novo: $out" >&2; exit 2; }
tmp=$(mktemp -p "$out")
# A chave não entra no argv do curl: `ps` a exporia a outro processo do mesmo
# usuário enquanto a requisição corre. O arquivo fica fora de "$out", que é o
# artefato da rodada e vai ser listado, copiado ou anexado.
keydir=$(mktemp -d)
trap 'rm -rf "$keydir"; rm -f "$tmp"' EXIT
hdr=$keydir/header
redact=$keydir/redact.sed
# O `mktemp -d` dá 700 ao diretório, mas os arquivos nasceriam 644 sob o umask
# padrão: a chave em repouso não pode depender de uma camada só.
# A máscara também é um arquivo, e não um argumento: `sed "s/$CHAVE/.../"`
# colocaria a chave no argv, que é justamente o que o `-H @` acima evita.
(umask 077
 printf 'Authorization: Bearer %s\n' "$TYPESAFE_API_KEY" >"$hdr"
 printf 's|%s|[REDACTED]|g\n' "$TYPESAFE_API_KEY" >"$redact")
# Glob sem match não itera: sem este guard o script sai verde com ok=0 e o
# replay depois marca todos os casos como review, como se o modelo tivesse
# ficado incerto em vez de nada ter sido enviado.
set -- "$req"/*.json
[ -f "$1" ] || { echo "nenhum payload .json em $req" >&2; exit 2; }
ok=0
fail=0
total=$#
for f in "$@"; do
  id=$(basename "$f" .json)
  # Entrada não-regular (diretório, link pendurado) conta como falha: sumir em
  # silêncio deixaria o caso ausente virar `review` no replay, como se fosse
  # incerteza do modelo.
  #
  # O link simbólico sai antes, com motivo próprio: `-f` segue o link, e o
  # `--data-binary @` abaixo mandaria o alvo pela rede. Quem escreve em `$req`
  # entre o `prepare` e aqui escolheria o arquivo exfiltrado, e um token
  # conflado mandaria procurar payload corrompido em vez do link.
  if [ -L "$f" ]; then
    fail=$((fail + 1))
    echo "$id skipped_symlink"
    continue
  fi
  if [ ! -f "$f" ]; then
    fail=$((fail + 1))
    echo "$id skipped_not_regular_file"
    continue
  fi
  rc=0
  code=$(curl -sS --max-time 20 -o "$tmp" -w '%{http_code}' \
    -H @"$hdr" \
    -H "Content-Type: application/json" \
    -X POST "${TYPESAFE_BASE_URL:-https://api.typesafe.ai}/v1/systemone" \
    --data-binary @"$f") || rc=$?
  if [ "$rc" != 0 ]; then
    fail=$((fail + 1))
    echo "$id curl_exit_$rc"
  elif [ "$code" = 200 ] && [ ! -s "$tmp" ]; then
    # 200 com corpo vazio (proxy, corte) não é resposta: falhar aqui mantém a
    # causa perto da origem, em vez de virar erro de schema no replay.
    fail=$((fail + 1))
    echo "$id empty_body"
  elif [ "$code" = 200 ]; then
    mv "$tmp" "$out/$id.json"
    chmod 600 "$out/$id.json"
    tmp=$(mktemp -p "$out")
    ok=$((ok + 1))
    echo "$id 200"
  else
    fail=$((fail + 1))
    echo "$id HTTP_${code:-err}"
    # O corpo do erro é a única pista de qual campo a API recusou, e ele é
    # sobrescrito na próxima iteração: sem isto, 64 casos saem como HTTP_400 e
    # repetir a rodada não recupera a explicação. Vai para stderr, fora do
    # diretório da rodada, truncado — e com a chave mascarada, porque gateway
    # que ecoa a requisição devolve o `Authorization` dentro do corpo.
    # Mascarar antes de truncar: cortar primeiro parte a chave ao meio, e o
    # pedaço que sobra não casa mais o padrão — sai limpo no stderr.
    sed -f "$redact" "$tmp" | head -c 400 >&2 || true
    echo >&2
  fi
done
echo "observe ok=$ok fail=$fail total=$total"
[ "$ok" -gt 0 ] && [ "$fail" -eq 0 ]
