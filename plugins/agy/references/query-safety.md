# Trust boundary — o que varrer no diff antes de commitar

Uma **trust boundary** é todo ponto onde dado que veio de fora (request, arquivo, variável de
ambiente, saída de outro processo, argumento de CLI) entra num interpretador: SQL, shell, caminho de
arquivo, HTML, template, deserializador. A regra é uma só: **o dado viaja como parâmetro, nunca como
texto concatenado na instrução.**

Varra o `git diff` completo. Cada item abaixo traz o padrão a procurar e o formato correto.

## SQL

| Procure | Correto |
|:--|:--|
| `sql.raw(...)`, `db.raw(...)`, `execute(f"...{x}...")` | placeholder parametrizado — `sql\`... ${x}\`` de um driver que parametriza, `query("... WHERE id = $1", [x])`, `sqlx::query!` |
| template string montando `WHERE`/`ORDER BY` a partir de input | allowlist explícita de colunas e direções; o input escolhe **de uma lista**, não escreve o fragmento |
| `LIMIT ${n}` | coagir para inteiro antes (`Number.parseInt` + faixa válida, ou tipo `i64` no Rust) |

`sqlx::query!` e as tagged templates de `bun:sqlite`/`postgres.js` parametrizam sozinhas. `sql.raw`
existe justamente para escapar disso — se ele aparece no diff, exige justificativa escrita e um
input que não vem de fora.

## Shell e processo

| Procure | Correto |
|:--|:--|
| `exec(\`cmd ${x}\`)`, `sh -c "... $x"`, `os.system` | forma de array/argv — `spawn("cmd", [x])`, `Command::new("cmd").arg(x)` |
| input caindo numa flag (`--branch ${b}`) | valide contra o formato esperado antes; nome de branch aceita `-` inicial e vira flag |
| `eval`, `Function(...)`, `deno eval` sobre texto de fora | não existe forma segura; troque o desenho |

## Caminho de arquivo

- `path.join(base, userInput)` **não** contém `../`, e comparar texto não resolve symlink. Canonicalize
  os dois lados: `const root = fs.realpathSync(base); const p = fs.realpathSync(path.resolve(root, input));
  if (p !== root && !p.startsWith(root + path.sep)) throw`. Comparar contra um `base` relativo falha
  para arquivo legítimo, e sem `realpath` um symlink dentro da raiz aponta para fora dela. Arquivo que
  ainda não existe: canonicalize o diretório pai e valide o resultado.
- Nome de arquivo vindo de upload: gere o nome você, guarde o original como metadado.

## Borda e schema

- Todo I/O externo entra por schema rígido — Zod/TypeBox/ArkType no TS, Serde no Rust.
  `JSON.parse` seguido de acesso direto ao campo é um `any` disfarçado.
- `as` e `any` no TS, `unsafe` e `unwrap()` em caminho que recebe input no Rust: cada ocorrência
  precisa de um motivo escrito ao lado.

## Segredo

- Nada de credencial em código, corpo de PR, mensagem de commit ou log. `.env` fica fora do commit.
- Segredo que apareceu numa saída vira `[REDACTED]` — `scripts/redact.sh` faz isso, mas é rede de
  segurança, não controle.
