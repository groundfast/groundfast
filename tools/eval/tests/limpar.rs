//! `limpar`: só a raiz que o join confirma sai do disco. O resto fica, com o
//! token que diz por quê.

mod comum;

use comum::*;
use serde_json::Value;
use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
    process::{Command, Output},
};

fn limpar(cena: &Cena, r: &Path, extra: &[&str]) -> Output {
    let mut args = vec!["limpar", "--run", r.to_str().unwrap()];
    args.extend(extra);
    cena.gf(&args)
}

fn existe(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok()
}

#[test]
fn tmpdir_nao_autoriza_apagar_kept_fora_da_raiz_do_sistema() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &nada, None);
    let b = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    let fora = cena.home().join("e-naoapague");
    fs::set_permissions(&a.kept, fs::Permissions::from_mode(0o700)).unwrap();
    fs::rename(&a.kept, &fora).unwrap();
    trocar(
        &r.join("workspaces.ndjson"),
        a.kept.to_str().unwrap(),
        fora.to_str().unwrap(),
    );
    let a = Run::em("t1--plug", &fora);
    agregado(&r, &[&a, &b]);
    log_do_eval(&r, &[&fora, &b.kept]);

    let o = cena.gf_env(
        &["limpar", "--run", r.to_str().unwrap()],
        &[("TMPDIR", cena.home().as_os_str())],
    );
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, &format!("TEMP-RECUSADO {}", fora.display())),
        "{}",
        stderr(&o)
    );
    assert!(fora.is_dir());
    assert_eq!(modo(&fora.join("sealed")), 0, "recusa não altera o selado");
}

/// Duas runs de braços diferentes, agregado e `eval.log` citando as duas.
fn duas_runs(cena: &Cena, r: &Path) -> (Run, Run) {
    let a = fabricar_run(cena, r, "t1--plug", &nada, None);
    let b = fabricar_run(cena, r, "t1--baseline", &nada, None);
    agregado(r, &[&a, &b]);
    log_do_eval(r, &[&a.kept, &b.kept]);
    (a, b)
}

#[test]
fn remove_o_kept_ligado_e_o_scaffold_falho_corroborado() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &nada, None);
    let falho = fabricar_scaffold_falho(&cena, &r, "t1--baseline");
    agregado(&r, &[&a, &falho]);
    // Um `tracePath` numa chave que o score não lê não vira candidato.
    let outro = cena.tmpdir().join("e-outro");
    fs::create_dir_all(outro.join("out")).unwrap();
    let ag = r.join("eval/aggregate-result.json");
    let mut doc: Value = serde_json::from_slice(&fs::read(&ag).unwrap()).unwrap();
    doc["cases"][0]["arms"]["without"] =
        serde_json::json!([{ "tracePath": format!("{}/out/trace.jsonl", outro.display()) }]);
    escrever(&ag, &doc.to_string());
    log_do_eval(&r, &[&a.kept, &falho.kept]);

    let o = limpar(&cena, &r, &[]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert_eq!(linhas_stderr(&o), Vec::<String>::new());
    let mut esperado = vec![
        format!("TEMP-REMOVIDO {}", a.kept.display()),
        format!("TEMP-REMOVIDO {}", falho.kept.display()),
    ];
    esperado.sort();
    assert_eq!(linhas_stdout(&o), esperado);
    assert!(!existe(&a.kept), "kept selado sai inteiro");
    assert!(!existe(&falho.kept));
    assert!(outro.is_dir());
}

#[test]
fn raiz_so_no_log_fica() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let (a, b) = duas_runs(&cena, &r);
    let intruso = cena.tmpdir().join("e-intruso");
    fs::create_dir(&intruso).unwrap();
    log_do_eval(&r, &[&a.kept, &b.kept, &intruso]);
    let o = limpar(&cena, &r, &[]);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert_eq!(
        linhas_stderr(&o),
        [format!("TEMP-NAO-CORROBORADO {}", intruso.display())]
    );
    assert!(intruso.is_dir());
    assert!(
        !existe(&a.kept) && !existe(&b.kept),
        "o join fechou: os ligados saem"
    );
}

#[test]
fn join_quebrado_nao_apaga_nada() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let (a, b) = duas_runs(&cena, &r);
    let ndjson = r.join("workspaces.ndjson");
    let mut texto = fs::read_to_string(&ndjson).unwrap();
    texto += "{\"case\":\"t1\",\"arm\":\"plug\",\"ws\":\"/tmp/e-sobra/home/cwd\",\"ts\":\"2026-09-30T00:00:00Z\"}\n";
    escrever(&ndjson, &texto);
    let o = limpar(&cena, &r, &[]);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    let mut mantidos = vec![
        format!("TEMP-MANTIDO {}", a.kept.display()),
        format!("TEMP-MANTIDO {}", b.kept.display()),
    ];
    mantidos.sort();
    let mut esperado = vec![
        "JOIN-SEM-RUN /tmp/e-sobra/home/cwd".to_string(),
        "TEMPS-MANTIDOS".to_string(),
    ];
    esperado.extend(mantidos);
    assert_eq!(linhas_stderr(&o), esperado);
    assert!(linhas_stdout(&o).is_empty());
    assert!(a.kept.is_dir() && b.kept.is_dir());
}

#[test]
fn manter_lista_sem_apagar() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let (a, b) = duas_runs(&cena, &r);
    let o = limpar(&cena, &r, &["--manter"]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let l = linhas_stderr(&o);
    assert_eq!(l[0], "TEMPS-MANTIDOS");
    assert_eq!(l.len(), 3, "{l:?}");
    assert!(l.contains(&format!("TEMP-MANTIDO {}", a.kept.display())));
    assert!(a.kept.is_dir() && b.kept.is_dir());
}

#[test]
fn kept_que_e_link_e_recusado() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let (a, b) = duas_runs(&cena, &r);
    let alvo = cena.p("alvo");
    // Mover diretório para outro pai reescreve o `..` dele: pede escrita nele.
    fs::set_permissions(&a.kept, fs::Permissions::from_mode(0o700)).unwrap();
    fs::rename(&a.kept, &alvo).unwrap();
    symlink(&alvo, &a.kept).unwrap();
    let o = limpar(&cena, &r, &[]);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert_eq!(
        linhas_stderr(&o),
        [format!("TEMP-RECUSADO {}", a.kept.display())]
    );
    assert!(a.kept.is_symlink() && alvo.join("sealed").is_dir());
    assert!(!existe(&b.kept));
}

/// Um diretório 000 no fim de uma cadeia mais funda que o `PATH_MAX` (25 níveis
/// de 200 bytes): o chmod por caminho do `limpar` não chega nele e o
/// `remove_dir_all` não o abre. É a falha de remoção que um teste causa sem
/// chmod em /tmp, o pai compartilhado do kept. O drop o abre de volta, com o
/// teste vermelho ou verde.
struct Fundo(PathBuf);

impl Fundo {
    /// `None` se o 000 não barra o usuário (root): não prova nada ali.
    fn criar(raiz: &Path) -> Option<Fundo> {
        fs::create_dir_all(raiz).unwrap();
        let fundo = Fundo(raiz.to_path_buf());
        let s = fundo.sh(
            "i=0; while [ $i -lt 25 ]; do mkdir \"$N\" && cd \"$N\" || exit 1; i=$((i+1)); done; \
             chmod 000 .; ls . >/dev/null 2>&1 && exit 7; exit 0",
        );
        assert!(
            matches!(s, Some(0 | 7)),
            "criando a cadeia funda: exit {s:?}"
        );
        (s == Some(0)).then_some(fundo)
    }

    /// `None` se o shell não sobe: o drop roda também com o teste vermelho, e
    /// panic ali aborta o processo. `bash`, não `sh`: o `cd` do dash monta o
    /// caminho absoluto e falha além do `PATH_MAX`; o do bash refaz relativo.
    fn sh(&self, script: &str) -> Option<i32> {
        Command::new("bash")
            .args(["-c", script])
            .env("N", "x".repeat(200))
            .current_dir(&self.0)
            .status()
            .ok()?
            .code()
    }
}

impl Drop for Fundo {
    fn drop(&mut self) {
        let _ = self.sh("while [ -d \"$N\" ] && cd \"$N\" 2>/dev/null; do :; done; chmod 700 \"$N\" 2>/dev/null");
    }
}

#[test]
fn remocao_que_falha_e_anunciada() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let (a, b) = duas_runs(&cena, &r);
    let selado = a.kept.join("sealed");
    fs::set_permissions(&selado, fs::Permissions::from_mode(0o700)).unwrap();
    let fundo = Fundo::criar(&selado.join("tmp/fundo"));
    fs::set_permissions(&selado, fs::Permissions::from_mode(0o000)).unwrap();
    let Some(_fundo) = fundo else {
        eprintln!("PULADO root: remocao_que_falha_e_anunciada");
        return;
    };
    let o = limpar(&cena, &r, &[]);
    let sobrou = existe(&a.kept);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert_eq!(
        linhas_stderr(&o),
        [format!("TEMP-FALHOU {}", a.kept.display())]
    );
    assert_eq!(
        linhas_stdout(&o),
        [format!("TEMP-REMOVIDO {}", b.kept.display())]
    );
    assert!(sobrou && !existe(&b.kept));
}

#[cfg(target_os = "macos")]
#[test]
fn uchg_no_kept_nao_barra_a_remocao() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let (a, b) = duas_runs(&cena, &r);
    // Um arquivo imutável dentro do `sealed` 000 e o próprio kept imutável: a
    // primeira passada do `chflags` não enxerga o que está sob o 000.
    let selado = a.kept.join("sealed");
    fs::set_permissions(&selado, fs::Permissions::from_mode(0o700)).unwrap();
    escrever(&selado.join("tmp/preso"), "x\n");
    let chflags = |flag: &str, p: &Path| {
        let s = Command::new("/usr/bin/chflags")
            .arg(flag)
            .arg(p)
            .status()
            .unwrap();
        assert!(s.success(), "chflags {flag} {}", p.display());
    };
    chflags("uchg", &selado.join("tmp/preso"));
    fs::set_permissions(&selado, fs::Permissions::from_mode(0o000)).unwrap();
    chflags("uchg", &a.kept);
    let o = limpar(&cena, &r, &[]);
    let sobrou = existe(&a.kept);
    if sobrou {
        let _ = Command::new("/usr/bin/chflags")
            .args(["-R", "nouchg"])
            .arg(&a.kept)
            .status();
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert!(!sobrou && !existe(&b.kept));
}
