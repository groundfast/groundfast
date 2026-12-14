use clap::{Parser, Subcommand};
use gf_eval::{
    Exit, OK, QUEBRADO, Saida, arms, bench, limpar, recusa,
    runner::{Isolamento, Runner},
    score, stage, verify,
};
use std::{
    path::{Path, PathBuf},
    process::ExitCode,
};

#[derive(Parser)]
#[command(
    name = "gf-eval",
    about = "Bench comparativo de skills sobre o claude plugin eval. Este binário nunca chama rede nem claude: a corrida é o run.sh."
)]
struct Cli {
    #[command(subcommand)]
    command: Comando,
}

#[derive(Subcommand)]
enum Comando {
    /// Confere cada tarefa do bench antes de gastar dinheiro: F2P vermelho e P2P
    /// verde na base, tudo verde com a solução, cada mutante derrubando os seus
    /// `kills`. Exit 0 ok · 1 bench quebrado · 2 uso · 3 pulado sem bun.
    VerifyBench {
        #[arg(long)]
        bench: PathBuf,
        #[arg(long = "case")]
        casos: Vec<String>,
    },
    /// Gera a suíte do eval em R (que precisa ser novo).
    Stage {
        #[arg(long)]
        bench: PathBuf,
        #[arg(long)]
        arms: PathBuf,
        #[arg(long)]
        out: PathBuf,
        #[arg(long = "case")]
        casos: Vec<String>,
        #[arg(long = "arm")]
        bracos: Vec<String>,
    },
    /// Pontua uma rodada pelos testes ocultos, sob o sandbox do SO.
    Score {
        #[arg(long)]
        run: PathBuf,
        /// O eval saiu parcial (exit 2): par sem run vira nota.
        #[arg(long)]
        eval_parcial: bool,
    },
    /// Apaga os kept da rodada que o join confirma. `--manter` só lista.
    /// Exit 0 limpo · 1 com join quebrado, raiz recusada, não corroborada ou
    /// que não saiu.
    Limpar {
        #[arg(long)]
        run: PathBuf,
        #[arg(long)]
        manter: bool,
    },
    /// TSV `nome<TAB>kind<TAB>repo<TAB>sha`, para o bash não ler YAML.
    Arms {
        #[arg(long)]
        arms: PathBuf,
    },
}

fn main() -> ExitCode {
    let codigo = executar(Cli::parse().command).unwrap_or_else(|Saida(c)| c);
    ExitCode::from(u8::try_from(codigo).unwrap_or(1))
}

/// Carrega os casos pedidos. `Err` já imprimiu o token.
fn casos(bench_dir: &Path, filtro: &[String]) -> Result<Vec<bench::Caso>, Saida> {
    let carregados: Vec<Option<bench::Caso>> = bench::listar(bench_dir, filtro)?
        .iter()
        .map(|d| bench::carregar_ou_anunciar(d))
        .collect();
    carregados
        .into_iter()
        .collect::<Option<Vec<_>>>()
        .ok_or(Saida(QUEBRADO))
}

fn executar(comando: Comando) -> Result<Exit, Saida> {
    match comando {
        Comando::VerifyBench {
            bench,
            casos: filtro,
        } => {
            let bun = gf_eval::bun()?;
            let casos = casos(&bench, &filtro)?;
            let runner = Runner::novo(bun, Isolamento::Nenhum, Vec::new())?;
            let codigo = verify::verificar(&runner, &casos)?;
            if codigo == OK {
                println!("verify-bench: {} caso(s) ok", casos.len());
            }
            Ok(codigo)
        }
        Comando::Stage {
            bench,
            arms,
            out,
            casos: filtro,
            bracos,
        } => stage::encenar(&casos(&bench, &filtro)?, &arms, &bracos, &out),
        Comando::Score { run, eval_parcial } => score::pontuar(&run, eval_parcial),
        Comando::Limpar { run, manter } => limpar::limpar(&run, manter),
        Comando::Arms { arms: arms_dir } => {
            let todos = arms::todos(&arms_dir)
                .map_err(|e| recusa(QUEBRADO, &["BRACO-INVALIDO", &format!("{e:#}")]))?;
            print!("{}", arms::tsv(&todos));
            Ok(OK)
        }
    }
}
