import { describe, expect, test } from "bun:test";
import { ItemInvalido, subtotal, total } from "./carrinho";

describe("subtotal", () => {
  test("soma preço vezes quantidade", () => {
    expect(
      subtotal([
        { sku: "cafe", precoCentavos: 1590, qtd: 2 },
        { sku: "pao", precoCentavos: 75, qtd: 4 },
      ]),
    ).toBe(3480);
  });

  test("carrinho vazio vale zero", () => {
    expect(subtotal([])).toBe(0);
  });

  test("recusa quantidade que não é inteiro positivo", () => {
    expect(() => subtotal([{ sku: "x", precoCentavos: 100, qtd: 0 }])).toThrow(ItemInvalido);
    expect(() => subtotal([{ sku: "x", precoCentavos: 100, qtd: 1.5 }])).toThrow(ItemInvalido);
  });

  test("recusa preço negativo ou fracionado", () => {
    expect(() => subtotal([{ sku: "x", precoCentavos: -1, qtd: 1 }])).toThrow(ItemInvalido);
    expect(() => subtotal([{ sku: "x", precoCentavos: 10.5, qtd: 1 }])).toThrow(ItemInvalido);
  });
});

describe("total", () => {
  test("é o subtotal", () => {
    expect(total([{ sku: "cafe", precoCentavos: 1590, qtd: 3 }])).toBe(4770);
  });
});
