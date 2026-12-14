#!/usr/bin/env bash
# Confere que o que o revisor vê do PR sai sem assinatura de ferramenta de IA:
# título, corpo e mensagens dos commits da branch. Roda antes do `push-branch.sh`,
# enquanto o commit ainda se emenda sem force-push.
#
# Uso: trace-gate.sh --body-file <arquivo> [--title <título>] [--base <ref>]
#   --base  referência explícita; sem ela, gh-merge-base da branch, senão a default que o remote informa
#           (`git ls-remote --symref`), senão origin/HEAD, senão origin/main. Base `origin/*` é atualizada
#           por `git fetch` antes do range (aviso no stderr se a rede falhar).
#
# Só roda no repo que ligou o portão (`git config groundfast.trace-gate on`, uma vez por clone);
# sem a marca, o link de sessão e o trailer do harness são permitidos.
#
# Saída (stdout):
#   OK                                  exit 0
#   PULADO sem-marca                    exit 0, repo sem o portão ligado
#   TRACO <fonte>:<linha>: <trecho>     exit 1, uma linha por achado; fonte é
#                                       titulo, corpo ou commit <sha curto>
#   USO <motivo>                        exit 2 (sem-corpo, corpo-ilegivel,
#                                       marca-invalida, base-invalida, base-config-invalida, sem-perl, sem-redact,
#                                       scan-falhou, argumento)
#
# Trailer `Co-Authored-By` e link de sessão vêm do harness (setting
# `attribution`), não do skill: o portão é a rede para quando eles vazam.
# O trecho sai redigido e truncado: mensagem de commit é texto livre do repo.
set -uo pipefail

d=$(cd "$(dirname "$0")" && pwd -P)
redact_lib="$d/../../../scripts/redact.sh"
[ -f "$redact_lib" ] && [ -r "$redact_lib" ] || { echo "USO sem-redact"; exit 2; }
# shellcheck source=../../../scripts/redact.sh
. "$redact_lib" || { echo "USO sem-redact"; exit 2; }

body='' title='' base=''
while [ $# -gt 0 ]; do
  case "$1" in
    --body-file) body=${2-}; shift 2 || { echo "USO argumento"; exit 2; } ;;
    --title) title=${2-}; shift 2 || { echo "USO argumento"; exit 2; } ;;
    --base) base=${2-}; shift 2 || { echo "USO argumento"; exit 2; } ;;
    *) echo "USO argumento"; exit 2 ;;
  esac
done
[ -n "$body" ] || { echo "USO sem-corpo"; exit 2; }
[ -r "$body" ] || { echo "USO corpo-ilegivel"; exit 2; }
enabled=$(git config --get --type=bool groundfast.trace-gate 2>/dev/null); erc=$?
[ "$erc" -le 1 ] || { echo "USO marca-invalida"; exit 2; }
[ "$enabled" = true ] || { echo "PULADO sem-marca"; exit 0; }
command -v perl >/dev/null || { echo "USO sem-perl"; exit 2; }

if [ -z "$base" ]; then
  branch=$(git branch --show-current 2>/dev/null)
  configured=$(git config --get "branch.$branch.gh-merge-base"); crc=$?
  [ "$crc" -le 1 ] || { echo "USO base-config-invalida"; exit 2; }
  if [ -n "$configured" ]; then
    base=origin/$configured
  else
    def=$(GIT_TERMINAL_PROMPT=0 timeout 20 git ls-remote --symref origin HEAD 2>/dev/null | awk '$1 == "ref:" { sub("refs/heads/", "", $2); print $2; exit }')
    if [ -n "$def" ]; then base=origin/$def
    else base=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) || base=origin/main; fi
  fi
fi
# Base remota velha põe no range commits que já estão na default; atualiza antes, se houver rede.
case $base in
  origin/*) GIT_TERMINAL_PROMPT=0 timeout 30 git fetch -q origin "+refs/heads/${base#origin/}:refs/remotes/$base" 2>/dev/null || echo "aviso: fetch de $base falhou; range medido na cópia local" >&2 ;;
esac
git rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1 || { echo "USO base-invalida"; exit 2; }

# Assinatura de ferramenta, não menção: o produto do repo pode citar um modelo
# com razão (uma integração com a API, um CLAUDE.md versionado). Case-insensitive.
patterns='Co-Authored-By:.*\b(Claude|Anthropic|Copilot|Codex|Cursor|Gemini|OpenAI|ChatGPT)\b
noreply@anthropic\.com
Claude-Session
claude\.ai/(code|chat|share)
chatgpt\.com/(c|share)/
Generated (with|by) .{0,20}\b(Claude|AI|Codex|Copilot|Cursor|Gemini)\b
\x{1F916}
\b(gerad|escrit|feit|criad|produzid)[oa]s? (pel[oa]s?|por|com) ([oa]s? )?(agente|IA|Claude|Codex|Gemini|modelo (de IA|Claude|GPT|Gemini))\b'

# Lê "fonte<TAB>texto" e imprime "fonte:linha: trecho" de cada linha que casa.
scan() {
  PATTERNS=$patterns perl -CSD -ne '
    BEGIN { @re = map { qr/$_/i } grep { length } split /\n/, $ENV{PATTERNS} }
    chomp; my ($src, $t) = split /\t/, $_, 2; $t //= "";
    $n{$src}++;
    for my $r (@re) { if ($t =~ $r) { print "$src:$n{$src}: $t\n"; last } }
  '
}

# Bloco de código cercado é diff colado (codigo.md), não texto do PR: entra vazio, mantendo a
# contagem de linhas. Fecha só com a mesma marca e comprimento igual ou maior (CommonMark); cerca
# sem fechamento não esconde nada; crase depois da abertura é código inline, não cerca.
# A indentação do item da lista é descontada antes de medir a cerca. Em perl: o mawk não aceita intervalo com alternância.
body_lines=$(perl -CSD -e '
  my @l = <STDIN>; chomp @l; my @o = @l; my ($open, $start, $indent, $depth); my @lists;
  for my $i (0 .. $#l) {
    my $view = $l[$i]; my $quotes = 0;
    $quotes++ while (!defined($open) || $quotes < $depth) && $view =~ s/^ {0,3}>[ \t]?//;
    if (defined($open) && $quotes != $depth) {
      $o[$_] = "" for $start .. $i - 1;
      undef $open; @lists = ();
    }
    if (!defined $open) {
      my $offset = 0;
      if ($view =~ /\S/) {
        my ($spaces) = $view =~ /^( *)/;
        pop @lists while @lists && length($spaces) < $lists[-1];
        if ($view =~ /^(( *)(?:[-+*]|\d{1,9}[.)])[ \t]+)(.*)$/) {
          $offset = length($1); $view = $3;
          pop @lists while @lists && $lists[-1] >= $offset;
          push @lists, $offset;
        } elsif (@lists) {
          $offset = $lists[-1]; $view = substr($view, $offset);
        }
      }
      ($open, $start, $indent, $depth) = ($1, $i, $offset, $quotes) if $view =~ /^ {0,3}(`{3,}(?=[^`]*$)|~{3,})/;
      next;
    }
    if ($indent && $view =~ /\S/ && $view !~ /^ {$indent}/) {
      $o[$_] = "" for $start .. $i - 1;
      undef $open;
      redo;
    }
    next unless $view =~ /^ {$indent}/;
    $view = substr($view, $indent);
    my ($c, $n) = (quotemeta(substr($open, 0, 1)), length $open);
    if ($view =~ /^ {0,3}(?:$c){$n,}\s*$/) { $o[$_] = "" for $start .. $i; undef $open }
  }
  print "corpo\t$_\n" for @o;
' <"$body") || { echo "USO scan-falhou"; exit 2; }

hits=$(
  {
    [ -n "$title" ] && printf 'titulo\t%s\n' "$title"
    printf '%s\n' "$body_lines"
    git log --format='%h' "$base..HEAD" 2>/dev/null | while read -r c; do
      git log -1 --format=%B "$c" | awk -v c="$c" '{ print "commit " c "\t" $0 }'
    done
  } | scan | redact
) || { echo "USO scan-falhou"; exit 2; }

if [ -n "$hits" ]; then
  printf '%s\n' "$hits" | sed 's/^/TRACO /'
  exit 1
fi
echo OK
