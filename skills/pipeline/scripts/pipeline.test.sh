#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# O dispatcher alcança o wrapper de push do babysit.
set +e
"$here/pipeline-cmd.sh" push-pr >"$tmp/push-pr.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "push-pr sem argumentos deveria sair 2"
grep -Fq 'uso: push-pr.sh' "$tmp/push-pr.out" || fail "push-pr não foi despachado"

# O passo 4 do issue-loop roda o portão de rastro pelo dispatcher, antes do push.
set +e
"$here/pipeline-cmd.sh" trace-gate >"$tmp/trace-gate.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "trace-gate sem argumentos deveria sair 2"
grep -Fq 'USO sem-corpo' "$tmp/trace-gate.out" || fail "trace-gate não foi despachado"

# Um único deadline cobre a issue e sobrevive à adoção pelo PR.
runtime="$tmp/runtime"
cycle="$here/../../babysit/scripts/cycle.sh"
XDG_RUNTIME_DIR="$runtime" "$cycle" pipeline-begin 42 acme/demo 60 >/dev/null
XDG_RUNTIME_DIR="$runtime" "$cycle" pipeline-check 42 acme/demo >/dev/null
issue_state="$runtime/groundfast/groundfast-babysit-acme-demo-42.state"
before=$(jq -r .deadline "$issue_state")
XDG_RUNTIME_DIR="$runtime" "$cycle" pipeline-adopt 42 acme/demo 77 >/dev/null
pr_state="$runtime/groundfast/groundfast-babysit-acme-demo-77.state"
[ ! -e "$issue_state" ] || fail "estado da issue sobreviveu à adoção"
[ "$before" = "$(jq -r .deadline "$pr_state")" ] || fail "deadline foi reiniciado"
[ "$(jq -r .phase "$pr_state")" = babysit ] || fail "fase não virou babysit"
XDG_RUNTIME_DIR="$runtime" "$cycle" end 77 acme/demo >/dev/null
set +e
XDG_RUNTIME_DIR="$runtime" "$cycle" pipeline-begin 43 acme/demo 45 >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "orçamento fora da enumeração foi aceito"
XDG_RUNTIME_DIR="$runtime" "$cycle" pipeline-begin 44 acme/demo 30 >/dev/null
XDG_RUNTIME_DIR="$runtime" "$cycle" pipeline-adopt 44 acme/demo 88 >/dev/null
expired="$runtime/groundfast/groundfast-babysit-acme-demo-88.state"
now=$(date +%s)
jq --argjson now "$now" '.start=($now-1800) | .deadline=($now-1)' "$expired" >"$expired.tmp"
mv "$expired.tmp" "$expired"
set +e
XDG_RUNTIME_DIR="$runtime" "$here/pipeline-cmd.sh" wait-ci 88 acme/demo >"$tmp/wait-expired.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 5 ] || fail "espera ignorou deadline expirado"
grep -Fq 'ORÇAMENTO ESTOURADO' "$tmp/wait-expired.out" || fail "espera não explicou corte por orçamento"
set +e
XDG_RUNTIME_DIR="$runtime" "$here/pipeline-cmd.sh" wait-review --ping 88 acme/demo >"$tmp/wait-ping-expired.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 5 ] || fail "wait-review --ping usou --ping como número do PR"
grep -Fq 'ORÇAMENTO ESTOURADO' "$tmp/wait-ping-expired.out" || fail "wait-review --ping não herdou o deadline"
# Deadline da issue no meio da espera (+4 s: folga para o pré-check em máquina
# carregada): wait-ci converte o próprio timeout em
# VEREDITO e sai 0; o dispatcher lê o relógio e diz que a issue estourou.
hang_bin="$tmp/hang-bin"
mkdir "$hang_bin"
printf '#!/usr/bin/env bash\nexec sleep 30\n' >"$hang_bin/gh"
chmod +x "$hang_bin/gh"
now=$(date +%s)
jq --argjson now "$now" '.start=($now-1800) | .deadline=($now+4)' "$expired" >"$expired.tmp"
mv "$expired.tmp" "$expired"
set +e
XDG_RUNTIME_DIR="$runtime" PATH="$hang_bin:$PATH" "$here/pipeline-cmd.sh" wait-ci 88 acme/demo >"$tmp/wait-cut.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 5 ] || fail "espera cortada pelo deadline da issue saiu $rc: $(cat "$tmp/wait-cut.out")"
grep -Fqx 'ORÇAMENTO ESTOURADO — deadline da issue passou durante a espera' "$tmp/wait-cut.out" || fail "corte pelo deadline sem a linha de orçamento: $(cat "$tmp/wait-cut.out")"
# Estado que some durante a espera (outra sessão, logout): a releitura que falha
# não é "não estourou" — sai com o erro dela, e o orçamento não reinicia calado.
gone_bin="$tmp/gone-bin"; mkdir "$gone_bin"
printf '#!/usr/bin/env bash\nrm -f %q\nexec sleep 30\n' "$expired" >"$gone_bin/gh"; chmod +x "$gone_bin/gh"
now=$(date +%s)
jq --argjson now "$now" '.start=($now-1800) | .deadline=($now+4)' "$expired" >"$expired.tmp"
mv "$expired.tmp" "$expired"
set +e
XDG_RUNTIME_DIR="$runtime" PATH="$gone_bin:$PATH" "$here/pipeline-cmd.sh" wait-ci 88 acme/demo >"$tmp/wait-gone.out" 2>&1
rc=$?
set -e
{ [ "$rc" -eq 3 ] && grep -Fq 'não iniciado' "$tmp/wait-gone.out"; } || fail "estado apagado durante a espera saiu $rc: $(cat "$tmp/wait-gone.out")"

# Fila automática pagina todas as respostas e falha fechada em erro explícito.
queue_bin="$tmp/queue-bin"
mkdir "$queue_bin"
cat >"$queue_bin/git" <<'SH'
#!/usr/bin/env bash
# `get-url [--push --all] origin`: URL do GitHub; GIT_FAKE_PUSHURL simula pushurl divergente.
if [ "${1:-}" = remote ] && [ "${2:-}" = get-url ] && [ "${!#}" = origin ]; then
  case " $* " in *" --push "*) [ -z "${GIT_FAKE_PUSHURL:-}" ] || { echo "$GIT_FAKE_PUSHURL"; exit 0; } ;; esac
  echo https://github.com/acme/demo.git; exit 0
fi
exec /usr/bin/git "$@"
SH
cat >"$queue_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then
  if [[ "$*" == *'issue(number:$num)'* ]]; then
    [ "${GH_FAIL_EXPLICIT:-0}" = 0 ] || exit 1
    printf '%s\n' '{"data":{"repository":{"issue":{"number":42,"title":"Explicit","url":"https://github.com/acme/demo/issues/42","state":"OPEN","author":{"login":"a"},"assignees":{"nodes":[]}}}}}'
  else
    printf '%s\n' '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"label":{"name":"ready-for-agent"}}}}'
  fi
  exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ]; then
  printf '[[{"number":1,"title":"%s","html_url":"https://github.com/acme/demo/issues/1","state":"open","user":{"login":"a"},"assignees":[]}],[{"number":2,"title":"Second","html_url":"https://github.com/acme/demo/issues/2","state":"open","user":{"login":"b"},"assignees":[]},{"number":3,"title":"PR","html_url":"https://github.com/acme/demo/pull/3","state":"open","pull_request":{},"user":{"login":"c"},"assignees":[]}]]' "${GH_MOCK_TITLE:-First}"
  exit 0
fi
exit 9
SH
chmod +x "$queue_bin/git" "$queue_bin/gh"
PATH="$queue_bin:$PATH" "$here/issue-queue.sh" acme/demo >"$tmp/queue.out"
grep -Fq 'pipelineáveis: 2' "$tmp/queue.out" || fail "paginação não trouxe duas issues"
# Título é texto de qualquer um que abre issue: mascarado antes do corte. A
# senha começa na coluna ~167 do título, onde a fatia antiga de 180 a partia.
PATH="$queue_bin:$PATH" GH_MOCK_TITLE="$(printf 'x%.0s' {1..150})postgres://admin:SenhaSecreta123@db" \
  "$here/issue-queue.sh" acme/demo >"$tmp/queue-title.out"
! grep -Fq 'admin:Sen' "$tmp/queue-title.out" || fail "issue-queue vazou pedaço de senha do título: $(grep -o 'postgres[^ ]*' "$tmp/queue-title.out")"
grep -Fq 'postgres://admin:[REDACTED]' "$tmp/queue-title.out" || fail "issue-queue não mascarou a URL do título: $(grep -o 'postgres[^ ]*' "$tmp/queue-title.out")"
grep -Fq '#1 OPEN' "$tmp/queue.out" || fail "primeira página ausente"
grep -Fq '#2 OPEN' "$tmp/queue.out" || fail "segunda página ausente"
! grep -Fq '#3 OPEN' "$tmp/queue.out" || fail "PR entrou como issue"
set +e
PATH="$queue_bin:$PATH" GH_FAIL_EXPLICIT=1 "$here/issue-queue.sh" acme/demo '#42' >"$tmp/queue-fail.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 4 ] || fail "erro de leitura explícita virou sucesso"

# Dependência nativa: bloqueada sai da fila com os bloqueadores abertos (de outro repo, com
# owner/name); blocked_by 0 e bloqueador fechado entram; só leitura que falha vira BLOQUEIO
# ILEGÍVEL e bloqueia aquela issue; issue repetida entre páginas aparece uma vez; #N avisa.
dep_bin="$tmp/dep-bin"
mkdir "$dep_bin"
cp "$queue_bin/git" "$dep_bin/git"
cat >"$dep_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then
  if [[ "$*" == *'issue(number:$num)'* ]]; then
    if [ "${GH_XREPO_BLOCKER:-0}" = 1 ]; then
      printf '%s\n' '{"data":{"repository":{"issue":{"number":42,"title":"Explicit","url":"https://github.com/acme/demo/issues/42","state":"OPEN","author":{"login":"a"},"assignees":{"nodes":[]},"blockedBy":{"pageInfo":{"hasNextPage":true},"nodes":[{"number":7,"state":"OPEN","repository":{"nameWithOwner":"Acme/Demo"}},{"number":5,"state":"OPEN","repository":{"nameWithOwner":"other/lib"}}]}}}}}'
    elif [ "${GH_NO_OPEN_BLOCKER:-0}" = 1 ]; then
      printf '%s\n' '{"data":{"repository":{"issue":{"number":42,"title":"Explicit","url":"https://github.com/acme/demo/issues/42","state":"OPEN","author":{"login":"a"},"assignees":{"nodes":[]},"blockedBy":{"nodes":[{"number":8,"state":"CLOSED"}]}}}}}'
    else
      printf '%s\n' '{"data":{"repository":{"issue":{"number":42,"title":"Explicit","url":"https://github.com/acme/demo/issues/42","state":"OPEN","author":{"login":"a"},"assignees":{"nodes":[]},"blockedBy":{"nodes":[{"number":7,"state":"OPEN"},{"number":8,"state":"CLOSED"},{"number":9,"state":"OPEN"}]}}}}}'
    fi
  else
    printf '%s\n' '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"label":{"name":"ready-for-agent"}}}}'
  fi
  exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ]; then
  r='"repository_url":"https://api.github.com/repos/acme/demo"'
  # A leitura por issue só é válida com --slurp: sem ele o gh real concatena páginas.
  case "$*" in *dependencies/blocked_by*) [[ "$*" == *--slurp* ]] || exit 9 ;; esac
  case "$*" in
    *issues/11/dependencies/blocked_by*) printf '[[{"number":7,"state":"open",%s},{"number":8,"state":"closed",%s}],[{"number":9,"state":"open",%s},{"number":5,"state":"open","repository_url":"https://api.github.com/repos/other/lib"}]]' "$r" "$r" "$r" ;;
    *issues/12/dependencies/blocked_by*) exit 1 ;;
    *issues/19/dependencies/blocked_by*) printf '[["x"]]' ;;
    *issues/20/dependencies/blocked_by*) printf '[[]]'; exit 1 ;;
    *issues/21/dependencies/blocked_by*) printf '[[{"number":7,"state":"open","repository_url":"https://api.github.com/repos/ACME/Demo"}]]' ;;
    *issues/14/dependencies/blocked_by*) printf '[[{"number":8,"state":"closed",%s}]]' "$r" ;;
    *issues/15/dependencies/blocked_by*) printf '[[]]' ;;
    *issues/22/dependencies/blocked_by*) printf '[[{"number":7,"state":"OPEN",%s},{"number":9,%s}]]' "$r" "$r" ;;
    *issues/1[678]/dependencies/blocked_by*) printf '[[{"number":7,"state":"open",%s}]]' "$r" ;;
    *dependencies/blocked_by*) exit 9 ;;
    *)
      s() { printf '"issue_dependencies_summary":{"blocked_by":%s,"blocking":0,"total_blocked_by":%s,"total_blocking":0}' "$1" "$1"; }
      i() { printf '{"number":%s,"title":"%s","html_url":"https://github.com/acme/demo/issues/%s","state":"open","user":{"login":"a"},"assignees":[]%s}' "$1" "$2" "$1" "${3:+,$3}"; }
      if [ "${GH_ALL_BLOCKED:-0}" = 1 ]; then
        printf '[[%s,%s]]' "$(i 11 Travada "$(s 2)")" "$(i 17 Segunda "$(s 1)")"
        exit 0
      fi
      printf '[[%s,%s,%s,%s,%s,%s,%s],[%s,%s,%s,%s,%s,%s,%s,%s]]' \
        "$(i 10 Livre "$(s 0)")" "$(i 11 Travada "$(s 2)")" "$(i 12 Ilegivel "$(s 1)")" \
        "$(i 14 Fechada "$(s 1)")" "$(i 15 Vazia "$(s 1)")" \
        "$(i 16 "${GH_LONG_TITLE:-Longa}" "$(s 1)")" "$(i 17 Segunda "$(s 1)")" \
        "$(i 10 Livre "$(s 0)")" "$(i 18 "${GH_TOKEN_TITLE:-Token}" "$(s 1)")" "$(i 13 'Outra livre')" "$(i 17 Segunda "$(s 1)")" \
        "$(i 19 Lixo "$(s 1)")" "$(i 20 SaiuUm "$(s 1)")" "$(i 21 Caixa "$(s 1)")" "$(i 22 Estado "$(s 1)")"
      ;;
  esac
  exit 0
fi
exit 9
SH
chmod +x "$dep_bin/git" "$dep_bin/gh"
# Título longo com acentos: o corte do redact cai no meio de um multibyte; a linha seguinte tem de sobreviver.
# Só fica vermelho no macOS: o cut do BSD recusa multibyte partido, o GNU corta por byte e passa.
long_title="Títulos $(printf 'ç%.0s' {1..150})"
token_title="vazou ghp_$(printf 'a%.0s' {1..36}) fim"
LC_ALL=en_US.UTF-8 PATH="$dep_bin:$PATH" GH_LONG_TITLE="$long_title" GH_TOKEN_TITLE="$token_title" \
  "$here/issue-queue.sh" acme/demo >"$tmp/queue-dep.out" 2>&1 || fail "fila com bloqueio saiu com erro: $(cat "$tmp/queue-dep.out")"
grep -Fq 'pipelineáveis: 4' "$tmp/queue-dep.out" || fail "fila com bloqueio deveria ter 4 pipelineáveis (10, 13, 14, 15): $(cat "$tmp/queue-dep.out")"
[ "$(grep -o '^#1[0-9] OPEN' "$tmp/queue-dep.out" | tr -d '\n')" = '#10 OPEN#14 OPEN#15 OPEN#13 OPEN' ] || fail "ordem da fila mudou (esperado 10, 14, 15, 13 — ordem de chegada): $(cat "$tmp/queue-dep.out")"
[ "$(grep -c '^#10 OPEN' "$tmp/queue-dep.out")" = 1 ] || fail "issue repetida entre páginas apareceu mais de uma vez: $(cat "$tmp/queue-dep.out")"
[ "$(grep -c '^#17 ' "$tmp/queue-dep.out")" = 1 ] || fail "bloqueada repetida entre páginas apareceu mais de uma vez"
grep -Fq '#13 OPEN' "$tmp/queue-dep.out" || fail "issue sem issue_dependencies_summary não entrou na fila"
grep -Fq '#14 OPEN' "$tmp/queue-dep.out" || fail "blocked_by 1 com bloqueador fechado deveria ficar na fila"
grep -Fq '#15 OPEN' "$tmp/queue-dep.out" || fail "lista de bloqueadores vazia deveria deixar a issue na fila"
! grep -Fq '#14 BLOQ' "$tmp/queue-dep.out" && ! grep -Fq '#15 BLOQ' "$tmp/queue-dep.out" || fail "leitura válida sem bloqueio aberto virou token de bloqueio"
! grep -Fq '#11 OPEN' "$tmp/queue-dep.out" || fail "issue bloqueada entrou na fila"
grep -Fq '#11 BLOQUEADA por #7, #9, other/lib#5 ·' "$tmp/queue-dep.out" || fail "bloqueada sem a linha BLOQUEADA por (só abertos; outro repo com owner/name): $(cat "$tmp/queue-dep.out")"
! grep -Fq '#8' "$tmp/queue-dep.out" || fail "bloqueador fechado apareceu"
! grep -Fq '#12 OPEN' "$tmp/queue-dep.out" || fail "issue com bloqueio ilegível entrou na fila"
grep -Fq '#12 BLOQUEIO ILEGÍVEL ·' "$tmp/queue-dep.out" || fail "falha de leitura sem o token BLOQUEIO ILEGÍVEL"
! grep -Fq '#12 BLOQUEADA' "$tmp/queue-dep.out" || fail "falha de leitura conflada com BLOQUEADA"
grep -Fq '#16 BLOQUEADA por #7 · Títulos' "$tmp/queue-dep.out" || fail "bloqueada de título longo com acentos sumiu: $(cat "$tmp/queue-dep.out")"
grep -Fq '#17 BLOQUEADA por #7 ·' "$tmp/queue-dep.out" || fail "bloqueada depois do título longo sumiu"
grep -Fq '#19 BLOQUEIO ILEGÍVEL ·' "$tmp/queue-dep.out" || fail "payload que o jq rejeita ([[\"x\"]]) não virou BLOQUEIO ILEGÍVEL: $(cat "$tmp/queue-dep.out")"
grep -Fq '#20 BLOQUEIO ILEGÍVEL ·' "$tmp/queue-dep.out" || fail "gh que sai 1 imprimindo [[]] não virou BLOQUEIO ILEGÍVEL"
grep -Fq '#21 BLOQUEADA por #7 ·' "$tmp/queue-dep.out" || fail "repository_url com outra caixa deveria sair como #N local: $(cat "$tmp/queue-dep.out")"
grep -Fq '#18 BLOQUEADA por #7 ·' "$tmp/queue-dep.out" || fail "bloqueada com token no título sumiu"
! grep -Fq 'ghp_a' "$tmp/queue-dep.out" || fail "token do título vazou na linha bloqueada"
# estado fora do "closed" (maiúsculo, ausente) conta como aberto: bloqueia, não libera
grep -Fq '#22 BLOQUEADA por #7, #9 ·' "$tmp/queue-dep.out" || fail "estado OPEN maiúsculo/ausente deveria bloquear: $(cat "$tmp/queue-dep.out")"
# issue sem bloqueio no resumo não faz leitura por issue (o fake sai 9 e viraria ILEGÍVEL)
! grep -Eq '^#(10|13) BLOQ' "$tmp/queue-dep.out" || fail "issue livre fez leitura de bloqueadores: $(cat "$tmp/queue-dep.out")"
# sem o resumo, a casa diz que não conferiu; resumo e lista divergentes também ficam visíveis
grep -Fqx 'AVISO: a API não trouxe issue_dependencies_summary para #13 — bloqueio nativo não conferido' "$tmp/queue-dep.out" \
  || fail "issue sem resumo entrou calada: $(cat "$tmp/queue-dep.out")"
grep -Fqx 'AVISO: #14 resumo diz bloqueio aberto e a lista não trouxe nenhum — entra na fila' "$tmp/queue-dep.out" \
  || fail "divergência resumo × lista calada (#14): $(cat "$tmp/queue-dep.out")"
grep -Fqx 'AVISO: #15 resumo diz bloqueio aberto e a lista não trouxe nenhum — entra na fila' "$tmp/queue-dep.out" \
  || fail "divergência resumo × lista calada (#15)"
# fila inteira bloqueada (o caso #141–#146 atrás do #138): zero pipelineáveis, seção e linhas
PATH="$dep_bin:$PATH" GH_ALL_BLOCKED=1 "$here/issue-queue.sh" acme/demo >"$tmp/queue-dep-all.out" 2>&1 || fail "fila toda bloqueada saiu com erro"
grep -Fqx 'pipelineáveis: 0' "$tmp/queue-dep-all.out" || fail "fila toda bloqueada deveria ter 0 pipelineáveis: $(cat "$tmp/queue-dep-all.out")"
grep -Fqx '(nenhuma issue elegível)' "$tmp/queue-dep-all.out" || fail "fila toda bloqueada sem (nenhuma issue elegível)"
grep -Fqx 'fora da fila por dependência nativa:' "$tmp/queue-dep-all.out" || fail "fila toda bloqueada sem o cabeçalho da seção"
grep -Fq '#11 BLOQUEADA por' "$tmp/queue-dep-all.out" && grep -Fq '#17 BLOQUEADA por #7' "$tmp/queue-dep-all.out" || fail "fila toda bloqueada sem as linhas: $(cat "$tmp/queue-dep-all.out")"
grep -Fq '[REDACTED]' "$tmp/queue-dep.out" || fail "linha bloqueada não mascarou o token do título"
PATH="$dep_bin:$PATH" "$here/issue-queue.sh" acme/demo '#42' >"$tmp/queue-dep-explicit.out"
grep -Fq '#42 OPEN' "$tmp/queue-dep-explicit.out" || fail "#N explícito bloqueado deveria entrar na lista"
grep -Fqx 'AVISO: #42 tem bloqueio aberto por #7, #9' "$tmp/queue-dep-explicit.out" || fail "#N explícito bloqueado sem aviso: $(cat "$tmp/queue-dep-explicit.out")"
PATH="$dep_bin:$PATH" GH_XREPO_BLOCKER=1 "$here/issue-queue.sh" acme/demo '#42' >"$tmp/queue-dep-xrepo.out"
grep -Fqx 'AVISO: #42 tem bloqueio aberto por #7, other/lib#5 (+ mais)' "$tmp/queue-dep-xrepo.out" || fail "AVISO de outro repo/paginação: $(cat "$tmp/queue-dep-xrepo.out")"
PATH="$dep_bin:$PATH" GH_NO_OPEN_BLOCKER=1 "$here/issue-queue.sh" acme/demo '#42' >"$tmp/queue-dep-free.out"
grep -Fq '#42 OPEN' "$tmp/queue-dep-free.out" || fail "#N explícito sem bloqueio aberto não entrou"
! grep -Fq 'AVISO' "$tmp/queue-dep-free.out" || fail "aviso de bloqueio sem bloqueio aberto: $(cat "$tmp/queue-dep-free.out")"

# Contexto pagina todos os comentários e também falha fechado.
context_bin="$tmp/context-bin"
mkdir "$context_bin"
cp "$queue_bin/git" "$context_bin/git"
cat >"$context_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = api ] && [[ "${2:-}" = repos/*/issues/42 ]]; then
  printf '%s\n' '{"number":42,"title":"Issue","html_url":"https://github.com/acme/demo/issues/42","state":"open","created_at":"2026-01-01","body":"Body\nCriterio de aceite: palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra fim-do-criterio.","user":{"login":"a"},"labels":[],"assignees":[]}'
  exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ]; then
  [ "${GH_FAIL_COMMENTS:-0}" = 0 ] || exit 1
  printf '%s\n' '[[{"created_at":"2026-01-02","body":"First comment","user":{"login":"a"}}],[{"created_at":"2026-01-03","body":"Second comment","user":{"login":"b"}}]]'
  exit 0
fi
exit 9
SH
chmod +x "$context_bin/git" "$context_bin/gh"
PATH="$context_bin:$PATH" "$here/issue-context.sh" 42 acme/demo >"$tmp/context.out"
grep -Fq 'First comment' "$tmp/context.out" || fail "primeira página de comentários ausente"
grep -Fq 'Second comment' "$tmp/context.out" || fail "segunda página de comentários ausente"
# Requisito escrito num parágrafo só chega inteiro: o corte de 200 do prompt tiraria o fim do critério.
grep -Fqx "Criterio de aceite: palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra palavra fim-do-criterio." "$tmp/context.out" || fail "linha longa do body chegou cortada: $(grep -m1 '^Criterio' "$tmp/context.out" | tail -c 40)"
set +e
PATH="$context_bin:$PATH" GH_FAIL_COMMENTS=1 "$here/issue-context.sh" 42 acme/demo >"$tmp/context-fail.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 4 ] || fail "erro de comentários virou contexto parcial"

# Duas sessões, inclusive sob o mesmo login, disputam a criação atômica do ref.
git init -q --bare -b main "$tmp/remote.git"
git init -q -b main "$tmp/seed"
git -C "$tmp/seed" config user.email test@example.com
git -C "$tmp/seed" config user.name Test
printf base >"$tmp/seed/file"
git -C "$tmp/seed" add file
git -C "$tmp/seed" commit -qm base
git -C "$tmp/seed" remote add origin "$tmp/remote.git"
git -C "$tmp/seed" push -qu origin main
for clone in one two; do
  git clone -q "$tmp/remote.git" "$tmp/$clone"
  git -C "$tmp/$clone" config user.email test@example.com
  git -C "$tmp/$clone" config user.name Test
done
claim_bin="$tmp/claim-bin"
mkdir "$claim_bin"
cp "$queue_bin/git" "$claim_bin/git"
cat >"$claim_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
# A API real devolve dezenas de headers antes do corpo.
headers() {
  printf 'HTTP/2.0 %s %s\r\n' "$1" "$2"
  for h in Server Date Content-Type Cache-Control Vary ETag X-GitHub-Media-Type X-GitHub-Request-Id; do
    printf '%s: x\r\n' "$h"
  done
  printf '\r\n'
}
case "${1:-} ${2:-}" in
  'api user')
    [ -z "${GH_USER_FAIL:-}" ] || { echo "HTTP 401: Bad credentials" >&2; exit 1; }
    echo "${GH_USER:-tester}" ;;
  'api repos/acme/demo/git/refs')
    echo post >>"$GH_FAKE_STATE/posts"
    shift 2
    ref= sha= method= include=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --method) method=$2; shift 2 ;;
        --include) include=1; shift ;;
        -f)
          case "$2" in ref=*) ref=${2#ref=} ;; sha=*) sha=${2#sha=} ;; *) exit 9 ;; esac
          shift 2 ;;
        *) exit 9 ;;
      esac
    done
    [ "$method" = POST ] && [ "$include" -eq 1 ] && [ -n "$ref" ] && [ -n "$sha" ] || exit 9
    mode=${GH_CREATE_MODE:-normal}
    case "$mode" in
      401|403|409|422|500)
        headers "$mode" Error; echo '{"message":"API error"}'; echo "gh: HTTP $mode" >&2; exit 1 ;;
      network) echo 'connection reset' >&2; exit 1 ;;
      timeout) exit 124 ;;
      timeout-conflict) headers 409 Conflict; exit 124 ;;
    esac
    if git --git-dir="${GH_FAKE_REMOTE:-$GH_FAKE_STATE/remote.git}" update-ref "$ref" "$sha" '' 2>/dev/null; then
      status=201
      [ "$mode" != status-200 ] || status=200
      [ "$mode" = no-status ] || headers "$status" Created
      [ "$mode" != stderr-noise ] || echo 'A new release of gh is available' >&2
      case "$mode" in
        invalid-json) echo '{'; exit 0 ;;
        empty) exit 0 ;;
        wrong-ref) ref="$ref/other" ;;
        wrong-sha) sha=0000000000000000000000000000000000000000 ;;
        missing-type) jq -nc --arg ref "$ref" --arg sha "$sha" '{ref:$ref,object:{sha:$sha}}'; exit 0 ;;
        multiple) echo '{}' ;;
      esac
      jq -nc --arg ref "$ref" --arg sha "$sha" '{ref:$ref,object:{type:"commit",sha:$sha}}'
      [ "$mode" != trailing ] || echo '{}'
      [ "$mode" != timeout-created ] || exit 124
      [ "$mode" != process-error ] || exit 1
    else
      # A vencedora atribuiu antes (now) ou atribui durante a espera do perdedor (late).
      case "${GH_WINNER_ASSIGNED:-}" in
        now) touch "$GH_FAKE_STATE/assigned" ;;
        late) touch "$GH_FAKE_STATE/assign-on-read" ;;
      esac
      headers "${GH_CONFLICT_STATUS:-422}" Conflict; echo '{"message":"Reference already exists"}'
      exit 1
    fi ;;
  'api repos/acme/demo/git/ref/heads/'*)
    echo get >>"$GH_FAKE_STATE/remote-reads"
    ref="refs/${2#repos/acme/demo/git/ref/}"
    case "${GH_REF_MODE:-normal}" in
      error) exit 1 ;;
      timeout) exit 124 ;;
      invalid-json) echo '{'; exit 0 ;;
      wrong-ref) ref="$ref/other" ;;
    esac
    sha=$(git --git-dir="${GH_FAKE_REMOTE:-$GH_FAKE_STATE/remote.git}" rev-parse --verify "$ref") || exit 1
    [ "${GH_REF_MODE:-normal}" != invalid-sha ] || sha=invalid
    type=commit; [ "${GH_REF_MODE:-normal}" != tag-type ] || type=tag
    jq -nc --arg ref "$ref" --arg sha "$sha" --arg type "$type" '{ref:$ref,object:{type:$type,sha:$sha}}'
    [ "${GH_REF_MODE:-normal}" != trailing ] || echo '{}'
    [ "${GH_REF_MODE:-normal}" != body-then-fail ] || exit 1 ;;
  'api graphql')
    if [ "${GH_REPO_NULL:-0}" = 1 ]; then
      printf '%s\n' '{"data":{"repository":null},"errors":[{"type":"NOT_FOUND"}]}'
      exit 1
    fi
    if [ "${GH_NOT_FOUND:-0}" = 1 ]; then
      printf '%s\n' '{"data":{"repository":{"issue":null}},"errors":[{"type":"NOT_FOUND","message":"Could not resolve to an Issue"}]}'
      exit 1
    fi
    if [ -f "$GH_FAKE_STATE/assign-on-read" ]; then
      rm "$GH_FAKE_STATE/assign-on-read"; touch "$GH_FAKE_STATE/assigned"
      assigned='[]'
    elif [ -f "$GH_FAKE_STATE/assigned" ]; then
      assigned='[{"login":"tester"}]'
      case "${GH_VERIFY_MODE:-normal}" in
        error) exit 1 ;;
        empty) assigned='[]' ;;
        other) assigned='[{"login":"other"}]' ;;
        multiple) assigned='[{"login":"tester"},{"login":"other"}]' ;;
      esac
    else
      assigned='[]'
    fi
    if [ -n "${GH_CLAIM_RACE:-}" ] && [ ! -f "$GH_FAKE_STATE/read-$GH_CLAIM_RACE" ]; then
      touch "$GH_FAKE_STATE/read-$GH_CLAIM_RACE"
      printf '%s\n' "$GH_CLAIM_RACE" >"$GH_FAKE_STATE/ready"
      read -r release <"$GH_FAKE_STATE/release-$GH_CLAIM_RACE"
    fi
    printf '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"issue":{"state":"%s","assignees":{"nodes":%s}}}}}\n' "${GH_ISSUE_STATE:-OPEN}" "$assigned" ;;
  'issue edit')
    echo edit >>"$GH_FAKE_STATE/edits"
    [ "${GH_EDIT_FAIL:-0}" = 0 ] || exit 1
    touch "$GH_FAKE_STATE/assigned"; echo ok ;;
  'issue comment')
    prev=; for a in "$@"; do [ "$prev" != --body-file ] || cp "$a" "$GH_FAKE_STATE/note-body"; prev=$a; done
    echo "https://github.com/acme/demo/issues/42#issuecomment-123" ;;
  'pr create')
    [ -z "${GH_PR_CREATE_FAIL:-}" ] || { echo "HTTP 422: $GH_PR_CREATE_FAIL" >&2; exit 1; }
    [ -z "${GH_PR_CREATE_EXISTS:-}" ] || { printf 'a pull request for branch "agent/issue-42" into branch "main" already exists:\nhttps://github.com/acme/demo/pull/12\n' >&2; exit 1; }
    prev=; for a in "$@"; do
      [ "$prev" != --body-file ] || cp "$a" "$GH_FAKE_STATE/pr-body"
      [ "$prev" != --title ] || printf '%s\n' "$a" >"$GH_FAKE_STATE/pr-title"
      [ "$prev" != --base ] || printf '%s\n' "$a" >"$GH_FAKE_STATE/pr-base"
      [ "$prev" != --attach ] || printf '%s\n' "$a" >>"$GH_FAKE_STATE/pr-attach"
      prev=$a
    done
    echo "${GH_PR_URL:-https://github.com/acme/demo/pull/77}" ;;
  'pr view')  # o corpo publicado: o gh trocou o caminho do anexo pela URL, salvo com GH_ATTACH_BROKEN
    [ -z "${GH_PR_VIEW_FAIL:-}" ] || exit 1
    if [ -n "${GH_ATTACH_BROKEN:-}" ]; then cat "$GH_FAKE_STATE/pr-body" 2>/dev/null || echo '![x](/t/pr-graph.ab/a.svg)'
    else sed -E '/^!\[/ s#\(/[^)]*pr-graph\.[^)]*\)#(https://github.com/user-attachments/assets/x)#' "$GH_FAKE_STATE/pr-body"; fi ;;
  'pr edit')
    [ -z "${GH_PR_EDIT_FAIL:-}" ] || exit 1
    printf '%s\n' "$*" >"$GH_FAKE_STATE/pr-edit-args"
    prev=; for a in "$@"; do [ "$prev" != --body-file ] || cp "$a" "$GH_FAKE_STATE/pr-edit-body"; prev=$a; done ;;
  'repo view')
    case "$*" in *defaultBranchRef*)
      [ -z "${GH_SHIM_BANNER:-}" ] || echo 'mise /tmp/config.toml tools: gh@2.0.0'
      echo "${GH_DEFAULT_BRANCH:-main}" ;;
    *) [ -n "${GH_REPO_VIEW:-}" ] || exit 9; echo "$GH_REPO_VIEW" ;; esac ;;
  *) exit 9 ;;
esac
SH
chmod +x "$claim_bin/git" "$claim_bin/gh"
# Ambas fotografam a issue sem assignee; a segunda cria só depois da primeira.
# Isso reproduz o push idempotente do mesmo OID sem depender do escalonador.
mkfifo "$tmp/ready" "$tmp/release-one" "$tmp/release-two"
exec 9<>"$tmp/ready"
# Abrir também para leitura mantém a escrita do pai finita se um filho expirar.
exec 7<>"$tmp/release-one" 8<>"$tmp/release-two"
(
  cd "$tmp/one"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" GH_CLAIM_RACE=one timeout 15 "$here/claim-issue.sh" 42 acme/demo >"$tmp/one.out" 2>&1
) & pid_one=$!
(
  cd "$tmp/two"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" GH_CLAIM_RACE=two timeout 15 "$here/claim-issue.sh" 42 acme/demo >"$tmp/two.out" 2>&1
) & pid_two=$!
read -r -t 10 ready_one <&9 || fail "primeira leitura não chegou à barreira"
read -r -t 10 ready_two <&9 || fail "segunda leitura não chegou à barreira"
[ "$ready_one" != "$ready_two" ] || fail "barreira recebeu a mesma sessão duas vezes"
printf 'continue\n' >&7
set +e
wait "$pid_one"; one_rc=$?
printf 'continue\n' >&8
wait "$pid_two"; two_rc=$?
set -e
exec 7>&- 8>&- 9>&-
[ "$one_rc" -eq 0 ] && [ "$two_rc" -eq 0 ] || fail "concorrentes saíram com erro"
[ "$(grep -l ' CLAIMED ' "$tmp/one.out" "$tmp/two.out" | wc -l)" -eq 1 ] || fail "claim não teve vencedor único"
[ "$(grep -l ' PULADO ' "$tmp/one.out" "$tmp/two.out" | wc -l)" -eq 1 ] || fail "perdedor não foi pulado"
[ "$(wc -l <"$tmp/edits")" -eq 1 ] || fail "claim atribuiu mais de uma vez"
[ "$(wc -l <"$tmp/posts")" -eq 2 ] || fail "as duas sessões não disputaram pela API"
[ "$(git --git-dir="$tmp/remote.git" show-ref refs/heads/agent/issue-42 | wc -l)" -eq 1 ] || fail "ref de claim não é único"
winner=one; grep -q ' CLAIMED ' "$tmp/two.out" && winner=two
printf extra >>"$tmp/seed/file"
git -C "$tmp/seed" add file
git -C "$tmp/seed" commit -qm extra
git -C "$tmp/seed" push -qu origin main
(
  cd "$tmp/$winner"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" "$here/prepare-issue.sh" 42 acme/demo >"$tmp/prepare.out" 2>&1
)
[ "$(git -C "$tmp/$winner" branch --show-current)" = agent/issue-42 ] || fail "prepare não materializou o claim"
# prepare-issue.sh faz `git push origin`: pushurl de outro repo é recusado antes do GitHub.
set +e
(cd "$tmp/$winner" && PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" GIT_FAKE_PUSHURL=https://github.com/mallory/outro.git \
  "$here/prepare-issue.sh" 42 acme/demo) >"$tmp/prepare-pushurl.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "prepare-issue com pushurl de outro repo deveria sair 3, saiu $rc"
grep -q '^push do origin .*mallory/outro' "$tmp/prepare-pushurl.out" || fail "prepare-issue não explicou o pushurl: $(cat "$tmp/prepare-pushurl.out")"
[ "$(git -C "$tmp/$winner" rev-parse HEAD)" = "$(git --git-dir="$tmp/remote.git" rev-parse refs/heads/main)" ] \
  || fail "prepare não fast-forwarded o claim até a default nova"

# Cada caso usa uma issue e estado próprios; o bare é a fronteira remota da API.
case_num=100
base_sha=$(git --git-dir="$tmp/remote.git" rev-parse refs/heads/main)
old_sha=$(git --git-dir="$tmp/remote.git" rev-list --max-parents=0 refs/heads/main)
claim_case() {
  local label=$1 expected_rc=$2 outcome=$3 existing=$4 created=$5 edits=$6 reads=$7
  shift 7
  local state="$tmp/case-$label" ref="refs/heads/agent/issue-$case_num" rc
  mkdir "$state"
  case "$existing" in
    same) git --git-dir="$tmp/remote.git" update-ref "$ref" "$base_sha" ;;
    different) git --git-dir="$tmp/remote.git" update-ref "$ref" "$old_sha" ;;
    prefix) git --git-dir="$tmp/remote.git" update-ref "$ref/other" "$base_sha" ;;
  esac
  set +e
  (
    cd "$tmp/$winner"
    env PATH="$claim_bin:$PATH" GH_FAKE_STATE="$state" GH_FAKE_REMOTE="$tmp/remote.git" "$@" \
      "$here/claim-issue.sh" "$case_num" acme/demo
  ) >"$state/output" 2>&1
  rc=$?
  set -e
  [ "$rc" -eq "$expected_rc" ] || fail "$label: exit $rc, esperado $expected_rc"
  grep -Fq "$outcome" "$state/output" || fail "$label: saída não contém $outcome"
  if [ "$expected_rc" -ne 0 ]; then
    ! grep -Eq ' CLAIMED | PULADO ' "$state/output" || fail "$label: erro virou sucesso"
  fi
  [ "$(wc -l <"$state/posts")" -eq 1 ] || fail "$label: criação repetida"
  if [ "$edits" -eq 0 ]; then
    [ ! -e "$state/edits" ] || fail "$label: atribuiu sem criação confirmada"
  else
    [ "$(wc -l <"$state/edits")" -eq "$edits" ] || fail "$label: número de atribuições errado"
  fi
  if [ "$reads" -eq 0 ]; then
    [ ! -e "$state/remote-reads" ] || fail "$label: consultou ref sem conflito HTTP"
  else
    [ "$(wc -l <"$state/remote-reads")" -eq "$reads" ] || fail "$label: consulta exata ausente"
  fi
  if [ "$created" -eq 1 ]; then
    git --git-dir="$tmp/remote.git" show-ref --verify --quiet "$ref" || fail "$label: apagou claim remoto"
    [ "$(git --git-dir="$tmp/remote.git" rev-parse "$ref")" = "$base_sha" ] || fail "$label: SHA criado incorreto"
  elif [ "$existing" = none ] || [ "$existing" = prefix ]; then
    ! git --git-dir="$tmp/remote.git" show-ref --verify --quiet "$ref" || fail "$label: criou ref inesperada"
  else
    local expected_sha=$base_sha
    [ "$existing" != different ] || expected_sha=$old_sha
    [ "$(git --git-dir="$tmp/remote.git" rev-parse "$ref")" = "$expected_sha" ] || fail "$label: alterou ref existente"
  fi
  case_num=$((case_num + 1))
}
# sleep falso para o assentamento: o loop conta a espera por iteração, não pelo
# relógio, e o registro prova que ele esperou antes do assignee tardio.
nosleep="$tmp/nosleep-bin"
mkdir "$nosleep"
printf '#!/usr/bin/env bash\necho "$*" >>"$GH_FAKE_STATE/sleeps"\n' >"$nosleep/sleep"
chmod +x "$nosleep/sleep"
for status in 409 422; do
  for existing in same different; do
    claim_case "conflict-$status-$existing" 0 PULADO "$existing" 0 0 1 GH_CONFLICT_STATUS="$status" GH_WINNER_ASSIGNED=now
  done
  # Ref sem assignee: claim órfão não vira PULADO eterno; assignee tardio ainda vira.
  claim_case "orphan-$status" 3 'sem assignee' same 0 0 1 GH_CONFLICT_STATUS="$status" GROUNDFAST_CLAIM_SETTLE=0
  claim_case "late-$status" 0 PULADO same 0 0 1 GH_CONFLICT_STATUS="$status" GH_WINNER_ASSIGNED=late GROUNDFAST_CLAIM_SETTLE=2 \
    PATH="$nosleep:$claim_bin:$PATH"
  [ "$(cat "$tmp/case-late-$status/sleeps" 2>/dev/null)" = 2 ] || fail "late-$status: assentamento não esperou (sleeps: $(cat "$tmp/case-late-$status/sleeps" 2>/dev/null))"
  claim_case "assignees-error-$status" 4 'leitura dos assignees falhou' same 0 0 1 \
    GH_CONFLICT_STATUS="$status" GH_WINNER_ASSIGNED=now GH_VERIFY_MODE=error
  claim_case "absent-$status" 4 'CONFLITO INCONCLUSIVO' none 0 0 1 GH_CREATE_MODE="$status"
  claim_case "prefix-$status" 4 'CONFLITO INCONCLUSIVO' prefix 0 0 1 GH_CREATE_MODE="$status"
  for mode in error timeout invalid-json invalid-sha tag-type trailing body-then-fail; do
    claim_case "read-$status-$mode" 4 'CONFLITO INCONCLUSIVO' same 0 0 1 GH_CONFLICT_STATUS="$status" GH_REF_MODE="$mode"
  done
  claim_case "read-$status-wrong-ref" 4 'CONFLITO INCONCLUSIVO' prefix 0 0 1 GH_CREATE_MODE="$status" GH_REF_MODE=wrong-ref
done
# O erro mostra o corpo e o stderr da API, não os headers.
for mode in 401 403 500; do
  claim_case "$mode" 4 'CLAIM RECUSADO' none 0 0 0 GH_CREATE_MODE="$mode"
  grep -Fq 'API error' "$tmp/case-$mode/output" || fail "$mode: corpo da API ausente no erro"
done
claim_case network 4 'falha de transporte' none 0 0 0 GH_CREATE_MODE=network
grep -Fq 'connection reset' "$tmp/case-network/output" || fail "network: stderr do gh ausente no erro"
claim_case timeout 4 'timeout na criação' none 0 0 0 GH_CREATE_MODE=timeout
claim_case timeout-conflict 4 'timeout na criação' same 0 0 0 GH_CREATE_MODE=timeout-conflict
claim_case timeout-created 4 'timeout na criação' none 1 0 0 GH_CREATE_MODE=timeout-created
for mode in invalid-json empty wrong-ref wrong-sha missing-type multiple trailing status-200 no-status process-error; do
  claim_case "$mode" 4 'resposta de criação inválida' none 1 0 0 GH_CREATE_MODE="$mode"
done
# Aviso do gh no stderr não invalida um 201 legítimo.
claim_case stderr-noise 0 CLAIMED none 1 1 0 GH_CREATE_MODE=stderr-noise
claim_case edit-failed 3 'atribuição falhou' none 1 1 0 GH_EDIT_FAIL=1
for mode in error empty other multiple; do
  claim_case "verify-$mode" 3 BLOQUEADO none 1 1 0 GH_VERIFY_MODE="$mode"
done

printf change >>"$tmp/$winner/file"
git -C "$tmp/$winner" add file
git -C "$tmp/$winner" commit -qm change
git -C "$tmp/$winner" push -qu origin agent/issue-42
# Parágrafo numa linha só é o normal em corpo de PR: a redação não o corta.
long_line="Parser melhorado$(printf ' palavra%.0s' {1..40}) fim-do-paragrafo."
printf 'Improve parser\n## O que\n%s\n\n## Por quê\nAceitar entrada.\n\n## Verificação\nTeste passou.\n\nCloses #42\n' "$long_line" \
  | (cd "$tmp/$winner" && PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" "$here/create-pr.sh" 42 acme/demo) \
  >"$tmp/create-pr.out"
grep -Fq '/pull/77' "$tmp/create-pr.out" || fail "PR válido não foi criado"
grep -Fqx "$long_line" "$tmp/pr-body" || fail "corpo do PR perdeu o fim da linha longa: $(grep -m1 '^Parser' "$tmp/pr-body" | tail -c 40)"
set +e
printf 'Incomplete\nsem contrato\n' \
  | (cd "$tmp/$winner" && PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" "$here/create-pr.sh" 42 acme/demo) \
  >"$tmp/create-pr-invalid.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "PR sem corpo canônico foi aceito"

# Cada guarda do create-pr.sh, isolada: o resto da entrada é válido, então só
# ela explica a recusa, e o `gh pr create` não é chamado.
pr_body() {  # corpo válido para a issue 42, com o que for passado no lugar da linha Closes
  printf '## O que\nParser.\n\n## Por quê\nEntrada.\n\n## Verificação\nTeste.\n\n%s\n' "${1-Closes #42}"
}
pr_args=(42 acme/demo)  # argumentos do create-pr.sh; os casos de --attach trocam
pr_case() {  # <nome> <rc> <trecho> <stdin> [env...]
  local name=$1 want_rc=$2 want=$3 input=$4 rc; shift 4
  rm -f "$tmp/pr-body" "$tmp/pr-title" "$tmp/pr-attach" "$tmp/pr-edit-body" "$tmp/pr-edit-args"
  set +e
  printf '%s' "$input" \
    | (cd "$tmp/$winner" && env PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" "$@" "$here/create-pr.sh" "${pr_args[@]}") \
    >"$tmp/pr-$name.out" 2>&1
  rc=$?
  set -e
  { [ "$rc" -eq "$want_rc" ] && grep -Fq -- "$want" "$tmp/pr-$name.out"; } \
    || fail "create-pr $name: rc $rc (quer $want_rc), saída: $(cat "$tmp/pr-$name.out")"
  if [ "$want_rc" -ne 0 ] && [ -e "$tmp/pr-body" ]; then fail "create-pr $name: gh pr create foi chamado"; fi
  return 0
}
sections='corpo exige seções ## O que, ## Por quê, ## Verificação e Closes #42'
pr_case sem-o-que      2 "$sections" "T
$(pr_body | sed '/^## O que$/d')"
pr_case sem-por-que    2 "$sections" "T
$(pr_body | sed '/^## Por quê$/d')"
pr_case sem-verificacao 2 "$sections" "T
$(pr_body | sed '/^## Verificação$/d')"
pr_case sem-closes     2 "$sections" "T
$(pr_body '')"
# `Closes #420` fecha outra issue, não a 42.
pr_case closes-outra   2 "$sections" "T
$(pr_body 'Closes #420')"
pr_case titulo-vazio   2 'título vazio — primeira linha da stdin' "
$(pr_body)"
pr_case corpo-vazio    2 'corpo vazio' 'T
'
# Repo vazio é o do clone, como sem o argumento.
pr_args=(42 '')
pr_case repo-vazio     0 '/pull/77' "T
$(pr_body)" GH_REPO_VIEW=acme/demo
pr_args=(42 acme/demo)
pr_case gh-falhou      4 'HTTP 422: branch sem diff' "T
$(pr_body)" GH_PR_CREATE_FAIL='branch sem diff'
# O portão só vale no repo que o ligou: sem a marca, o link de sessão passa.
pr_case rastro-sem-marca 0 '/pull/' "T
$(pr_body)
Claude-Session: https://claude.ai/code/session_x"
git -C "$tmp/$winner" config groundfast.trace-gate off
git -C "$tmp/$winner" config groundfast.trace-gate quase
pr_case rastro-config-invalida 3 'portão de rastro não rodou' "T
$(pr_body)"
git -C "$tmp/$winner" config groundfast.trace-gate off
pr_case rastro-desligado 0 '/pull/' "T
$(pr_body)
Claude-Session: https://claude.ai/code/session_x"
git -C "$tmp/$winner" config groundfast.trace-gate on
pr_case rastro-corpo   2 'reescreva o texto' "T
$(pr_body)
Claude-Session: https://claude.ai/code/session_x"
grep -Fq 'emende o commit' "$tmp/pr-rastro-corpo.out" && fail "rastro-corpo mandou emendar commit: $(cat "$tmp/pr-rastro-corpo.out")"
pr_case rastro-titulo  2 'reescreva o texto' "Generated with Claude
$(pr_body)"
grep -Fq 'emende o commit' "$tmp/pr-rastro-titulo.out" && fail "rastro-titulo mandou emendar commit: $(cat "$tmp/pr-rastro-titulo.out")"
clean_oid=$(git -C "$tmp/$winner" rev-parse HEAD)
git -C "$tmp/$winner" commit -q --allow-empty -m $'wip\n\nCo-Authored-By: Claude <noreply@anthropic.com>'
git -C "$tmp/$winner" push -q origin agent/issue-42
pr_case rastro-commit  2 'emende o commit' "T
$(pr_body)"
grep -Fq 'reescreva o texto' "$tmp/pr-rastro-commit.out" && fail "rastro-commit mandou reescrever texto: $(cat "$tmp/pr-rastro-commit.out")"
pr_case rastro-commit-e-corpo 2 'emende o commit' "T
$(pr_body)
Claude-Session: https://claude.ai/code/session_x"
grep -Fq 'reescreva o texto' "$tmp/pr-rastro-commit-e-corpo.out" || fail "rastro-commit-e-corpo não mandou reescrever texto: $(cat "$tmp/pr-rastro-commit-e-corpo.out")"
git -C "$tmp/$winner" reset -q --hard "$clean_oid"
git --git-dir="$tmp/remote.git" update-ref refs/heads/agent/issue-42 "$clean_oid"
git -C "$tmp/$winner" update-ref refs/remotes/origin/agent/issue-42 "$clean_oid"
# Portão que não roda (perl quebrado) não vira "rastro" nem libera o PR.
mkdir -p "$tmp/perl-quebrado"
printf '#!/bin/sh\ncase " $* " in *" -ne "*) exit 9 ;; esac\nexec "$TRACE_TEST_PERL" "$@"\n' >"$tmp/perl-quebrado/perl"
chmod +x "$tmp/perl-quebrado/perl"
pr_case portao-falhou  3 'portão de rastro não rodou' "T
$(pr_body)" PATH="$tmp/perl-quebrado:$claim_bin:$PATH" TRACE_TEST_PERL="$(command -v perl)"
# Título e corpo são publicados: segredo sai mascarado nos dois.
tok=ghp_$(printf 'a%.0s' {1..36})
pr_case segredo        0 '/pull/77' "Fix $tok
$(pr_body)
token $tok"
grep -Fqx 'Fix ghp_[REDACTED]' "$tmp/pr-title" || fail "create-pr publicou o título sem redação: $(cat "$tmp/pr-title")"
grep -Fq "$tok" "$tmp/pr-body" && fail "create-pr publicou o corpo sem redação"
# Branch errada, e branch cujo commit local não está em origin.
git -C "$tmp/$winner" switch -q -c agent/issue-43
pr_case outra-branch   3 'branch atual (agent/issue-43) não é agent/issue-42' "T
$(pr_body)"
git -C "$tmp/$winner" switch -q agent/issue-42
git -C "$tmp/$winner" branch -q -D agent/issue-43
published=$(git -C "$tmp/$winner" rev-parse refs/remotes/origin/agent/issue-42)
git -C "$tmp/$winner" update-ref refs/remotes/origin/agent/issue-42 HEAD~1
pr_case nao-publicada  3 'agent/issue-42 não está publicada exatamente no commit local' "T
$(pr_body)"
git -C "$tmp/$winner" update-ref refs/remotes/origin/agent/issue-42 "$published"

# Diagrama (pr-diagram.sh): com 3 arquivos, o PR só abre com `## Diagrama` + SVG anexado ou com a
# linha `diagrama: pulado: <motivo>`. Os casos acima mexem em 1 arquivo e não pedem diagrama.
pr_case diagrama-pequeno 0 'DIAGRAMA nao-se-aplica 1' "T
$(pr_body)"
printf a >"$tmp/$winner/a2"; printf b >"$tmp/$winner/a3"
git -C "$tmp/$winner" add a2 a3
git -C "$tmp/$winner" commit -qm mais
git -C "$tmp/$winner" push -q origin agent/issue-42
# Mesmo com origin/main, a branch padrão remota pode ser trunk.
git -C "$tmp/$winner" branch trunk HEAD
git -C "$tmp/$winner" push -q origin trunk
git -C "$tmp/$winner" update-ref refs/remotes/origin/trunk "$(git -C "$tmp/$winner" rev-parse origin/main)"
git -C "$tmp/$winner" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
pr_case default-mudou 0 'DIAGRAMA nao-se-aplica 0' "T
$(pr_body)" GH_DEFAULT_BRANCH=trunk
[ "$(cat "$tmp/pr-base")" = trunk ] || fail 'origin/HEAD velho substituiu a default remota'
git -C "$tmp/$winner" symbolic-ref -q refs/remotes/origin/HEAD >"$tmp/origin-head" || :
git -C "$tmp/$winner" symbolic-ref --delete refs/remotes/origin/HEAD 2>/dev/null || :
pr_case default-remota 0 'DIAGRAMA nao-se-aplica 0' "T
$(pr_body)" GH_DEFAULT_BRANCH=trunk
[ "$(cat "$tmp/pr-base")" = trunk ] || fail 'não usou a default remota'
pr_case default-com-banner 0 'DIAGRAMA nao-se-aplica 0' "T
$(pr_body)" GH_DEFAULT_BRANCH=trunk GH_SHIM_BANNER=1
if [ -s "$tmp/origin-head" ]; then git -C "$tmp/$winner" symbolic-ref refs/remotes/origin/HEAD "$(cat "$tmp/origin-head")"; fi
before_base=$(git -C "$tmp/$winner" rev-parse HEAD)
git -C "$tmp/$winner" commit -q --allow-empty -m 'Claude-Session: fixture da base'
git -C "$tmp/$winner" branch base-configurada HEAD
git -C "$tmp/$winner" push -q origin base-configurada
git -C "$tmp/$winner" update-ref refs/remotes/origin/base-configurada "$(git -C "$tmp/$winner" rev-parse origin/main)"
git -C "$tmp/$winner" commit -q --allow-empty -m 'filha sem rastro'
git -C "$tmp/$winner" push -q origin agent/issue-42
git -C "$tmp/$winner" config "branch.agent/issue-42.gh-merge-base" base-configurada
pr_case base-configurada 0 'DIAGRAMA nao-se-aplica 0' "T
$(pr_body)"
[ "$(cat "$tmp/pr-base")" = base-configurada ] || fail 'base validada difere da enviada ao gh'
git -C "$tmp/$winner" config --unset "branch.agent/issue-42.gh-merge-base"
git -C "$tmp/$winner" reset -q --hard "$before_base"
git -C "$tmp/$winner" push -q --force origin agent/issue-42
isolated=$(printf 'base isolada\n' | git -C "$tmp/$winner" commit-tree HEAD^{tree})
git -C "$tmp/$winner" update-ref refs/heads/sem-ancestral "$isolated"
git -C "$tmp/$winner" push -q origin sem-ancestral
git -C "$tmp/$winner" config "branch.agent/issue-42.gh-merge-base" sem-ancestral
pr_case base-sem-ancestral 3 'DIAGRAMA indeterminado diff-falhou' "T
$(pr_body)"
git -C "$tmp/$winner" config --unset "branch.agent/issue-42.gh-merge-base"
pr_case diagrama-ausente 2 'DIAGRAMA ausente 3: gere o diagrama' "T
$(pr_body)"
pr_case diagrama-pulado 0 'DIAGRAMA pulado sem-bun' "T
$(pr_body)

diagrama: pulado: sem-bun"
grep -Fq '/pull/77' "$tmp/pr-diagrama-pulado.out" || fail "diagrama-pulado: PR não foi criado"
[ ! -e "$tmp/pr-attach" ] || fail "diagrama-pulado: anexou sem --attach: $(cat "$tmp/pr-attach")"
pr_case diagrama-inventado 2 'DIAGRAMA motivo-desconhecido sem-tempo: use na linha' "T
$(pr_body)

diagrama: pulado: sem-tempo"
pr_case diagrama-release 0 'DIAGRAMA pulado release' "release: v1.2.3
$(pr_body)

diagrama: pulado: release"
pr_case diagrama-release-fora 2 'DIAGRAMA release-sem-titulo: o motivo `release` só vale' "T
$(pr_body)

diagrama: pulado: release"
mkdir "$tmp/pr-graph.a1b2c3"
svg=$tmp/pr-graph.a1b2c3/architecture.svg
printf '<svg xmlns="http://www.w3.org/2000/svg"/>\n' >"$svg"
diag_body="T
$(pr_body)

## Diagrama

![Arquitetura da mudança]($svg)"
pr_args=(42 acme/demo --attach "$svg#Arquitetura da mudança")
pr_case anexo-alt-diferente 2 'DIAGRAMA ausente' "${diag_body/Arquitetura da mudança/Outro texto}"
pr_case diagrama-anexado 0 'DIAGRAMA anexado' "$diag_body"
[ "$(cat "$tmp/pr-attach")" = "$svg#Arquitetura da mudança" ] || fail "diagrama-anexado: --attach repassado errado: $(cat "$tmp/pr-attach" 2>&1)"
[ ! -e "$tmp/pr-edit-body" ] || fail "diagrama-anexado: editou o PR com o anexo no lugar"
# Caminho local dentro de bloco de código (o diff do codigo.md) não é imagem quebrada.
pr_case anexo-cita-caminho 0 'DIAGRAMA anexado' "$diag_body
\`\`\`diff
+![x](/t/pr-graph.ab/a.svg)
\`\`\`"
[ ! -e "$tmp/pr-edit-body" ] || fail "anexo-cita-caminho: tirou o diagrama por um caminho citado no diff"
# Imagem que ficou com caminho local: a seção vira a linha de pulo, só neste PR, e o resto do corpo fica.
pr_case anexo-quebrado 0 'DIAGRAMA pulado upload-parcial' "$diag_body
Mapa para ler o diff, não substituto do review.
Notas finais.
Closes #42" GH_ATTACH_BROKEN=1
grep -Fqx 'diagrama: pulado: upload-parcial' "$tmp/pr-edit-body" && ! grep -Eq 'Diagrama|pr-graph\.' "$tmp/pr-edit-body" \
  && grep -Fqx 'Notas finais.' "$tmp/pr-edit-body" && grep -Fqx 'Closes #42' "$tmp/pr-edit-body" || fail "anexo-quebrado: corpo reescrito errado: $(cat "$tmp/pr-edit-body" 2>&1)"
grep -Fq 'https://github.com/acme/demo/pull/77 --repo acme/demo' "$tmp/pr-edit-args" || fail "anexo-quebrado: editou outro PR: $(cat "$tmp/pr-edit-args")"
# Um `## Diagrama` citado em bloco de código não é a seção: fica no corpo, e a de verdade sai.
pr_case anexo-quebrado-cercado 0 'DIAGRAMA pulado upload-parcial' "T
$(pr_body)

\`\`\`md
## Diagrama
exemplo citado
\`\`\`

## Diagrama

![Arquitetura da mudança]($svg)" GH_ATTACH_BROKEN=1
grep -Fqx 'exemplo citado' "$tmp/pr-edit-body" && grep -Fqx '## Diagrama' "$tmp/pr-edit-body" \
  && [ "$(grep -c '^```' "$tmp/pr-edit-body")" -eq 2 ] && ! grep -q 'pr-graph\.' "$tmp/pr-edit-body" \
  || fail "anexo-quebrado-cercado: corpo reescrito errado: $(cat "$tmp/pr-edit-body" 2>&1)"
# URL de PR de outro repo na saída do gh não é este PR: nada é editado.
pr_case exemplo-til 0 '/pull/77' "$diag_body
~~~
exemplo ![doc]($svg)
~~~"
[ ! -e "$tmp/pr-edit-body" ] || fail 'exemplo cercado removeu diagrama válido'
pr_case exemplo-comentado 0 '/pull/77' "$diag_body
<!--
exemplo ![doc]($svg)
-->"
[ ! -e "$tmp/pr-edit-body" ] || fail 'exemplo em comentário removeu diagrama válido'
relative_svg=pr-graph.z9y8x7/architecture.svg
mkdir "$tmp/$winner/pr-graph.z9y8x7"
cp "$svg" "$tmp/$winner/$relative_svg"
pr_args=(42 acme/demo --attach "$relative_svg#Arquitetura da mudança")
pr_case anexo-relativo 0 'DIAGRAMA pulado upload-parcial' "${diag_body//$svg/$relative_svg}" GH_ATTACH_BROKEN=1
pr_args=(42 acme/demo --attach "$svg#Arquitetura da mudança")
rm "$tmp/$winner/$relative_svg"
rmdir "$tmp/$winner/pr-graph.z9y8x7"
pr_case corpo-grande 0 'DIAGRAMA pulado upload-parcial' "$diag_body
$(awk 'BEGIN {for(i=0;i<100;i++) printf "%02000d\n", i}')" GH_ATTACH_BROKEN=1
[ -e "$tmp/pr-edit-body" ] || fail 'SIGPIPE impediu recuperação do corpo grande'
pr_case anexo-outro-repo 0 'DIAGRAMA sem-url' "$diag_body" GH_ATTACH_BROKEN=1 GH_PR_URL=https://github.com/outro/repo/pull/9
[ ! -e "$tmp/pr-edit-body" ] || fail "anexo-outro-repo: editou PR de outro repo"
# Sem a linha literal, a seção acaba no `Closes #`.
pr_case anexo-quebrado-sem-literal 0 'DIAGRAMA pulado upload-parcial' "$diag_body
Closes #42" GH_ATTACH_BROKEN=1
[ "$(tail -n 2 "$tmp/pr-edit-body")" = "diagrama: pulado: upload-parcial
Closes #42" ] || fail "anexo-quebrado-sem-literal: $(cat "$tmp/pr-edit-body")"
# O gh imprime o repo na grafia dele; o owner/name passado pode vir em outra caixa.
pr_args=(42 ACME/Demo --attach "$svg#Arquitetura da mudança")
pr_case anexo-caixa 0 'DIAGRAMA pulado upload-parcial' "$diag_body" GH_ATTACH_BROKEN=1
pr_args=(42 acme/demo --attach "$svg#Arquitetura da mudança")
# PR que já existia: o gh sai não-zero com a URL dele, e esse corpo não é mexido.
pr_case anexo-pr-existente 4 'already exists' "$diag_body" GH_ATTACH_BROKEN=1 GH_PR_CREATE_EXISTS=1
[ ! -e "$tmp/pr-edit-body" ] || fail "anexo-pr-existente: editou o PR que já existia"
pr_case anexo-quebrado-edit-falhou 0 'DIAGRAMA imagem-quebrada' "$diag_body" GH_ATTACH_BROKEN=1 GH_PR_EDIT_FAIL=1
pr_case anexo-sem-conferir 0 'DIAGRAMA corpo-nao-conferido' "$diag_body" GH_PR_VIEW_FAIL=1
[ ! -e "$tmp/pr-edit-body" ] || fail "anexo-sem-conferir: editou sem ler o corpo"
mkdir -p "$tmp/nomktemp"; printf '#!/bin/sh\nexit 1\n' >"$tmp/nomktemp/mktemp"; chmod +x "$tmp/nomktemp/mktemp"
pr_case sem-tmp 3 'mktemp falhou' "$diag_body" PATH="$tmp/nomktemp:$claim_bin:$PATH"
# O SVG é o único arquivo que sobe: fora do diretório do pr-graph.sh, link ou ausente, recusa.
printf x >"$tmp/segredo.svg"
pr_args=(42 acme/demo --attach "$tmp/segredo.svg#x")
pr_case anexo-fora 2 '--attach só leva SVG do pr-graph.sh' "$diag_body"
ln -s "$tmp/segredo.svg" "$tmp/pr-graph.a1b2c3/link.svg"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.a1b2c3/link.svg#x")
pr_case anexo-link 2 'não é arquivo regular' "$diag_body"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.a1b2c3/nada.svg#x")
pr_case anexo-ausente 2 'não é arquivo regular' "$diag_body"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.a1b2c3/../segredo.svg#x")
pr_case anexo-subindo 2 '--attach só leva SVG do pr-graph.sh' "$diag_body"
mkdir -p "$tmp/fora"; printf x >"$tmp/fora/segredo.svg"
ln -s "$tmp/fora" "$tmp/pr-graph.zzzzzz"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.zzzzzz/segredo.svg#x")
pr_case anexo-dir-link 2 '--attach só leva SVG do pr-graph.sh' "$diag_body"
mkdir "$tmp/pr-graph.x1"; printf x >"$tmp/pr-graph.x1/s.svg"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.x1/s.svg#x")
pr_case anexo-outro-dir 2 '--attach só leva SVG do pr-graph.sh' "$diag_body"
mkdir "$tmp/pr-graph.a1b2c3/sub"; printf x >"$tmp/pr-graph.a1b2c3/sub/s.svg"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.a1b2c3/sub/s.svg#x")
pr_case anexo-subdir 2 '--attach só leva SVG do pr-graph.sh' "$diag_body"
pr_args=(42 acme/demo --attach "$tmp/pr-graph.a1b2c3/../pr-graph.a1b2c3/architecture.svg#x")
pr_case anexo-volta 2 '--attach só leva SVG do pr-graph.sh' "$diag_body"
pr_args=(42 acme/demo --attach)
pr_case anexo-sem-valor 2 'uso: create-pr.sh' "$diag_body"
pr_args=(42 acme/demo --outra "$svg")
pr_case flag-estranha 2 'uso: create-pr.sh' "$diag_body"
# Sem owner/name, o --attach não é tomado pelo repo: a recusa é a do repo, não a de uso.
pr_args=(42 --attach "$svg#Arquitetura da mudança")
pr_case anexo-sem-repo 2 'não consegui determinar o repositório' "$diag_body"
pr_args=(42 acme/demo)

set +e
(
  cd "$tmp/$winner"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp/nf" GH_NOT_FOUND=1 \
    "$here/claim-issue.sh" 98 acme/demo
) >"$tmp/not-found.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "NOT_FOUND deveria ser PULADO"
grep -Fq 'PULADO' "$tmp/not-found.out" || fail "NOT_FOUND não explicou PULADO"

# Repo inacessível não é issue ausente; nenhuma escrita remota é autorizada.
mkdir "$tmp/repo-null"
set +e
(
  cd "$tmp/$winner"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp/repo-null" GH_REPO_NULL=1 \
    "$here/claim-issue.sh" 97 acme/demo
) >"$tmp/repo-null.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 4 ] || fail "repo nulo: exit $rc, esperado 4; $(<"$tmp/repo-null.out")"
grep -Fq 'não consegui ler #97 antes do claim' "$tmp/repo-null.out" || fail "repo nulo: erro de leitura ausente"
! grep -Eq 'PULADO|CLAIMED' "$tmp/repo-null.out" || fail "repo nulo: erro virou sucesso"
[ ! -e "$tmp/repo-null/posts" ] || fail "repo nulo: criou claim"
[ ! -e "$tmp/repo-null/edits" ] || fail "repo nulo: atribuiu issue"

# Status sem stdout, mas com erro, não prova árvore limpa.
status_bin="$tmp/status-bin"
mkdir "$status_bin" "$tmp/status-failed"
cat >"$status_bin/git" <<SH
#!/usr/bin/env bash
[ "\${1:-}" != status ] || exit 1
exec "$claim_bin/git" "\$@"
SH
cat >"$status_bin/gh" <<SH
#!/usr/bin/env bash
echo call >>"$tmp/status-failed/calls"
exec "$claim_bin/gh" "\$@"
SH
chmod +x "$status_bin/git" "$status_bin/gh"
set +e
(
  cd "$tmp/$winner"
  PATH="$status_bin:$claim_bin:$PATH" GH_FAKE_STATE="$tmp/status-failed" GH_FAKE_REMOTE="$tmp/remote.git" \
    "$here/claim-issue.sh" 96 acme/demo
) >"$tmp/status-failed.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "git status falho: exit $rc, esperado 3; $(<"$tmp/status-failed.out")"
grep -Fxq 'git status falhou — não reclamo a issue' "$tmp/status-failed.out" || fail "git status falho: motivo ausente"
! grep -Eq 'PULADO|CLAIMED' "$tmp/status-failed.out" || fail "git status falho: erro virou sucesso"
[ ! -e "$tmp/status-failed/calls" ] || fail "git status falho: chamou gh"
[ ! -e "$tmp/status-failed/posts" ] || fail "git status falho: criou claim"
[ ! -e "$tmp/status-failed/edits" ] || fail "git status falho: atribuiu issue"

git -C "$tmp/$winner" branch agent/issue-99 >/dev/null
set +e
(
  cd "$tmp/$winner"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp/local-branch" \
    "$here/claim-issue.sh" 99 acme/demo
) >"$tmp/local-branch.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "branch local órfã deveria BLOQUEAR"
grep -Fq 'BLOQUEADO' "$tmp/local-branch.out" || fail "branch local não explicou BLOQUEADO"

# ci-cause é despachável (lê o log pela stdin) e aparece no uso.
printf 'Error: src/x.ts:12:3 boom\n' | "$here/pipeline-cmd.sh" ci-cause >"$tmp/ci-cause.out" 2>&1 || fail "ci-cause não foi despachado"
grep -Fq 'src/x.ts:12' "$tmp/ci-cause.out" || fail "ci-cause sem candidato: $(cat "$tmp/ci-cause.out")"

# pr-graph vai ao script do /pr, com o exit dele (USO = 2).
rc=0; "$here/pipeline-cmd.sh" pr-graph >"$tmp/pr-graph.out" 2>&1 || rc=$?
[ "$rc" -eq 2 ] && grep -Fq 'USO pr-graph.sh' "$tmp/pr-graph.out" || fail "pr-graph não foi despachado: rc $rc, $(cat "$tmp/pr-graph.out")"
# O stdout do pr-graph é só o token que o passo Diagrama lê; o diagnóstico fica no stderr.
fake=$tmp/fake-tree
mkdir -p "$fake/skills/pipeline/scripts" "$fake/skills/pr/scripts" "$fake/scripts"
cp "$here/pipeline-cmd.sh" "$fake/skills/pipeline/scripts/"
cp "$here/../../../scripts/strip-shim.sh" "$fake/scripts/"
printf '#!/usr/bin/env bash\necho "render: detalhe" >&2\necho "PULADO render-falhou"\nexit 3\n' >"$fake/skills/pr/scripts/pr-graph.sh"
chmod +x "$fake/skills/pr/scripts/pr-graph.sh"
rc=0; "$fake/skills/pipeline/scripts/pipeline-cmd.sh" pr-graph main >"$tmp/pr-graph-fd.out" 2>"$tmp/pr-graph-fd.err" || rc=$?
[ "$rc" -eq 3 ] && [ "$(cat "$tmp/pr-graph-fd.out")" = "PULADO render-falhou" ] && grep -Fq 'render: detalhe' "$tmp/pr-graph-fd.err" \
  || fail "pr-graph misturou stderr no token: rc $rc, out $(cat "$tmp/pr-graph-fd.out"), err $(cat "$tmp/pr-graph-fd.err")"

# Validação do dispatcher pipeline-cmd com subcomando inválido
set +e
"$here/pipeline-cmd.sh" invalid-subcommand >"$tmp/invalid-cmd.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "pipeline-cmd com subcomando inválido deveria sair 2, saiu $rc"
grep -Fq 'uso: pipeline-cmd.sh' "$tmp/invalid-cmd.out" || fail "uso ausente na falha do pipeline-cmd"

# Despacho e validação de issue-note via pipeline-cmd.sh
set +e
"$here/pipeline-cmd.sh" issue-note invalid acme/demo >"$tmp/note-invalid.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "issue-note com número inválido deveria sair 2, saiu $rc"

set +e
printf '' | (cd "$tmp/$winner" && PATH="$claim_bin:$PATH" "$here/pipeline-cmd.sh" issue-note 42 acme/demo) >"$tmp/note-empty.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "issue-note vazia deveria sair 2, saiu $rc"

printf 'Update from pipeline\n%s\ntoken: ghp_%s\n' "$long_line" "$(printf 'a%.0s' {1..36})" | (cd "$tmp/$winner" && PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" "$here/pipeline-cmd.sh" issue-note 42 acme/demo) >"$tmp/note-ok.out"
grep -Fq 'nota publicada em issue #42' "$tmp/note-ok.out" || fail "nota não foi publicada"
grep -Fqx "$long_line" "$tmp/note-body" || fail "nota publicada perdeu o fim da linha longa: $(grep -m1 '^Parser' "$tmp/note-body" | tail -c 40)"
grep -Fqx 'token: ghp_[REDACTED]' "$tmp/note-body" || fail "nota publicada sem redação do token: $(grep -m1 '^token' "$tmp/note-body")"

# prepare-issue.sh recusando branch remota divergente de origin/main
git -C "$tmp/seed" checkout -q --orphan diverged-55
printf "diverged" >"$tmp/seed/diverged.txt"
git -C "$tmp/seed" add diverged.txt
git -C "$tmp/seed" commit -qm "diverged base"
git -C "$tmp/seed" push -qu origin diverged-55:refs/heads/agent/issue-55
git -C "$tmp/seed" checkout -q main

set +e
(
  cd "$tmp/$winner"
  PATH="$claim_bin:$PATH" GH_FAKE_STATE="$tmp" \
    "$here/prepare-issue.sh" 55 acme/demo
) >"$tmp/prepare-diverged.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 3 ] || fail "prepare-issue com branch divergente deveria sair 3, saiu $rc"
grep -Fq 'divergiu de origin/main' "$tmp/prepare-diverged.out" || fail "prepare-issue não avisou sobre divergência"

# Clone sem origin: com ou sem owner/name, a fila diz como sair do beco (#80).
noorigin_bin="$tmp/noorigin-bin"
mkdir "$noorigin_bin"
printf '#!/usr/bin/env bash\nexit 1\n' >"$noorigin_bin/gh"
chmod +x "$noorigin_bin/gh"
git init -q "$tmp/noorigin"
for args in "" "acme/demo"; do
  set +e
  # shellcheck disable=SC2086 # args vazio precisa sumir do argv
  (cd "$tmp/noorigin" && env PATH="$noorigin_bin:$PATH" "$here/issue-queue.sh" $args) >"$tmp/noorigin.out" 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "issue-queue sem origin (args '$args') deveria sair 3, saiu $rc"
  grep -Fq 'git remote add origin' "$tmp/noorigin.out" || fail "issue-queue sem origin (args '$args') não disse como adicionar o origin"
  ! grep -Fq 'passe owner/name' "$tmp/noorigin.out" || fail "issue-queue sem origin (args '$args') ainda manda passar owner/name"
done

# repo-context.sh: validações de resolução
(
  cd "$tmp/$winner"
  export PATH="$claim_bin:$PATH"
  . "$here/../../../scripts/origin-guard.sh"
  . "$here/../../../scripts/strip-shim.sh"
  . "$here/repo-context.sh"

  set +e
  resolve_repo_context "invalid format" >"$tmp/repo-ctx-invalid.out" 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 2 ] || fail "resolve_repo_context com formato inválido deveria sair 2, saiu $rc"

  set +e
  resolve_repo_context "wrong/repo" >"$tmp/repo-ctx-mismatch.out" 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "resolve_repo_context com origin divergente deveria sair 3, saiu $rc"

  resolve_repo_context "acme/demo" || fail "resolve_repo_context com repo válido falhou"
  [ "$owner" = "acme" ] && [ "$name" = "demo" ] || fail "owner/name resolvidos incorretamente"
)

# Guardas do prepare-issue.sh, cada uma com issue e estado próprios: o claim
# remoto existe e está na default, então só a guarda explica a recusa, e a
# branch da issue não é materializada.
prep_orig=$(git -C "$tmp/$winner" branch --show-current)
prep_case() {  # <nome> <issue> <rc> <trecho> [env...] — PREP_CLAIM_AT=<sha> põe o claim remoto fora da default
  local name=$1 n=$2 want_rc=$3 want=$4 st="$tmp/prep-$1" rc; shift 4
  mkdir "$st"; touch "$st/assigned"
  git --git-dir="$tmp/remote.git" update-ref "refs/heads/agent/issue-$n" "${PREP_CLAIM_AT:-$(git --git-dir="$tmp/remote.git" rev-parse refs/heads/main)}"
  set +e
  # shellcheck disable=SC2031 # o export PATH do subshell do repo-context.sh não sai dele
  (cd "$tmp/$winner" && env PATH="$claim_bin:$PATH" GH_FAKE_STATE="$st" "$@" "$here/prepare-issue.sh" "$n" acme/demo) >"$st/out" 2>"$st/err"
  rc=$?
  set -e
  cat "$st/err" >>"$st/out"
  { [ "$rc" -eq "$want_rc" ] && grep -Fq -- "$want" "$st/out"; } \
    || fail "prepare-issue $name: rc $rc (quer $want_rc), saída: $(cat "$st/out")"
  if [ "$name" != local-existe ] && git -C "$tmp/$winner" show-ref --verify --quiet "refs/heads/agent/issue-$n"; then
    fail "prepare-issue $name: materializou agent/issue-$n mesmo recusando"
  fi
  return 0
}
prep_case user-falhou   70 4 'HTTP 401: Bad credentials' GH_USER_FAIL=1
prep_case user-invalido 71 4 'x;id' GH_USER='x;id'
prep_case leitura       72 4 'não consegui validar #72' GH_VERIFY_MODE=error
prep_case fechada       73 3 '#73 está CLOSED' GH_ISSUE_STATE=CLOSED
prep_case outro-dono    74 3 '#74 não tem claim exclusivo de @tester' GH_VERIFY_MODE=other
prep_case dois-donos    75 3 '#75 não tem claim exclusivo de @tester' GH_VERIFY_MODE=multiple
# Só arquivo não rastreado também é tree suja: o switch o levaria junto.
: >"$tmp/$winner/nao-rastreado"
prep_case suja          76 3 'working tree suja'
rm -f "$tmp/$winner/nao-rastreado"
git -C "$tmp/$winner" branch agent/issue-77
prep_case local-existe  77 3 'branch local já existe: agent/issue-77'
git -C "$tmp/$winner" branch -q -D agent/issue-77
# main local divergente de origin: não é sobrescrita nem usada como base.
git -C "$tmp/$winner" switch -q main
git -C "$tmp/$winner" reset -q --hard origin/main~1
git -C "$tmp/$winner" -c user.name=t -c user.email=t@t commit -q --allow-empty -m local-divergente
git -C "$tmp/$winner" switch -q "$prep_orig"
prep_case main-divergente 78 3 'main local divergiu ou está à frente de origin'
git -C "$tmp/$winner" switch -q "$prep_orig"
git -C "$tmp/$winner" branch -q -f main origin/main
# Push do fast-forward recusado (aqui por um hook pre-push): o motivo do git
# chega ao stderr, redigido e limitado às 5 últimas linhas, depois da mensagem de sempre.
# Bug: o pipeline parar com "não consegui fast-forward" sem dizer quem recusou, ou imprimir credencial da
# URL do remoto, ou despejar a saída inteira do push.
mkdir "$tmp/refuse-hooks"
cat >"$tmp/refuse-hooks/pre-push" <<'SH'
#!/bin/sh
for i in 1 2 3 4 5; do echo "ruido-antigo-$i" >&2; done
echo "pre-push gate blocked this push: review found 1 major finding. See /x/report.html." >&2
echo "remote: https://oauth:SenhaDoRemoto123@example.com/acme/demo.git" >&2
exit 1
SH
chmod +x "$tmp/refuse-hooks/pre-push"
git -C "$tmp/$winner" config core.hooksPath "$tmp/refuse-hooks"
PREP_CLAIM_AT=$old_sha prep_case push-recusado 79 4 'não consegui fast-forward agent/issue-79 até origin/main'
git -C "$tmp/$winner" config --unset core.hooksPath
grep -Fq 'pre-push gate blocked this push' "$tmp/prep-push-recusado/err" || fail "prepare-issue sem o motivo do push recusado no stderr: $(cat "$tmp/prep-push-recusado/out")"
grep -Fq 'oauth:[REDACTED]@example.com' "$tmp/prep-push-recusado/out" || fail "prepare-issue não redigiu a URL do push: $(cat "$tmp/prep-push-recusado/out")"
! grep -Fq 'SenhaDoRemoto123' "$tmp/prep-push-recusado/out" || fail "prepare-issue imprimiu a credencial do push: $(cat "$tmp/prep-push-recusado/out")"
! grep -Fq 'ruido-antigo-1' "$tmp/prep-push-recusado/out" || fail "prepare-issue não limitou a saída do push a 5 linhas: $(cat "$tmp/prep-push-recusado/out")"
[ "$(git --git-dir="$tmp/remote.git" rev-parse refs/heads/agent/issue-79)" = "$old_sha" ] || fail "o push recusado mexeu no claim remoto"

echo "pipeline.test.sh: PASS"
