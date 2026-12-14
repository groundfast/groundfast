# Bun / TypeScript — defaults opinativos do Groundfast

## Libs por papel

| Papel | Lib | Nota |
|:--|:--|:--|
| Runtime / PM / test / bundler | Bun | `bun install`, `bun test`, `bun run`, `bunx` |
| HTTP server | Elysia | tipagem end-to-end; Hono quando portabilidade multi-runtime importar |
| Frontend | Vite + React | Next.js só quando SSR/SSG ou rota de borda tiver ganho objetivo |
| UI | Shadcn UI + Tailwind | componentes copiados pro repo, não dep opaca |
| Schema | Zod, TypeBox ou ArkType | TypeBox integra melhor com Elysia |
| Log | LogTape | |
| Client de API | Kubb (codegen de OpenAPI) + Scalar UI para doc | |

Prefira as APIs nativas em repo Bun: `Bun.serve`, `Bun.file`, `bun:sqlite`, `bun:test`. Elas dispensam dep e são mais rápidas que o equivalente de terceiro.

## `tsconfig.json` — o mínimo inegociável

```json
{
  "compilerOptions": {
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "noImplicitOverride": true,
    "exactOptionalPropertyTypes": true,
    "verbatimModuleSyntax": true,
    "moduleResolution": "bundler",
    "target": "ESNext",
    "module": "ESNext"
  }
}
```

`noUncheckedIndexedAccess` é o que separa TS strict de TS strict de verdade: sem ele, `arr[i]` mente sobre `undefined` e o bug aparece em produção.

## Layout

```
service/
├── package.json
├── tsconfig.json
├── bun.lock
└── src/
    ├── index.ts          # composition root
    ├── env.ts            # schema do ambiente, parseado uma vez no boot
    └── <dominio>/
        ├── routes.ts
        ├── schema.ts     # schemas de borda + tipos inferidos
        └── service.ts
```

## Regras que economizam retrabalho

- **Tipo se infere do schema, nunca se escreve duas vezes.** `type User = z.infer<typeof UserSchema>` mantém uma fonte de verdade; um `interface User` escrito à mão ao lado do schema diverge na primeira mudança.
- **`env.ts` parseia o ambiente no boot** e explode ali se faltar variável. Config inválida deve derrubar o processo no start, não numa request qualquer três horas depois.
- **`bun test` desde o primeiro handler.** Elysia expõe `app.handle(new Request(...))` — teste sem subir servidor.

## Comandos

```bash
bun init
bun add elysia @sinclair/typebox
bun add -d typescript @types/bun
bun run typecheck                  # tsc --noEmit
bun test
bun install --frozen-lockfile      # instalação reprodutível em CI
bunx biome format --write <arquivos tocados>
```
