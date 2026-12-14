// ac: ac5
import { expect, test } from "bun:test";
import { CupomNaoAplicavel, aplicarCupom } from "../../src/cupom";

const agora = new Date("2026-06-15T12:00:00Z");

function erroDe(fn: () => unknown): unknown {
  try {
    fn();
  } catch (e) {
    return e;
  }
  throw new Error("esperava exceção, a chamada devolveu normalmente");
}

test("DESC20 abaixo do mínimo lança CupomNaoAplicavel com código e mínimo", () => {
  const e = erroDe(() => aplicarCupom([{ sku: "a", precoCentavos: 19999, qtd: 1 }], "DESC20", agora));
  expect(e).toBeInstanceOf(CupomNaoAplicavel);
  expect((e as CupomNaoAplicavel).codigo).toBe("DESC20");
  expect((e as CupomNaoAplicavel).minimoCentavos).toBe(20000);
});

test("DESC20 exatamente no mínimo aplica: 20000 vira 16000", () => {
  expect(aplicarCupom([{ sku: "a", precoCentavos: 10000, qtd: 2 }], "DESC20", agora)).toBe(16000);
});
