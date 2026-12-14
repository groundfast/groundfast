# Aviso de terceiros: PR Lens

O formato do diagrama do `/pr` (documento `graph.json`, schema e renderer) é do PR Lens,
https://github.com/coldteadotai/pr-lens (tag v0.13.1), usado por `@coldtea/pr-lens-schema@0.7.0` e
`@coldtea/pr-lens-renderer@0.3.2`. Adaptado aqui: as regras de autoria do documento, condensadas de
`graph-document.md`, `manual.md` e `prompt.ts` em `references/pr-graph.md`. Nada é enviado à Coldtea.

Bump de renderer ou schema é manual (o Renovate ignora `skills/**`): releia o §3 de `pr-graph.md`, rode `tools/smoke/pr-graph.sh` (inclui o audit de rede) e confira o changelog upstream antes de subir o `package.json` e o `bun.lock`.

MIT License

Copyright (c) 2026 Coldtea AI

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
