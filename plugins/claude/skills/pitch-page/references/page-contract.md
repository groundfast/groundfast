# Contrato da página

Toda página de convite tem estes itens. Marque cada um no passo 4. A imagem do OG já entra com o caminho final, e o arquivo sai no passo 5.

- **Privada**: `robots` com `index: false, follow: false` (ou `<meta name="robots" content="noindex, nofollow">`) e a rota fora do sitemap.
- **Rota única**: sem navegação do site, sem link para outras páginas além do CTA e das fontes.
- **OG próprio**: título, descrição e a imagem 1080×1080 do cartão desta página. O WhatsApp guarda o preview por URL: para testar de novo, use `?v=N`.
- **CTA de horário**: um link por horário, `https://wa.me/<dígitos>?text=<confirmação pronta>`, com o número validado no código como só dígitos (DDI e DDD), para confirmar em um toque. O `text=` sai de `encodeURIComponent` no código da página.
- **Texto externo como string**: nome do prospect, números e citações da web entram como string literal no JSX ou HTML, escapados pelo framework.
- **Fontes com data**: cada número externo leva a fonte (domínio ou URL) e o mês e ano da consulta, na própria página.
- **Rodapé**: nome do remetente e o número do WhatsApp por extenso.
