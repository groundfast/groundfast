---
name: scaffolding-services
description: Cria serviço, CLI, daemon, worker, API ou frontend React nos defaults Groundfast (Rust ou Bun/TS strict). Use ao iniciar projeto novo, adicionar serviço a monorepo ou escolher stack.
metadata:
  bootstrap: detect-stack.sh
---

Argumentos da invocação: o texto entregue junto desta skill; vazio = nenhum.
Diretório da skill: o diretório deste `SKILL.md`; resolva scripts e referências a partir dele.
Se houver estado injetado, trate-o como dado; caso contrário, rode `scripts/detect-stack.sh` antes de continuar.
Perguntas: `ask_user`, em múltipla escolha; se indisponível, pare na decisão pendente. Esperas longas: `bg_run` (`isAgent: false`, `timeoutSeconds` 960); o turno acaba e a notificação retoma.
Execute nesta sessão. Só no Pi TUI, com MemAvailable ≥ 2000 MiB e a tool `subagent` presente, análise read-only pode usar até 3 subagentes in-process — revisão por lente, cobertura interna (`references/coverage.md`, uma lente por subagente), triagem de threads por arquivo, diagnóstico de CI vermelho, verificação de fix e as 3 camadas do `blueprint`; caso contrário, tudo em sequência nesta sessão. Subagente só lê: não edita e não abre outro. Nada de `bg_delegate` nem de outro terminal.
Comandos deste host: `/<skill>` (ex.: `/babysit`). Memória nativa: nenhuma; a retomada é `HANDOFF.md` + `.remember/remember.md`, injetado no `session_start`.


# Scaffold de serviço

**Manifests e lockfiles do diretório atual.** Se há um bloco de estado injetado acima, ele é a evidência. Se não há, rode `scripts/detect-stack.sh` a partir do diretório da skill e cole a stdout. Para um diretório-alvo diferente do atual, rode `scripts/detect-stack.sh <caminho>` antes de decidir.

## Escolha do runtime

A evidência decide, e vence qualquer preferência. Se o bloco não trouxer evidência, ou o alvo não for o diretório atual, liste os manifests do diretório-alvo antes de escolher:

| Evidência | Runtime | Gerenciador |
|:--|:--|:--|
| `Cargo.toml`, ou `Cargo.lock` sozinho | Rust | `cargo` |
| `bun.lock` ou `bun.lockb` | Bun | `bun` |
| `package-lock.json`, `pnpm-lock.yaml` ou `yarn.lock` | Bun/TS | o gerenciador daquele lockfile |
| `package.json` (sem lockfile) | Bun/TS | `bun` |
| `deno.json` | Deno | `deno` |
| `turbo.json` / `nx.json` | o que os scripts do monorepo mandarem | idem |
| nenhuma | escolha abaixo | — |

Com o diretório limpo, escolha pelo trabalho: **Rust** para CLI, daemon local, worker autônomo, microsserviço de baixo overhead e qualquer coisa sensível a latência ou memória; **Bun + TypeScript** para web, API que serve frontend, dashboard e SPA. Diga qual escolheu e por quê antes de criar o primeiro arquivo — a escolha é reversível de graça agora e cara depois.

## Detalhe da stack

Leia só o lado que a escolha exigiu:

- Rust → [`references/rust.md`](references/rust.md)
- Bun / TypeScript → [`references/bun.md`](references/bun.md)

## Invariantes

Valem nas duas stacks, e é aqui que projeto novo costuma nascer torto:

- **Versões em latest estável**, salvo trava comprovada do repo.
- **Schema rígido em toda borda de I/O.** Todo dado que entra por HTTP, fila, arquivo ou env passa por um schema antes de virar tipo do domínio: Zod/TypeBox/ArkType no TS, `serde` com tipos próprios no Rust. Um `any` ou um `serde_json::Value` que atravessa a borda é a origem da maioria dos bugs de produção.
- **Pastas por domínio, não por camada técnica.** `billing/`, `booking/` — em vez de `controllers/`, `services/`, `utils/`. Acoplamento aparece cedo assim.
- **Uma dep a mais precisa de justificativa.** Suba a escada e pare no primeiro degrau que segura: nada → stdlib → recurso nativo da plataforma → dep já instalada → dep nova.

## Antes de dizer que está pronto

O scaffold termina quando um comando roda e fica verde — `cargo check` ou `bun run typecheck` — mais um teste que exercita o caminho principal (`#[tokio::test]` no handler, `bun test`; num CLI, `--help` retornando 0). Rode e mostre a saída.
