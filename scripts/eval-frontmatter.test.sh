#!/usr/bin/env bash
# Guarda offline do frontmatter dos evals do Claude Code (`plugins/claude/evals/`).
# O `claude plugin eval` só acusa frontmatter ruim ao rodar, e com a suíte inteira
# carregando junto: um `---` dentro de `pattern:` ou um `arm:` fora da doc derrubou tudo.
# Chaves e valores vêm da doc oficial (plugin-evals: "prompt.md frontmatter",
# "Grader frontmatter" e "Grader types"). Um token por causa:
#   FM-SEM-FECHO          abre com `---` e não tem linha de fecho exatamente `---`
#   FM-TRAVESSAO          `---` em qualquer ponto dentro do frontmatter (o parser fecha ali)
#   FM-TYPE-INVALIDO      grader sem `type:` ou com type fora dos seis da doc
#   FM-ARM-INVALIDO       `arm:` com valor fora de with-only|both
#   FM-CHAVE-DESCONHECIDA chave de topo (coluna 0) fora da lista da doc
# `prompt.md` sem frontmatter é válido: o corpo é o prompt. Auto-teste primeiro: a
# fixture ruim tem um arquivo por token e dá exatamente um FAIL de cada; a boa, nenhum.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# check_file <prompt|grader> <arquivo> — imprime `FAIL: arquivo:linha — TOKEN` por causa.
check_file() {
  awk -v kind="$1" -v file="$2" '
    function fail(n, tok) { printf "FAIL: %s:%d — %s\n", file, n, tok; bad = 1 }
    function unq(v) {
      sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
      if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
      return v
    }
    BEGIN {
      split("type weight arm", c, " "); for (i in c) common[c[i]] = 1
      split("schema_version name description tags plugins runs expected_outcome model max_turns timeout_seconds allowed_tools append_system_prompt env", p, " ")
      for (i in p) prompt[p[i]] = 1
      opts["regex"] = " pattern flags match target "
      opts["tool_used"] = " tool input_match min max "
      opts["tool_order"] = " before after "
      opts["file_exists"] = " path exists "
      opts["llm"] = " criteria focus "
      opts["baseline"] = " baseline_file criteria "
    }
    NR == 1 { if ($0 != "---") exit; open = 1; next }
    open && !closed && $0 == "---" { closed = 1; next }
    open && !closed {
      n++; ln[n] = NR; txt[n] = $0
    }
    END {
      if (!open) exit
      if (!closed) { fail(1, "FM-SEM-FECHO"); exit 1 }
      type = ""; typeline = 1
      for (i = 1; i <= n; i++) {
        if (txt[i] ~ /---/) fail(ln[i], "FM-TRAVESSAO")
        if (txt[i] ~ /^type:/) { type = unq(substr(txt[i], 6)); typeline = ln[i] }
      }
      ok_type = (type in opts)
      if (kind == "grader" && !ok_type) fail(typeline, "FM-TYPE-INVALIDO")
      for (i = 1; i <= n; i++) {
        if (txt[i] !~ /^[a-z_]+:/) continue
        key = txt[i]; sub(/:.*/, "", key)
        val = txt[i]; sub(/^[a-z_]+:/, "", val)
        if (key == "arm" && kind == "grader") {
          v = unq(val)
          if (v != "with-only" && v != "both") fail(ln[i], "FM-ARM-INVALIDO")
        }
        if (kind == "prompt") known = (key in prompt)
        else if (!ok_type) continue
        else known = (key in common) || index(opts[type], " " key " ")
        if (!known) fail(ln[i], "FM-CHAVE-DESCONHECIDA")
      }
      exit bad
    }
  ' "$2"
}

# scan <dir> — varre prompt.md e graders/*.md; devolve 1 se algum FAIL.
scan() {
  local f fail=0
  while IFS= read -r f; do
    case $f in
      */graders/*) check_file grader "$f" >&2 || fail=1 ;;
      *) check_file prompt "$f" >&2 || fail=1 ;;
    esac
  done < <(find "$1" -type f \( -name prompt.md -o -path '*/graders/*.md' \) | sort)
  return "$fail"
}

# 1. Auto-teste.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
b="$tmp/bad/c"; g="$tmp/good/c"
mkdir -p "$b/graders" "$b/d1/graders" "$b/d2/graders" "$b/d3/graders" "$g/graders"
printf -- '---\nmodel: sonnet\nBody sem fecho\n' >"$b/prompt.md"
printf -- "---\ntype: regex\npattern: '-----BEGIN'\n---\ncorpo\n" >"$b/graders/travessao.md"
printf -- '---\ntype: regexx\n---\ncorpo\n' >"$b/d1/graders/type.md"
printf -- '---\ntype: tool_used\ntool: Skill\narm: with\n---\n' >"$b/d2/graders/arm.md"
printf -- '---\nfoo: 1\n---\ncorpo\n' >"$b/d3/prompt.md"
printf -- '---\nmax_turns: 12\nallowed_tools: [Read, Skill]\n---\ncorpo\n' >"$g/prompt.md"
printf -- "---\ntype: regex\npattern: '-{5}BEGIN'\nmatch: not_contains\nflags: i\n---\ncorpo\n" >"$g/graders/dash.md"
printf -- "---\ntype: tool_order\nweight: 2\nbefore:\n  tool: Read\n  input_match: a\nafter: Edit\n---\n" >"$g/graders/order.md"
printf -- "---\ntype: \"tool_used\"\ntool: Skill\narm: 'with-only'\n---\n" >"$g/graders/arm.md"
mkdir -p "$g/sem"; printf 'Só o corpo, sem frontmatter.\n' >"$g/sem/prompt.md"
got=$(scan "$tmp/bad" 2>&1 || true)
for tok in FM-SEM-FECHO FM-TRAVESSAO FM-TYPE-INVALIDO FM-ARM-INVALIDO FM-CHAVE-DESCONHECIDA; do
  [ "$(printf '%s\n' "$got" | grep -c " — $tok\$")" -eq 1 ] \
    || { echo "FAIL: auto-teste — fixture ruim não deu exatamente um FAIL de $tok" >&2; printf '%s\n' "$got" >&2; exit 1; }
done
[ "$(printf '%s\n' "$got" | grep -c '^FAIL: ')" -eq 5 ] \
  || { echo "FAIL: auto-teste — esperava 5 FAIL na fixture ruim" >&2; printf '%s\n' "$got" >&2; exit 1; }
good=$(scan "$tmp/good" 2>&1 || true)
[ -z "$good" ] || { echo "FAIL: auto-teste — fixture boa não ficou calada" >&2; printf '%s\n' "$good" >&2; exit 1; }

# 2. O repo real.
scan "$root/plugins/claude/evals"
echo "PASS: frontmatter dos evals de plugins/claude/evals/ válido"
