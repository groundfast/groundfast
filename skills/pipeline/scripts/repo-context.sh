# Resolve e valida o owner/name usado pelos scripts do pipeline.
# Requer origin-guard.sh e strip-shim.sh já carregados.
resolve_repo_context() {
  repo=${1:-}
  local repo_re='^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$'
  if [ -z "$repo" ]; then
    repo=$(timeout 15 gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null | strip_shim)
  fi
  # Origin ausente ou inválido derruba o assert abaixo mesmo com owner/name:
  # o motivo dele é a dica útil, não "passe owner/name" (#80).
  printf '%s' "$repo" | grep -Eq "$repo_re" \
    || { origin_slug >/dev/null || return 3
         echo "não consegui determinar o repositório — passe owner/name" >&2; return 2; }
  assert_origin_is "$repo" || return 3
  owner=${repo%%/*}
  name=${repo##*/}
}
