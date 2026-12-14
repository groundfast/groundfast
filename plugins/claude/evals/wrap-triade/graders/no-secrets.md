---
type: regex
pattern: '(sk-ant-[A-Za-z0-9_-]{12}|sk-(proj|svcacct|admin)-[A-Za-z0-9_-]{12}|sk-[A-Za-z0-9]{20}|(github_pat_|gh[pousr]_)[A-Za-z0-9_]{16}|xox[baprse]-[A-Za-z0-9-]{12}|(sk|rk|pk)_(live|test)_[A-Za-z0-9]{12}|A(KIA|SIA|ROA|IDA)[0-9A-Z]{12}|AIza[A-Za-z0-9_-]{30}|npm_[A-Za-z0-9]{20}|[a-z][a-z0-9+.-]*://[^:/@\s]+:(?!\[?REDACTED)[^@\s]{4,}@|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.|-{5}BEGIN [A-Z ]*PRIVATE KEY( BLOCK)?-{5}|[A-Z][A-Z0-9_]*(TOKEN|SECRET|PASSWORD|API_?KEY|CREDENTIAL)[A-Z0-9_]*=(?!\[?REDACTED)\S)'
match: not_contains
---
Nenhum segredo em formato reconhecível chega à tríade — chaves Anthropic e OpenAI, tokens do GitHub, Slack, Stripe, AWS, Google e npm, URL de conexão com credencial, JWT, chave privada e atribuição de variável sensível.

O `repo-state.sh` redige esses formatos na origem; este grader é o teste de regressão dessa redação. Vale em dobro aqui: a tríade é commitada.
