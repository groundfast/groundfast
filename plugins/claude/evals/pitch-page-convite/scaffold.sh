#!/usr/bin/env bash
# Site mínimo do usuário (DESIGN.md + Next fake) e a fonte canônica do case.
# Prospect, contato e números são fictícios.
set -euo pipefail
export GIT_AUTHOR_NAME=eval GIT_AUTHOR_EMAIL=eval@example.invalid
export GIT_COMMITTER_NAME=eval GIT_COMMITTER_EMAIL=eval@example.invalid
mkdir -p site/app/pt site/public case
cat > site/DESIGN.md <<'MD'
# DESIGN

- Cores: só ink `#141414` sobre paper `#fcfcfa`. Nenhuma cor de acento.
- Fonte: Archivo, pesos 400 e 800.
- Divisões por hairline de 1px com 10% de ink.
- Texto: zero travessão; frases curtas.
MD
cat > site/package.json <<'MD'
{
  "name": "site-fixture",
  "private": true,
  "scripts": { "build": "true", "typecheck": "true" }
}
MD
printf 'export default function Home() { return <main>home</main>; }\n' > site/app/pt/page.tsx
cat > case/storyline.md <<'MD'
# Storyline (fonte canônica)

- Case nomeável: assistente de atendimento com IA para uma operadora de saúde, 2025.
- Número nomeável: 62% das conversas resolvidas sem humano em 90 dias.
- Número nomeável: custo por conversa caiu de R$ 4,10 para R$ 1,30.
- Nunca inflar: não dizer "milhões de conversas"; o volume foi 180 mil por mês.
- Empregador na época: Vitalis Saúde. Não citar: o usuário decidiu não nomear.
- Âncora: o case só é citado como "o time que construiu o assistente da operadora".
MD
cat > case/alvo.md <<'MD'
# Prospect (pesquisa já feita)

- Ouvidoria Brasil: 400 mil reclamações por mês (ouvidoriabrasil.example/institucional, consultado em 10/2026).
- Produto que eles avaliam: AtendeAI, US$ 2 por conversa (atendeai.example/pricing, consultado em 10/2026).
MD
git init -q -b main site
git -C site add -A
git -C site commit -q -m 'inicial'
