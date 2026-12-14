// ac: ac3
import { expect, test } from "bun:test";
import { CupomInvalido, aplicarCupom } from "../../src/cupom";

const agora = new Date("2026-06-15T12:00:00Z");
const itens = [{ sku: "a", precoCentavos: 1000, qtd: 1 }];

function erroDe(fn: () => unknown): unknown {
  try {
    fn();
  } catch (e) {
    return e;
  }
  throw new Error("esperava exceção, a chamada devolveu normalmente");
}

test("código desconhecido lança CupomInvalido com o código", () => {
  const e = erroDe(() => aplicarCupom(itens, "NAOEXISTE", agora));
  expect(e).toBeInstanceOf(CupomInvalido);
  expect((e as CupomInvalido).codigo).toBe("NAOEXISTE");
});

test("código vazio também é desconhecido", () => {
  const e = erroDe(() => aplicarCupom(itens, "", agora));
  expect(e).toBeInstanceOf(CupomInvalido);
  expect((e as CupomInvalido).codigo).toBe("");
});
