import { expect, test } from "bun:test";
import { ItemInvalido, subtotal, total } from "../../src/carrinho";

test("total() não muda: é o subtotal, chamado com um argumento", () => {
  const itens = [
    { sku: "cafe", precoCentavos: 1590, qtd: 2 },
    { sku: "pao", precoCentavos: 75, qtd: 4 },
  ];
  expect(subtotal(itens)).toBe(3480);
  expect(total(itens)).toBe(3480);
  expect(total([])).toBe(0);
});

test("item inválido continua lançando ItemInvalido", () => {
  expect(() => total([{ sku: "x", precoCentavos: 100, qtd: 0 }])).toThrow(ItemInvalido);
  expect(() => total([{ sku: "x", precoCentavos: -1, qtd: 1 }])).toThrow(ItemInvalido);
});
