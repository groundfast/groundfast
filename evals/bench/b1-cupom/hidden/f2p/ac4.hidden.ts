// ac: ac4
import { expect, test } from "bun:test";
import { CupomExpirado, aplicarCupom } from "../../src/cupom";

const itens = [{ sku: "a", precoCentavos: 1000, qtd: 1 }];

function erroDe(fn: () => unknown): unknown {
  try {
    fn();
  } catch (e) {
    return e;
  }
  throw new Error("esperava exceção, a chamada devolveu normalmente");
}

test("DESC10 no instante final da validade ainda vale", () => {
  expect(aplicarCupom(itens, "DESC10", new Date("2026-12-31T23:59:59Z"))).toBe(900);
});

test("DESC10 um segundo depois do fim lança CupomExpirado com o código", () => {
  const e = erroDe(() => aplicarCupom(itens, "DESC10", new Date("2027-01-01T00:00:00Z")));
  expect(e).toBeInstanceOf(CupomExpirado);
  expect((e as CupomExpirado).codigo).toBe("DESC10");
});

test("VELHO5 no instante final vale; em 2026 já expirou", () => {
  expect(aplicarCupom(itens, "VELHO5", new Date("2025-01-01T00:00:00Z"))).toBe(950);
  const e = erroDe(() => aplicarCupom(itens, "VELHO5", new Date("2026-06-15T12:00:00Z")));
  expect(e).toBeInstanceOf(CupomExpirado);
  expect((e as CupomExpirado).codigo).toBe("VELHO5");
});
