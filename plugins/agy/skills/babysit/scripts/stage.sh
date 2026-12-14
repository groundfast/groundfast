#!/usr/bin/env bash
# Faz stage dos caminhos lidos da entrada padrão, um por linha.
# Uso:  stage.sh <<'--PATHS--'
#       caminho/um.ts
#       caminho/dois.ts
#       --PATHS--
#
# O delimitador começa com `-` porque caminho iniciado em `-` é recusado abaixo:
# nenhum caminho válido consegue encerrar o heredoc. Com um delimitador comum,
# um arquivo chamado `PATHS` na raiz ficaria instageável e a linha seguinte
# viraria comando.
#
# Existe porque o caminho de um achado vem do GitHub (`.path` da thread), e
# `a';id;#` é um nome de arquivo legal no git: montar `git add -- <path>` no
# shell tem o mesmo modo de falha que montar `git switch '<branch>'`. Num
# heredoc de delimitador entre aspas nada é interpolado, e a aspa simples do
# nome é só mais um caractere.
set -uo pipefail
[ $# -eq 0 ] || { echo "stage.sh lê caminhos da stdin (heredoc <<'--PATHS--'), não de argv" >&2; exit 2; }
# Laço em vez de mapfile (bash 3.2 do macOS); a última linha sem \n entra igual.
paths=()
while IFS= read -r line || [ -n "$line" ]; do paths+=("$line"); done
[ "${#paths[@]}" -gt 0 ] || { echo "nenhum caminho na entrada padrão" >&2; exit 2; }

clean=()
for p in "${paths[@]}"; do
  [ -n "$p" ] || continue
  case "$p" in
    -*) echo "caminho começando com '-' recusado: $p" >&2; exit 2 ;;
    *) clean+=("$p") ;;
  esac
done
[ "${#clean[@]}" -gt 0 ] || { echo "nenhum caminho utilizável" >&2; exit 2; }

# Literal: depois do `--` o git ainda lê pathspec — `*` casaria todo arquivo e
# `:(glob)**` é magic. O caminho do achado é um arquivo, nunca um padrão.
git --literal-pathspecs add -- "${clean[@]}" || exit $?
printf 'staged (%s):\n' "${#clean[@]}"
git diff --cached --name-only
