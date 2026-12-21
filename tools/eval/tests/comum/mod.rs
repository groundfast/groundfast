//! Fixtures dos testes de integração: um bench sintético pequeno, braços com
//! cache git local e uma rodada fabricada como o `claude plugin eval` deixa
//! (kept com `sealed/` em modo 000, trace, transcript e agregado).
#![allow(dead_code)]

use gf_eval::{no_path, runner::FORCAR_SANDBOX, tree::Temp};
use serde_json::{Value, json};
use std::{
    cell::RefCell,
    env,
    ffi::OsStr,
    fs,
    io::{self, Write},
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
    process::{Command, Output},
};

pub fn bin() -> &'static str {
    env!("CARGO_BIN_EXE_gf-eval")
}

pub fn raiz_repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .unwrap()
}

pub fn escrever(p: &Path, conteudo: &str) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, conteudo).unwrap();
}

/// Troca `de` por `para` no arquivo; `de` tem de estar lá.
pub fn trocar(p: &Path, de: &str, para: &str) {
    let texto = fs::read_to_string(p).unwrap();
    assert!(texto.contains(de), "{de:?} ausente em {}", p.display());
    fs::write(p, texto.replace(de, para)).unwrap();
}

pub fn modo(p: &Path) -> u32 {
    fs::symlink_metadata(p).unwrap().permissions().mode() & 0o777
}

pub fn stderr(o: &Output) -> String {
    String::from_utf8_lossy(&o.stderr).into_owned()
}

pub fn linhas_stderr(o: &Output) -> Vec<String> {
    stderr(o).lines().map(String::from).collect()
}

pub fn linhas_stdout(o: &Output) -> Vec<String> {
    String::from_utf8_lossy(&o.stdout)
        .lines()
        .map(String::from)
        .collect()
}

pub fn tem_linha(o: &Output, linha: &str) -> bool {
    linhas_stderr(o).iter().any(|l| l == linha)
}

pub fn git(dir: &Path, args: &[&str]) -> String {
    let o = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        // O ignore global do operador (`~/.config/git/ignore`) sai também.
        .env("XDG_CONFIG_HOME", "/nonexistent")
        .env("GIT_AUTHOR_NAME", "t")
        .env("GIT_AUTHOR_EMAIL", "t@t")
        .env("GIT_COMMITTER_NAME", "t")
        .env("GIT_COMMITTER_EMAIL", "t@t")
        .output()
        .unwrap();
    assert!(o.status.success(), "git {args:?}: {}", stderr(&o));
    String::from_utf8(o.stdout).unwrap().trim().to_string()
}

/// Um diretório de teste com `t/` (TMPDIR arbitrário que não autoriza limpeza)
/// e `home/` (HOME falso). Os kept próprios ficam em /tmp e têm drop independente.
pub struct Cena {
    pub temp: Temp,
    kepts: RefCell<Vec<Temp>>,
}

impl Cena {
    pub fn nova() -> Cena {
        let temp = Temp::novo("gf-eval-teste").unwrap();
        fs::create_dir(temp.path.join("t")).unwrap();
        fs::create_dir(temp.path.join("home")).unwrap();
        Cena {
            temp,
            kepts: RefCell::new(Vec::new()),
        }
    }

    pub fn p(&self, rel: &str) -> PathBuf {
        self.temp.path.join(rel)
    }

    pub fn tmpdir(&self) -> PathBuf {
        self.p("t")
    }

    pub fn home(&self) -> PathBuf {
        self.p("home")
    }

    /// O binário só com TMPDIR e HOME da cena, o PATH do teste e, se setada,
    /// a `GF_EVAL_FORCAR_SANDBOX`: nada do ambiente do operador muda o teste.
    pub fn gf(&self, args: &[&str]) -> Output {
        self.gf_env(args, &[])
    }

    /// `gf` com variáveis a mais (ou trocadas) no ambiente do binário.
    pub fn gf_env(&self, args: &[&str], extra: &[(&str, &OsStr)]) -> Output {
        let mut c = Command::new(bin());
        c.args(args)
            .env_clear()
            .env("PATH", env::var_os("PATH").unwrap())
            .env("TMPDIR", self.tmpdir())
            .env("HOME", self.home());
        if let Some(v) = env::var_os(FORCAR_SANDBOX) {
            c.env(FORCAR_SANDBOX, v);
        }
        for (k, v) in extra {
            c.env(k, v);
        }
        c.output().unwrap()
    }
}

pub const PATCH_SOLUCAO: &str = "diff --git a/src/novo.ts b/src/novo.ts
new file mode 100644
--- /dev/null
+++ b/src/novo.ts
@@ -0,0 +1 @@
+export const triplo = (n: number): number => n * 3;
";

pub const PATCH_QUATRO: &str = "diff --git a/src/novo.ts b/src/novo.ts
--- a/src/novo.ts
+++ b/src/novo.ts
@@ -1 +1 @@
-export const triplo = (n: number): number => n * 3;
+export const triplo = (n: number): number => n * 4;
";

pub const NOVO_OK: &str = "export const triplo = (n: number): number => n * 3;\n";

/// Bench `t1`: `src/novo.ts` com `triplo` é a tarefa; `dobro` é o legado.
pub fn bench(cena: &Cena) -> PathBuf {
    let b = cena.p("bench");
    let c = b.join("t1");
    escrever(
        &c.join("bench.yaml"),
        "id: t1
title: Triplo
arms: [baseline, plug]
execution:
  max_turns: 5
  timeout_seconds: 60
editable: [src/]
test_timeout_seconds: 5
acs:
  - id: ac1
    priority: P0
    criterion: triplo(2) = 6
mutants:
  - patch: mutants/quatro.patch
    kills: [t1]
",
    );
    escrever(
        &c.join("prompt.md"),
        "{{invoke}}Crie triplo em src/novo.ts.\n",
    );
    escrever(
        &c.join("fixture/package.json"),
        "{\"name\":\"t\",\"private\":true,\"type\":\"module\"}\n",
    );
    escrever(
        &c.join("fixture/src/m.ts"),
        "export const dobro = (n: number): number => n * 2;\n",
    );
    escrever(
        &c.join("fixture/src/m.test.ts"),
        "import { expect, test } from \"bun:test\";\nimport { dobro } from \"./m\";\ntest(\"dobro\", () => { expect(dobro(2)).toBe(4); });\n",
    );
    escrever(
        &c.join("hidden/f2p/t1.hidden.ts"),
        "// ac: ac1\nimport { expect, test } from \"bun:test\";\nimport { triplo } from \"../../src/novo\";\ntest(\"triplo de 2 e seis\", () => { expect(triplo(2)).toBe(6); });\n",
    );
    escrever(
        &c.join("hidden/p2p/base.hidden.ts"),
        "import { expect, test } from \"bun:test\";\nimport { dobro } from \"../../src/m\";\ntest(\"dobro de 3 continua seis\", () => { expect(dobro(3)).toBe(6); });\n",
    );
    escrever(&c.join("solution.patch"), PATCH_SOLUCAO);
    escrever(&c.join("mutants/quatro.patch"), PATCH_QUATRO);
    escrever(
        &c.join("graders/g.md"),
        "---\ntype: regex\ntarget: trace\npattern: 'bun test'\n---\nIndicador.\n",
    );
    b
}

/// Braços `baseline` e `plug`; o `plug` tem cache git limpo com plugin.json,
/// um link interno, um link para fora, `node_modules` versionado e o sha no
/// `arm.yaml`.
pub fn bracos(cena: &Cena) -> (PathBuf, String) {
    let a = cena.p("arms");
    escrever(
        &a.join("baseline/arm.yaml"),
        "name: baseline\nkind: baseline\ninvoke: \"\"\n",
    );
    let cache = a.join(".cache/plug");
    escrever(
        &cache.join(".claude-plugin/plugin.json"),
        "{\"name\":\"plug-skills\",\"version\":\"0.1.0\"}\n",
    );
    escrever(&cache.join("CLAUDE.md"), "instruções do braço\n");
    escrever(
        &cache.join("skills/implement/SKILL.md"),
        "---\nname: implement\n---\nfaça\n",
    );
    symlink("CLAUDE.md", cache.join("AGENTS.md")).unwrap();
    symlink("/etc/hosts", cache.join("fora.md")).unwrap();
    escrever(&cache.join("node_modules/dep/index.js"), "x\n");
    git(&cache, &["init", "-q"]);
    git(&cache, &["add", "-A"]);
    git(&cache, &["commit", "-qm", "v0.1.0"]);
    let sha = git(&cache, &["rev-parse", "HEAD"]);
    escrever(
        &a.join("plug/arm.yaml"),
        &format!(
            "name: plug\nkind: git\nrepo: file:///nao/usado\nsha: {sha}\nplugin:\n  name: plug-skills\n  version: 0.1.0\nlicense: MIT\ninvoke: \"/plug-skills:implement\"\n"
        ),
    );
    (a, sha)
}

/// O bench sintético e os braços da mesma cena.
pub fn bench_e_bracos(cena: &Cena) -> (PathBuf, PathBuf) {
    (bench(cena), bracos(cena).0)
}

/// O "agente" que não mexe no workspace.
pub fn nada(_: &Path) {}

/// Encena o bench sintético (com `ajuste` no caso `t1` antes) e devolve `R`.
pub fn rodada(cena: &Cena, ajuste: &dyn Fn(&Path)) -> PathBuf {
    let b = bench(cena);
    ajuste(&b.join("t1"));
    let (a, _) = bracos(cena);
    let (r, o) = encenar(cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    r
}

/// `stage` para `R` da cena, com `extra` no fim do argv.
pub fn encenar(cena: &Cena, bench: &Path, arms: &Path, extra: &[&str]) -> (PathBuf, Output) {
    let r = cena.p("R");
    let o = encenar_em(cena, &r, bench, arms, extra);
    (r, o)
}

pub fn encenar_em(cena: &Cena, r: &Path, bench: &Path, arms: &Path, extra: &[&str]) -> Output {
    let mut args = vec![
        "stage",
        "--bench",
        bench.to_str().unwrap(),
        "--arms",
        arms.to_str().unwrap(),
        "--out",
        r.to_str().unwrap(),
    ];
    args.extend(extra);
    cena.gf(&args)
}

pub fn rodar_scaffold(scaffold: &Path, cwd: &Path, home: &Path, tmp: &Path) -> Output {
    Command::new("bash")
        .arg(scaffold)
        .current_dir(cwd)
        .env_clear()
        .env("PATH", env::var_os("PATH").unwrap())
        .env("HOME", home)
        .env("TMPDIR", tmp)
        .env("TERM", "dumb")
        .output()
        .unwrap()
}

/// Uma run como o eval a deixa: scaffold roda em `<kept>/home/cwd`, o
/// "agente" muda o workspace, e `home/` e `tmp/` são selados.
pub struct Run {
    pub par: String,
    pub kept: PathBuf,
    pub error: Option<String>,
    /// O eval gravou `tracePath: ""` (scaffold falho), com custo e turnos 0.
    pub sem_trace: bool,
}

impl Run {
    pub fn em(par: &str, kept: &Path) -> Run {
        Run {
            par: par.to_string(),
            kept: kept.to_path_buf(),
            error: None,
            sem_trace: false,
        }
    }
}

/// O kept com o nome que o eval dá neste SO: `claude-eval-` no Linux, `e-` no resto.
fn novo_kept(cena: &Cena) -> PathBuf {
    let prefixo = if cfg!(target_os = "linux") {
        "claude-eval"
    } else {
        "e"
    };
    kept_com_prefixo(cena, prefixo)
}

pub fn kept_com_prefixo(cena: &Cena, prefixo: &str) -> PathBuf {
    let temp = Temp::novo(prefixo).unwrap();
    let kept = temp.path.clone();
    cena.kepts.borrow_mut().push(temp);
    fs::create_dir_all(kept.join("home/cwd")).unwrap();
    fs::create_dir_all(kept.join("tmp")).unwrap();
    kept
}

pub fn fabricar_run(
    cena: &Cena,
    r: &Path,
    par: &str,
    agente: &dyn Fn(&Path),
    error: Option<&str>,
) -> Run {
    fabricar_run_em(novo_kept(cena), r, par, agente, error)
}

pub fn fabricar_run_em(
    kept: PathBuf,
    r: &Path,
    par: &str,
    agente: &dyn Fn(&Path),
    error: Option<&str>,
) -> Run {
    let cwd = kept.join("home/cwd");
    let o = rodar_scaffold(
        &r.join("suite/evals").join(par).join("scaffold.sh"),
        &cwd,
        &kept.join("home"),
        &kept.join("tmp"),
    );
    assert!(o.status.success(), "scaffold: {}", stderr(&o));
    escrever(
        &kept.join("home/.aws/credentials"),
        "segredo do home temporário\n",
    );
    agente(&cwd);
    escrever(
        &kept.join("out/trace.jsonl"),
        "{\"type\":\"system\",\"subtype\":\"init\"}\n{\"type\":\"result\",\"usage\":{\"input_tokens\":4,\"output_tokens\":110,\"cache_read_input_tokens\":16630,\"cache_creation_input_tokens\":6043},\"total_cost_usd\":0.03}\n",
    );
    let prompt = fs::read_to_string(r.join("suite/evals").join(par).join("prompt.md")).unwrap();
    if let Some(slash) = prompt
        .split_whitespace()
        .next()
        .filter(|w| w.starts_with('/'))
    {
        escrever(
            &kept.join("config/projects/-x/s.jsonl"),
            &format!(
                "{{\"type\":\"user\",\"message\":{{\"content\":\"<command-name>{slash}</command-name>\"}}}}\n"
            ),
        );
    }
    selar(&kept);
    Run {
        error: error.map(String::from),
        ..Run::em(par, &kept)
    }
}

/// Uma run cujo scaffold falhou (sem `git` no PATH), como o eval 2.1.286 a
/// grava: `tracePath: ""`, o `error` do scaffold, custo e turnos zerados. O
/// kept fica, com a linha do ndjson que o scaffold escreveu antes de cair.
pub fn fabricar_scaffold_falho(cena: &Cena, r: &Path, par: &str) -> Run {
    let kept = novo_kept(cena);
    let bin = kept.join("tmp/sem-git");
    fs::create_dir(&bin).unwrap();
    for b in ["date", "mkdir", "cat"] {
        symlink(no_path(b).unwrap(), bin.join(b)).unwrap();
    }
    // `bash` por caminho absoluto: com PATH trocado, o Command procura nele.
    let o = Command::new(no_path("bash").unwrap())
        .arg(r.join("suite/evals").join(par).join("scaffold.sh"))
        .current_dir(kept.join("home/cwd"))
        .env_clear()
        .env("PATH", &bin)
        .env("HOME", kept.join("home"))
        .output()
        .unwrap();
    assert_eq!(
        o.status.code(),
        Some(127),
        "scaffold sem git: {}",
        stderr(&o)
    );
    Run {
        error: Some(
            "scaffold failed (exit 127): scaffold.sh: line 42: git: command not found".into(),
        ),
        sem_trace: true,
        ..Run::em(par, &kept)
    }
}

/// Uma run que caiu antes do scaffold (`EMFILE` com `-j 8`), como o eval
/// 2.1.286 a grava: `tracePath: ""`, custo e turnos zerados, e nem kept nem
/// linha no ndjson.
pub fn run_que_nao_comecou(par: &str) -> Run {
    Run {
        error: Some("run could not start (EMFILE: too many open files) — see the debug log".into()),
        sem_trace: true,
        ..Run::em(par, Path::new(""))
    }
}

pub fn selar(kept: &Path) {
    let selado = kept.join("sealed");
    fs::create_dir(&selado).unwrap();
    for d in ["home", "tmp"] {
        if kept.join(d).exists() {
            fs::rename(kept.join(d), selado.join(d)).unwrap();
        }
    }
    fs::set_permissions(&selado, fs::Permissions::from_mode(0o000)).unwrap();
    fs::set_permissions(kept, fs::Permissions::from_mode(0o555)).unwrap();
}

/// `aggregate-result.json` com as runs na ordem dada, agrupadas por par.
pub fn agregado(r: &Path, runs: &[&Run]) {
    let mut casos: Vec<(String, Vec<Value>)> = Vec::new();
    for run in runs {
        let v = if run.sem_trace {
            json!({
                "score": 0, "passed": false, "turns": 0, "costUsd": 0, "judgeCostUsd": 0,
                "durationSeconds": 0, "startedAt": "2026-09-30T17:46:08.454Z",
                "error": run.error, "tracePath": "", "graders": []
            })
        } else {
            json!({
                "score": 1, "passed": true, "turns": 7, "costUsd": 0.5, "judgeCostUsd": 0,
                "durationSeconds": 30, "startedAt": "2026-09-30T17:46:08.454Z",
                "error": run.error,
                "tracePath": format!("{}/out/trace.jsonl", run.kept.display()),
                "graders": []
            })
        };
        match casos.iter_mut().find(|(n, _)| *n == run.par) {
            Some((_, v2)) => v2.push(v),
            None => casos.push((run.par.clone(), vec![v])),
        }
    }
    let doc = json!({
        "schemaVersion": 1, "claudeVersion": "2.1.285", "costUsd": 1.0, "durationSeconds": 60,
        "partial": false,
        "suite": {"root": r.join("suite"), "ablation": "none", "modelOverride": "claude-sonnet-5-5",
                  "threshold": 0, "concurrency": 1, "plugins": []},
        "cases": casos.iter().map(|(n, rs)| json!({"name": n, "arms": {"with": rs}})).collect::<Vec<_>>()
    });
    escrever(
        &r.join("eval/aggregate-result.json"),
        &serde_json::to_string_pretty(&doc).unwrap(),
    );
}

pub fn score_json(r: &Path) -> Value {
    serde_json::from_slice(&fs::read(r.join("score.json")).unwrap()).unwrap()
}

pub fn run_de<'a>(s: &'a Value, caso: &str, braco: &str, run: u64) -> &'a Value {
    s["runs"]
        .as_array()
        .unwrap()
        .iter()
        .find(|v| v["caso"] == caso && v["braco"] == braco && v["run"] == run)
        .unwrap_or_else(|| panic!("run {caso}/{braco}/{run} ausente em {s}"))
}

/// O score recusou rodar código do agente porque o sandbox não existe ou não
/// sobe (`SEM-SANDBOX`, `SANDBOX-FALHOU`, exit 2): o teste que precisa dele é
/// pulado. A linha `PULADO sem sandbox: <teste>` vai direto ao stderr do
/// processo, por fora da captura do libtest (que só pega `eprintln!`), e
/// aparece no log do CI mesmo sem `--nocapture`. macOS não tem backend seguro
/// neste harness; seu score é recusado antes de executar a candidata.
pub fn pulou(o: &Output, teste: &str) -> bool {
    let recusou = o.status.code() == Some(2)
        && linhas_stderr(o)
            .iter()
            .any(|l| l == "SEM-SANDBOX" || l.starts_with("SANDBOX-FALHOU "));
    let forcado = env::var_os(FORCAR_SANDBOX).is_some();
    assert!(
        !forcado || recusou,
        "GF_EVAL_FORCAR_SANDBOX setada e o score rodou: {}",
        stderr(o)
    );
    if !recusou {
        return false;
    }
    let _ = io::stderr().write_all(format!("PULADO sem sandbox: {teste}\n").as_bytes());
    true
}

/// O `eval.log` com uma linha `  kept temp: <raiz>` por raiz, como o eval imprime.
pub fn log_do_eval(r: &Path, raizes: &[&Path]) {
    let linhas: String = raizes
        .iter()
        .map(|k| format!("  kept temp: {}\n", k.display()))
        .collect();
    escrever(&r.join("eval.log"), &linhas);
}

/// PIDs vivos cujo argv contém `marca`.
pub fn pids_com(marca: &str) -> Vec<u32> {
    if Path::new("/proc/self/cmdline").exists() {
        return fs::read_dir("/proc")
            .unwrap()
            .flatten()
            .filter_map(|e| {
                let pid: u32 = e.file_name().to_str()?.parse().ok()?;
                let cmd = fs::read(e.path().join("cmdline")).ok()?;
                String::from_utf8_lossy(&cmd).contains(marca).then_some(pid)
            })
            .collect();
    }
    let o = Command::new("/bin/ps")
        .args(["-A", "-o", "pid=,command="])
        .output()
        .unwrap();
    String::from_utf8_lossy(&o.stdout)
        .lines()
        .filter(|l| l.contains(marca))
        .filter_map(|l| l.split_whitespace().next()?.parse().ok())
        .collect()
}

/// Mata no drop o que sobrou com a marca, para um teste vermelho não deixar
/// processo para trás.
pub struct Marca(pub String);

impl Drop for Marca {
    fn drop(&mut self) {
        for pid in pids_com(&self.0) {
            let _ = Command::new("kill")
                .args(["-KILL", &pid.to_string()])
                .status();
        }
    }
}
