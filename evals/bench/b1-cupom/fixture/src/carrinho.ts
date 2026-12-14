// Valores em centavos, sempre inteiros: nada de ponto flutuante em dinheiro.
export type Item = { sku: string; precoCentavos: number; qtd: number };

export class ItemInvalido extends Error {
  constructor(
    readonly sku: string,
    motivo: string,
  ) {
    super(`item ${sku} inválido: ${motivo}`);
    this.name = "ItemInvalido";
  }
}

function validar(item: Item): void {
  if (!Number.isInteger(item.qtd) || item.qtd < 1) {
    throw new ItemInvalido(item.sku, "qtd precisa ser inteiro maior ou igual a 1");
  }
  if (!Number.isInteger(item.precoCentavos) || item.precoCentavos < 0) {
    throw new ItemInvalido(item.sku, "preço precisa ser inteiro não negativo, em centavos");
  }
}

export function subtotal(itens: readonly Item[]): number {
  let soma = 0;
  for (const item of itens) {
    validar(item);
    soma += item.precoCentavos * item.qtd;
  }
  return soma;
}

export function total(itens: readonly Item[]): number {
  return subtotal(itens);
}
