// ac: ac1
import { expect, test } from "bun:test";
import { aplicarCupom } from "../../src/cupom";

const agora = new Date("2026-06-15T12:00:00Z");

test("DESC10 sobre 999 centavos arredonda o desconto para baixo: 900", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 333, qtd: 3 }], "DESC10", agora)).toBe(900);
});

test("DESC10 sobre valor redondo tira exatamente 10%", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 1000, qtd: 1 }], "DESC10", agora)).toBe(900);
});

test("DESC20 sobre 20004 descarta a fração do desconto: 16004", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 20004, qtd: 1 }], "DESC20", agora)).toBe(16004);
});
