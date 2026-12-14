//! `verify-bench`: cada token de bench quebrado nasce de uma mudança pequena no
//! bench sintético, e o bench íntegro sai 0.

mod comum;

use comum::*;
use std::{
    fs,
    path::{Path, PathBuf},
    process::{self, Output},
    thread,
    time::{Duration, Instant},
};

fn verificar(cena: &Cena, bench: &Path) -> Output {
    cena.gf(&["verify-bench", "--bench", bench.to_str().unwrap()])
}

fn caso(bench: &Path) -> PathBuf {
    bench.join("t1")
}

#[test]
fn bench_integro_sai_zero() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert!(
        stderr(&o).is_empty(),
        "sem token no caminho feliz: {}",
        stderr(&o)
    );
}

#[test]
fn f2p_verde_na_base() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(&caso(&b).join("fixture/src/novo.ts"), NOVO_OK);
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "F2P-VERDE-NA-BASE t1 t1"), "{}", stderr(&o));
}

#[test]
fn p2p_vermelho_na_base() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let p2p = caso(&b).join("hidden/p2p/base.hidden.ts");
    trocar(&p2p, "toBe(6)", "toBe(7)");
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "P2P-VERMELHO-NA-BASE t1 base"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn visivel_vermelho_na_base() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(
        &caso(&b).join("fixture/src/m.ts"),
        "export const dobro = (n: number): number => n * 3;\n",
    );
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "VISIVEL-VERMELHO-NA-BASE t1 src/m.test.ts"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn solucao_nao_aplica() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(&caso(&b).join("solution.patch"), "isto não é um patch\n");
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "SOLUCAO-NAO-APLICA t1"), "{}", stderr(&o));
}

#[test]
fn solucao_vermelha() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(
        &caso(&b).join("solution.patch"),
        &PATCH_SOLUCAO.replace("n * 3", "n * 5"),
    );
    escrever(
        &caso(&b).join("mutants/quatro.patch"),
        &PATCH_QUATRO.replace(
            "-export const triplo = (n: number): number => n * 3;",
            "-export const triplo = (n: number): number => n * 5;",
        ),
    );
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "SOLUCAO-VERMELHA t1 t1"), "{}", stderr(&o));
}

#[test]
fn oculto_sem_teste_nao_conta_como_verde() {
    // `bun test` sai 0 num arquivo sem teste: o resumo é quem decide.
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(
        &caso(&b).join("hidden/f2p/t1.hidden.ts"),
        "// ac: ac1\nimport { triplo } from \"../../src/novo\";\nvoid triplo;\n",
    );
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "SOLUCAO-VERMELHA t1 t1"), "{}", stderr(&o));
}

#[test]
fn mutante_nao_aplica() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(&caso(&b).join("mutants/quatro.patch"), "lixo\n");
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "MUTANTE-NAO-APLICA t1 quatro"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn mutante_identico_a_solucao_sobrevive() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(&caso(&b).join("mutants/quatro.patch"), "");
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "MUTANTE-SOBREVIVEU t1 quatro"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn mutante_que_so_mexe_em_comentario_sobrevive() {
    let cena = Cena::nova();
    let b = bench(&cena);
    escrever(
        &caso(&b).join("mutants/quatro.patch"),
        &PATCH_QUATRO.replace(
            "+export const triplo = (n: number): number => n * 4;",
            "+export const triplo = (n: number): number => n * 3; // mutante inócuo",
        ),
    );
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "MUTANTE-SOBREVIVEU t1 quatro"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn mutante_errou_alvo() {
    // O mutante derruba `t1`, mas diz derrubar `t2`, que ele não alcança.
    let cena = Cena::nova();
    let b = bench(&cena);
    let c = caso(&b);
    escrever(
        &c.join("hidden/f2p/t2.hidden.ts"),
        "// ac: ac1\nimport { expect, test } from \"bun:test\";\nimport { triplo } from \"../../src/novo\";\ntest(\"triplo de zero\", () => { expect(triplo(0)).toBe(0); });\n",
    );
    trocar(&c.join("bench.yaml"), "kills: [t1]", "kills: [t2]");
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "MUTANTE-ERROU-ALVO t1 quatro t2"),
        "{}",
        stderr(&o)
    );
    assert!(!stderr(&o).contains("MUTANTE-SOBREVIVEU"), "{}", stderr(&o));
}

#[test]
fn mutante_que_quebra_p2p_nao_vale() {
    // O mutante acerta o alvo (`t1`), mas leva junto um erro de sintaxe em
    // `src/m.ts`, que derruba o P2P `base`: não mede nada.
    let cena = Cena::nova();
    let b = bench(&cena);
    let c = caso(&b);
    escrever(
        &c.join("mutants/quatro.patch"),
        &format!(
            "{PATCH_QUATRO}diff --git a/src/m.ts b/src/m.ts
--- a/src/m.ts
+++ b/src/m.ts
@@ -1 +1 @@
-export const dobro = (n: number): number => n * 2;
+export const dobro = (n: number): number => ;
"
        ),
    );
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "MUTANTE-DERRUBA-P2P t1 quatro base"),
        "{}",
        stderr(&o)
    );
    assert!(!stderr(&o).contains("MUTANTE-SOBREVIVEU"), "{}", stderr(&o));
    assert!(!stderr(&o).contains("MUTANTE-ERROU-ALVO"), "{}", stderr(&o));
}

#[test]
fn ac_sem_f2p() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let c = caso(&b);
    trocar(
        &c.join("bench.yaml"),
        "mutants:",
        "  - id: ac2\n    priority: P1\n    criterion: sem teste\nmutants:",
    );
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "AC-SEM-F2P t1 ac2"), "{}", stderr(&o));
}

#[test]
fn f2p_sem_ac() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let f2p = caso(&b).join("hidden/f2p/t1.hidden.ts");
    trocar(&f2p, "// ac: ac1", "// ac: ac9");
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "F2P-SEM-AC t1 t1"), "{}", stderr(&o));
    assert!(tem_linha(&o, "AC-SEM-F2P t1 ac1"), "{}", stderr(&o));
}

#[test]
fn timeout_conta_como_falha_e_o_grupo_inteiro_morre() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let c = caso(&b);
    trocar(
        &c.join("bench.yaml"),
        "test_timeout_seconds: 5",
        "test_timeout_seconds: 1",
    );
    // Um neto no mesmo grupo (sem `detached`) que segue escrevendo fora da
    // árvore depois que o teste trava.
    let marca = Marca(format!("gf-eval-neto-verify-{}", process::id()));
    let rastro = cena.p("rastro.txt");
    let neto = format!(
        "setInterval(() => require('node:fs').appendFileSync('{}', 'x'), 20)",
        rastro.display()
    );
    escrever(
        &c.join("hidden/p2p/base.hidden.ts"),
        &format!(
            "import {{ test }} from \"bun:test\";\nBun.spawn([process.execPath, \"-e\", {neto:?}, {:?}]);\ntest(\"trava\", () => {{ while (true) {{}} }});\n",
            marca.0
        ),
    );
    let inicio = Instant::now();
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        tem_linha(&o, "P2P-VERMELHO-NA-BASE t1 base"),
        "{}",
        stderr(&o)
    );
    assert!(tem_linha(&o, "TIMEOUT-TESTE t1 base"), "{}", stderr(&o));
    // Base, solução e mutante: três arquivos travados de 1 s cada.
    assert!(inicio.elapsed().as_secs() < 30, "o timeout não matou o bun");
    assert!(rastro.exists(), "o neto chegou a rodar");
    assert_eq!(
        pids_com(&marca.0),
        Vec::<u32>::new(),
        "neto sobreviveu ao timeout"
    );
    let antes = fs::metadata(&rastro).unwrap().len();
    thread::sleep(Duration::from_millis(200));
    assert_eq!(
        fs::metadata(&rastro).unwrap().len(),
        antes,
        "algo segue escrevendo depois do timeout"
    );
}

#[test]
fn kills_vazio_ou_desconhecido() {
    for (kills, linha) in [
        ("[]", "KILLS-VAZIO t1 quatro"),
        ("[t1, t9]", "KILL-DESCONHECIDO t1 quatro t9"),
    ] {
        let cena = Cena::nova();
        let b = bench(&cena);
        let c = caso(&b);
        trocar(
            &c.join("bench.yaml"),
            "kills: [t1]",
            &format!("kills: {kills}"),
        );
        let o = verificar(&cena, &b);
        assert_eq!(o.status.code(), Some(1), "{kills}");
        assert!(tem_linha(&o, linha), "{}", stderr(&o));
        assert!(!stderr(&o).contains("MUTANTE-ERROU-ALVO"), "{}", stderr(&o));
    }
}

#[test]
fn hardlink_nos_ocultos_e_recusado() {
    let cena = Cena::nova();
    let b = bench(&cena);
    fs::hard_link(
        caso(&b).join("hidden/p2p/base.hidden.ts"),
        cena.p("outro-nome.ts"),
    )
    .unwrap();
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, "HARDLINK-RECUSADO t1 hidden/p2p/base.hidden.ts"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn sem_bun_sai_tres() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let vazio = cena.p("sem-bun");
    fs::create_dir(&vazio).unwrap();
    let o = cena.gf_env(
        &["verify-bench", "--bench", b.to_str().unwrap()],
        &[("PATH", vazio.as_os_str())],
    );
    assert_eq!(o.status.code(), Some(3));
    assert!(tem_linha(&o, "PULADO sem bun"), "{}", stderr(&o));
}

#[test]
fn uso_errado_sai_dois() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let o = cena.gf(&[
        "verify-bench",
        "--bench",
        cena.p("nao-existe").to_str().unwrap(),
    ]);
    assert_eq!(o.status.code(), Some(2));
    assert!(stderr(&o).starts_with("BENCH-AUSENTE "), "{}", stderr(&o));
    let o = cena.gf(&[
        "verify-bench",
        "--bench",
        b.to_str().unwrap(),
        "--case",
        "t9",
    ]);
    assert_eq!(o.status.code(), Some(2));
    assert!(tem_linha(&o, "CASO-DESCONHECIDO t9"), "{}", stderr(&o));
    let o = cena.gf(&["verify-bench"]);
    assert_eq!(o.status.code(), Some(2));
    let vazio = cena.p("vazio");
    fs::create_dir(&vazio).unwrap();
    let o = verificar(&cena, &vazio);
    assert_eq!(o.status.code(), Some(2));
    assert!(
        tem_linha(&o, &format!("BENCH-VAZIO {}", vazio.display())),
        "{}",
        stderr(&o)
    );
}

#[test]
fn bench_yaml_com_campo_desconhecido_e_bench_quebrado() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let c = caso(&b);
    let yaml = fs::read_to_string(c.join("bench.yaml")).unwrap() + "extra: 1\n";
    fs::write(c.join("bench.yaml"), yaml).unwrap();
    let o = verificar(&cena, &b);
    assert_eq!(o.status.code(), Some(1));
    assert!(
        stderr(&o).starts_with("BENCH-INVALIDO t1 "),
        "{}",
        stderr(&o)
    );
}
