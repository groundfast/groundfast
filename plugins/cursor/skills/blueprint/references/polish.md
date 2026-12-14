# Polimento: PDF, SVG ou PNG para cliente

`scripts/polish.sh <raiz> [--format pdf|svg|png] [--logo <arquivo>] [--out <dir>]` converte as folhas Mermaid de `docs/architecture/` em arquivo para cliente via Ferroprint publicado no Chrome do sistema, com carimbo (projeto, revisão, data, autor, logo opcional).

- **PDF** (padrão): arquivo único com cada folha + tabela `Evidências` selecionável.
- **SVG / PNG**: um arquivo por folha em `<projeto>-blueprint-<rev>-<formato>/` (sem tabela; SVG é vetor).
- **Aviso prévio obrigatório:** informe ao usuário antes de rodar que o Chrome baixa o app do GitHub Pages (`bjarneo.github.io`), processa desenho/logo localmente em perfil temporário e grava a saída fora do repo.

## Ação por token

- `OK <caminho> folhas=<n>`: entregue ao usuário o caminho e a contagem.
- `USO logo-svg` / `USO logo-*`: o app só aceita PNG ou JPEG ≤ 2 MiB; nunca converta SVG por conta própria — peça outro arquivo ao usuário.
- `USO <outro>`: argumento inválido (`saida-inexistente`, `saida-dentro-do-repo`, `destino-fora-da-raiz`); corrija e tente uma única vez.
- `PULADO chrome-ausente`: informe que precisa de Chrome/Chromium (`GROUNDFAST_CHROME=<binário>` se fora do padrão) e pare sem instalar.
- `PULADO sem-folhas`: recomende rodar a skill sem `polish` antes.
- `PULADO sem-rede` / `PULADO leitura-falhou <arq>` / outros `PULADO`: informe o motivo e pare.
- `FALHOU <motivo>`: o script já tentou novamente sem deixar arquivo; mostre token + stderr ao usuário e pare.

Na folha polida, elementos inferidos aparecem só pelo texto `inferido` (o app ignora `classDef`). Como root, rode apenas em runner/container efêmero (`--no-sandbox`).

**Feito quando:** `OK` entregue ao usuário ou motivo da parada reportado, sem alterar nenhum arquivo do repo.
