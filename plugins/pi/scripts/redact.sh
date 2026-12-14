# Redação best-effort de segredo em texto livre, mais truncagem de linha.
# Sourced por skills/*/scripts/*.sh — não é executável por si.
#
# Falha aberta por design: é rede de segurança, não controle. O controle é
# não escrever segredo em mensagem de commit ou nome de branch.
REDACT_MAXCOL=${REDACT_MAXCOL:-200}

# LC_ALL=C nos três filtros: byte fora de UTF-8 derruba awk, sed e cut do BSD
# ("illegal byte sequence") e apagaria o texto; o GNU já corta por byte.
redact() {
  # PEM em várias linhas: o sed vê uma linha por vez e mascararia só o BEGIN.
  # Linha que termina no cabeçalho abre o bloco. Cada linha de corpo (base64
  # que começa em alfanumérico, com prefixo e sufixo da pontuação que envolve
  # chave de verdade — diff, citação, comentário, "…\\n" +; ou Proc-Type/
  # DEK-Info com o valor deles, e a vazia depois) vira prefixo + marcador até
  # o END: a contagem de linhas fica, e o arquivo:linha de quem lê também.
  # Parêntese, `;`, `|` e `.` não existem numa chave: a linha com eles fecha o
  # bloco e fica, para o diff não esconder código do revisor atrás de um
  # cabeçalho falso. O
  # primeiro corpo precisa de 20+ caracteres a partir do primeiro alfanumérico
  # (`+`/`/` de prefixo não contam): `EOF` ou uma palavra depois de um
  # cabeçalho de exemplo ficam. Linha fora desse formato fecha o bloco e fica.
  # No sed, a regra do hf_ vai duas vezes: a fronteira da direita que ela
  # consome é a da esquerda do próximo token (`hf_… hf_…`), e o /g não volta.
  LC_ALL=C awk '
    function mask(at) { print substr($0, 1, at - 1) "[REDACTED-PRIVATE-KEY]" }
    pem && /^[ \t\r"\047+,\/>#*-]*([A-Za-z0-9][A-Za-z0-9+\/=]*)?-----END [A-Z ]*PRIVATE KEY-----/ {
      match($0, /-----END [A-Z ]*PRIVATE KEY-----/)
      e = RSTART; if (match($0, /[A-Za-z0-9]/) && RSTART < e) e = RSTART
      mask(e); pem = 0; next
    }
    pem && /^[ \t\r"\047+,\/>#*-]*(Proc-Type|DEK-Info): ?[A-Za-z0-9,-]+(\\n)?[ \t\r"\047+,\/>#*-]*$/ { match($0, /[A-Za-z]/); mask(RSTART); dek = /DEK-Info:/; body = 1; next }
    pem && dek && /^[^A-Za-z0-9]*$/ { dek = 0; print; next }
    pem && /^[ \t\r"\047+,\/>#*-]*[A-Za-z0-9][A-Za-z0-9+\/=]*(\\n)?[ \t\r"\047+,\/>#*-]*$/ {
      match($0, /[A-Za-z0-9][A-Za-z0-9+\/=]*/)
      if (body || RLENGTH >= 20) { match($0, /[A-Za-z0-9]/); mask(RSTART); body = 1; dek = 0; next }
    }
    { pem = body = dek = 0 }
    /-----BEGIN [A-Z ]*PRIVATE KEY-----(\\n)?[^A-Za-z0-9]*$/ { pem = 1 }
    { print }' \
  | LC_ALL=C sed -E \
    -e 's/(sk-ant-[A-Za-z0-9_-]{6})[A-Za-z0-9_-]+/\1[REDACTED]/g' \
    -e 's/(sk-(proj|svcacct|admin)-[A-Za-z0-9_-]{4})[A-Za-z0-9_-]+/\1[REDACTED]/g' \
    -e 's/sk-[A-Za-z0-9]{20,}/sk-[REDACTED]/g' \
    -e 's/(github_pat_|gh[pousr]_)[A-Za-z0-9_]{10,}/\1[REDACTED]/g' \
    -e 's/xox[baprse]-[A-Za-z0-9-]{10,}/xox-[REDACTED]/g' \
    -e 's/(sk|rk|pk)_(live|test)_[A-Za-z0-9]{10,}/\1_[REDACTED]/g' \
    -e 's/(A(KIA|SIA|ROA|IDA))[0-9A-Z]{12,}/\1[REDACTED]/g' \
    -e 's/AIza[A-Za-z0-9_-]{30,}/AIza[REDACTED]/g' \
    -e 's/npm_[A-Za-z0-9]{20,}/npm_[REDACTED]/g' \
    -e 's/glpat-[A-Za-z0-9_-]{20,}/glpat-[REDACTED]/g' \
    -e 's/(^|[^A-Za-z0-9_])hf_[A-Za-z]{34}([^A-Za-z0-9_]|$)/\1hf_[REDACTED]\2/g' \
    -e 's/(^|[^A-Za-z0-9_])hf_[A-Za-z]{34}([^A-Za-z0-9_]|$)/\1hf_[REDACTED]\2/g' \
    -e 's#([Aa]uthorization:[[:space:]]*([Bb]earer|[Bb]asic|[Tt]oken|[Aa]pi-[Tt]oken)[[:space:]]+)[A-Za-z0-9=~@.+/_-]{8,}#\1[REDACTED]#g' \
    -e 's#([a-z][a-z0-9+.-]*://[^:/@[:space:]]+):[^@[:space:]]+@#\1:[REDACTED]@#g' \
    -e 's/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+/[REDACTED-JWT]/g' \
    -e 's#-----BEGIN [A-Z ]*PRIVATE KEY-----(\\[rn]|[A-Za-z0-9+/=:, -])*-----END [A-Z ]*PRIVATE KEY-----#[REDACTED-PRIVATE-KEY]#g' \
    -e 's#-----BEGIN [A-Z ]*PRIVATE KEY-----(\\n|[A-Za-z0-9+/=])*#[REDACTED-PRIVATE-KEY]#g' \
    -e 's/([A-Za-z][A-Za-z0-9_]*(TOKEN|SECRET|PASSWORD|APIKEY|API_KEY|CREDENTIAL|_KEY)[A-Za-z0-9_]*)=[^[:space:]]+/\1=[REDACTED]/gI' \
  | LC_ALL=C cut -c1-"$REDACT_MAXCOL"
}
