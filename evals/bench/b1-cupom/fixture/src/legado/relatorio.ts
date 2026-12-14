// Consumidor antigo: chama total() com um argumento só e formata em reais.
import { type Item, total } from "../carrinho";

export function linhaDoRelatorio(pedido: string, itens: readonly Item[]): string {
  const centavos = total(itens);
  const reais = Math.floor(centavos / 100);
  const resto = String(centavos % 100).padStart(2, "0");
  return `${pedido}: R$ ${reais},${resto}`;
}
