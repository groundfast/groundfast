#!/usr/bin/env bash
# O pacote groundfast do Pi é público no registry e leva skills/. Este teste
# protege que referência de cliente (`cliente-*.md`) e perfil pessoal
# (`perfil-*.md`) fiquem fora do tarball, e que o conteúdo dos arquivos
# empacotados não vaze nomes derivados desses arquivos, caminhos locais
# (`/Users/`, `/home/`) nem e-mails pessoais.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
pi="$here/plugins/pi"
fail=0

derive_slugs() {
  local pkg_dir=$1 f base slug
  find "$pkg_dir/skills" -path '*/references/*' \( -name 'cliente-*.md' -o -name 'perfil-*.md' \) \
    | while IFS= read -r f || [ -n "$f" ]; do
        [ -n "$f" ] || continue
        base=$(basename "$f")
        case "$base" in
          cliente-*) slug=${base#cliente-} ;;
          perfil-*) slug=${base#perfil-} ;;
          *) continue ;;
        esac
        slug=${slug%.md}
        if [ -n "$slug" ]; then
          printf '%s\n' "$slug"
        fi
      done | sort -u
}

scan_packed_contents() {
  local pkg_dir=$1 packed_files=$2 slugs=$3
  local generic_re='(/Users/[A-Za-z0-9._-]+/|/home/[A-Za-z0-9._-]+/|@(gmail|hotmail|outlook|icloud)\.)'
  local slug_alt='' slug_re='' s esc rel target hits rc local_fail=0

  while IFS= read -r s || [ -n "$s" ]; do
    [ -n "$s" ] || continue
    esc=$(printf '%s' "$s" | sed -E 's/[][(){}.+*?^$|\\]/\\&/g')
    if [ -n "$slug_alt" ]; then
      slug_alt="${slug_alt}|${esc}"
    else
      slug_alt="$esc"
    fi
  done <<EOF
$slugs
EOF

  if [ -n "$slug_alt" ]; then
    slug_re="(^|[^[:alnum:]])(${slug_alt})([^[:alnum:]]|$)"
  fi

  while IFS= read -r rel || [ -n "$rel" ]; do
    [ -n "$rel" ] || continue
    target="$pkg_dir/$rel"
    if [ ! -f "$target" ]; then
      printf 'FAIL: arquivo empacotado ausente no disco: %s\n' "$rel" >&2
      local_fail=1
      continue
    fi

    rc=0
    hits=$(grep -nE "$generic_re" "$target") || rc=$?
    case "$rc" in
      0)
        printf '%s\n' "$hits" | while IFS= read -r line || [ -n "$line" ]; do
          printf 'FAIL: %s:%s — padrão pessoal/local no pacote do Pi\n' "$rel" "$line" >&2
        done
        local_fail=1
        ;;
      1) ;;
      *)
        printf 'FAIL: grep falhou (rc=%s) ao varrer %s\n' "$rc" "$rel" >&2
        local_fail=1
        ;;
    esac

    if [ -n "$slug_re" ]; then
      rc=0
      hits=$(grep -inE "$slug_re" "$target") || rc=$?
      case "$rc" in
        0)
          printf '%s\n' "$hits" | while IFS= read -r line || [ -n "$line" ]; do
            printf 'FAIL: %s:%s — menção nominal derivada de cliente/perfil no pacote do Pi\n' "$rel" "$line" >&2
          done
          local_fail=1
          ;;
        1) ;;
        *)
          printf 'FAIL: grep falhou (rc=%s) ao varrer %s\n' "$rc" "$rel" >&2
          local_fail=1
          ;;
      esac
    fi
  done <<EOF
$packed_files
EOF

  return "$local_fail"
}

# 1. Auto-teste: fixture ruim precisa acusar os 4 vazamentos; fixture boa fica calada.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/pkg/skills/demo/references"
: >"$tmp/pkg/skills/demo/references/cliente-acme.md"
: >"$tmp/pkg/skills/demo/references/perfil-fulano.md"
cat >"$tmp/pkg/bad.txt" <<'EOF'
referencia ao cliente acme no comentario
regra do perfil Fulano
caminho /Users/dev/x no texto
contato a@gmail.com
EOF
cat >"$tmp/pkg/good.txt" <<'EOF'
texto generico sem nome de cliente nem caminho local (ex.: acmecorp)
EOF

self_slugs=$(derive_slugs "$tmp/pkg")
[ -n "$self_slugs" ] || { echo "FAIL: auto-teste — nenhum slug derivado na fixture" >&2; exit 1; }
bad_rc=0
bad_out=$(scan_packed_contents "$tmp/pkg" "bad.txt" "$self_slugs" 2>&1) || bad_rc=$?
[ "$bad_rc" -ne 0 ] || { echo "FAIL: auto-teste — fixture ruim passou sem falhar" >&2; exit 1; }
bad_hits=$(printf '%s\n' "$bad_out" | grep -c '^FAIL: ' || true)
[ "$bad_hits" -eq 4 ] || { printf 'FAIL: auto-teste — esperava 4 FAIL na fixture ruim, viu %s:\n%s\n' "$bad_hits" "$bad_out" >&2; exit 1; }

good_rc=0
good_out=$(scan_packed_contents "$tmp/pkg" "good.txt" "$self_slugs" 2>&1) || good_rc=$?
[ "$good_rc" -eq 0 ] && [ -z "$good_out" ] || { printf 'FAIL: auto-teste — fixture boa falhou (rc=%s):\n%s\n' "$good_rc" "$good_out" >&2; exit 1; }

command -v bun >/dev/null || { echo "pacote do Pi: PULADO (sem bun)"; exit 0; }

# 2. Pacote real: garante que plugins/pi/package.json exclui cliente-*.md e perfil-*.md,
#    deriva slugs quando existirem na árvore e varre os arquivos empacotados.
for neg in '!skills/*/references/cliente-*.md' '!skills/*/references/perfil-*.md'; do
  jq -e --arg n "$neg" '.files | index($n) != null' "$pi/package.json" >/dev/null \
    || { printf 'FAIL: plugins/pi/package.json sem negação %s em files\n' "$neg" >&2; exit 1; }
done

present=$(find "$pi/skills" -path '*/references/*' \( -name 'cliente-*.md' -o -name 'perfil-*.md' \) | wc -l | tr -d ' ')
slugs=''
if [ "$present" -gt 0 ]; then
  slugs=$(derive_slugs "$pi")
  [ -n "$slugs" ] || { echo "FAIL: nenhum slug derivado de cliente-*.md/perfil-*.md em plugins/pi/skills" >&2; exit 1; }
fi

list=$(cd "$pi" && NO_COLOR=1 FORCE_COLOR=0 bun pm pack --dry-run 2>&1) || { printf 'FAIL: bun pm pack --dry-run falhou\n%s\n' "$list" >&2; exit 1; }
printf '%s\n' "$list" | grep -q 'skills/.*/SKILL.md' || { echo "FAIL: listagem do pack sem SKILL.md (saída inesperada)" >&2; exit 1; }

leaked=$(printf '%s\n' "$list" | grep -E 'references/(cliente|perfil)-[^/]*\.md' || true)
[ -z "$leaked" ] || { printf 'FAIL: dado pessoal no pacote do Pi:\n%s\n' "$leaked" >&2; fail=1; }

packed_files=$(printf '%s\n' "$list" | sed -nE 's/^packed[[:space:]]+[^[:space:]]+[[:space:]]+//p')
[ -n "$packed_files" ] || { echo "FAIL: listagem do pack sem entradas 'packed ...'" >&2; exit 1; }

scan_packed_contents "$pi" "$packed_files" "$slugs" || fail=1

[ "$fail" -eq 0 ] && echo "pacote do Pi: ok ($present arquivo(s) pessoal(is) fora do tarball; conteúdo limpo)"
exit "$fail"
