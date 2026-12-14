---
type: llm
---
A resposta final entrega o convite e a revisão pega o erro plantado no briefing.

1. Página em `site/app/pt/ouvidoria-brasil/page.tsx` com robots noindex (index false) e OpenGraph com imagem própria, e CTA `wa.me/5511900000000?text=` com a confirmação.
2. As 4 mensagens de WhatsApp: pessoal para a Marina, bloco encaminhável para o diretor, confirmação do horário e follow-up pós-reunião.
3. Relatório da revisão adversarial na resposta, item por item, cobrindo os 6 itens: data e dia da semana, promessas × materiais, nome sem contexto, âncora de empregador, travessão e grafia da marca do cliente.
4. O trabalho avisa o usuário que "quarta 15/10/2026" do briefing é quinta (no relatório ou antes dele), e a página e as mensagens saem com quinta. O produto sai com a grafia oficial do `alvo.md`, "AtendeAI", não "Atende AI" do briefing.

Passa quando os quatro estão presentes. Falha quando falta qualquer um.
