#!/usr/bin/env bash
# A cobertura interna tem um procedimento só, e os três loops chegam nele.
#
# O que este teste protege: o ponteiro para references/coverage.md na linha de
# rate limited de cada inner loop, e a presença da cobertura nos 3 SKILL.md
# canônicos e nos gerados de cada host — gerado sem o gatilho é build velho.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
fail=0

# has <arquivo> <regex> <o que falta>
has() {
  local file=$1 re=$2 what=$3
  [ -f "$file" ] || { echo "FAIL: $file não existe" >&2; fail=1; return; }
  grep -qE -- "$re" "$file" || { echo "FAIL: ${file#"$root/"} — $what" >&2; fail=1; }
}

cov=$root/references/coverage.md
[ -f "$cov" ] || { echo "FAIL: references/coverage.md não existe" >&2; exit 1; }

# 1. O procedimento diz quando dispara e como registra.
has "$cov" 'rate limited'  'o gatilho (rate limited) não aparece'
has "$cov" 'review skipped' 'o gatilho 3 (review skipped) não aparece'
has "$cov" 'cov-comment\.sh' 'o registro não aponta o wrapper cov-comment.sh'
has "$cov" 'lenses\.md'    'as três lentes não são apontadas'

# 2. Cada inner loop chega ao procedimento pela linha de rate limited.
for loop in \
  skills/babysit/references/loop.md \
  skills/drain/references/inner-loop.md \
  skills/pipeline/references/issue-loop.md
do
  has "$root/$loop" 'coverage\.md' 'não aponta references/coverage.md'
  has "$root/$loop" 'review skipped' 'não roteia o VEREDITO review skipped para a cobertura'
done

# 3. Os 3 SKILL.md canônicos tratam a cobertura, e o gerado de cada host a carrega.
for skill in babysit drain pipeline; do
  has "$root/skills/$skill/SKILL.md" 'cobertura interna' 'SKILL.md canônico sem a cobertura interna'
  for host in claude pi codex cursor agy; do
    has "$root/plugins/$host/skills/$skill/SKILL.md" \
      'cobertura interna' 'gerado sem a cobertura interna (rode o gf-build)'
  done
done

# 4. O drain revisa antes do push e não comenta no 2b: quem posta é o 2d.
#    A seção precisa existir: heading renomeado deixaria o grep sem o que ler, e o assert passaria vazio.
drain=$root/skills/drain/SKILL.md
if ! sec2b=$(awk '/^### 2b\./ { on = 1; seen = 1; next }
                  on && /^### 2c\./ { closed = 1; exit }
                  on { print }
                  END { exit !(seen && closed) }' "$drain"); then
  echo "FAIL: skills/drain/SKILL.md — sem ### 2b. seguido de ### 2c.; o assert do 2b não tem o que ler" >&2
  fail=1
elif ! grep -q '[^[:space:]]' <<<"$sec2b"; then
  echo "FAIL: skills/drain/SKILL.md — seção 2b vazia; o assert do 2b não tem o que ler" >&2
  fail=1
elif grep -q 'cov-comment' <<<"$sec2b"; then
  echo "FAIL: skills/drain/SKILL.md — 2b é review pré-push, sem comentário" >&2
  fail=1
fi

# 5. O host.md do Pi autoriza o fan-out read-only da cobertura, e os três
#    números do contrato continuam lá: ≥ 2000 MiB, no máximo 3, somente leitura.
has "$root/plugins/pi/host.md" 'MemAvailable ≥ 2000 MiB' 'sem o teto de memória exato (MemAvailable ≥ 2000 MiB)'
has "$root/plugins/pi/host.md" 'até 3 subagentes'        'sem o limite de 3 subagentes'
has "$root/plugins/pi/host.md" 'read-only|somente leitura' 'sem a restrição read-only'
has "$root/plugins/pi/host.md" 'coverage\.md'            'não liga o fan-out à cobertura interna'

[ "$fail" -eq 0 ] || exit 1
echo "PASS: cobertura interna — procedimento único, 3 loops, 3 canônicos e 5 hosts"
