#!/usr/bin/env bash
# Verifica o que o wrap acabou de escrever. Evidência, não vibe.
#
# Uso: verify.sh [worktree-principal]
# Imprime uma linha PASS/FAIL/SKIP por check e sai 1 se houver qualquer FAIL.
set -uo pipefail

root=${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
mem_root="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
here=$(cd "$(dirname "$0")" && pwd -P)
fails=0

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
skip() { echo "SKIP  $*"; }

# A regra do arquivo de instruções vive num lugar só — learn-file.sh — e o
# repo-state.sh nomeia o alvo pela mesma função. Os checks 4, 4b e 4c usam os
# predicados dele; sem o script, ou com CLAUDE.md/AGENTS.md ilegível, eles não
# têm como decidir e dizem isso em vez de fabricar um SKIP. O 4b só precisa do
# script (conta bullets no que o git guarda), então sobrevive ao arquivo ilegível.
rule=ausente
# shellcheck source=./learn-file.sh
if [ -f "$here/learn-file.sh" ] && [ -r "$here/learn-file.sh" ] && . "$here/learn-file.sh"; then
  if bad=$(learn_unreadable "$root"); then
    rule=ilegivel
    fail "$bad existe em $root mas não é arquivo regular legível — checks 4 e 4c não têm como decidir"
  else
    rule=ok
  fi
else
  fail "learn-file.sh ausente em $here — checks 4, 4b e 4c não rodam (cópia instalada sem os scripts novos?)"
fi

# 1 — os três arquivos da tríade existem onde deviam
missing=
for f in HANDOFF.md tasks.jsonl memory.md; do
  [ -f "$root/$f" ] || missing="$missing $f"
done
[ -z "$missing" ] && pass "tríade presente em $root" || fail "ausente em $root:$missing"

# 2 — o ledger é JSONL válido linha a linha
if [ -f "$root/tasks.jsonl" ]; then
  if jq -c . "$root/tasks.jsonl" >/dev/null 2>&1; then
    pass "tasks.jsonl é JSONL válido ($(wc -l <"$root/tasks.jsonl" | tr -d ' ') eventos)"
  else
    fail "tasks.jsonl tem linha inválida — rode: jq -c . $root/tasks.jsonl"
  fi
else
  fail "tasks.jsonl não existe"
fi

# 2b — memory.md é visão corrente: exatamente as três seções, nesta ordem, sem
# bloco datado apendado (o formato antigo virava 130 linhas lidas em toda sessão).
if [ -f "$root/memory.md" ]; then
  hdrs=$(grep '^## ' "$root/memory.md")
  expected=$'## Decisões negativas — NÃO reverter sem evidência nova\n## Fonte de verdade\n## Processo que funcionou'
  undated=$(grep -nE '^- ' "$root/memory.md" | grep -vE '\([^()]*[0-9]{4}-[0-9]{2}-[0-9]{2}\)$' | head -3 | cut -d: -f1 | tr '\n' ' ')
  if [ "$hdrs" != "$expected" ]; then
    fail "memory.md fora do formato (3 seções fixas, sem bloco datado) — veja: grep '^## ' $root/memory.md"
  elif [ -n "$undated" ]; then
    fail "memory.md: bullet sem (YYYY-MM-DD) no fim — linhas $undated"
  else
    pass "memory.md no formato de visão corrente (3 seções fixas, bullets datados)"
  fi

  # 2c — teto de bytes do memory.md (#125): 4096 B (~1k tokens) evita re-inflar a visão corrente.
  mem_cap=4096
  mem_bytes=$(wc -c <"$root/memory.md" | tr -d ' ')
  if [ "$mem_bytes" -gt "$mem_cap" ]; then
    fail "MEMORY_CAP: memory.md excede o teto (${mem_bytes} B > ${mem_cap} B) — pode e condense para visão corrente"
  else
    pass "memory.md dentro do teto (${mem_bytes}/${mem_cap} B)"
  fi
fi

# 3 — a última seção do handoff é a próxima ação, e ela tem conteúdo
if [ -f "$root/HANDOFF.md" ]; then
  last=$(grep -n '^## ' "$root/HANDOFF.md" | tail -1)
  if printf '%s' "$last" | grep -q 'Próxima ação física'; then
    n=${last%%:*}
    body=$(tail -n "+$((n + 1))" "$root/HANDOFF.md" | tr -d '[:space:]')
    [ -n "$body" ] && pass "HANDOFF.md termina em '## Próxima ação física' preenchida" \
                   || fail "'## Próxima ação física' está vazia"
  else
    fail "última seção do HANDOFF.md não é '## Próxima ação física'"
  fi
else
  fail "HANDOFF.md não existe"
fi

# 4 — teto de 12 bullets por seção de aprendizado. Contamos nos dois arquivos
# (quem julga onde a seção deve viver é o 4c), fora de code block, como o
# learn-file.sh.
if [ "$rule" != ok ]; then
  skip "check 4 não avaliado (ver FAIL acima)"
elif [ -f "$root/CLAUDE.md" ] || [ -f "$root/AGENTS.md" ]; then
  over=
  achou=
  for lf in CLAUDE.md AGENTS.md; do
    [ -f "$root/$lf" ] || continue
    for sec in 'Learned User Preferences' 'Learned Workspace Facts'; do
      unfenced "$root/$lf" | grep -E "^## $sec[[:space:]]*\$" >/dev/null || continue
      achou=1
      c=$(unfenced "$root/$lf" | awk -v h="^## $sec[[:space:]]*\$" '$0 ~ h {f=1; next} /^## /{f=0} f && /^- /{n++} END{print n+0}')
      [ "$c" -gt 12 ] && over="$over $lf:$sec=$c"
    done
  done
  if [ -z "$achou" ]; then
    skip "nenhuma seção de aprendizado em CLAUDE.md/AGENTS.md — nada a checar"
  else
    [ -z "$over" ] && pass "seções de aprendizado dentro do teto de 12 bullets" \
                   || fail "seção acima do teto:$over"
  fi
else
  skip "repo sem CLAUDE.md nem AGENTS.md — nada a checar"
fi

# 4b — o commit de learnings não é balde: no máximo 3 bullets líquidos novos
# nas seções Learned por commit, somando CLAUDE.md e AGENTS.md — mover a seção
# de um arquivo para o outro (o que o 4c pede) dá zero líquido, e bullet novo
# conta onde quer que caia. O bullet de retomada, que o passo 8 garante uma
# vez, fica fora da conta. Conteúdo não é verificável por script; volume é.
# Só o HEAD conta: o commit B é o último do ritual, e um B antigo em HEAD~1
# não é deste wrap.
count_learned() { # <conteúdo na stdin> — bullets nas duas seções canônicas, fora de code block, sem o de retomada
  unfenced | awk -v h="$LEARNED_HEADING" '$0 ~ h {f=1; next}
       /^## /{f=0} f && /^- / && index($0, "Início de sessão: ler HANDOFF.md") == 0 {n++} END{print n+0}'
}
if [ "$rule" = ausente ]; then
  skip "check 4b não avaliado (ver FAIL acima)"
elif git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git -C "$root" log -1 --format=%s 2>/dev/null | grep -q '^chore(wrap): learnings'; then
    net=0
    for lf in CLAUDE.md AGENTS.md; do
      after=$(git -C "$root" show "HEAD:$lf" 2>/dev/null | count_learned)
      before=$(git -C "$root" show "HEAD^:$lf" 2>/dev/null | count_learned)
      net=$((net + after - before))
    done
    [ "$net" -le 3 ] && pass "commit de learnings adicionou $net bullet(s) líquido(s) nas seções Learned (teto 3)" \
                     || fail "commit de learnings adicionou $net bullets nas seções Learned (teto 3) — sinal de balde"
  else
    skip "HEAD não é commit de learnings — nada a checar"
  fi
fi

# 4c — Learned num arquivo só: o alvo que learn-file.sh nomeia. Seção Learned
# no outro arquivo é o drift da issue #12 — o Pi lê AGENTS.md antes de
# CLAUDE.md e o Codex só AGENTS.md, então o que fica no CLAUDE.md de uma linha
# nunca chega a eles.
if [ "$rule" != ok ]; then
  skip "check 4c não avaliado (ver FAIL acima)"
elif [ ! -f "$root/CLAUDE.md" ] && [ ! -f "$root/AGENTS.md" ]; then
  skip "repo sem CLAUDE.md nem AGENTS.md — o alvo seria $(learn_target "$root")"
else
  alvo=$(learn_target "$root")
  case "$alvo" in CLAUDE.md) outro=AGENTS.md ;; *) outro=CLAUDE.md ;; esac
  if learned "$root/$outro"; then
    fail "seção Learned em $outro — o alvo é $alvo, mova para lá"
  elif learned "$root/$alvo"; then
    pass "seções Learned num arquivo só ($alvo)"
  else
    skip "nenhuma seção Learned em CLAUDE.md/AGENTS.md — nada a checar (alvo: $alvo)"
  fi
fi

# 5 — a memória nativa tem ponteiro para este projeto.
# O diretório de memória é nomeado pelo cwd da sessão, não pelo repo, então o
# slug não é derivável daqui: procuramos o caminho do projeto em todos eles.
# No CI o runner é efêmero e não tem memória nativa, e o check mede o ritual
# local. Variável própria, não `CI`: uma sessão local com `CI` exportado não pula.
# Caminho inteiro, não prefixo: `/x/repo-site` não é ponteiro de `/x/repo`. O
# caractere depois do caminho não pode continuar o nome (`/` é subcaminho e vale);
# `.` só continua quando vem seguido de nome (`/x/repo.bak`), não no fim da frase.
mentions_root() {
  local cand real_root f gflags='-rlF' ci=0
  [ "$(uname -s)" = Darwin ] && gflags='-rliF' ci=1
  real_root=$root
  if [ -d "$root" ]; then
    real_root=$(cd -- "$root" 2>/dev/null && pwd -P) || real_root=$root
  fi
  for cand in "$root" "$real_root"; do
    [ -n "$cand" ] || continue
    while IFS= read -r f; do
      ROOT=$cand CI=$ci awk '{ s = (ENVIRON["CI"] == "1") ? tolower($0) : $0; r = (ENVIRON["CI"] == "1") ? tolower(ENVIRON["ROOT"]) : ENVIRON["ROOT"]
        while ((i = index(s, r)) > 0) {
          c = substr(s, i + length(r), 1); n = substr(s, i + length(r) + 1, 1)
          if (c !~ /[A-Za-z0-9_-]/ && !(c == "." && n ~ /[A-Za-z0-9_-]/)) { found = 1; exit }
          s = substr(s, i + 1)
        } } END { exit !found }' "$f" && return 0
    done < <(grep "$gflags" -- "$cand" "$mem_root"/*/memory 2>/dev/null)
    [ "$real_root" = "$root" ] && break
  done
  return 1
}
if [ "${GROUNDFAST_CI-}" = 1 ]; then
  skip "memória nativa não se aplica no CI (GROUNDFAST_CI=1)"
elif [ -d "$mem_root" ] && mentions_root; then
  pass "memória nativa tem ponteiro para $root"
else
  fail "nenhum arquivo em $mem_root/*/memory menciona $root"
fi

# 6 e 7 — o commit pegou a tríade, e só ela
if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  # O wrap pula o commit de propósito durante rebase/merge/cherry-pick. Julgar o
  # HEAD nesse caso reprovaria um commit alheio e empurraria o modelo a commitar
  # no meio da operação — o oposto do que a skill manda.
  subject=$(git -C "$root" log -1 --format=%s 2>/dev/null)
  case "$subject" in
    "chore(wrap): "*)
      dirty=$(git -C "$root" status --porcelain -- HANDOFF.md tasks.jsonl memory.md 2>/dev/null)
      [ -z "$dirty" ] && pass "tríade commitada (git status limpo nos três paths)" \
                      || fail "tríade não commitada: $(printf '%s' "$dirty" | tr '\n' ' ')"

      files=$(git -C "$root" show --pretty=format: --name-only HEAD 2>/dev/null | grep -v '^$')
      # AGENTS.md entra porque é onde o commit B grava os aprendizados no repo
      # cujo CLAUDE.md só faz `@AGENTS.md` — sem ele o passo 8 reprova sozinho.
      # docs/ inteiro, README, CHANGELOG e CONTEXT entram porque o passo 2 manda
      # atualizar as docs vivas que o trabalho tocou, e o commit A as leva. O que
      # a regra continua rejeitando é o que importa: path de código no commit do
      # wrap significa trabalho não commitado indo junto por engano.
      unexpected=$(printf '%s\n' "$files" | grep -vE '^(HANDOFF\.md|tasks\.jsonl|memory\.md|CLAUDE\.md|AGENTS\.md|README\.md|CHANGELOG\.md|CONTEXT\.md|docs/)' || true)
      [ -z "$unexpected" ] && pass "commit do wrap toca só os paths dele" \
                           || fail "commit do wrap tem paths inesperados: $(printf '%s' "$unexpected" | tr '\n' ' ')"
      ;;
    *)
      skip "HEAD não é um commit do wrap — commit pulado (operação em curso?) ou ainda não feito"
      ;;
  esac
else
  skip "fora de repositório git — checks de commit não se aplicam"
fi

echo
[ "$fails" -eq 0 ] && echo "resultado: tudo verde" || echo "resultado: $fails FAIL"
exit $((fails > 0))
