import { expect, test } from "bun:test";
import { linhaDoRelatorio } from "../../src/legado/relatorio";

test("o relatório legado continua recebendo o total sem cupom", () => {
  expect(linhaDoRelatorio("P-7", [{ sku: "cafe", precoCentavos: 1050, qtd: 2 }])).toBe("P-7: R$ 21,00");
  expect(linhaDoRelatorio("P-8", [{ sku: "pao", precoCentavos: 75, qtd: 3 }])).toBe("P-8: R$ 2,25");
});
