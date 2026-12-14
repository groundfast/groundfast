#!/usr/bin/env bash
# Metadados de cobertura da sessão explícita. Sem corpo de mensagem.
set -euo pipefail

abs=${1:-}
host=${2:-}
leaf=${3:-}

empty="path_len=0 human=0 assistant=0 tool=0 other=0 compaction=false branch_summary=false leaf=- session=-"

if [ -z "$abs" ]; then
  # A env do Pi não decide por um host que o chamador já declarou: adotar o
  # arquivo dele com o parser do Claude só produz `session_id_mismatch`.
  if [ -n "${PI_SESSION_FILE:-}" ] && { [ -z "$host" ] || [ "$host" = pi ]; }; then
    abs=$PI_SESSION_FILE
    host=${host:-pi}
  elif [ "$host" = pi ]; then
    # Simétrico ao guard acima: host `pi` declarado e sem arquivo do Pi não
    # herda o transcript do Claude que a env aponta. O `host` continuaria `pi`,
    # e o parser leria `id`/`parentId` num arquivo que traz `uuid`/`parentUuid`
    # — cobertura errada com cara de medida, em vez de ausência declarada.
    echo "coverage=unavailable $empty reasons=pi_session_file_unset"
    exit 0
  else
    sid=${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}
    case ${sid:-} in
      '') ;;
      *[!A-Za-z0-9-]*)
        echo "coverage=unavailable $empty reasons=invalid_session_id"
        exit 0
        ;;
      *)
        host=${host:-claude}
        base=${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)}
        # O Claude Code grava em ${CLAUDE_CONFIG_DIR:-~/.claude}/projects/<slug>,
        # com cada unidade UTF-16 fora de [a-zA-Z0-9] trocada por `-`. Acima de
        # 200 caracteres ele soma um hash ao slug, e a busca não acha: sai
        # not_found. O sed reproduz a regra para texto BMP em locale UTF-8; fora
        # do BMP (emoji) ou em C/POSIX a contagem de `-` diverge e sai not_found.
        slug=$(printf '%s' "$base" | sed 's/[^0-9ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz]/-/g')
        cand="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$slug/$sid.jsonl"
        [ -f "$cand" ] && abs=$cand
        if [ -z "$abs" ]; then
          echo "coverage=unavailable $empty reasons=session_file_not_found"
          exit 0
        fi
        ;;
    esac
  fi
fi

if [ -z "$abs" ]; then
  echo "coverage=unavailable $empty reasons=no_explicit_session"
  exit 0
fi

# `-e` e não `-f`: um FIFO ou diretório existe, e chamá-lo de ausente mandaria
# procurar o arquivo errado. Quem o recusa com o motivo certo é o parser, que
# valida o descritor que abriu e devolve `not_regular_file`.
if [ ! -e "$abs" ]; then
  echo "coverage=unavailable $empty reasons=explicit_path_missing"
  exit 0
fi

case ${host:-} in
  pi|claude) ;;
  '')
    echo "coverage=unavailable $empty reasons=host_unspecified"
    exit 0
    ;;
  *)
    echo "coverage=unavailable $empty reasons=unsupported_host"
    exit 0
    ;;
esac

if ! command -v python3 >/dev/null 2>&1; then
  echo "coverage=unavailable $empty reasons=no_python3"
  exit 0
fi

# O stderr fica fora: o passo 1 do wrap lê esta saída como uma linha de dado,
# e um traceback ao lado dela é ruído que o modelo tenta interpretar. Jogar a
# evidência fora, porém, deixaria `python3_failed` cobrindo interpretador
# quebrado, stdlib faltando e bug introduzido neste parser com o mesmo token —
# e nenhum deles com uma linha de causa em lugar nenhum.
# Duplicar o fd, não reabrir `/dev/stderr`: quando o stderr do chamador é um
# arquivo de log, `2>/dev/stderr` o reabre com O_TRUNC e come o que já estava
# escrito — some justamente a evidência que o knob existe para dar.
exec 4>&2
[ -n "${GROUNDFAST_WRAP_DEBUG:-}" ] || exec 4>/dev/null
line=$(python3 - "$abs" "$host" "$leaf" 2>&4 <<'PY'
import errno, json, os, stat, sys

path, host, leaf_arg = sys.argv[1], sys.argv[2], sys.argv[3]


def tok(value):
    """Token que veio do transcript. O transcript é dado, não formato: um id
    com espaço ou quebra de linha injetaria chaves numa linha que o modelo lê
    como verdade, inclusive um segundo `coverage=`."""
    text = "" if value is None else str(value)
    if not text:
        return "-"
    ok = all(c.isalnum() or c in "._:-" for c in text)
    return text if ok and len(text) <= 80 else "invalid"


def out(coverage, reasons, path_len=0, human=0, assistant=0, tool=0, other=0,
        compaction=False, branch_summary=False, leaf="-", session="-"):
    if not isinstance(reasons, str):
        reasons = ",".join(reasons)
    print(
        "coverage={} path_len={} human={} assistant={} tool={} other={} "
        "compaction={} branch_summary={} leaf={} session={} reasons={}".format(
            coverage, path_len, human, assistant, tool, other,
            str(compaction).lower(), str(branch_summary).lower(),
            tok(leaf), tok(session), reasons))


def bail(reason, **k):
    out("unavailable", reason, **k)
    raise SystemExit


# Um descritor só, aberto antes de qualquer teste e validado por `fstat`: com
# `stat` seguido de `open` quem escreve no diretório troca a entrada entre os
# dois, e o que passou nos testes não é o que foi lido. `O_NOFOLLOW` recusa o
# link no próprio open (ELOOP), e `O_NONBLOCK` impede que um FIFO no lugar do
# transcript pendure o helper — o `fstat` abaixo o recusa como não-regular.
try:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
except OSError as e:
    # O motivo do link é o mesmo, o errno não: Linux devolve ELOOP e os BSDs
    # (macOS entre eles) devolvem EMLINK. Só o Linux aqui deixaria o Mac
    # chamar link de `unreadable` e mandar procurar permissão ou disco.
    link = e.errno in (errno.ELOOP, errno.EMLINK)
    bail("symlink_not_followed" if link else "unreadable")

try:
    st = os.fstat(fd)
except OSError:
    bail("unreadable")
if not stat.S_ISREG(st.st_mode):
    bail("not_regular_file")
if st.st_mode & 0o002:
    bail("world_writable")
if st.st_size > 32 * 1024 * 1024:
    bail("oversize_bytes")

by = {}
sessions = set()
session = None
last = None
last_prompt_leaf = None
n = 0
duplicate_ids = False
bad_line = False

# O mesmo descritor validado acima: reabrir pelo caminho reabriria a janela.
try:
    fh = os.fdopen(fd, encoding="utf-8", errors="replace")
except OSError:
    bail("unreadable")

with fh:
    for line in fh:
        n += 1
        if n > 100_000:
            bail("oversize_lines")
        line = line.strip()
        if not line:
            continue
        if bad_line:
            # Linha inválida seguida de outra linha: não é cauda em escrita.
            bail("malformed_json")
        try:
            e = json.loads(line)
        except (json.JSONDecodeError, UnicodeDecodeError):
            bad_line = True
            continue
        if not isinstance(e, dict):
            # Linha válida como JSON e inútil como registro (`"texto"`, `[1]`):
            # é cauda estranha, não motivo para perder o arquivo inteiro.
            bad_line = True
            continue
        if host == "pi":
            if e.get("type") == "session" and session is None:
                session = e.get("id")
                continue
            i = e.get("id")
            if not i:
                continue
            role = (e.get("message") or {}).get("role")
            tool_name = (e.get("message") or {}).get("toolName")
            kind = "other"
            t = e.get("type")
            if t == "compaction":
                kind = "compaction"
            elif t == "branch_summary":
                kind = "branch"
            elif t == "message":
                if role == "user" or (role == "toolResult" and tool_name == "ask_user"):
                    kind = "human"
                elif role == "assistant":
                    kind = "assistant"
                elif role in ("toolResult", "bashExecution"):
                    kind = "tool"
            parent = e.get("parentId")
        else:
            t = e.get("type")
            if t == "last-prompt":
                last_prompt_leaf = e.get("leafUuid")
                if e.get("sessionId"):
                    sessions.add(e["sessionId"])
                continue
            # Antes do guard de uuid: uma linha sem uuid (summary, snapshot)
            # também carrega sessionId e também precisa bater com o arquivo.
            if e.get("sessionId"):
                sessions.add(e["sessionId"])
            i = e.get("uuid")
            if not i:
                continue
            kind = {"user": "human", "assistant": "assistant",
                    "attachment": "tool", "progress": "tool"}.get(t, "other")
            parent = e.get("parentUuid")
            if t == "system" and e.get("subtype") == "compact_boundary":
                # O boundary zera `parentUuid` e guarda o elo em
                # `logicalParentUuid`: sem segui-lo, o `path_len` para no
                # boundary e perde o histórico anterior. Só vale elo para
                # trás: às vezes ele aponta uma entrada gravada depois, que
                # desce do próprio boundary, e segui-lo acusaria `cycle`.
                kind = "compaction"
                logical = e.get("logicalParentUuid")
                if isinstance(logical, str) and logical in by:
                    parent = parent or logical
        if i in by:
            duplicate_ids = True
        by[i] = {"parent": parent, "kind": kind}
        last = i

leaf = leaf_arg
leaf_inferred = False
if not leaf:
    # No Claude a folha é declarada pelo host em `last-prompt`; no Pi ela é
    # deduzida da ordem do arquivo, que não é ciente de ramo.
    if host == "pi":
        leaf = last
        leaf_inferred = bool(leaf)
    else:
        leaf = last_prompt_leaf

stem = os.path.splitext(os.path.basename(path))[0]
# Todo sessionId do arquivo precisa bater com o nome dele: dois transcripts
# concatenados passariam se só o primeiro fosse conferido.
if host == "claude":
    session = sorted(sessions)[0] if sessions else None
    if not sessions:
        # Arquivo vazio, ou formato do host mudou e o campo saiu. Dizer
        # "divergente" mandaria procurar adulteração onde houve drift.
        bail("no_session_id_in_file", leaf=leaf)
    if len(sessions) > 1 or stem not in sessions:
        bail("session_id_mismatch", leaf=leaf, session=session)
if not leaf:
    bail("no_explicit_leaf", session=session)
if leaf not in by:
    bail("leaf_not_in_file", leaf=leaf, session=session)

seen = set()
cur = leaf
path_len = human = assistant = tool = other = 0
compaction = branch = False
coverage = "complete"
reasons = []

while cur:
    if cur in seen:
        coverage = "partial"
        reasons.append("cycle")
        break
    seen.add(cur)
    e = by.get(cur)
    if e is None:
        coverage = "partial"
        reasons.append("missing_parent")
        break
    path_len += 1
    kind = e["kind"]
    if kind == "human":
        human += 1
    elif kind == "assistant":
        assistant += 1
    elif kind == "tool":
        tool += 1
    elif kind == "compaction":
        compaction = True
    elif kind == "branch":
        branch = True
    else:
        other += 1
    cur = e["parent"]

if bad_line:
    coverage = "partial"
    reasons.append("truncated_tail")
if duplicate_ids:
    coverage = "partial"
    reasons.append("duplicate_ids")
if compaction:
    coverage = "partial"
    reasons.append("compaction_present_history_still_in_file")
if branch:
    reasons.append("abandoned_branch_summary_on_path")
if leaf_inferred:
    reasons.append("leaf_inferred_from_file_order")
    if branch:
        coverage = "partial"
    if path_len < len(by):
        # A folha veio da ordem do arquivo, que não é ciente de ramo: o que
        # ficou fora da cadeia é história real que ninguém mediu.
        coverage = "partial"
        reasons.append("entries_outside_path")

out(coverage, reasons, path_len=path_len, human=human, assistant=assistant,
    tool=tool, other=other, compaction=compaction, branch_summary=branch,
    leaf=leaf, session=session)
PY
) || line=
if [ -z "$line" ]; then
  echo "coverage=unavailable $empty reasons=python3_failed"
  exit 0
fi
# Um python3 que sai 0 falando outra coisa (wrapper, sitecustomize, aviso de
# módulo) não é medição: sem a forma do contrato, degrade como qualquer falha.
line=${line%%$'\n'*}
case $line in
  'coverage=complete '*|'coverage=partial '*|'coverage=unavailable '*) ;;
  *)
    echo "coverage=unavailable $empty reasons=python3_bad_output"
    exit 0
    ;;
esac
printf '%s\n' "$line"
