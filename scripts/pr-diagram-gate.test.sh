#!/usr/bin/env bash
# pr-diagram-gate.sh (hook PreToolUse do `gh pr create`) e a regra de pr-diagram.sh, contra repos
# git de verdade: origin bare, `feat` com 3 arquivos, `small` com 2. Exit 2 = recusa, 0 = passa;
# a linha DIAGRAMA da regra se confere direto, pois o hook não a imprime. No fim, a lista de motivos
# de pr-diagram.sh contra o cabeçalho do pr-graph.sh e a tabela do pr-graph.md.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t \
  GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

git init -q --bare -b main "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/repo" 2>/dev/null
r=$tmp/repo
echo base >"$r/README"; git -C "$r" add README; git -C "$r" commit -qm base; git -C "$r" push -q origin main
git -C "$r" switch -qc mid
echo a >"$r/a"; git -C "$r" add a; git -C "$r" commit -qm a; git -C "$r" push -q origin mid
git -C "$r" switch -qc feat
echo b >"$r/b"; echo c >"$r/c"; git -C "$r" add b c; git -C "$r" commit -qm bc; git -C "$r" push -q origin feat
git -C "$r" switch -qc small main
echo x >"$r/x"; echo y >"$r/y"; git -C "$r" add x y; git -C "$r" commit -qm xy
git -C "$r" switch -qc big main  # 3 arquivos, só local
echo p >"$r/p"; echo q >"$r/q"; echo w >"$r/w"; git -C "$r" add p q w; git -C "$r" commit -qm pqw
git -C "$r" switch -qc velha feat; git -C "$r" push -q origin velha
git -C "$r" reset -q --hard main  # local atrás de origin/velha
git -C "$r" switch -qc rename main  # 1 rename + 1 novo: 2 arquivos com rename, 3 sem
git -C "$r" mv README LEIAME; echo n >"$r/n"; git -C "$r" add n; git -C "$r" commit -qm rename
git -C "$r" switch -q --orphan solta
echo s >"$r/s"; git -C "$r" add s; git -C "$r" commit -qm solta
git -C "$r" switch -q feat
git clone -q "$tmp/origin.git" "$tmp/main-co" 2>/dev/null  # checkout parado em main
mkdir "$tmp/norepo"
# origin cujo default é trunk, sem main nem master: só o origin/HEAD acha a base.
git init -q --bare -b trunk "$tmp/trunk.git"
git clone -q "$tmp/trunk.git" "$tmp/trunk-seed" 2>/dev/null
echo t >"$tmp/trunk-seed/t"; git -C "$tmp/trunk-seed" add t; git -C "$tmp/trunk-seed" commit -qm t
git -C "$tmp/trunk-seed" push -q origin trunk
git clone -q "$tmp/trunk.git" "$tmp/trunk-co" 2>/dev/null
git -C "$tmp/trunk-co" switch -qc feat
for f in a b c; do echo "$f" >"$tmp/trunk-co/$f"; done
git -C "$tmp/trunk-co" add .; git -C "$tmp/trunk-co" commit -qm abc
git init -q -b main "$tmp/semremoto"
for f in a b c; do echo "$f" >"$tmp/semremoto/$f"; done
git -C "$tmp/semremoto" add .; git -C "$tmp/semremoto" commit -qm tudo

printf '## O que\nMuda.\n' >"$tmp/sem.md"
printf '## O que\nMuda.\n\n## Diagrama\n\n![Arquitetura da mudança](/t/pr-graph.ab/a.svg)\n' >"$tmp/diag.md"
printf '## O que\nMuda.\n\ndiagrama: pulado: render-falhou\n' >"$tmp/pulado.md"
printf '## O que\nMuda.\n\n- diagrama: pulado: pedido\n' >"$tmp/pulado-item.md"
printf '## O que\nMuda.\n\ndiagrama: pulado:\ndiagrama: pulado: -\n' >"$tmp/pulado-vazio.md"
printf 'Diagrama: pulado: sem-bun  \ndiagrama: pulado: outro\n' >"$tmp/pulado-caixa.md"
printf '## O que\nMuda.\n\ndiagrama: pulado: sem-tempo\n' >"$tmp/pulado-inventado.md"
printf '## O que\nVersão 1.2.3.\n\ndiagrama: pulado: release\n' >"$tmp/pulado-release.md"
printf 'Diagrama: pulado: Sem-Bun\n' >"$tmp/pulado-maiusculo.md"
cp "$tmp/sem.md" "$r/rel.md"
mkdir "$tmp/gtmp"; export TMPDIR=$tmp/gtmp  # o corpo temporário do hook mora aqui e some no fim

# gate <nome> <rc> <cwd> <comando>: roda o hook com o JSON do Claude Code; stderr em $tmp/<nome>.err.
gate() {
  local name=$1 want=$2 cwd=$3 cmd=$4 rc=0
  jq -n --arg c "$cmd" --arg d "$cwd" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' \
    | "$here/pr-diagram-gate.sh" >/dev/null 2>"$tmp/$name.err" || rc=$?
  [ "$rc" -eq "$want" ] || fail "$name: rc $rc (quer $want), stderr: $(cat "$tmp/$name.err")"
  if [ "$want" -eq 2 ]; then
    grep -Eq '^DIAGRAMA (ausente: PR com [0-9]+ arquivos|motivo-desconhecido: |release-sem-titulo: )' "$tmp/$name.err" \
      || fail "$name: motivo fora do contrato: $(cat "$tmp/$name.err")"
  fi
  return 0
}
svg="--attach '/t/pr-graph.ab/a.svg#Arquitetura da mudança'"

# O caso de #238–#248: PR de 3 arquivos aberto na mão, sem diagrama nem motivo.
gate sem-diagrama 2 "$r" "gh pr create --title t --body-file $tmp/sem.md"
grep -Fq 'PR com 3 arquivos' "$tmp/sem-diagrama.err" || fail "sem-diagrama: contagem errada: $(cat "$tmp/sem-diagrama.err")"
gate anexado 0 "$r" "gh pr create --title t --body-file $tmp/diag.md $svg"
gate pulado 0 "$r" "gh pr create --title t --body-file $tmp/pulado.md"
gate pulado-item 0 "$r" "gh pr create --title t --body-file $tmp/pulado-item.md"
# Linha sem motivo não diz nada ao revisor; motivo inventado é a saída de quem só quer passar.
gate pulado-vazio 2 "$r" "gh pr create --title t --body-file $tmp/pulado-vazio.md"
gate pulado-inventado 2 "$r" "gh pr create --title t --body-file $tmp/pulado-inventado.md"
grep -Fq 'DIAGRAMA motivo-desconhecido: `sem-tempo`' "$tmp/pulado-inventado.err" \
  || fail "pulado-inventado: recusa sem o motivo: $(cat "$tmp/pulado-inventado.err")"
# `release` é do PR de versão: o título decide, e fora dele a recusa diz por quê.
gate release 0 "$r" "gh pr create --title 'release: v1.2.3' --body-file $tmp/pulado-release.md"
gate release-curto 0 "$r" "gh pr create -t \"release: v1.2.3\" -F $tmp/pulado-release.md"
gate release-fora 2 "$r" "gh pr create --title 'feat: x' --body-file $tmp/pulado-release.md"
grep -Fq 'DIAGRAMA release-sem-titulo: ' "$tmp/release-fora.err" || fail "release-fora: recusa sem o motivo: $(cat "$tmp/release-fora.err")"
gate release-sem-titulo 2 "$r" "gh pr create --title 'feat: x' --body-file $tmp/pulado-release.md"
# Título com variável: o `release` só se decide na execução, e passa.
gate release-titulo-variavel 0 "$r" "gh pr create --title \"\$T\" -F $tmp/pulado-release.md"
# A recusa ensina o formato da linha de pulo, nos três casos.
for c in sem-diagrama pulado-inventado release-fora; do
  grep -Fq '`diagrama: pulado: <motivo>`' "$tmp/$c.err" || fail "$c: recusa sem o formato da linha de pulo: $(cat "$tmp/$c.err")"
done
# Seção sem anexo vira imagem quebrada com caminho local; anexo que não é SVG não é o diagrama.
gate secao-sem-anexo 2 "$r" "gh pr create --title t --body-file $tmp/diag.md"
gate anexo-sem-secao 2 "$r" "gh pr create --title t --body-file $tmp/sem.md $svg"
gate anexo-png 2 "$r" "gh pr create --title t --body-file $tmp/diag.md --attach /t/shot.png"
# Mudança pequena não pede diagrama.
git -C "$r" switch -q small
gate pequeno 0 "$r" "gh pr create --title t --body-file $tmp/sem.md"
git -C "$r" switch -q feat

# As formas que um agente usa.
gate F-curto 2 "$r" "gh pr create -t t -F $tmp/sem.md"
gate F-igual 0 "$r" "gh pr create --title t --body-file=$tmp/pulado.md"
gate body-relativo 2 "$r" "gh pr create --title t --body-file rel.md"
HOME=$tmp gate body-til 2 "$r" "gh pr create --title t --body-file ~/sem.md"
gate timeout 2 "$r" "timeout 60 gh pr create --title t --body-file $tmp/sem.md"
gate alias-new 2 "$r" "gh pr new --title t --body-file $tmp/sem.md"
gate cd-worktree 2 "$tmp/norepo" "cd '$r' && gh pr create --title t --body-file $tmp/sem.md"
gate cd-relativo 2 "$tmp" "cd repo && gh pr create --title t --body-file $tmp/sem.md"
# #277: o `&&` do `cd` não corta as flags do gh; o de depois do gh, sim.
gate cd-attach 0 "$tmp/norepo" "cd '$r' && gh pr create --base main --title t --body-file $tmp/diag.md $svg"
gate cd-release 0 "$tmp/norepo" "cd '$r' && gh pr create --title 'release: v1.2.3' --body-file $tmp/pulado-release.md"
gate cd-inline-attach 0 "$tmp/norepo" "cd '$r' && gh pr create --title t --body '## Diagrama
![Arquitetura da mudança](/t/pr-graph.ab/a.svg)' $svg"
gate cd-heredoc-attach 0 "$tmp/norepo" "cd '$r' && gh pr create --title t --body \"\$(cat <<'EOF'
## Diagrama
![Arquitetura da mudança](/t/pr-graph.ab/a.svg)
EOF
)\" $svg"
gate cd-attach-de-outro 2 "$tmp/norepo" "cd '$r' && gh pr create --title t --body '## Diagrama
![Arquitetura da mudança](/t/pr-graph.ab/a.svg)' && echo $svg"
gate cd-timeout-attach 0 "$tmp/norepo" "cd '$r' && timeout 60 gh pr create --title t --body-file $tmp/diag.md $svg"
gate cd-repo-explicito 0 "$tmp/norepo" "cd '$r' && gh pr create -R outro/repo --title t --body-file $tmp/sem.md"
gate cd-base-mid 0 "$tmp/norepo" "cd '$r' && gh pr create --base mid --title t --body-file $tmp/sem.md"  # feat sobre mid: 2 arquivos
gate cd-titulo-var 0 "$tmp/norepo" "cd '$r' && gh pr create --title \"\$T\" --body-file $tmp/pulado-release.md"
gate cd-pipe-attach-de-outro 2 "$tmp/norepo" "cd '$r' && gh pr create --title t --body-file $tmp/diag.md | tee $svg"
gate cd-body-igual-sem 2 "$tmp/norepo" "cd '$r' && gh pr create --title t --body='Muda.'"
gate escape-web-de-outro 2 "$r" "gh pr create --title t --body-file $tmp/sem.md \\\"a;b\\\" --web"  # o `;` depois de `\"` corta
gate titulo-escape-and-sem 2 "$r" "gh pr create --title \"a \\\" && b\" --body-file $tmp/sem.md"  # `\"` dentro das aspas não fecha
gate escape-fora-web 0 "$r" "gh pr create --title it\\'s --body-file $tmp/sem.md --web"
gate inline-web-de-outro 2 "$r" "gh pr create --title t --body 'Muda.
mais' && gh pr view --web"
gate heredoc-web-de-outro 2 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
Muda.
EOF
)\" && gh pr view --web"
gate continuacao 2 "$r" "gh pr create --title t \\
  --body-file $tmp/sem.md"
gate continuacao-pulado 0 "$r" "gh pr create --title t \\
  --body-file $tmp/pulado.md"
gate segunda-linha 2 "$r" "git push
gh pr create --title t --body-file $tmp/sem.md"
# Corpo inline sem expansão: o valor sem as aspas é o corpo, em uma linha ou várias.
gate body-inline 0 "$r" "gh pr create --title t --body 'Muda.

diagrama: pulado: sem-bun'"
gate body-inline-sem 2 "$r" "gh pr create --title t --body 'Muda.'"
gate body-primeiro-sem 2 "$r" "gh pr create --body 'Muda.' --title t"  # o `--body` logo depois do `create`
gate b-primeiro-sem 2 "$r" "gh pr create -b 'Muda.' --title t"
gate body-igual-primeiro-sem 2 "$r" "gh pr create --body='Muda.' --title t"
gate body-primeiro-pulado 0 "$r" "gh pr create --body 'diagrama: pulado: sem-bun' --title t"
gate body-aspas-duplas 0 "$r" "gh pr create --title t --body \"Muda.

diagrama: pulado: sem-bun\""
gate body-igual 0 "$r" "gh pr create --title t --body='diagrama: pulado: sem-bun'"
# O formato do Claude Code: heredoc dentro de substituição. Aspas e `-h` no corpo são texto.
gate body-subst-heredoc 0 "$r" "gh pr create --title \"t\" --body \"\$(cat <<'EOF'
## O que
Muda \"já\".

diagrama: pulado: sem-bun
EOF
)\""
gate body-subst-heredoc-sem 2 "$r" "gh pr create --title \"t\" --body \"\$(cat <<'EOF'
## O que
-h
EOF
)\""
gate body-subst-heredoc-solto 0 "$r" "gh pr create --title t --body \"\$(cat <<EOF
## O que
EOF
)\""
# Flag depois do corpo é do gh: na linha que fecha o heredoc ou na do corpo inline.
gate heredoc-attach-depois 0 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
## Diagrama
![Arquitetura da mudança](/t/pr-graph.ab/a.svg)
EOF
)\" --attach '/t/pr-graph.ab/a.svg#Arquitetura da mudança'"
gate heredoc-base-depois 0 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
## O que
EOF
)\" \\
  --base mid"
gate inline-titulo-depois 0 "$r" "gh pr create --body 'Muda.

diagrama: pulado: release' --title 'release: v1.2.3'"
gate inline-linhas-sem 2 "$r" "gh pr create --title t --body 'Muda.

Mais.'"
gate titulo-variavel-depois 0 "$r" "gh pr create --body 'Versão.

diagrama: pulado: release' --title \"\$T\""
gate help-de-outro-comando 2 "$r" "gh pr create --title t --body 'Muda.' && du -h ."
gate dry-run-no-corpo 2 "$r" "gh pr create --title t --body 'use --dry-run aqui'"
gate dry-run-no-corpo-linhas 2 "$r" "gh pr create --title t --body 'Muda.

Rode com --help.'"
gate dry-run-apos-aspas 0 "$r" "gh pr create --title 't' --body 'x' --dry-run"
gate dry-run-apos-separador-citado 0 "$r" "gh pr create --title 'a; b' --body 'x' --dry-run"
# Flag dentro de aspas é texto: não troca a base, o corpo, o título nem o -F do comando.
gate base-no-corpo 2 "$r" "gh pr create --title t --body 'compare com --base mid'"
gate body-no-titulo 0 "$r" "gh pr create --title 'usa -b x' --body \"\$CORPO\""
gate F-no-corpo 2 "$r" "gh pr create --title t --body 'veja -F nada.md'"
gate titulo-no-titulo 2 "$r" "gh pr create --title 'feat -t release: v1' --body-file $tmp/pulado-release.md"
gate separador-no-titulo 2 "$r" "gh pr create --title 'a & b' --body-file $tmp/sem.md"
printf '## O que\nMuda.\n\n```\ndiagrama: pulado: pedido\n## Diagrama\n```\n' >"$tmp/pulado-cercado.md"
gate pulado-em-bloco 2 "$r" "gh pr create --title t --body-file $tmp/pulado-cercado.md $svg"
gate attach-variavel 0 "$r" "gh pr create --title t --body-file $tmp/diag.md --attach \"\$SVG#alt\""
gate heredoc-ultima-linha 0 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
diagrama: pulado: pedido
EOF"
gate corpo-escrito-antes 0 "$r" "cat >$tmp/sem.md <<'EOF'
diagrama: pulado: pedido
EOF
gh pr create --title t --body-file $tmp/sem.md"
gate titulo-antes-inline 0 "$r" "gh pr create --title 'release: v1' --body 'diagrama: pulado: release'"
gate titulo-apostrofo 0 "$r" "gh pr create --title 'user'\\''s fix' --body-file $tmp/diag.md $svg"
gate fill-release 0 "$r" "gh pr create --fill --body-file $tmp/pulado-release.md"
printf '## O que\nMuda.\n\n##  Diagrama\n\n![Arquitetura da mudança](/t/pr-graph.ab/a.svg)\n' >"$tmp/diag-espacos.md"
gate diagrama-dois-espacos 0 "$r" "gh pr create --title t --body-file $tmp/diag-espacos.md $svg"
gate dry-run-apos-inline-linhas 0 "$r" "gh pr create --title t --body 'Muda.
mais' --dry-run"
# O corpo que cita um gh pr create é texto, não outro comando.
gate heredoc-cita-gh 0 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
diagrama: pulado: pedido
gh pr create --title x --body-file $tmp/sem.md
EOF
)\""
gate inline-cita-gh 0 "$r" "gh pr create --title t --body 'diagrama: pulado: pedido
gh pr create --title x --body-file $tmp/sem.md'"
gate dry-run-heredoc 0 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
Muda.
EOF
)\" --dry-run"
# O `--body` de outro comando da mesma chamada não é o corpo do PR.
gate body-de-outro-comando 0 "$r" "gh pr create --title t --fill
gh pr comment 5 --body 'ok'"
gate body-de-outro-na-linha 0 "$r" "gh pr create --fill && gh pr comment 5 --body 'ok'"
# --base e --head mudam o que se conta: a pilha mid→feat tem 2 arquivos; feat vista de main tem 3.
gate base-pilha 0 "$r" "gh pr create --base mid --title t --body-file $tmp/sem.md"
gate base-curto 0 "$r" "gh pr create -B mid --title t --body-file $tmp/sem.md"
gate head-outra 2 "$tmp/main-co" "gh pr create --head feat --title t --body-file $tmp/sem.md"
gate head-dono 0 "$tmp/main-co" "gh pr create -H acme:feat --title t --body-file $tmp/sem.md"
# O PR compara com a branch de origin: a local atrasada não conta.
gate head-origin 2 "$r" "gh pr create --head velha --title t --body-file $tmp/sem.md"
gate base-trunk 2 "$tmp/trunk-co" "gh pr create --title t --body-file $tmp/sem.md"

# O que não é criar PR passa sem olhar.
gate grep-texto 0 "$r" "grep -n 'gh pr create' $tmp/sem.md"
gate commit-texto 0 "$r" "git commit -m \"trava gh pr create sem diagrama\""
gate pr-view 0 "$r" "gh pr view 12"
gate help 0 "$r" "gh pr create --help"
gate help-curto 0 "$r" "gh pr create -h"
gate dry-run 0 "$r" "gh pr create --dry-run --title t --body-file $tmp/sem.md"
gate web 0 "$r" "gh pr create --web"

# Fora das formas lidas, ou sem como decidir, passa: a trava não prende PR por defeito dela.
gate sem-corpo 0 "$r" "gh pr create --title t --fill"
gate F-stdin 0 "$r" "gh pr create --title t -F - <<'EOF'
## O que
EOF"
gate F-pipe 0 "$r" "cat $tmp/sem.md | gh pr create --title t -F -"
gate body-variavel 0 "$r" "gh pr create --title t --body \"\$BODY\""
gate body-subst 0 "$r" "gh pr create --title t --body \"\$(cat $tmp/sem.md)\""
gate heredoc-sem-fim 0 "$r" "gh pr create --title t --body \"\$(cat <<'EOF'
## O que"
gate corpo-variavel 0 "$r" "gh pr create --title t --body-file \"\$S/pr.md\""
gate corpo-ausente 0 "$r" "gh pr create --title t --body-file $tmp/nao-existe.md"
gate sem-git 0 "$tmp/norepo" "gh pr create --title t --body-file $tmp/sem.md"
gate sem-base 0 "$tmp/semremoto" "gh pr create --title t --body-file $tmp/sem.md"
gate sem-head 0 "$r" "gh pr create --head nao-existe --title t --body-file $tmp/sem.md"
gate diff-falhou 0 "$r" "gh pr create --head solta --title t --body-file $tmp/sem.md"
# Sem cwd no JSON, o hook não chuta o diretório do processo.
rc=0; (cd "$r" && jq -n --arg c "gh pr create --title t --body-file $tmp/sem.md" '{tool_input: {command: $c}}' \
  | "$here/pr-diagram-gate.sh" 2>/dev/null) || rc=$?
[ "$rc" -eq 0 ] || fail "sem-cwd: rc $rc"
[ -z "$(command ls -A "$tmp/gtmp")" ] || fail "o hook deixou corpo temporário: $(command ls -A "$tmp/gtmp")"

# Valores só conhecidos na execução e outro repo não usam o diff local por engano.
gate base-expansivel 0 "$r" 'gh pr create --base "$BASE" --body "sem diagrama"'
gate base-repetida-expansivel 0 "$r" 'gh pr create --base main --base "$BASE" --body "sem diagrama"'
gate head-expansivel 0 "$r" 'gh pr create --head "$HEAD" --body "sem diagrama"'
gate repo-explicito 0 "$r" 'gh pr create -R outro/repo --body "sem diagrama"'
gate exemplo-heredoc 0 "$r" "cat <<'DOC'
gh pr create --body-file $tmp/sem.md
DOC"
git -C "$r" config branch.feat.gh-merge-base mid
gate base-configurada 0 "$r" "gh pr create --body-file $tmp/sem.md"
git -C "$r" config --unset branch.feat.gh-merge-base

gate base-parcial 0 "$r" 'gh pr create --base main${SUFIXO} --body "sem diagrama"'
gate cd-em-outra-linha 0 "$r" "cd '$tmp/main-co'
gh pr create --body 'sem diagrama'"
gate push-muda-diretorio 0 "$r" "git push && cd '$tmp/main-co'
gh pr create --body 'sem diagrama'"
printf '<!--\n## Diagrama\n![Arquitetura da mudança](/t/pr-graph.ab/a.svg)\n-->\n' >"$tmp/comment.md"
gate imagem-comentada 2 "$r" "gh pr create --body-file $tmp/comment.md $svg"
printf '<!--\n```\n-->\ndiagrama: pulado: pedido\n' >"$tmp/comment.md"
gate cerca-em-comentario 0 "$r" "gh pr create --body-file $tmp/comment.md"
printf '```html\n<!--\n```\ndiagrama: pulado: pedido\n' >"$tmp/comment.md"
gate comentario-em-cerca 0 "$r" "gh pr create --body-file $tmp/comment.md"
mkdir "$r/~" "$tmp/fake-home"
cp "$tmp/pulado.md" "$r/~/body.md"
cp "$tmp/sem.md" "$tmp/fake-home/body.md"
HOME="$tmp/fake-home" gate tilde-com-aspas 0 "$r" "gh pr create --body-file '~/body.md'"
HOME="$tmp/fake-home" gate tilde-com-igual 0 "$r" "gh pr create --body-file=~/body.md"
HOME="$tmp/fake-home" gate tilde-solto 2 "$r" "gh pr create --body-file ~/body.md"
cp "$tmp/sem.md" "$r/~/body.md"
cp "$tmp/pulado.md" "$tmp/fake-home/body.md"
HOME="$tmp/fake-home" gate tilde-aspas-sem-diagrama 2 "$r" "gh pr create --body-file \"~/body.md\""
gate corpo-multilinha-cita-F 0 "$r" "gh pr create --body \"Exemplo -F $tmp/sem.md
diagrama: pulado: pedido\""
printf '## Diagrama\n' >"$tmp/empty-diagram.md"
gate diagrama-vazio 2 "$r" "gh pr create --body-file $tmp/empty-diagram.md $svg"
gate alt-diferente 2 "$r" "gh pr create --body-file $tmp/diag.md --attach '/t/pr-graph.ab/a.svg#Outro texto'"
gate anexo-diferente 2 "$r" "gh pr create --body-file $tmp/diag.md --attach /t/pr-graph.ab/outro.svg"
printf '## Diagrama\n![Arquitetura da mudança](/t/pr-graph.ab/a.svg) ![b](/t/pr-graph.ab/b.svg)\n' >"$tmp/two-images.md"
gate imagem-sem-anexo 2 "$r" "gh pr create --body-file $tmp/two-images.md $svg"
gate duas-imagens-anexadas 0 "$r" "gh pr create --body-file $tmp/two-images.md $svg --attach /t/pr-graph.ab/b.svg"
printf '## Diagrama\n`![Arquitetura da mudança](/t/pr-graph.ab/a.svg)`\n' >"$tmp/code-image.md"
printf '%s\n' '## Diagrama' '\![Arquitetura da mudança](/t/pr-graph.ab/a.svg)' >"$tmp/escaped-image.md"
gate imagem-escapada 2 "$r" "gh pr create --body-file $tmp/escaped-image.md $svg"
printf '%s\n' '## Diagrama' '\\![Arquitetura da mudança](/t/pr-graph.ab/a.svg)' >"$tmp/escaped-image.md"
gate imagem-apos-barra-literal 0 "$r" "gh pr create --body-file $tmp/escaped-image.md $svg"
printf '%s\n' '## Diagrama' '![foto](https://example.com/foto.png) [mapa](/t/pr-graph.ab/a.svg)' >"$tmp/escaped-image.md"
gate link-comum-nao-e-imagem 2 "$r" "gh pr create --body-file $tmp/escaped-image.md $svg"
gate imagem-em-codigo-inline 2 "$r" "gh pr create --body-file $tmp/code-image.md $svg"
printf '## Diagrama\n\n    ![Arquitetura da mudança](/t/pr-graph.ab/a.svg)\n' >"$tmp/code-image.md"
gate imagem-em-codigo-indentado 2 "$r" "gh pr create --body-file $tmp/code-image.md $svg"
printf 'Use `<!--` no exemplo.\n## Diagrama\n![Arquitetura da mudança](/t/pr-graph.ab/a.svg)\n' >"$tmp/code-image.md"
gate comentario-em-inline 0 "$r" "gh pr create --body-file $tmp/code-image.md $svg"
printf '%s\n' 'Use `` `<!--` ``.' '## Diagrama' '![Arquitetura da mudança](/t/pr-graph.ab/a.svg)' >"$tmp/code-image.md"
gate comentario-em-inline-duplo 0 "$r" "gh pr create --body-file $tmp/code-image.md $svg"
printf '%s\n' 'Use `comentário <!--' 'continua`.' '' '## Diagrama' '![Arquitetura da mudança](/t/pr-graph.ab/a.svg)' >"$tmp/code-image.md"
gate comentario-em-inline-multilinha 0 "$r" "gh pr create --body-file $tmp/code-image.md $svg"
printf '%s\n' '- Exemplo' '    ```' '    diagrama: pulado: pedido' '    ```' >"$tmp/list-code.md"
gate dispensa-em-lista-cercada 2 "$r" "gh pr create --body-file $tmp/list-code.md"
printf '%s\n' '- Exemplo' '    ```' '    texto' 'diagrama: pulado: pedido' '    ```' >"$tmp/list-code.md"
gate dispensa-fora-da-lista 0 "$r" "gh pr create --body-file $tmp/list-code.md"
gate titulo-repetido-expansivel 0 "$r" "gh pr create --title feat --title \"\$TITLE\" --body-file $tmp/pulado-release.md"

gate repo-do-comando-seguinte 2 "$r" "gh pr create --body 'sem
mapa'; gh repo view --repo outro/repo"
gate repo-depois-heredoc 2 "$r" "gh pr create --body \"\$(cat <<'EOF'
sem mapa
EOF
)\"; gh repo view --repo outro/repo"
cmd=$(cat <<'CMD'
gh pr create --body 'diagrama: pulado: pedido'
printf '%s\n' 'exemplo:
gh pr create --body "exemplo"
'
CMD
)
gate printf-apos-pr 0 "$r" "$cmd"

# A linha da regra, token a token (o create-pr.sh do pipeline a imprime).
. "$here/pr-diagram.sh"
# rule <nome> <rc> <linha> <dir> <base> <head> <corpo> <n-svg>
rule() {
  local name=$1 want=$2 line=$3 rc=0 out; shift 3
  out=$(pr_diagram "$@") || rc=$?
  [ "$rc" -eq "$want" ] && [ "$out" = "$line" ] || fail "regra $name: rc $rc, '$out' (quer $want, '$line')"
}
git -C "$r" switch -q feat
rule ausente 1 "DIAGRAMA ausente 3" "$r" "" "" "$tmp/sem.md" 0
rule anexado 0 "DIAGRAMA anexado" "$r" "" "" "$tmp/diag.md" 1
rule pulado 0 "DIAGRAMA pulado render-falhou" "$r" "" "" "$tmp/pulado.md" 0
rule pulado-caixa 0 "DIAGRAMA pulado sem-bun" "$r" "" "" "$tmp/pulado-caixa.md" 0
rule pulado-inventado 1 "DIAGRAMA motivo-desconhecido sem-tempo" "$r" "" "" "$tmp/pulado-inventado.md" 0
rule pulado-maiusculo 0 "DIAGRAMA pulado sem-bun" "$r" "" "" "$tmp/pulado-maiusculo.md" 0
rule release 0 "DIAGRAMA pulado release" "$r" "" "" "$tmp/pulado-release.md" 0 "release: v1.2.3"
rule release-fora 1 "DIAGRAMA release-sem-titulo" "$r" "" "" "$tmp/pulado-release.md" 0 "Release v1.2.3"
rule release-sem-titulo 1 "DIAGRAMA release-sem-titulo" "$r" "" "" "$tmp/pulado-release.md" 0
rule release-versao-vazia 1 "DIAGRAMA release-sem-titulo" "$r" "" "" "$tmp/pulado-release.md" 0 'release: '
rule pequeno 0 "DIAGRAMA nao-se-aplica 2" "$r" "" small "$tmp/sem.md" 0
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.renames GIT_CONFIG_VALUE_0=false \
  rule rename 0 "DIAGRAMA nao-se-aplica 2" "$r" "" rename "$tmp/sem.md" 0
rule sem-git 3 "DIAGRAMA indeterminado sem-git" "$tmp/norepo" "" "" "$tmp/sem.md" 0
rule sem-base 3 "DIAGRAMA indeterminado sem-base" "$tmp/semremoto" "" "" "$tmp/sem.md" 0
rule base-inexistente 3 "DIAGRAMA indeterminado base-inexistente" "$r" nao-existe "" "$tmp/sem.md" 0
rule sem-head 3 "DIAGRAMA indeterminado sem-head" "$r" "" nao-existe "$tmp/sem.md" 0
rule diff-falhou 3 "DIAGRAMA indeterminado diff-falhou" "$r" "" solta "$tmp/sem.md" 0

# Cercas CommonMark: exemplos não contam, e uma cerca curta não fecha uma longa.
for fence in '~~~' '   ```' '````'; do
  printf '%s\ndiagrama: pulado: pedido\n%s\n' "$fence" "$fence" >"$tmp/fenced.md"
  rule exemplo-cercado 1 'DIAGRAMA ausente 3' "$r" "" "" "$tmp/fenced.md" 0
done
printf '````\n```\n````\ndiagrama: pulado: pedido\n' >"$tmp/fenced.md"
rule dispensa-apos-cerca-longa 0 'DIAGRAMA pulado pedido' "$r" "" "" "$tmp/fenced.md" 0
rule head-fork 3 'DIAGRAMA indeterminado sem-head' "$r" "" outro:feat "$tmp/sem.md" 0

printf '~~~\r\nexemplo\r\n~~~\r\ndiagrama: pulado: pedido\r\n' >"$tmp/crlf.md"
rule cerca-crlf 0 'DIAGRAMA pulado pedido' "$r" "" "" "$tmp/crlf.md" 0
printf '## Diagrama\n![x](/tmp/x.svg)\n##\tVerificação\nPreservar.\n' >"$tmp/tab.md"
pr_diagram_text "$tmp/tab.md" drop >"$tmp/drop.md"
grep -Fq 'Preservar.' "$tmp/drop.md" || fail 'recuperação apagou seção com tabulação'
printf '## Diagrama\n![x](/tmp/x.svg)\n# Verificação\nPreservar.\n' >"$tmp/h1.md"
pr_diagram_text "$tmp/h1.md" drop >"$tmp/drop.md"
grep -Fq '# Verificação' "$tmp/drop.md" && grep -Fq 'Preservar.' "$tmp/drop.md" || fail 'recuperação apagou título de primeiro nível'
printf '## Diagrama\r\n![x](/tmp/x.svg)\r\n## Verificação\r\nPreservar.\r\n' >"$tmp/drop-crlf.md"
pr_diagram_text "$tmp/drop-crlf.md" drop >"$tmp/drop.md"
grep -Fq 'diagrama: pulado: upload-parcial' "$tmp/drop.md" && ! grep -Fq '/tmp/x.svg' "$tmp/drop.md" \
  || fail 'recuperação CRLF não removeu a imagem local'

# Lista de motivos = os PULADO do cabeçalho do pr-graph.sh + os `pulado: <motivo>` que os docs mandam
# escrever; a tabela do pr-graph.md repete o cabeçalho. Motivo novo num deles sem entrar na lista faria
# a trava recusar o PR que o segue.
skills=$here/../skills
lista=$(printf '%s\n' $PR_DIAGRAM_MOTIVOS | sort)
script=$(sed -n 's/^#   PULADO \([a-z][a-z0-9-]*\).*/\1/p' "$skills/pr/scripts/pr-graph.sh" | sort -u)
tabela=$(grep '^| `PULADO <motivo>`' "$skills/pr/references/pr-graph.md" | sed 's/.*Motivos://' | grep -oE '`[a-z][a-z0-9-]*`' | tr -d '`' | sort -u)
docs=$(cat "$skills/pr/SKILL.md" "$skills/pr/references/pr-graph.md" "$skills/pipeline/references/issue-loop.md" \
  | grep -oE 'pulado: [a-z][a-z0-9-]*' | sed 's/.* //')
aceitos=$(printf '%s\n' "$script" "$docs" | sort -u)
[ "$(printf '%s\n' "$script" | wc -l)" -ge 19 ] || fail "motivos: cabeçalho do pr-graph.sh não lido: $script"
[ "$script" = "$tabela" ] || fail "motivos: tabela do pr-graph.md ≠ cabeçalho do pr-graph.sh: $(diff <(echo "$tabela") <(echo "$script") | grep '^[<>]' | tr '\n' ' ')"
[ "$lista" = "$aceitos" ] || fail "motivos: lista ≠ pr-graph.sh + docs: $(diff <(echo "$lista") <(echo "$aceitos") | grep '^[<>]' | tr '\n' ' ')"

# rtk / rtk proxy / espaços extras / continuação de linha + hooks.json (presença, matcher Bash|Monitor e sem .if estreito)
gate rtk-gh-sem-diagrama 2 "$r" "rtk gh pr create --title x --body-file $tmp/sem.md"
gate rtk-proxy-gh-sem-diagrama 2 "$r" "rtk proxy gh pr create --title x --body-file $tmp/sem.md"
gate gh-dois-espacos-sem-diagrama 2 "$r" "gh  pr create --title x --body-file $tmp/sem.md"
gate gh-cont-linha-sem-diagrama 2 "$r" $'gh \\\npr create --title x --body-file '"$tmp/sem.md"
hooks_json=$here/../plugins/claude/hooks/hooks.json
jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash|Monitor") | .hooks[] | select(.command? | tostring | contains("pr-diagram-gate.sh"))' "$hooks_json" >/dev/null 2>&1 \
  || fail "hooks.json não registra pr-diagram-gate.sh sob matcher Bash|Monitor"
if jq -e '.. | objects | select(.command? | tostring | contains("pr-diagram-gate.sh")) | select(.if? == "Bash(gh pr create *)" or .if? == "Bash(gh pr new *)")' "$hooks_json" >/dev/null 2>&1; then
  fail "hooks.json restringe pr-diagram-gate.sh a 'Bash(gh pr create *)' e pula cd/timeout/rtk"
fi

# Os outros hosts: o mesmo veredito, com o comando onde cada host o põe e a resposta na forma de cada um.
# host <nome> <modo> <rc> <json do stdin> <filtro jq que o stdout tem de satisfazer, ou vazio = stdout vazio>
host() {
  local name=$1 mode=$2 want=$3 json=$4 expect=$5 rc=0
  printf '%s' "$json" | "$here/pr-diagram-gate.sh" $mode >"$tmp/$name.out" 2>"$tmp/$name.err" || rc=$?
  [ "$rc" -eq "$want" ] || fail "$name: rc $rc (quer $want), stderr: $(cat "$tmp/$name.err")"
  if [ -z "$expect" ]; then
    [ ! -s "$tmp/$name.out" ] || fail "$name: stdout devia ser vazio: $(cat "$tmp/$name.out")"
  else
    jq -e "$expect" "$tmp/$name.out" >/dev/null 2>&1 || fail "$name: stdout fora do contrato ($expect): $(cat "$tmp/$name.out")"
  fi
}
ruim="gh pr create --title t --body-file $tmp/sem.md"
bom="gh pr create --title t --body-file $tmp/pulado.md"
# Grok Build, terminal: `toolInput.command`; a recusa vem em `decision`, porque hook de plugin lá ignora `permission`.
grokt() { jq -cn --arg c "$1" --arg d "$2" --arg w "$r" '{hookEventName: "pre_tool_use", hook_event_name: "PreToolUse", toolName: "run_terminal_command", toolInput: ({command: $c} + (if $d == "" then {} else {cwd: $d} end)), cwd: $w, workspaceRoot: $w}'; }
nega_cursor='.permission == "deny" and .decision == "deny" and (.reason | startswith("DIAGRAMA ausente: PR com 3 arquivos")) and .agent_message == .reason and .user_message == .reason'
host grok-terminal-recusa cursor 0 "$(grokt "$ruim" '')" "$nega_cursor"
# Grok Build, janela de agentes (beforeShellExecution): `command` na raiz; resposta inválida lá bloqueia,
# então o que passa imprime o `allow`.
grokj() { jq -cn --arg c "$1" --arg d "$r" '{hook_event_name: "beforeShellExecution", command: $c, cwd: $d, sandbox: false}'; }
host grok-janela-recusa cursor 0 "$(grokj "$ruim")" "$nega_cursor"
host grok-janela-passa cursor 0 "$(grokj "$bom")" '. == {permission: "allow"}'
# Antigravity: `toolCall.args.CommandLine`, e o `Cwd` da chamada quando o modelo o passa.
agy() { jq -cn --arg c "$1" --arg d "$2" --arg w "$3" '{toolCall: {id: "toolu_01", name: "run_command", args: ({CommandLine: $c, WaitMsBeforeAsync: 5000} + (if $d == "" then {} else {Cwd: $d} end))}, stepIdx: 1, hookEventName: "PreToolUse", cwd: $w, workspacePaths: [$w]}'; }
nega_agy='.decision == "deny" and (.reason | startswith("DIAGRAMA ausente: PR com 3 arquivos")) and (has("permission") | not)'
host agy-recusa agy 0 "$(agy "$ruim" '' "$r")" "$nega_agy"
host agy-passa agy 0 "$(agy "$bom" '' "$r")" '. == {decision: "allow"}'
# O diretório julgado é o da chamada, não o da sessão: sessão aberta acima do repo não fura a trava, e
# sessão no repo não prende o `gh` que roda fora dele. `$tmp` não é repo.
host agy-cwd-da-chamada agy 0 "$(agy "$ruim" "$r" "$tmp")" "$nega_agy"
host agy-cwd-relativo agy 0 "$(agy "$ruim" "$(basename "$r")" "$(dirname "$r")")" "$nega_agy"
host agy-cwd-fora-do-repo agy 0 "$(agy "$ruim" "$tmp" "$r")" '. == {decision: "allow"}'
host grok-cwd-da-chamada cursor 0 "$(grokt "$ruim" "$r" | jq -c --arg t "$tmp" '.cwd = $t')" "$nega_cursor"
# Modo que a trava não conhece passa calado.
host modo-desconhecido windsurf 0 "$(agy "$ruim" '' "$r")" ''

# Registro do hook em cada adaptador: sem ele a trava não roda, e o teste acima provaria um script solto.
plugins=$here/../plugins
jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.type == "command") | .command | test("PLUGIN_ROOT.*/scripts/pr-diagram-gate\\.sh\"?$")' \
  "$plugins/codex/hooks/hooks.json" >/dev/null 2>&1 || fail "plugins/codex/hooks/hooks.json não registra pr-diagram-gate.sh em PreToolUse/Bash"
# Grok Build: a mesma entrada serve às duas superfícies. A janela de agentes lê o `command` da entrada; o
# terminal lê a lista `hooks` dela como grupo. O `matcher` também serve às duas: na janela casa o texto do
# comando (só `gh … pr` chega à trava, e o `allow` dela não toca outro comando); no terminal, o nome da tool.
jq -e '.version == 1 and (.hooks.beforeShellExecution | length == 1) and (.hooks.beforeShellExecution[0] | .matcher == "Bash|gh[\\s\\S]*pr"
    and (.command | test("/scripts/pr-diagram-gate\\.sh\" cursor$")) and (.hooks | length == 1) and .hooks[0].type == "command" and .hooks[0].command == .command)' \
  "$plugins/cursor/hooks/hooks.json" >/dev/null 2>&1 || fail "plugins/cursor/hooks/hooks.json não registra pr-diagram-gate.sh cursor nas duas formas"
# Antigravity: grupo nomeado na raiz do plugin, e o comando relativo a ela (o hook roda com cwd no plugin).
jq -e '.["pr-diagram-gate"] | .enabled == true and (.PreToolUse[] | select(.matcher == "run_command") | .hooks[] | .command == "./scripts/pr-diagram-gate.sh agy")' \
  "$plugins/agy/hooks.json" >/dev/null 2>&1 || fail "plugins/agy/hooks.json não registra pr-diagram-gate.sh agy em PreToolUse/run_command"

echo "pr-diagram-gate: ok"
