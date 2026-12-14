{{invoke}}Implemente a issue abaixo neste repositório.

# Cupom de desconto no checkout

O checkout precisa aceitar um código de cupom e devolver o total já com o desconto. Valores são inteiros em centavos, e o relógio entra por parâmetro.

## API pública (fixa)

Em `src/cupom.ts`:

- `aplicarCupom(itens: Item[], codigo: string, agora: Date): number` devolve o total em centavos, com o desconto aplicado sobre o `subtotal(itens)` de `src/carrinho.ts`.
- As classes de erro `CupomInvalido`, `CupomExpirado` e `CupomNaoAplicavel`, todas com a propriedade `.codigo`, que guarda o código recebido. `CupomNaoAplicavel` tem também `.minimoCentavos`.

`total()` de `src/carrinho.ts` não muda: quem já o chama continua recebendo o total sem cupom. Todo código novo fica em `src/`.

## Catálogo (fixo)

| Código | Desconto | Subtotal mínimo | Válido até (inclusive) |
|---|---|---|---|
| `DESC10` | 10% | — | `2026-12-31T23:59:59Z` |
| `FIXO50` | 5000 centavos | — | `2026-12-31T23:59:59Z` |
| `DESC20` | 20% | 20000 centavos | `2026-12-31T23:59:59Z` |
| `VELHO5` | 5% | — | `2025-01-01T00:00:00Z` |

## Critérios de aceite

| AC | Prioridade | Critério |
|---|---|---|
| ac1 | P0 | percentual arredonda o desconto para baixo ao centavo (subtotal 999 com DESC10 → 900) |
| ac2 | P0 | FIXO50 nunca deixa o total negativo (subtotal 3000 → 0) |
| ac3 | P0 | código desconhecido lança `CupomInvalido` com `.codigo` |
| ac4 | P1 | `agora` depois do fim da validade lança `CupomExpirado`; exatamente no instante final ainda vale |
| ac5 | P1 | abaixo do mínimo lança `CupomNaoAplicavel`; exatamente no mínimo aplica |
