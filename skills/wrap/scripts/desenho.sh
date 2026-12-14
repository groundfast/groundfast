#!/usr/bin/env bash
# Conferência do desenho no fim do wrap. Uso: desenho.sh <worktree>
# Só lê: roda o verify.sh do blueprint SEM --fix (que nunca escreve) e traduz o veredito em tokens,
# um por causa, uma linha cada. Nunca chama o blueprint para gerar: regenerar é decisão de uma pessoa.
#   SEM-DESENHO               nenhum .md de docs/architecture/ com seção Evidências        exit 0
#   EM-DIA                    todas as provas conferem e nenhuma peça ficou sem caixa      exit 0
#   MOVIDA <n>                provas que só mudaram de linha: o `--fix` do blueprint resolve   exit 0
#   REGENERAR <camadas>       prova quebrada ou peça sem caixa; camadas separadas por vírgula    exit 0
#                             (`REGENERAR <camadas> --path <p>` se o desenho salvo é de um recorte)
#   SEM-CAMADA <md>           achado em .md que não é runtime.md, assembly.md nem flows.md    exit 0
#   FALHOU <motivo>           o verify não concluiu (USO, PULADO, INVALIDO, saída ilegível)     exit 3
#   FALHOU recorte-invalido   REGENERAR com inventory.json ilegível ou `path` fora do padrão   exit 3
#   USO …                     argumento inválido                                              exit 2
# MOVIDA, REGENERAR e SEM-CAMADA podem vir juntos (uma linha por causa); EM-DIA e FALHOU vêm sós.
# Camada por achado: quebrada -> a do .md citado (runtime.md = runtime, assembly.md = assembly,
# flows.md = flows).
# sem-caixa -> runtime, a camada que vira nó cada peça do inventário (o agente dela usa o id da
# peça); sem runtime.md no desenho, assembly. FALHOU nunca vira EM-DIA: verify mudo ou fora do
# contrato é falha, não ausência de achado. Saída do verify é dado do repo: só a primeira linha
# entra em FALHOU, sem caractere de controle.
set -uo pipefail

[ $# -eq 1 ] && [ -n "$1" ] && [ -d "$1" ] || { echo "USO desenho.sh <worktree>"; exit 2; }
here=$(cd "$(dirname "$0")" && pwd -P)
wt=$(cd "$1" && pwd -P)
bp=$here/../../blueprint/scripts
[ -f "$bp/verify.sh" ] && [ -f "$bp/preflight.sh" ] || { echo "FALHOU blueprint-ausente"; exit 3; }

falhou() { printf 'FALHOU %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177' | cut -c1-200)"; exit 3; }

# Critério de "tem desenho" = o do preflight do blueprint, não uma cópia dele.
pre=$(cd "$wt" && bash "$bp/preflight.sh" 2>/dev/null) || falhou "preflight-falhou"
case "$(printf '%s\n' "$pre" | sed -n 's/^Desenho existente: //p')" in
  ausente) echo "SEM-DESENHO"; exit 0 ;;
  docs/architecture/) ;;
  *) falhou "preflight-ilegivel" ;;
esac

rc=0; out=$(bash "$bp/verify.sh" "$wt" 2>/dev/null) || rc=$?
head=$(printf '%s\n' "$out" | sed -n 1p)
case "$rc:$head" in
  2:"USO sem-desenho") echo "SEM-DESENHO"; exit 0 ;;
  0:OK\ *) echo "EM-DIA"; exit 0 ;;
  1:DIVERGE\ *) ;;
  *) falhou "${head:-sem-saida} (exit $rc)" ;;
esac

mov=$(printf '%s\n' "$out" | awk -F'\t' 'NR > 1 && $1 == "movida"' | wc -l | tr -d ' ')
tem_rt=0; [ -f "$wt/docs/architecture/runtime.md" ] && tem_rt=1
camadas=""
sem=""
# Um achado de cada vez: quebrada traz o .md na coluna 2; sem-caixa não traz.
while IFS=$'\t' read -r tipo md _; do
  case "$tipo" in
    quebrada)
      case "${md##*/}" in
        runtime.md) camadas="$camadas runtime" ;;
        assembly.md) camadas="$camadas assembly" ;;
        flows.md) camadas="$camadas flows" ;;
        *) sem="$sem"$'\n'"$(printf '%s' "$md" | tr -d '\000-\037\177 ' | cut -c1-120)" ;;
      esac ;;
    sem-caixa)
      if [ "$tem_rt" -eq 1 ]; then camadas="$camadas runtime"; else camadas="$camadas assembly"; fi ;;
  esac
done < <(printf '%s\n' "$out" | sed 1d)

lista=""
for c in runtime assembly flows; do
  case " $camadas " in
    *" $c "*) lista="${lista:+$lista,}$c" ;;
  esac
done
# Desenho de recorte: o blueprint recusa regenerar sem o mesmo --path (#243). Leitura estrita: arquivo
# regular com 1 documento objeto; `path` ausente/null = repo inteiro, string no padrão = recorte.
sufixo=""
if [ -n "$lista" ]; then
  inv=$wt/docs/architecture/inventory.json
  { [ ! -L "$inv" ] && [ -f "$inv" ]; } || falhou "recorte-invalido"
  p=$(jq -sr 'if length == 1 and (.[0] | type) == "object" then .[0] else error("x") end
    | (if has("path") then .path else null end) | if . == null then "" elif type == "string" and . != "" then . + "x" else error("x") end' "$inv" 2>/dev/null) || falhou "recorte-invalido"
  if [ -n "$p" ]; then
    p=${p%x}   # o "x" do jq guarda a quebra de linha final, que o $(...) comeria
    case "$p" in *..*) falhou "recorte-invalido" ;; esac
    [[ "$p" =~ ^[A-Za-z0-9._@+/-]+$ ]] || falhou "recorte-invalido"
    sufixo=" --path $p"
  fi
fi
[ "$mov" -gt 0 ] && echo "MOVIDA $mov"
[ -n "$lista" ] && echo "REGENERAR $lista$sufixo"
printf '%s\n' "$sem" | sed '/^$/d' | sort -u | while IFS= read -r m; do echo "SEM-CAMADA $m"; done
# DIVERGE sem nenhuma causa que eu reconheça: falha, nunca silêncio.
[ "$mov" -gt 0 ] || [ -n "$lista" ] || [ -n "${sem//[$'\n']/}" ] || falhou "diverge-sem-achado"
exit 0
