# shellcheck shell=bash
# Diagrama do PR (skills/pr/references/pr-graph.md): a mudança pede o diagrama, e o corpo o traz?
# Sourced; define pr_diagram. Quem chama: o hook pr-diagram-gate.sh e o create-pr.sh do pipeline.
#
# pr_diagram <dir> <base> <head> <corpo> <n-svg-anexados> [<título>] [<anexos>]
#   <base>/<head> vazios = default da base (gh-merge-base da branch, senão origin/HEAD, senão main ou master) e HEAD.
#   <anexos> são os `.svg` anexados, um por linha, com `#alt` opcional; o corpo precisa referenciar
#   todos na `## Diagrama`, e sem eles o `DIAGRAMA anexado` não confere imagens com anexos.
#   <corpo> é um arquivo; a linha `diagrama: pulado: <motivo>` com motivo de PR_DIAGRAM_MOTIVOS ou a
#   seção `## Diagrama` com ao menos um SVG anexado contam como diagrama decidido. O motivo `release`
#   só vale com <título> `release: <versão>`, o PR de versão.
#   stdout: uma linha, um token por causa
#     DIAGRAMA anexado · DIAGRAMA pulado <motivo> · DIAGRAMA nao-se-aplica <n>   exit 0
#     DIAGRAMA ausente <n> · DIAGRAMA motivo-desconhecido <motivo>                 exit 1
#     DIAGRAMA release-sem-titulo                                                  exit 1
#     DIAGRAMA indeterminado sem-git|sem-base|base-inexistente|sem-head|diff-falhou|texto-falhou exit 3
# O limiar é o mesmo do gatilho do pr-graph.md: 3 arquivos, contados por
# `git diff --name-only --find-renames base...head`. Só git local, sem rede.

# Motivos de pulo: os `PULADO` do pr-graph.sh e os `pulado: <motivo>` que o pr-graph.md, o SKILL.md
# do pr e o issue-loop.md mandam escrever (pr-diagram-gate.test.sh acusa a divergência).
PR_DIAGRAM_MOTIVOS='pedido release grafo-invalido upload-falhou upload-parcial sem-timeout sem-redact sem-bun sem-gh
gh-timeout gh-sem-attach plugin-incompleto sem-cache sem-hash sem-rede install-falhou redacao-falhou
redacao-alterou-grafo tmpdir-com-espaco nada-a-desenhar svg-suspeito render-timeout render-falhou
render-crash'

pr_diagram() {
  local dir=$1 base=$2 head=$3 body=$4 attached=$5 title=${6-} paths=${7-} base_ref='' head_ref names n motivo b m prose images image_paths attached_paths path
  git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || { echo "DIAGRAMA indeterminado sem-git"; return 3; }
  if [ -n "$base" ]; then
    base_ref=$(_pr_diagram_ref "$dir" "$base")
  else
    b=$(pr_diagram_base "$dir")
    [ -z "$b" ] || base_ref=$(_pr_diagram_ref "$dir" "$b")
  fi
  [ -n "$base_ref" ] || [ -z "$base" ] || { echo "DIAGRAMA indeterminado base-inexistente"; return 3; }
  [ -n "$base_ref" ] || { echo "DIAGRAMA indeterminado sem-base"; return 3; }
  if [ -n "$head" ]; then
    # O nome de outro fork não identifica uma ref de origin, mesmo que a branch coincida.
    head_ref=$(_pr_diagram_ref "$dir" "$head")
  else
    head_ref=HEAD
  fi
  [ -n "$head_ref" ] || { echo "DIAGRAMA indeterminado sem-head"; return 3; }
  names=$(git -C "$dir" diff --name-only --find-renames "$base_ref...$head_ref" 2>/dev/null) \
    || { echo "DIAGRAMA indeterminado diff-falhou"; return 3; }
  n=$(printf '%s' "$names" | grep -c .)
  [ "$n" -ge 3 ] || { echo "DIAGRAMA nao-se-aplica $n"; return 0; }
  # Fora dos blocos de código: o corpo pode citar a linha ou a seção como exemplo.
  prose=$(pr_diagram_text "$body" 2>/dev/null) || { echo "DIAGRAMA indeterminado texto-falhou"; return 3; }
  motivo=$(printf '%s\n' "$prose" | LC_ALL=C grep -Eio '^(- )?diagrama: pulado: [a-z0-9][a-z0-9-]*[[:space:]]*$' \
    | head -1 | sed -E 's/.*: //; s/[[:space:]]+$//' | LC_ALL=C tr '[:upper:]' '[:lower:]')
  if [ -n "$motivo" ]; then
    for m in $PR_DIAGRAM_MOTIVOS; do
      [ "$m" != "$motivo" ] || break
    done
    [ "$m" = "$motivo" ] || { echo "DIAGRAMA motivo-desconhecido $motivo"; return 1; }
    case $motivo/$title in
      release/'release: '?*) ;;
      release/*) echo "DIAGRAMA release-sem-titulo"; return 1 ;;
    esac
    echo "DIAGRAMA pulado $motivo"; return 0
  fi
  images=$(printf '%s\n' "$prose" | awk '
    /^##[ \t]+Diagrama[ \t\r]*$/ { section = 1; next }
    /^##?[ \t]+/ { section = 0 }
    section { print }' | perl -ne '
      while (/(\\*)!\[([^]]*)\]\(([^)]+)\)/g) { print "$3#$2\n" unless length($1) % 2 }
    ')
  if [ "$attached" -gt 0 ] && [ -n "$images" ]; then
    image_paths=$(printf '%s\n' "$images" | sed 's/#[^#]*$//')
    attached_paths=$(printf '%s\n' "$paths" | sed 's/#.*//')
    while IFS= read -r path; do
      [ -n "$path" ] || continue
      case $path in
        *'#'*) printf '%s\n' "$images" | grep -Fx "$path" >/dev/null ;;
        *) printf '%s\n' "$image_paths" | grep -Fx "$path" >/dev/null ;;
      esac || { echo "DIAGRAMA ausente $n"; return 1; }
    done <<<"$paths"
    if [ -n "$paths" ]; then
      while IFS= read -r path; do
        case $path in *://*) continue ;; *.svg) ;; *) continue ;; esac
        printf '%s\n' "$attached_paths" | grep -Fx "$path" >/dev/null || { echo "DIAGRAMA ausente $n"; return 1; }
      done <<<"$image_paths"
    fi
    echo "DIAGRAMA anexado"; return 0
  fi
  echo "DIAGRAMA ausente $n"; return 1
}

# A mesma base é passada ao gh: a configuração da branch vence o default remoto.
pr_diagram_base() {
  local dir=$1 branch base b
  branch=$(git -C "$dir" branch --show-current 2>/dev/null)
  base=$(git -C "$dir" config --get "branch.$branch.gh-merge-base" 2>/dev/null)
  if [ -z "$base" ]; then
    base=$(git -C "$dir" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
    base=${base#origin/}
  fi
  if [ -z "$base" ]; then
    for b in main master; do
      git -C "$dir" rev-parse -q --verify "refs/remotes/origin/$b" >/dev/null 2>&1 && { base=$b; break; }
    done
  fi
  printf '%s' "$base"
}

# Preserva linhas, mas esconde código cercado e comentários HTML. No modo drop remove só a seção do diagrama,
# conservando o texto original (inclusive código) das demais seções.
pr_diagram_text() {
  perl -CSD -e '
    my ($file, $mode) = @ARGV;
    open my $fh, "<", $file or exit 3;
    my @raw = <$fh>; chomp @raw;
    my (@clean, @lists, $fence, $width, $indent, $html, $inline_row, $inline_col);
    sub escaped {
      my ($line, $pos) = @_; my $n = 0;
      $n++ while $pos > 0 && substr($line, --$pos, 1) eq "\\";
      return $n % 2;
    }
    sub visible {
      my ($line, $row) = @_; my $out = $line; my $pos = 0;
      if (defined $inline_row) {
        return " " x length($line) if $row < $inline_row;
        substr($out, 0, $inline_col) = " " x $inline_col;
        $pos = $inline_col; undef $inline_row;
      }
      while ($pos < length $line) {
        if ($html) {
          my $end = index($line, "-->", $pos);
          my $to = $end < 0 ? length($line) : $end + 3;
          substr($out, $pos, $to - $pos) = " " x ($to - $pos);
          return $out if $end < 0;
          $html = 0; $pos = $to; next;
        }
        if (substr($line, $pos, 4) eq "<!--" && !escaped($line, $pos)) { $html = 1; next }
        if (substr($line, $pos, 1) eq "`" && !escaped($line, $pos)) {
          my $after = $pos; $after++ while substr($line, $after, 1) eq "`";
          my ($end_row, $end_col);
          CLOSE: for my $j ($row .. $#raw) {
            my $candidate = $raw[$j];
            last if $j > $row && $candidate =~ /^(?:\s*$| {0,3}(?:\#{1,6}\s|`{3,}|~{3,}|[-+*]\s|\d{1,9}[.)]\s))/;
            pos($candidate) = $j == $row ? $after : 0;
            while ($candidate =~ /`+/g) {
              if (length($&) == $after - $pos) { ($end_row, $end_col) = ($j, $+[0]); last CLOSE }
            }
          }
          if (defined $end_row) {
            my $to = $end_row == $row ? $end_col : length($line);
            substr($out, $pos, $to - $pos) = " " x ($to - $pos);
            if ($end_row > $row) { ($inline_row, $inline_col) = ($end_row, $end_col); return $out }
            $pos = $to; next;
          }
          $pos = $after; next;
        }
        $pos++;
      }
      return $out;
    }
    for my $i (0 .. $#raw) {
      my $view = $raw[$i]; $view =~ s/\r$//;
      if (defined $fence) {
        if ($indent && $view =~ /\S/ && $view !~ /^ {$indent}/) { undef $fence; redo }
        $clean[$i] = "";
        if ($view =~ /^ {$indent}/) {
          $view = substr($view, $indent); my $mark = quotemeta $fence;
          undef $fence if $view =~ /^ {0,3}(?:$mark){$width,}\s*$/;
        }
        next;
      }
      my $offset = 0;
      if (!$html && !defined($inline_row)) {
        if ($view =~ /\S/) {
          my ($spaces) = $view =~ /^( *)/;
          pop @lists while @lists && length($spaces) < $lists[-1];
          if ($view =~ /^(( *)(?:[-+*]|\d{1,9}[.)])[ \t]+)(.*)$/) {
            $offset = length($1); $view = $3;
            pop @lists while @lists && $lists[-1] >= $offset;
            push @lists, $offset;
          } elsif (@lists) { $offset = $lists[-1]; $view = substr($view, $offset) }
        }
        if ($view =~ /^ {0,3}(`{3,}(?=[^`]*$)|~{3,})/) {
          ($fence, $width, $indent) = (substr($1, 0, 1), length($1), $offset);
          $clean[$i] = ""; next;
        }
        if ($view =~ /^ {4}/) { $clean[$i] = ""; next }
      }
      $view = substr(visible($raw[$i], $i), $offset);
      $view =~ s/\r$//; $view =~ s/^ {0,3}//; $clean[$i] = $view;
    }
    my $skip = 0;
    for my $i (0 .. $#raw) {
      my $text = $clean[$i] // "";
      if (($mode // "") eq "drop") {
        if ($text =~ /^##[ \t]+Diagrama[ \t]*$/) { print "diagrama: pulado: upload-parcial\n"; $skip = 1; next }
        if ($skip && $text =~ /^Mapa para ler o diff/) { $skip = 0; next }
        $skip = 0 if $skip && $text =~ /^(#{1,2}[ \t]+|Closes #)/;
        print "$raw[$i]\n" unless $skip;
      } else { print "$text\n" }
    }
  ' "$1" "${2-}"
}

# Branch de origin primeiro (o PR compara com o remoto), depois ref local.
_pr_diagram_ref() {
  if git -C "$1" rev-parse -q --verify "refs/remotes/origin/$2" >/dev/null 2>&1; then
    echo "origin/$2"
  elif git -C "$1" rev-parse -q --verify "$2^{commit}" >/dev/null 2>&1; then
    echo "$2"
  fi
}
