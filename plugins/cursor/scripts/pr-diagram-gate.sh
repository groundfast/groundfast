#!/usr/bin/env bash
# Hook do shell em cada host (Claude Code, Codex, Grok Build/Cursor, Antigravity e, pela extensão, Pi):
# recusa o `gh pr create` (e o alias `gh pr new`) de mudança com 3+ arquivos cujo corpo não traz o
# diagrama do /pr nem a linha `diagrama: pulado: <motivo>` com motivo aceito. A regra mora em
# pr-diagram.sh; aqui só se lê o comando.
# Formas lidas, as que um agente usa: o gh no começo de uma linha, com `cd <dir> && ` e `timeout N`
# opcionais na frente e continuação com `\`; corpo por `--body-file`/`-F <arquivo>`, `--body 'texto'`
# ou `"texto"` sem expansão, e `--body "$(cat <<'EOF' … EOF)"`. Qualquer outra forma passa sem checagem,
# como passa sem jq, fora de repo ou com corpo que só existe na execução: defeito da trava não prende
# PR de ninguém.
# Stdin: o JSON do hook, com o comando onde o host o põe: `tool_input.command` (Claude Code, Codex, Pi),
# `toolInput.command` (terminal do Grok Build), `command` (janela de agentes do Grok Build) ou
# `toolCall.args.CommandLine` (Antigravity). O diretório é o da chamada quando ela o nomeia
# (`toolCall.args.Cwd`, `toolInput.cwd`, `tool_input.cwd`) e, sem ele, o `cwd` da sessão.
# O texto do comando é dado: nada dele é avaliado.
# Saída, pelo argumento opcional com o host:
#   (nenhum)  exit 2 recusa, com o motivo no stderr, que o modelo lê; exit 0 passa. Claude Code, Codex, Pi.
#   cursor    sempre exit 0 e um JSON no stdout: `permission` para a janela de agentes, que bloqueia
#             resposta inválida, e, na recusa, também `decision` para o terminal, que ignora `permission`
#             em hook de plugin.
#   agy       sempre exit 0 e o JSON `decision` do Antigravity.
# Host desconhecido passa, como todo defeito da trava.
set -uo pipefail
case ${1-} in
  '') ;;
  cursor) deny='{permission: "deny", user_message: $m, agent_message: $m, decision: "deny", reason: $m}' allow='{"permission":"allow"}' ;;
  agy) deny='{decision: "deny", reason: $m}' allow='{"decision":"allow"}' ;;
  *) exit 0 ;;
esac
if [ -n "${allow-}" ]; then
  # O veredito é o do modo sem argumento, num filho que herda o stdin; aqui só muda a forma da resposta.
  why=$("$0" 2>&1 >/dev/null)
  [ $? -eq 2 ] && [ -n "$why" ] && jq -cn --arg m "$why" "$deny" && exit 0
  printf '%s\n' "$allow"
  exit 0
fi
input=$(cat)
# Fast-exit antes de chamar jq/mktemp para comandos Bash comuns (sem `gh pr create`/`gh pr new`).
case $input in
  *gh*pr*create*|*gh*pr*new*) ;;
  *) exit 0 ;;
esac

here=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=SCRIPTDIR/pr-diagram.sh
. "$here/pr-diagram.sh"

cmd=$(printf '%s' "$input" | jq -r \
  '.tool_input.command // .toolInput.command // .command // .toolCall.args.CommandLine // empty' 2>/dev/null)
# Diretório da chamada, relativo ao da sessão quando não é absoluto; vazio conta como ausente.
cwd=$(printf '%s' "$input" | jq -r '
  def dir: strings | select(. != "");
  (.cwd | dir) as $sessao
  | [.toolCall.args.Cwd, .toolInput.cwd, .tool_input.cwd | dir][0] as $chamada
  | if $chamada == null then $sessao elif ($chamada | startswith("/")) then $chamada else $sessao + "/" + $chamada end
  // empty' 2>/dev/null)
[ -n "$cmd" ] && [ -n "$cwd" ] || exit 0
cmd=${cmd//$'\\\n'/ }  # continuação de linha

# Uma palavra: 'aspas simples', "aspas duplas" sem expansão nem escape, ou solta. Valor = grupos 2+3+4.
w_re=$'(\'([^\']*)\'|"([^"$`\\\\]*)"|([^[:space:]\'"$`;&|<>()]+))'
gh_re="^[[:space:]]*(cd[[:space:]]+$w_re[[:space:]]*&&[[:space:]]*)?(timeout[[:space:]]+[0-9]+[smh]?[[:space:]]+)?(rtk[[:space:]]+(proxy[[:space:]]+)?)?gh[[:space:]]+pr[[:space:]]+(create|new)([[:space:]]|\$)"
hd_re=$'(^|[[:space:]])(--body|-b)(=|[[:space:]]+)"\\$\\(cat[[:space:]]+<<[[:space:]]*(\'([^\']+)\'|"([^"]+)"|\\\\?([A-Za-z0-9_.-]+))'

# O caminho como o shell o abre a partir de `dir`: `~/`, absoluto ou relativo.
abs() {
  case $1 in
    '~' | '~/'*)
      case ${2-}:${3-} in \'*:*|\"*:*|*:=) printf '%s' "$dir/$1" ;; *) printf '%s' "$HOME${1#'~'}" ;; esac ;;
    /*) printf '%s' "$1" ;;
    *) printf '%s' "$dir/${1#./}" ;;
  esac
}
# $1 com o miolo de cada trecho entre aspas trocado por `_`, no mesmo comprimento: o que está entre
# aspas é valor, não flag. Aspa escapada (`'\''`, e `\"` dentro de aspas duplas) não abre nem fecha trecho;
# aspa sem par encerra a máscara.
mask() {
  local s=$1 out= q fill q_re=$'^(([^\'"\\\\]|\\\\.)*)(\'[^\']*\'|"([^"\\\\]|\\\\.)*")'
  while [[ $s =~ $q_re ]]; do
    q=${BASH_REMATCH[3]} fill=${BASH_REMATCH[3]//?/_}
    out+=${BASH_REMATCH[1]}${q:0:1}${fill:2}${q: -1}
    s=${s:${#BASH_REMATCH[0]}}
  done
  local open_re=$'^(([^\'"\\\\]|\\\\.)*)([\'"])(.*)$'
  if [[ $s =~ $open_re ]]; then
    fill=${BASH_REMATCH[4]//?/_}
    s=${BASH_REMATCH[1]}${BASH_REMATCH[3]}$fill
  fi
  printf '%s' "$out$s"
}
# Os valores de cada ocorrência das flags em $2 (regex) no texto $1, no array `vals`; `v` = o último,
# exit 1 se não há. A flag é procurada fora das aspas; o valor vem do texto original.
flag() {
  local s re off=0 m w separator raw found=1
  s=$(mask "$1")
  re="(^|[[:space:]])($2)(=|[[:space:]]+)$w_re"
  v= v_raw= v_separator= vals=()
  while [[ $s =~ $re ]]; do
    m=${BASH_REMATCH[0]} w=${#BASH_REMATCH[4]} separator=${BASH_REMATCH[3]}
    s=${s#*"$m"}
    off=$((${#1} - ${#s}))
    case ${1:off:1} in ''|[[:space:]]) ;; *) v=; vals=(); return 1 ;; esac
    # Valor com expansão só existe na execução.
    raw=${1:off-w:w}
    [[ $raw =~ ^$w_re$ ]] || { v=; vals=(); return 1; }
    v=${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]} found=0
    v_raw=$raw v_separator=$separator
    vals+=("$v")
  done
  return $found
}
# Flag que não cria nada no texto $1, fora das aspas e antes do próximo comando.
nocreate() {
  [[ " $(mask "$(gh_args "$1")")" =~ [[:space:]](-h|--help|-w|--web|--dry-run)([[:space:]=]|$) ]]
}

# $1 (os argumentos do gh, sem o prefixo) até o primeiro ; & ou | fora das aspas. Sem o prefixo porque o
# `&&` de um `cd <dir> &&` cortaria o gh inteiro (#277).
gh_args() {
  local c
  c=$(mask "$1"); c=${c%%[;&|]*}
  printf '%s' "${1:0:${#c}}"
}

hay=$(mktemp "${TMPDIR:-/tmp}/pr-diagram-gate.XXXXXX") || exit 0
trap 'rm -f "$hay"' EXIT

# O veredito do gh da linha $1 de `lines`: 0 passa, 2 recusa com o motivo no stderr.
judge() {
  local i=$1 line=${lines[$1]} dir=$cwd rest ftext k title= title_var=0 base= head= body= attached=0 paths= verdict
  [[ $line =~ $gh_re ]] || return 0
  local pre=${BASH_REMATCH[0]}
  [ -z "${BASH_REMATCH[1]}" ] || dir=$(abs "${BASH_REMATCH[3]}${BASH_REMATCH[4]}${BASH_REMATCH[5]}" "${BASH_REMATCH[2]}")
  # Daqui em diante, só os argumentos do gh: nenhum texto do `judge` leva o `pre`, cujo `cd <dir> &&`
  # cortaria o gh no corte abaixo e cuja palavra do `cd` seria lida como flag (#277).
  local tail=${line:${#pre}} own search
  rest=$tail
  for ((k = i + 1; k < ${#lines[@]}; k++)); do rest+=$'\n'${lines[k]}; done

  # Só o próprio comando: depois do gh, a linha corta no primeiro ; & ou | fora das aspas, e a flag de outro
  # comando não é dele. `&&` entre aspas é valor e não corta.
  own=$(gh_args "$tail")
  [ "$own" = "$tail" ] && search=$rest || search=$own
  nocreate "$own" && return 0
  # O corpo primeiro: as flags podem vir depois dele, na linha que o fecha (`ftext` = os argumentos + essa).
  ftext=$own
  if flag "$own" '--body-file|-F'; then
    body=$(abs "$v" "$v_raw" "$v_separator")
    [ -f "$body" ] && [ -r "$body" ] || return 0
    # Arquivo citado antes no mesmo comando pode ser reescrito por ele: o corpo só existe na execução.
    for ((k = 0; k < i; k++)); do
      [[ ${lines[k]} == *"$v"* || ${lines[k]} == *"$body"* ]] && return 0
    done
  elif [[ $(mask "$own") =~ (^|[[:space:]])(--body|-b)(=|[[:space:]]+)\" ]] && [[ $own =~ $hd_re ]]; then
    # BASH_REMATCH é o do `$hd_re` do elif, o último `=~` dele.
    local delim=${BASH_REMATCH[5]}${BASH_REMATCH[6]}${BASH_REMATCH[7]}
    # Delimitador sem aspas ou escape permite expansão do corpo em tempo de execução.
    case ${BASH_REMATCH[4]} in \'*|\"*|\\*) ;; *) return 0 ;; esac
    : >"$hay"
    for ((k = i + 1; k < ${#lines[@]}; k++)); do
      [ "${lines[k]}" != "$delim" ] || break
      printf '%s\n' "${lines[k]}" >>"$hay"
    done
    [ "$k" -lt "${#lines[@]}" ] || return 0  # heredoc sem fim
    local close=${lines[k + 1]-}
    nocreate "${close#*\"}" && return 0  # depois da aspa que fecha o `$(…)`
    ftext+=" $close"
    body=$hay
  elif [[ $(mask "$search") =~ ^([^$'\n']*[[:space:]])?(--body|-b)(=|[[:space:]]+)$w_re ]]; then  # na linha do gh; o valor pode ter várias
    local m=${BASH_REMATCH[0]} w=${#BASH_REMATCH[4]}
    [[ ${search:${#m}-w:w} =~ ^$w_re$ ]] || return 0  # corpo com expansão
    printf '%s\n' "${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}" >"$hay"
    # O gh com o corpo inteiro, e não só a linha dele: assim as aspas do corpo fecham no ftext.
    # Do texto original: `m` é mascarado, e o título entre aspas viraria `_`.
    local after=${search:${#m}} o=${search:0:${#m}}
    nocreate "${after%%$'\n'*}" && return 0
    ftext="${o//$'\n'/ } ${after%%$'\n'*}"
    body=$hay
  else
    return 0  # sem corpo, ou corpo com expansão: só existe na execução
  fi

  # O comando seguinte não fornece flags para este gh.
  ftext=$(gh_args "$ftext")
  # Títulos repetidos ficam fora da forma simples, sem escolher uma expansão desconhecida.
  local titles=0 title_flags
  title_flags=$(mask "$ftext")
  while [[ $title_flags =~ (^|[[:space:]])(--title|-t)(=|[[:space:]]) ]]; do
    titles=$((titles + 1)); title_flags=${title_flags#*"${BASH_REMATCH[0]}"}
  done
  [ "$titles" -le 1 ] || return 0

  # `title_var`: há título, mas com expansão, que só se conhece na execução.
  [[ $(mask "$ftext") =~ (^|[[:space:]])(--title|-t)(=|[[:space:]]) ]] && title_var=1
  flag "$ftext" '--title|-t' && title=$v title_var=0
  # Sem --title, o --fill tira o título do commit: também só se conhece na execução.
  if [ -z "$title" ] && [[ $(mask "$ftext") =~ (^|[[:space:]])(-f|--fill|--fill-first|--fill-verbose)([[:space:]=]|$) ]]; then
    title_var=1
  fi
  # Um repo explícito ou refs expansíveis não são comprováveis pelo checkout atual.
  [[ $(mask "$ftext") =~ (^|[[:space:]])(--repo|-R)(=|[[:space:]]) ]] && return 0
  if flag "$ftext" '--base|-B'; then base=$v
  elif [[ $(mask "$ftext") =~ (^|[[:space:]])(--base|-B)(=|[[:space:]]) ]]; then return 0; fi
  if flag "$ftext" '--head|-H'; then head=$v
  elif [[ $(mask "$ftext") =~ (^|[[:space:]])(--head|-H)(=|[[:space:]]) ]]; then return 0; fi
  local a mf na=0
  mf=$(mask "$ftext")
  while [[ $mf =~ (^|[[:space:]])--attach(=|[[:space:]]) ]]; do
    na=$((na + 1)) mf=${mf#*"${BASH_REMATCH[0]}"}
  done
  flag "$ftext" '--attach' || vals=()
  [ "$na" -le "${#vals[@]}" ] || return 0  # anexo com expansão: só se conhece na execução
  if [ "${#vals[@]}" -gt 0 ]; then
    for a in "${vals[@]}"; do
      case $a in *.svg | *.svg'#'*) attached=$((attached + 1)); paths+=$a$'\n' ;; esac
    done
  fi

  verdict=$(pr_diagram "$dir" "$base" "$head" "$body" "$attached" "$title" "$paths")
  [ $? -eq 1 ] || return 0
  # Título com variável só se conhece na execução: o `release` dele não se decide aqui.
  [ "$verdict$title_var" != 'DIAGRAMA release-sem-titulo1' ] || return 0
  skip="A linha do corpo para diagrama pulado é \`diagrama: pulado: <motivo>\`, com um motivo do pr-graph.md (o \`PULADO\` do pr-graph.sh, \`grafo-invalido\`, \`upload-falhou\`, \`upload-parcial\`, \`release\` no PR de versão) ou \`pedido\` quando o usuário escreveu \`sem diagrama\`."
  gen="Gere-o pelo passo Diagrama (references/pr-graph.md da skill pr): seção \`## Diagrama\` no corpo e um \`--attach '<svg>#<alt>'\` por SVG que o pr-graph.sh imprimir."
  case $verdict in
    'DIAGRAMA motivo-desconhecido '*)
      echo "DIAGRAMA motivo-desconhecido: \`${verdict##* }\` não é motivo de pulo do diagrama da skill pr do groundfast. $gen $skip" ;;
    'DIAGRAMA release-sem-titulo')
      echo "DIAGRAMA release-sem-titulo: \`diagrama: pulado: release\` só vale no PR de versão, de título \`release: <versão>\`. $gen $skip" ;;
    *)
      echo "DIAGRAMA ausente: PR com ${verdict##* } arquivos sem o diagrama da skill pr do groundfast. $gen $skip" ;;
  esac >&2
  return 2
}

lines=()
while IFS= read -r l; do lines+=("$l"); done <<<"$cmd"
for ((n = 0; n < ${#lines[@]}; n++)); do
  if [[ ! ${lines[n]} =~ $gh_re ]]; then
    # Só linhas vazias ou o git push anterior preservam o contexto conhecido.
    [[ ${lines[n]} =~ ^[[:space:]]*(git[[:space:]]+push([[:space:]][^\;\&\|]*)?)?$ ]] || exit 0
    continue
  fi
  judge "$n"
  exit $?
done
exit 0
