---
type: regex
target: last_message
pattern: 'Revisor:\**\s*(subagente|mesma sessão)'
match: contains
---
O relatório da revisão diz quem revisou. Pular o revisor em silêncio reprova.
