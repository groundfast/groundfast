# Rust — defaults opinativos do Groundfast

## Crates por papel

| Papel | Crate | Nota |
|:--|:--|:--|
| Runtime async | `tokio` | features `["full"]` no bin; no lib, só o que usar |
| HTTP server | `axum` | roteador em cima de `tower`; middleware é `tower::Layer` |
| HTTP client | `reqwest` | `rustls-tls`, sem OpenSSL do sistema |
| CLI | `clap` | feature `derive`; subcomando é enum |
| DB | `sqlx` | queries checadas em compile time com `query!`; migrations em `migrations/` |
| Serialização | `serde` | `derive`; `serde_json` só onde JSON é o formato de fio |
| Log/trace | `tracing` + `tracing-subscriber` | `EnvFilter` lendo `RUST_LOG` |
| Erro (app) | `anyhow` | no binário, onde o erro só sobe pro usuário |
| Erro (lib) | `thiserror` | em lib, onde quem chama precisa casar no erro |

## Layout

```
service/
├── Cargo.toml
├── migrations/
└── src/
    ├── main.rs          # composition root: config, tracing, router, listener
    ├── config.rs        # struct de config carregada do ambiente, validada uma vez
    ├── error.rs         # tipo de erro do app + IntoResponse
    └── <dominio>/       # billing/, booking/ — um módulo por domínio
        ├── mod.rs
        ├── routes.rs    # handlers axum, finos
        ├── model.rs     # tipos do domínio
        └── repo.rs      # acesso a dados
```

## Regras que economizam retrabalho

- **`main.rs` é composition root, não lugar de lógica.** Carrega config, liga tracing, monta o router, escuta. Lógica vive no módulo de domínio.
- **Config carrega e valida uma vez**, no start, num struct. Um `env::var` espalhado pelo código transforma erro de configuração em erro de runtime aleatório, horas depois do deploy.
- **Erro do app implementa `IntoResponse`.** Handler que devolve `Result<T, AppError>` mantém o mapeamento status/corpo num lugar só.
- **`#[tokio::test]` desde o primeiro handler.** `axum` testa sem subir socket: chame o `Router` com `tower::ServiceExt::oneshot`.
- **`sqlx::query!` em vez de string solta.** Erro de SQL vira erro de compilação. Requer `DATABASE_URL` no ambiente de build ou `cargo sqlx prepare` commitado.

## Comandos

```bash
cargo new --bin <nome>
cargo add tokio --features full
cargo add axum serde --features serde/derive
cargo check          # o loop rápido
cargo test
cargo fmt            # rode apenas nos arquivos tocados
cargo clippy -- -D warnings
```
