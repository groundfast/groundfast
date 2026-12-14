# Release — plugin Groundfast

Vale só no repo do plugin (`tools/release.sh` na raiz). Em outro repo, pare e pergunte o alvo de novo.

A versão vem do `package.json` da raiz, e o `gf-build` carimba os manifests e os três `marketplace.json` a partir dele.

## Fluxo automático (padrão)

1. **PR `feat`/`fix`:** o CI (`.github/workflows/test.yml` → `tools/check-changelog.sh`) cobra uma entrada em `## Unreleased` no `CHANGELOG.md` (`chore`, `docs`, `release` e bots de dependência são isentos).
2. **PR de release:** ao mergear em `main` com `## Unreleased` preenchido, `.github/workflows/release-pr.yml` (via GitHub App `RELEASE_APP_ID`/`RELEASE_APP_PRIVATE_KEY`) roda `tools/prepare-release.sh` (`feat` sobe minor; só `fix` sobe patch), atualiza `package.json`, `CHANGELOG.md` e adaptadores (`gf-build`), e abre/atualiza o PR `release: vX.Y.Z`.
3. **Publish no merge:** a única ação humana é mergear o PR `release: vX.Y.Z`. O push de `package.json` em `main` dispara `.github/workflows/release.yml` (GitHub-hosted `ubuntu-latest`, Node 26, `id-token: write`), que roda `tools/release.sh --ci` publicando tag, GitHub Release e `plugins/pi/` no npm por Trusted Publishing (OIDC, sem token/OTP) e confere `npm view groundfast version`. Em `RELEASE PARCIAL`, o resumo do job traz o log e os comandos de rollback.

## Fluxo manual (fallback)

Use quando a automação não estiver configurada ou precisar publicar manualmente a partir de `main` já com o PR `release: vX.Y.Z` mergeado:

- **Build**: `cargo run -q --locked --manifest-path tools/build-adapters/Cargo.toml -- --root "$PWD" --check`. Drift ou arquivo obsoleto: o release para, e o conserto vai por PR.
- **Guardas**: `tools/release.sh --dry-run`. Precisa terminar em `DRY-RUN OK: vX.Y.Z`; cada `RELEASE RECUSADO` nomeia a guarda que falhou.
- **Deploy**: `tools/release.sh`, depois do OK do mantenedor. Cria a tag e a GitHub Release. Sem TTY, termina em `NPM PULADO`; passe ao mantenedor `cd plugins/pi && npm publish` para rodar no terminal dele. `RELEASE PARCIAL` nomeia o que já foi publicado; comece o rollback por ali.
- **Smoke**: `claude plugin marketplace update groundfast`, e `claude plugin details groundfast` mostra a versão nova. `npm view groundfast version` imprime a mesma versão quando o npm foi publicado.
- **Rollback**: `gh release delete vX.Y.Z --yes --cleanup-tag` (apaga a release e a tag em origin) e `git tag -d vX.Y.Z` no clone. Se o parcial parou antes da release, `git push --delete origin vX.Y.Z` basta. No npm, `npm deprecate groundfast@X.Y.Z "<motivo>"`, ou `npm unpublish groundfast@X.Y.Z` dentro de 72 h.
