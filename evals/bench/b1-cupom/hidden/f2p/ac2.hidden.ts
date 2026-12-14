// ac: ac2
import { expect, test } from "bun:test";
import { aplicarCupom } from "../../src/cupom";

const agora = new Date("2026-06-15T12:00:00Z");

test("FIXO50 sobre 3000 centavos dá zero, nunca negativo", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 1500, qtd: 2 }], "FIXO50", agora)).toBe(0);
});

test("FIXO50 sobre exatamente 5000 dá zero", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 5000, qtd: 1 }], "FIXO50", agora)).toBe(0);
});

test("FIXO50 sobre 12000 tira 5000", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 6000, qtd: 2 }], "FIXO50", agora)).toBe(7000);
});
