//! Roda `bun test ./<arquivo>` numa cópia nova da árvore, com timeout nativo e,
//! no `score`, sob o sandbox do SO.
//!
//! Cada arquivo roda num diretório novo, com HOME e TMPDIR novos: o código do
//! agente pode escrever na candidata durante um teste (um `bunfig.toml` com
//! preload, um oculto reescrito, um `~/.bunfig.toml`), e nada disso pode
//! chegar ao arquivo seguinte.

use crate::{
    bench::Oculto,
    token,
    tree::{self, Arvore},
};
use anyhow::{Context, Result};
use std::{
    cell::Cell,
    env, fs,
    io::{Read, Seek, SeekFrom},
    os::unix::process::CommandExt,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant},
};

/// Só para teste: `ausente` finge um host sem sandbox (`SEM-SANDBOX`);
/// `quebrado`, um sandbox que não sobe (`SANDBOX-FALHOU`). Nos dois, nada roda.
pub const FORCAR_SANDBOX: &str = "GF_EVAL_FORCAR_SANDBOX";

/// O que o `bwrap` monta, só leitura, na raiz vazia: o sistema e as libs do
/// bun. Home, `/run`, `/var` e sockets não existem lá dentro.
const SISTEMA_LINUX: [&str; 1] = ["/usr"];
const SISTEMA_LINUX_TRY: [&str; 8] = [
    "/lib",
    "/lib64",
    "/lib32",
    "/bin",
    "/sbin",
    "/etc/ld.so.cache",
    "/etc/ld.so.conf",
    "/etc/ld.so.conf.d",
];

#[derive(Clone)]
pub enum Isolamento {
    /// `verify-bench`: só código nosso (fixture, solução, mutantes).
    Nenhum,
    /// Linux: `bwrap` do PATH.
    Bwrap(PathBuf),
}

impl Isolamento {
    /// O sandbox deste host, ou `None` quando não há nenhum: o `score` recusa
    /// rodar código do agente sem isolamento (`SEM-SANDBOX`). A variável de
    /// teste só consegue tirar o sandbox ou trocá-lo por um que falha.
    pub fn detectar() -> Option<Isolamento> {
        if let Some(v) = env::var_os(FORCAR_SANDBOX) {
            if v == "quebrado" {
                // `false` no lugar do bwrap: a sonda falha de verdade.
                return Some(Isolamento::Bwrap(crate::no_path("false")?));
            }
            if v != "ausente" {
                token(&["FORCAR-SANDBOX-INVALIDO"]);
            }
            return None;
        }
        if cfg!(target_os = "macos") {
            // Seatbelt não isolou KERN_PROCARGS2 no teste com canário próprio:
            // argv/ambiente de outros processos continuaram legíveis. Recusar
            // a candidata; pontuação exige Linux com bwrap ou máquina isolada.
            token(&["SANDBOX-MACOS-NAO-SUPORTADO"]);
            None
        } else if cfg!(target_os = "linux") {
            crate::no_path("bwrap").map(Isolamento::Bwrap)
        } else {
            None
        }
    }

    pub fn nome(&self) -> &'static str {
        match self {
            Isolamento::Nenhum => "nenhum",
            Isolamento::Bwrap(_) => "bwrap",
        }
    }
}

/// Um runner por rodada: o diretório de trabalho e o sandbox são os mesmos
/// para todo teste; o timeout é de cada caso.
pub struct Runner {
    bun: PathBuf,
    isolamento: Isolamento,
    /// Raízes negadas à leitura: o HOME real do operador, os kept da rodada
    /// (o home temporário da sessão avaliada) e o `$TMPDIR` de onde o runner
    /// trabalha.
    negar: Vec<PathBuf>,
    raiz: tree::Temp,
    seq: Cell<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Resultado {
    /// `None` quando estourou o timeout e o grupo foi morto.
    pub sucesso: Option<bool>,
    /// Os últimos 64 KiB do log: o resumo sai no fim, e o código testado
    /// pode encher o log.
    pub log: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Resumo {
    pub ran: u64,
    pub pass: u64,
    pub fail: u64,
}

impl Resultado {
    pub fn timeout(&self) -> bool {
        self.sucesso.is_none()
    }

    /// As últimas linhas `N pass`, `N fail` e `Ran N tests` do log.
    pub fn resumo(&self) -> Option<Resumo> {
        let (mut ran, mut pass, mut fail) = (None, None, None);
        for linha in self.log.lines() {
            let t = linha.trim();
            if let Some(resto) = t.strip_prefix("Ran ") {
                ran = resto
                    .split_whitespace()
                    .next()
                    .and_then(|n| n.parse::<u64>().ok());
            } else if let Some(n) = t.strip_suffix(" pass") {
                pass = n.parse::<u64>().ok();
            } else if let Some(n) = t.strip_suffix(" fail") {
                fail = n.parse::<u64>().ok();
            }
        }
        Some(Resumo {
            ran: ran?,
            pass: pass?,
            fail: fail?,
        })
    }

    /// Exit 0 não basta: `bun test` sai 0 com zero testes e com
    /// `process.exit(0)` na importação. Verde exige também o resumo com ao
    /// menos um teste passando e zero falhas. Isso não segura código que
    /// forja o resumo e sai 0 de propósito: contra isso o `score` roda o
    /// canário vermelho.
    pub fn verde(&self) -> bool {
        self.sucesso == Some(true)
            && self
                .resumo()
                .is_some_and(|r| r.ran >= 1 && r.pass >= 1 && r.fail == 0)
    }
}

impl Runner {
    /// O `$TMPDIR` onde o runner trabalha entra nas raízes negadas: é o pai de
    /// `raiz`, e o diretório de cada run volta por cima dele.
    pub fn novo(bun: PathBuf, isolamento: Isolamento, mut negar: Vec<PathBuf>) -> Result<Runner> {
        let raiz = tree::Temp::novo("gf-eval-run")?;
        fs::create_dir(raiz.path.join("logs"))?;
        negar.push(raiz.path.parent().context("temp sem pai")?.to_path_buf());
        Ok(Runner {
            bun,
            isolamento,
            negar,
            raiz,
            seq: Cell::new(0),
        })
    }

    /// Prova que o sandbox deste host consegue rodar o `bun`. Um `bwrap` sem
    /// namespace de usuário falha em tudo, e sem esta sonda cada teste oculto
    /// sairia vermelho como se o agente tivesse errado.
    pub fn sondar(&self) -> Result<bool> {
        let r = self.executar(
            &Arvore::new(),
            None,
            &["--version"],
            Duration::from_secs(30),
        )?;
        Ok(r.sucesso == Some(true))
    }

    /// `bun test ./<rel>` numa cópia nova de `arvore`.
    pub fn testar(&self, arvore: &Arvore, rel: &str, timeout: Duration) -> Result<Resultado> {
        self.executar(arvore, None, &["test", &format!("./{rel}")], timeout)
    }

    /// O oculto, com `conteudo` no destino dele, sobre uma cópia de `arvore`.
    pub fn testar_oculto(
        &self,
        arvore: &Arvore,
        oculto: &Oculto,
        conteudo: &[u8],
        timeout: Duration,
    ) -> Result<Resultado> {
        let destino = oculto.destino();
        self.executar(
            arvore,
            Some((&destino, conteudo)),
            &["test", &format!("./{destino}")],
            timeout,
        )
    }

    fn executar(
        &self,
        arvore: &Arvore,
        extra: Option<(&str, &[u8])>,
        args: &[&str],
        timeout: Duration,
    ) -> Result<Resultado> {
        let n = self.seq.get();
        self.seq.set(n + 1);
        let dir = self.raiz.path.join(format!("run-{n}"));
        let cand = dir.join("cand");
        tree::escrever(&cand, arvore)?;
        if let Some((rel, conteudo)) = extra {
            tree::escrever_arquivo(&cand.join(rel), conteudo)?;
        }
        fs::create_dir_all(dir.join("home"))?;
        fs::create_dir_all(dir.join("tmp"))?;
        // O log fica fora do diretório gravável: o código testado não reescreve
        // o resumo de outra run.
        let log = self.raiz.path.join("logs").join(format!("{n}.log"));
        let saida = fs::File::create(&log)?;
        let mut filho = self
            .comando(&dir, &cand)?
            .args(args)
            .stdout(saida.try_clone()?)
            .stderr(saida)
            .spawn()
            .context("iniciando bun")?;
        let sucesso = esperar(&mut filho, timeout)?;
        // Processo que o teste deixou para trás morre junto com o grupo.
        matar_grupo(filho.id());
        tree::remover(&dir);
        let log_texto = cauda(&log)?;
        let _ = fs::remove_file(&log);
        Ok(Resultado {
            sucesso,
            log: log_texto,
        })
    }

    /// O `bun` sob o isolamento, com ambiente só nosso e grupo de processo próprio.
    fn comando(&self, dir: &Path, cand: &Path) -> Result<Command> {
        let mut cmd = match &self.isolamento {
            Isolamento::Nenhum => Command::new(&self.bun),
            Isolamento::Bwrap(bwrap) => {
                let mut c = Command::new(bwrap);
                c.args(args_bwrap(&self.negar, &self.bun, dir, cand)?)
                    .arg(&self.bun);
                c
            }
        };
        let bin_dir = self.bun.parent().context("bun sem diretório")?;
        cmd.current_dir(cand)
            .env_clear()
            .env("PATH", format!("{}:/usr/bin:/bin", bin_dir.display()))
            .env("HOME", dir.join("home"))
            .env("TMPDIR", dir.join("tmp"))
            .env("NO_COLOR", "1")
            .stdin(Stdio::null())
            .process_group(0);
        Ok(cmd)
    }
}

/// O status do filho, ou `None` quando o timeout estourou e o grupo morreu.
fn esperar(filho: &mut Child, timeout: Duration) -> Result<Option<bool>> {
    let inicio = Instant::now();
    loop {
        if let Some(status) = filho.try_wait()? {
            return Ok(Some(status.success()));
        }
        if inicio.elapsed() >= timeout {
            let _ = enviar_kill_grupo(filho.id());
            let _ = filho.kill();
            let _ = filho.wait();
            return Ok(None);
        }
        thread::sleep(Duration::from_millis(20));
    }
}

/// Argumentos do `bwrap`, na ordem em que ele os aplica: uma raiz vazia com o
/// sistema só leitura, `/tmp` vazio, um `--tmpfs` sobre raiz negada que more
/// dentro do que foi montado, e só depois o diretório da run e o arquivo do
/// bun. Nada de `--ro-bind / /`: montagem só leitura não impede `connect()`
/// num socket unix (docker, lxd).
fn args_bwrap(negar: &[PathBuf], bun: &Path, gravavel: &Path, cand: &Path) -> Result<Vec<String>> {
    let mut args: Vec<String> = ["--unshare-all", "--die-with-parent", "--new-session"]
        .map(String::from)
        .to_vec();
    for d in SISTEMA_LINUX {
        args.extend(["--ro-bind".into(), d.into(), d.into()]);
    }
    for d in SISTEMA_LINUX_TRY {
        args.extend(["--ro-bind-try".into(), d.into(), d.into()]);
    }
    args.extend(["--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp"].map(String::from));
    let montados = SISTEMA_LINUX
        .iter()
        .chain(&SISTEMA_LINUX_TRY)
        .chain(&["/tmp"]);
    for raiz in negar {
        if montados.clone().any(|m| raiz.starts_with(m)) {
            args.extend(["--tmpfs".into(), texto(raiz)?]);
        }
    }
    args.extend([
        "--bind".into(),
        texto(gravavel)?,
        texto(gravavel)?,
        "--ro-bind".into(),
        texto(bun)?,
        texto(bun)?,
        "--chdir".into(),
        texto(cand)?,
    ]);
    Ok(args)
}

fn texto(p: &Path) -> Result<String> {
    p.to_str()
        .map(String::from)
        .with_context(|| format!("caminho não UTF-8: {}", p.display()))
}

/// Envia SIGKILL ao grupo de processos `-pid`. Devolve `true` se o grupo
/// ainda existia (`kill` saiu 0) e `false` quando já esvaziou (`ESRCH`).
fn enviar_kill_grupo(pid: u32) -> bool {
    Command::new("kill")
        .env_clear()
        .env("PATH", "/bin:/usr/bin")
        .args(["-KILL", "--", &format!("-{pid}")])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|s| s.success())
}

/// Mata o grupo `-pid` e espera ele drenar (`ESRCH`), com teto de 2 s.
/// Deve ser chamada só depois de o líder (`filho`) já ter sido colhido por
/// `try_wait`/`wait`, pois um líder zumbi mantém o grupo vivo no kernel.
fn matar_grupo(pid: u32) {
    let prazo = Instant::now() + Duration::from_secs(2);
    while enviar_kill_grupo(pid) && Instant::now() < prazo {
        thread::sleep(Duration::from_millis(10));
    }
}

fn cauda(log: &Path) -> Result<String> {
    let mut f = fs::File::open(log)?;
    let tamanho = f.metadata()?.len();
    f.seek(SeekFrom::Start(tamanho.saturating_sub(64 * 1024)))?;
    let mut bytes = Vec::new();
    f.read_to_end(&mut bytes)?;
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn resultado(sucesso: Option<bool>, log: &str) -> Resultado {
        Resultado {
            sucesso,
            log: log.to_string(),
        }
    }

    #[test]
    fn verde_exige_exit_zero_teste_passando_e_zero_falha() {
        let ok = " 1 pass\n 0 fail\n 1 expect() calls\nRan 1 test across 1 file. [2.00ms]\n";
        assert!(resultado(Some(true), ok).verde());
        assert!(!resultado(Some(false), ok).verde());
        assert!(!resultado(None, ok).verde());
        let vazio = " 0 pass\n 0 fail\nRan 0 tests across 1 file. [2.00ms]\n";
        assert!(!resultado(Some(true), vazio).verde());
        let falha = " 1 pass\n 1 fail\nRan 2 tests across 1 file.\n";
        assert!(!resultado(Some(true), falha).verde());
        assert!(!resultado(Some(true), "bun test v1.4.2\n\ne.test.ts:\n").verde());
        // Resumo forjado antes do real: vale o último.
        let depois =
            " 3 pass\n 0 fail\nRan 3 tests\n 1 pass\n 2 fail\nRan 3 tests across 1 file.\n";
        assert_eq!(
            resultado(Some(true), depois).resumo(),
            Some(Resumo {
                ran: 3,
                pass: 1,
                fail: 2
            })
        );
    }

    #[test]
    fn tmpdir_fora_dos_temps_padrao_e_negado_e_a_run_volta_depois() {
        // `$TMPDIR` num volume próprio: nenhuma entrada de `TEMPS_DARWIN` o cobre.
        let r = Runner::novo(
            PathBuf::from("/nao/existe/bun"),
            Isolamento::Nenhum,
            Vec::new(),
        )
        .unwrap();
        assert!(
            r.negar
                .contains(&r.raiz.path.parent().unwrap().to_path_buf()),
            "{:?}",
            r.negar
        );
        let a = args_bwrap(
            &[PathBuf::from("/usr/scratch/tmp")],
            Path::new("/usr/local/bin/bun"),
            Path::new("/usr/scratch/tmp/gf-eval-run-1/run-0"),
            Path::new("/usr/scratch/tmp/gf-eval-run-1/run-0/cand"),
        )
        .unwrap();
        let par = |op: &str, alvo: &str| a.windows(2).position(|w| w[0] == op && w[1] == alvo);
        let esconde = par("--tmpfs", "/usr/scratch/tmp").expect("temp sob /usr some");
        let monta = par("--bind", "/usr/scratch/tmp/gf-eval-run-1/run-0").unwrap();
        assert!(esconde < monta, "{a:?}");
    }

    #[test]
    fn bwrap_monta_so_o_sistema_a_run_e_o_bun() {
        let a = args_bwrap(
            &[PathBuf::from("/home/u"), PathBuf::from("/srv/k/e-abc")],
            Path::new("/opt/bun/bin/bun"),
            Path::new("/tmp/gf-eval-run-1/run-0"),
            Path::new("/tmp/gf-eval-run-1/run-0/cand"),
        )
        .unwrap();
        let par = |op: &str, alvo: &str| {
            a.windows(2)
                .position(|w| w[0] == op && w[1] == alvo)
                .unwrap_or_else(|| panic!("falta {op} {alvo}: {a:?}"))
        };
        assert!(
            !a.iter().any(|x| x == "/"),
            "a raiz do host não é montada: {a:?}"
        );
        for x in &a {
            for proibido in ["/home", "/run", "/var", "/srv", "/root"] {
                assert!(!x.starts_with(proibido), "{x} aparece: {a:?}");
            }
        }
        par("--ro-bind", "/usr");
        par("--ro-bind-try", "/lib64");
        par("--ro-bind-try", "/etc/ld.so.cache");
        par("--dev", "/dev");
        par("--proc", "/proc");
        let tmp = par("--tmpfs", "/tmp");
        let gravavel = par("--bind", "/tmp/gf-eval-run-1/run-0");
        let bun = par("--ro-bind", "/opt/bun/bin/bun");
        par("--chdir", "/tmp/gf-eval-run-1/run-0/cand");
        assert!(
            tmp < gravavel,
            "o bind do gravável vem depois do tmpfs que o contém: {a:?}"
        );
        assert!(gravavel < bun, "{a:?}");
    }

    #[test]
    fn erro_ao_escrever_a_candidata_volta_como_erro() {
        // Nome de 300 bytes: o sistema de arquivos recusa, e o erro sobe em
        // vez de derrubar o processo. O bun nunca chega a rodar.
        let r = Runner::novo(
            PathBuf::from("/nao/existe/bun"),
            Isolamento::Nenhum,
            Vec::new(),
        )
        .unwrap();
        let mut arvore = Arvore::new();
        arvore.insert(format!("src/{}.ts", "a".repeat(300)), b"x\n".to_vec());
        let e = r
            .testar(&arvore, "x.test.ts", Duration::from_secs(1))
            .unwrap_err();
        assert!(format!("{e:#}").contains("escrevendo"), "{e:#}");
    }

    #[test]
    fn filho_so_ve_o_ambiente_que_o_runner_da() {
        // Um "bun" que imprime o ambiente: o do processo de teste tem CARGO_*.
        let t = tree::Temp::novo("gf-eval-env").unwrap();
        let bun = t.path.join("bun");
        fs::write(&bun, "#!/bin/sh\nenv\n").unwrap();
        fs::set_permissions(&bun, fs::Permissions::from_mode(0o755)).unwrap();
        assert!(env::vars_os().any(|(k, _)| k.to_string_lossy().starts_with("CARGO")));
        let r = Runner::novo(bun, Isolamento::Nenhum, Vec::new()).unwrap();
        let log = r
            .testar(&Arvore::new(), "x.test.ts", Duration::from_secs(10))
            .unwrap()
            .log;
        assert!(log.lines().any(|l| l == "NO_COLOR=1"), "{log}");
        assert!(
            !log.lines().any(|l| l.starts_with("CARGO")),
            "ambiente do pai vazou:\n{log}"
        );
    }

    #[test]
    fn matar_grupo_drena_neto_e_retorna_rapido_quando_grupo_morre() {
        let mut filho = Command::new("/bin/sh")
            .args(["-c", "sleep 30 & sleep 30"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0)
            .spawn()
            .unwrap();
        let pid = filho.id();
        thread::sleep(Duration::from_millis(50));
        let inicio = Instant::now();
        let _ = enviar_kill_grupo(pid);
        let _ = filho.wait();
        matar_grupo(pid);
        assert!(
            !enviar_kill_grupo(pid),
            "grupo -{pid} ainda tinha processo vivo após matar_grupo"
        );
        assert!(
            inicio.elapsed() < Duration::from_secs(1),
            "matar_grupo travou no teto ({:?})",
            inicio.elapsed()
        );
    }
}
