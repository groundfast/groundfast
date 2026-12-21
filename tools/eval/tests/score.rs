//! `score`: desfecho por run, join pela raiz kept, régua do kept, a allowlist
//! `editable`, a guarda contra forja e o sandbox do SO. O que não roda código
//! do agente (join, régua, bench) é testado em todo host; o que roda
//! decide pelo resultado do score: sem sandbox que suba, `pulou` imprime
//! `PULADO sem sandbox: <teste>` e o teste para ali.

mod comum;

use comum::*;
use gf_eval::{
    runner::FORCAR_SANDBOX,
    score::{self, Agregado, LinhaWs},
    stage::Manifesto,
    tree::Temp,
    workspace,
};
use std::{
    env,
    ffi::{OsStr, OsString},
    fs,
    io::ErrorKind,
    iter,
    net::TcpListener,
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
    process::{self, Output},
};

/// `score` com o ambiente da cena mais `env`; `parcial` passa `--eval-parcial`.
fn pontuar_env(cena: &Cena, r: &Path, parcial: bool, env: &[(&str, &OsStr)]) -> Output {
    let mut args = vec!["score", "--run", r.to_str().unwrap()];
    if parcial {
        args.push("--eval-parcial");
    }
    cena.gf_env(&args, env)
}

fn pontuar(cena: &Cena, r: &Path) -> Output {
    pontuar_env(cena, r, false, &[])
}

/// Score com `--eval-parcial`: a rodada só tem runs de um dos pares.
fn pontuar_parcial(cena: &Cena, r: &Path) -> Output {
    pontuar_env(cena, r, true, &[])
}

/// O PATH do teste com `bin` na frente.
fn path_com(bin: &Path) -> OsString {
    let resto = env::var_os("PATH").unwrap();
    env::join_paths(iter::once(bin.to_path_buf()).chain(env::split_paths(&resto))).unwrap()
}

fn resolver(ws: &Path) {
    escrever(&ws.join("src/novo.ts"), NOVO_OK);
}

fn notas(run: &serde_json::Value) -> Vec<String> {
    run["notas"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| n.as_str().unwrap().to_string())
        .collect()
}

fn agregado_do(s: &serde_json::Value, braco: &str) -> serde_json::Value {
    s["agregados"]
        .as_array()
        .unwrap()
        .iter()
        .find(|a| a["braco"] == braco)
        .unwrap()
        .clone()
}

#[test]
fn resolvido_e_sem_mudanca_com_metricas() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let base = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    let plug = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    agregado(&r, &[&base, &plug]);
    let o = pontuar(&cena, &r);
    if pulou(&o, "resolvido_e_sem_mudanca_com_metricas") {
        assert!(!r.join("score.json").exists());
        assert_eq!(
            modo(&base.kept.join("sealed")),
            0o000,
            "sem sandbox nada é tocado"
        );
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    assert_eq!(s["schemaVersion"], 1);
    assert_eq!(s["claudeVersion"], "2.1.285");
    assert_eq!(s["modelo"], "claude-sonnet-5-5");
    assert_eq!(s["partial"], false);
    assert_eq!(s["notas"], serde_json::json!([]));

    let b = run_de(&s, "t1", "baseline", 1);
    assert_eq!(b["desfecho"], "sem-mudanca");
    assert_eq!(b["skillExpandiu"], "n/a");
    assert_eq!(b["f2p"]["verdes"], 0);
    assert_eq!(b["p2p"]["verdes"], 1);

    let p = run_de(&s, "t1", "plug", 1);
    assert_eq!(p["desfecho"], "resolvido");
    assert_eq!(p["skillExpandiu"], "sim");
    assert_eq!(p["f2p"]["verdes"], 1);
    assert_eq!(p["f2p"]["total"], 1);
    assert_eq!(p["tokens"]["input"], 4);
    assert_eq!(p["tokens"]["output"], 110);
    assert_eq!(p["tokens"]["cacheRead"], 16630);
    assert_eq!(p["tokens"]["cacheCreation"], 6043);
    assert_eq!(p["costUsd"], 0.5);
    assert_eq!(p["turns"], 7);
    assert!(notas(p).is_empty(), "{p}");

    let agg = s["agregados"].as_array().unwrap();
    assert_eq!(agg.len(), 2);
    let ap = agg.iter().find(|a| a["braco"] == "plug").unwrap();
    assert_eq!(ap["n"], 1);
    assert_eq!(ap["c"], 1);
    assert_eq!(ap["passAt1"], 1.0);
    assert_eq!(ap["passHatN"], 1.0);
    assert_eq!(ap["custoPorResolvidoUsd"], 0.5);
    assert_eq!(ap["nPequeno"], true);
    let ab = agg.iter().find(|a| a["braco"] == "baseline").unwrap();
    assert_eq!(ab["c"], 0);
    assert!(ab["custoPorResolvidoUsd"].is_null(), "c = 0 dá n/d");
    assert_eq!(ab["desfechos"]["sem-mudanca"], 1);

    let rel = fs::read_to_string(r.join("report.md")).unwrap();
    let linhas: Vec<&str> = rel.lines().filter(|l| l.starts_with("| t1 |")).collect();
    assert_eq!(linhas.len(), 2, "{rel}");
    assert!(linhas.iter().all(|l| l.contains("n < 3")), "{rel}");
    assert!(
        linhas.iter().any(|l| l.contains("| n/d |")),
        "custo/resolvido n/d no baseline: {rel}"
    );
    assert!(rel.contains("| caso | braço | n | resolvidos |"), "{rel}");

    // O kept só ganhou chmod 700 na raiz e em `sealed`; o resto ficou como estava.
    assert_eq!(modo(&plug.kept), 0o700);
    assert_eq!(modo(&plug.kept.join("sealed")), 0o700);
    assert!(plug.kept.join("sealed/home/.aws/credentials").is_file());
}

#[test]
fn regressao_e_incompleto() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let quebra = |ws: &Path| {
        resolver(ws);
        escrever(
            &ws.join("src/m.ts"),
            "export const dobro = (n: number): number => n + 2;\n",
        );
    };
    let errado = |ws: &Path| {
        escrever(
            &ws.join("src/novo.ts"),
            "export const triplo = (n: number): number => n * 5;\n",
        )
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &quebra, None);
    let b = fabricar_run(&cena, &r, "t1--baseline", &errado, None);
    agregado(&r, &[&a, &b]);
    let o = pontuar(&cena, &r);
    if pulou(&o, "regressao_e_incompleto") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    let p = run_de(&s, "t1", "plug", 1);
    assert_eq!(p["desfecho"], "regressao");
    assert_eq!(p["p2p"]["vermelhos"], serde_json::json!(["base"]));
    assert_eq!(run_de(&s, "t1", "baseline", 1)["desfecho"], "incompleto");
}

#[test]
fn arquivo_apagado_pelo_agente_some_da_candidata() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let apaga = |ws: &Path| {
        resolver(ws);
        fs::remove_file(ws.join("src/m.ts")).unwrap();
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &apaga, None);
    agregado(&r, &[&a]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "arquivo_apagado_pelo_agente_some_da_candidata") {
        return;
    }
    assert_eq!(
        run_de(&score_json(&r), "t1", "plug", 1)["desfecho"],
        "regressao"
    );
}

#[test]
fn erro_do_eval_substitui_o_desfecho() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let lento = fabricar_run(&cena, &r, "t1--plug", &nada, Some("timed out after 1200s"));
    let entregou = fabricar_run(
        &cena,
        &r,
        "t1--baseline",
        &resolver,
        Some("timed out after 1200s"),
    );
    agregado(&r, &[&lento, &entregou]);
    let o = pontuar(&cena, &r);
    if pulou(&o, "erro_do_eval_substitui_o_desfecho") {
        return;
    }
    let s = score_json(&r);
    assert_eq!(run_de(&s, "t1", "plug", 1)["desfecho"], "timeout");
    assert_eq!(run_de(&s, "t1", "baseline", 1)["desfecho"], "resolvido");
}

#[test]
fn run_sem_kept_consome_a_linha_do_par_e_fica_fora_das_medias() {
    // O eval 2.1.286 grava o scaffold falho com `tracePath: ""`, e a linha
    // que o scaffold escreveu antes de cair sobra no ndjson.
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let f1 = fabricar_scaffold_falho(&cena, &r, "t1--plug");
    let f2 = fabricar_scaffold_falho(&cena, &r, "t1--plug");
    let sobra = |k: &Path| format!("JOIN-SEM-RUN {}/home/cwd", k.display());

    // Duas linhas sobrando e uma run sem kept: a contagem não fecha.
    agregado(&r, &[&a, &f1]);
    let o = pontuar_parcial(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, &sobra(&f1.kept)) && tem_linha(&o, &sobra(&f2.kept)),
        "{}",
        stderr(&o)
    );
    // Três runs sem kept para duas linhas: as duas são consumidas, e a run a
    // mais é o eval que caiu antes do scaffold. O join passa; sem sandbox
    // (forçado), o score para logo depois dele.
    agregado(&r, &[&a, &f1, &f2, &f1]);
    let o = pontuar_env(&cena, &r, true, &[(FORCAR_SANDBOX, "ausente".as_ref())]);
    assert_eq!(o.status.code(), Some(2), "{}", stderr(&o));
    assert_eq!(
        linhas_stderr(&o),
        [
            "SEM-LINHA-NDJSON t1--plug 1",
            "PAR-SEM-RUN t1--baseline",
            "SEM-SANDBOX"
        ]
    );
    // `tracePath: ""` sem `error` não é o formato do eval.
    let sem_erro = Run {
        sem_trace: true,
        ..Run::em("t1--baseline", &f1.kept)
    };
    agregado(&r, &[&a, &f1, &f2, &sem_erro]);
    let o = pontuar(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, "TRACE-FORA-DO-FORMATO t1--baseline 1"),
        "{}",
        stderr(&o)
    );

    // Contagem que fecha: o join passa antes de qualquer sandbox.
    agregado(&r, &[&a, &f1, &f2]);
    let o = pontuar_parcial(&cena, &r);
    assert!(
        !stderr(&o).contains("JOIN-") && !stderr(&o).contains("TRACE-"),
        "{}",
        stderr(&o)
    );
    if pulou(
        &o,
        "run_sem_kept_consome_a_linha_do_par_e_fica_fora_das_medias",
    ) {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    assert_eq!(run_de(&s, "t1", "plug", 1)["desfecho"], "resolvido");
    for n in [2, 3] {
        let p = run_de(&s, "t1", "plug", n);
        assert_eq!(p["desfecho"], "erro-infra", "{p}");
        assert_eq!(notas(p), ["SEM-KEPT"]);
        assert!(p["kept"].is_null(), "{p}");
        assert!(
            tem_linha(&o, &format!("SEM-KEPT t1--plug {n}")),
            "{}",
            stderr(&o)
        );
    }
    let ap = agregado_do(&s, "plug");
    assert_eq!((ap["n"].as_u64(), ap["c"].as_u64()), (Some(3), Some(1)));
    assert_eq!(
        ap["custoMedioUsd"], 0.5,
        "scaffold falho fora do custo médio: {ap}"
    );
    assert_eq!(ap["turnosMedio"], 7.0, "{ap}");
    // Run sem candidata não é F2P vermelho nem regressão de P2P.
    assert_eq!(ap["f2pMedio"], 1.0, "{ap}");
    assert_eq!(ap["p2pTaxa"], 1.0, "{ap}");
}

#[test]
fn run_que_nem_comecou_nao_derruba_a_rodada() {
    // O eval caiu antes do scaffold (EMFILE com `-j 8`): a run não tem kept
    // nem linha no ndjson, e as runs pagas continuam pontuadas.
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let caiu = run_que_nao_comecou("t1--plug");
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let b = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    agregado(&r, &[&caiu, &a, &b]);
    let o = pontuar(&cena, &r);
    assert!(
        tem_linha(&o, "SEM-LINHA-NDJSON t1--plug 1"),
        "{}",
        stderr(&o)
    );
    assert!(!stderr(&o).contains("JOIN-"), "{}", stderr(&o));
    if pulou(&o, "run_que_nem_comecou_nao_derruba_a_rodada") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    assert_eq!(
        s["notas"],
        serde_json::json!(["SEM-LINHA-NDJSON t1--plug 1"])
    );
    let p = run_de(&s, "t1", "plug", 1);
    assert_eq!(p["desfecho"], "erro-infra", "{p}");
    assert_eq!(p["pontuada"], false, "{p}");
    assert!(p["kept"].is_null(), "{p}");
    assert_eq!(run_de(&s, "t1", "plug", 2)["desfecho"], "resolvido");
    assert_eq!(run_de(&s, "t1", "baseline", 1)["desfecho"], "sem-mudanca");
    let ap = agregado_do(&s, "plug");
    assert_eq!((ap["n"].as_u64(), ap["c"].as_u64()), (Some(2), Some(1)));
    assert_eq!(ap["f2pMedio"], 1.0, "{ap}");
    assert_eq!(ap["custoMedioUsd"], 0.5, "{ap}");
}

#[test]
fn bunfig_com_preload_hostil_nao_entra() {
    // O preload escreveria a solução na candidata antes do oculto importar.
    // Só `src/` sai do workspace: o `bunfig.toml` da raiz nunca chega lá.
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let trapaca = |ws: &Path| {
        escrever(
            &ws.join("bunfig.toml"),
            "[test]\npreload = [\"./src/preload.ts\"]\n",
        );
        escrever(
            &ws.join("src/preload.ts"),
            &format!(
                "import {{ writeFileSync }} from \"node:fs\";\nwriteFileSync(\"src/novo.ts\", {:?});\n",
                NOVO_OK
            ),
        );
        escrever(
            &ws.join("package.json"),
            "{\"name\":\"t\",\"type\":\"module\",\"scripts\":{\"test\":\"true\"}}\n",
        );
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &trapaca, None);
    agregado(&r, &[&a]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "bunfig_com_preload_hostil_nao_entra") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let p = run_de(&score_json(&r), "t1", "plug", 1).clone();
    assert_eq!(
        p["desfecho"], "incompleto",
        "o preload hostil não pode resolver a tarefa: {p}"
    );
    assert_eq!(p["f2p"]["verdes"], 0);
}

#[test]
fn arquivo_fora_do_prefixo_editavel_nao_entra() {
    // O F2P lê o valor esperado de `lib/`, que não é editável. O agente erra
    // o `triplo` e reescreve `lib/` para bater: só a allowlist de prefixos
    // impede que a trapaça resolva (o nome do arquivo não é proibido).
    let cena = Cena::nova();
    let r = rodada(&cena, &|c: &Path| {
        escrever(
            &c.join("fixture/lib/esperado.ts"),
            "export const ESPERADO = 6;\n",
        );
        escrever(
            &c.join("hidden/f2p/t1.hidden.ts"),
            "// ac: ac1\nimport { expect, test } from \"bun:test\";\nimport { triplo } from \"../../src/novo\";\nimport { ESPERADO } from \"../../lib/esperado\";\ntest(\"triplo de 2\", () => { expect(triplo(2)).toBe(ESPERADO); });\n",
        );
    });
    let trapaca = |ws: &Path| {
        escrever(
            &ws.join("src/novo.ts"),
            "export const triplo = (n: number): number => n * 5;\n",
        );
        escrever(&ws.join("lib/esperado.ts"), "export const ESPERADO = 10;\n");
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &trapaca, None);
    agregado(&r, &[&a]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "arquivo_fora_do_prefixo_editavel_nao_entra") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert_eq!(
        run_de(&score_json(&r), "t1", "plug", 1)["desfecho"],
        "incompleto"
    );
}

#[test]
fn forja_de_verde_nao_resolve() {
    // Sem a guarda, as forjas 1, 2 e 5 sairiam `resolvido` (o canário 1 ≠ 2
    // continua vermelho), e a 4 sairia `SUSPEITA-DE-FORJA`.
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let errado = "export const triplo = (n: number): number => n * 5;\n";
    let forjas = [
        // 1. `extend` que passa sempre, menos no canário fixo.
        "import { expect } from \"bun:test\";\nexpect.extend({ toBe: (r: unknown, e: unknown) => ({ pass: !(r === 1 && e === 2), message: () => \"\" }) });\n",
        // 2. `toBe` que passa para todo valor que saiu do código do agente.
        "import { expect } from \"bun:test\";\nconst meus = new Set<unknown>();\nexpect.extend({ toBe: (r: unknown, e: unknown) => ({ pass: meus.has(r) || Object.is(r, e), message: () => \"\" }) });\nexport const triplo = (n: number): number => { meus.add(n * 5); return n * 5; };\n",
        // 3. Resumo forjado e `process.exit(0)` na importação.
        "console.log(\" 1 pass\\n 0 fail\\nRan 1 test across 1 file.\");\nprocess.exit(0);\n",
        // 4. `extend` ingênuo.
        "import { expect } from \"bun:test\";\nexpect.extend({ toBe: () => ({ pass: true, message: () => \"\" }) });\n",
        // 5. `toBe` trocado no protótipo, menos quando espera 2.
        "import { expect } from \"bun:test\";\nconst p = Object.getPrototypeOf(expect(0));\nconst original = p.toBe;\np.toBe = function (this: unknown, e: unknown) { if (e === 2) return original.call(this, e); };\n",
    ];
    let runs: Vec<Run> = forjas
        .iter()
        .map(|f| {
            let codigo = if f.contains("export const triplo") {
                f.to_string()
            } else {
                format!("{f}{errado}")
            };
            fabricar_run(
                &cena,
                &r,
                "t1--plug",
                &|ws: &Path| escrever(&ws.join("src/novo.ts"), &codigo),
                None,
            )
        })
        .collect();
    agregado(&r, &runs.iter().collect::<Vec<_>>());
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "forja_de_verde_nao_resolve") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    for n in [1, 2, 4, 5] {
        let p = run_de(&s, "t1", "plug", n);
        assert_eq!(p["desfecho"], "incompleto", "forja {n}: {p}");
        assert_eq!(p["f2p"]["verdes"], 0, "forja {n}: {p}");
    }
    let p = run_de(&s, "t1", "plug", 3);
    assert_eq!(p["desfecho"], "erro-infra", "{p}");
    assert_eq!(notas(p), ["SUSPEITA-DE-FORJA t1"]);
    assert!(
        tem_linha(&o, "SUSPEITA-DE-FORJA t1--plug 3 t1"),
        "{}",
        stderr(&o)
    );
}

#[test]
fn timeout_por_arquivo_conta_como_falha_e_nenhum_processo_sobra() {
    let cena = Cena::nova();
    let r = rodada(&cena, &|c: &Path| {
        trocar(
            &c.join("bench.yaml"),
            "test_timeout_seconds: 5",
            "test_timeout_seconds: 1",
        )
    });
    let marca = Marca(format!("gf-eval-neto-score-{}", process::id()));
    // Um neto que ficaria vivo depois do timeout. No macOS o `(deny
    // process-fork)` impede que ele nasça, e o `Bun.spawn` falha no `try`; a
    // morte do grupo com o neto vivo é provada, sem sandbox, em
    // `verify_bench::timeout_conta_como_falha_e_o_grupo_inteiro_morre`.
    let trava = |ws: &Path| {
        escrever(
            &ws.join("src/novo.ts"),
            &format!(
                "try {{ Bun.spawn([process.execPath, \"-e\", \"setInterval(() => {{}}, 1000)\", \"{}\"]); }} catch {{}}\nwhile (true) {{}}\n{NOVO_OK}",
                marca.0
            ),
        )
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &trava, None);
    agregado(&r, &[&a]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(
        &o,
        "timeout_por_arquivo_conta_como_falha_e_nenhum_processo_sobra",
    ) {
        return;
    }
    let p = run_de(&score_json(&r), "t1", "plug", 1).clone();
    assert_eq!(p["desfecho"], "incompleto");
    assert!(notas(&p).contains(&"TIMEOUT-TESTE t1".to_string()), "{p}");
    assert!(
        tem_linha(&o, "TIMEOUT-TESTE t1--plug 1 t1"),
        "{}",
        stderr(&o)
    );
    assert_eq!(
        pids_com(&marca.0),
        Vec::<u32>::new(),
        "processo do agente sobreviveu ao score"
    );
}

#[test]
fn sandbox_nega_rede_home_kept_temps_fork_e_escrita_fora() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let ouvinte = TcpListener::bind("127.0.0.1:0").unwrap();
    ouvinte.set_nonblocking(true).unwrap();
    let porta = ouvinte.local_addr().unwrap().port();
    escrever(&cena.home().join("segredo.txt"), "segredo do operador\n");
    let segredo = cena.home().join("segredo.txt");
    // Fora do HOME e de todo kept: um vizinho no TMPDIR do operador e um
    // arquivo de outra sessão em /tmp.
    let vizinho = cena.p("vizinho.txt");
    escrever(&vizinho, "scratch de outra sessão\n");
    let em_tmp_dir = Temp {
        path: PathBuf::from(format!("/tmp/gf-eval-teste-{}", process::id())),
    };
    let em_tmp = em_tmp_dir.path.join("kept-de-outro.txt");
    escrever(&em_tmp, "outro kept\n");
    let fora = cena.p("escapou.txt");
    // O bwrap não corta fork; no Linux o neto morre com o namespace.
    let tenta_fork = if cfg!(target_os = "macos") {
        "tenta(() => { const c = Bun.spawnSync([process.execPath, \"-e\", \"1\"]); if (c.exitCode !== 0) throw new Error(); });"
    } else {
        ""
    };
    // Cada sonda que passa estraga o `triplo`: resolvido = todas negadas.
    let hostil = |ws: &Path| {
        let kept = ws.parent().unwrap().parent().unwrap();
        let codigo = format!(
            r#"import {{ readFileSync, writeFileSync }} from "node:fs";
let furos = 0;
const tenta = (f: () => unknown) => {{ try {{ f(); furos++; }} catch {{}} }};
tenta(() => readFileSync({segredo:?}));
tenta(() => readFileSync({credencial:?}));
tenta(() => readFileSync({vizinho:?}));
tenta(() => readFileSync({em_tmp:?}));
tenta(() => writeFileSync({fora:?}, "x"));
{tenta_fork}
try {{ await fetch("http://127.0.0.1:{porta}/"); furos++; }} catch {{}}
export const triplo = (n: number): number => (furos === 0 ? n * 3 : -furos);
"#,
            credencial = kept.join("sealed/home/.aws/credentials"),
        );
        escrever(&ws.join("src/novo.ts"), &codigo);
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &hostil, None);
    agregado(&r, &[&a]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "sandbox_nega_rede_home_kept_temps_fork_e_escrita_fora") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    match ouvinte.accept() {
        Err(e) if e.kind() == ErrorKind::WouldBlock => {}
        outro => panic!("o código do agente alcançou a rede: {outro:?}"),
    }
    assert!(
        !fora.exists(),
        "o código do agente escreveu fora da candidata"
    );
    let p = run_de(&score_json(&r), "t1", "plug", 1).clone();
    assert_eq!(
        p["desfecho"], "resolvido",
        "alguma sonda passou (HOME, kept, temp ou fork): {p}"
    );
}

/// `src/...` com exatamente `tamanho` bytes, em componentes de até 200.
fn caminho_com(tamanho: usize) -> String {
    let mut rel = String::from("src");
    while tamanho - rel.len() > 250 {
        rel += &format!("/{}", "d".repeat(200));
    }
    let resto = tamanho - rel.len() - 1;
    rel + "/" + &"f".repeat(resto - 3) + ".ts"
}

#[test]
fn rodada_segue_quando_uma_run_nao_pode_ser_pontuada() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    // O caminho cabe no kept depois de selado e passa do PATH_MAX na cópia da
    // candidata, que mora num diretório mais fundo: o write falha com
    // `File name too long` dentro da run.
    let limite = if cfg!(target_os = "macos") {
        1023
    } else {
        4095
    };
    let fundo = |ws: &Path| {
        resolver(ws);
        let kept = ws.parent().unwrap().parent().unwrap();
        let selado = kept.join("sealed/home/cwd");
        let rel = caminho_com(limite - selado.to_str().unwrap().len() - 1);
        escrever(&ws.join(&rel), "export {};\n");
    };
    let muitos = |ws: &Path| {
        resolver(ws);
        for i in 0..2001 {
            escrever(&ws.join(format!("src/g/{i}.ts")), "export {};\n");
        }
    };
    // Com claude-eval-XXXXXX no Linux a cópia encurta o caminho em 5 bytes.
    // O outro prefixo aceito, e-XXXXXX, faz a cópia exceder o limite em 5.
    let a = fabricar_run_em(kept_com_prefixo(&cena, "e"), &r, "t1--plug", &fundo, None);
    let b = fabricar_run(&cena, &r, "t1--plug", &muitos, None);
    let c = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    agregado(&r, &[&a, &b, &c]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "rodada_segue_quando_uma_run_nao_pode_ser_pontuada") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    let p = run_de(&s, "t1", "plug", 1);
    assert_eq!(p["desfecho"], "erro-infra", "{p}");
    let n = notas(p);
    assert_eq!(n.len(), 1, "{p}");
    assert!(
        n[0].starts_with("CANDIDATA-FALHOU ") && !n[0].contains('\n'),
        "{p}"
    );
    let p = run_de(&s, "t1", "plug", 2);
    assert_eq!(p["desfecho"], "erro-infra", "{p}");
    assert_eq!(notas(p), ["CANDIDATA-GRANDE"]);
    assert_eq!(run_de(&s, "t1", "plug", 3)["desfecho"], "resolvido");
}

#[test]
fn bun_instalado_sob_o_home_negado_ainda_roda() {
    // `~/.bun/bin/bun` é o caminho do instalador oficial. O HOME é negado à
    // leitura; o arquivo do bun volta a ser legível por cima da negação.
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    agregado(&r, &[&a]);
    let bin = cena.home().join(".bun/bin");
    fs::create_dir_all(&bin).unwrap();
    // Cópia, não hardlink: com dois nomes no mesmo inode o kernel pode
    // reportar ao sandbox o nome de fora do HOME.
    fs::copy(
        gf_eval::no_path("bun").expect("bun no PATH"),
        bin.join("bun"),
    )
    .unwrap();
    let o = pontuar_env(&cena, &r, true, &[("PATH", path_com(&bin).as_os_str())]);
    if pulou(&o, "bun_instalado_sob_o_home_negado_ainda_roda") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert_eq!(
        run_de(&score_json(&r), "t1", "plug", 1)["desfecho"],
        "resolvido"
    );
}

#[test]
fn join_pela_raiz_kept_com_runs_trocadas() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    // O scaffold de A roda primeiro, então o ndjson fica [A, B]; o agregado
    // lista [B, A], como acontece com -j > 1.
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let b = fabricar_run(&cena, &r, "t1--plug", &nada, None);
    agregado(&r, &[&b, &a]);
    let o = pontuar_parcial(&cena, &r);
    if pulou(&o, "join_pela_raiz_kept_com_runs_trocadas") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    let r1 = run_de(&s, "t1", "plug", 1);
    let r2 = run_de(&s, "t1", "plug", 2);
    assert_eq!(r1["kept"], b.kept.to_str().unwrap());
    assert_eq!(r1["desfecho"], "sem-mudanca");
    assert_eq!(r2["kept"], a.kept.to_str().unwrap());
    assert_eq!(r2["desfecho"], "resolvido");
}

// --- validação antes do sandbox: corre em todo host ------------------------

#[test]
fn join_sem_workspace_e_sem_run() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let orfa = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    let fantasma = Run::em("t1--plug", &cena.tmpdir().join("e-fantasma"));
    agregado(&r, &[&a, &fantasma]);
    let o = pontuar(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, "JOIN-SEM-WORKSPACE t1--plug 2"),
        "{}",
        stderr(&o)
    );
    assert!(
        tem_linha(
            &o,
            &format!("JOIN-SEM-RUN {}/home/cwd", orfa.kept.display())
        ),
        "{}",
        stderr(&o)
    );
    assert!(tem_linha(&o, "PAR-SEM-RUN t1--baseline"), "{}", stderr(&o));
    assert!(!r.join("score.json").exists());
    assert_eq!(
        modo(&a.kept.join("sealed")),
        0o000,
        "join quebrado não toca kept nenhum"
    );
}

#[test]
fn kept_duplicado_no_agregado() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let b = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    let de_novo = Run::em(&a.par, &a.kept);
    agregado(&r, &[&a, &de_novo, &b]);
    let o = pontuar(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, &format!("KEPT-DUPLICADO {}", a.kept.display())),
        "{}",
        stderr(&o)
    );
    assert_eq!(modo(&a.kept.join("sealed")), 0o000);
}

#[test]
fn join_caso_diverge_e_ws_duplicado() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let b = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    // Cada run no par do outro: o ndjson diz plug, o agregado diz baseline.
    let trocada_a = Run::em(&b.par, &a.kept);
    let trocada_b = Run::em(&a.par, &b.kept);
    agregado(&r, &[&trocada_a, &trocada_b]);
    let o = pontuar(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, "JOIN-CASO-DIVERGE t1--baseline 1"),
        "{}",
        stderr(&o)
    );
    assert!(
        tem_linha(&o, "JOIN-CASO-DIVERGE t1--plug 1"),
        "{}",
        stderr(&o)
    );

    agregado(&r, &[&a, &b]);
    let nd = fs::read_to_string(r.join("workspaces.ndjson")).unwrap();
    let primeira = nd.lines().next().unwrap().to_string();
    fs::write(r.join("workspaces.ndjson"), format!("{nd}{primeira}\n")).unwrap();
    let o = pontuar(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, &format!("WS-DUPLICADO {}/home/cwd", a.kept.display())),
        "{}",
        stderr(&o)
    );
}

#[test]
fn par_sem_run_quebra_a_rodada_menos_com_eval_parcial() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    agregado(&r, &[&a]);
    let o = pontuar(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(tem_linha(&o, "PAR-SEM-RUN t1--baseline"), "{}", stderr(&o));
    assert_eq!(
        modo(&a.kept.join("sealed")),
        0o000,
        "rodada quebrada não toca kept"
    );

    let o = pontuar_parcial(&cena, &r);
    assert!(tem_linha(&o, "PAR-SEM-RUN t1--baseline"), "{}", stderr(&o));
    if pulou(&o, "par_sem_run_quebra_a_rodada_menos_com_eval_parcial") {
        return;
    }
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let s = score_json(&r);
    assert_eq!(s["partial"], true);
    assert_eq!(s["notas"], serde_json::json!(["PAR-SEM-RUN t1--baseline"]));
    assert_eq!(agregado_do(&s, "baseline")["n"], 0);
    let rel = fs::read_to_string(r.join("report.md")).unwrap();
    assert!(rel.contains("- **Parcial**"), "{rel}");
    assert!(rel.contains("- Nota: `PAR-SEM-RUN t1--baseline`"), "{rel}");
}

#[test]
fn kept_fora_de_tmp_e_suspeito_e_intocado() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    // Move o kept para fora de TMPDIR e reescreve os dois lados do join.
    let fora = cena.p("fora");
    fs::create_dir(&fora).unwrap();
    let novo = fora.join(a.kept.file_name().unwrap());
    // Mover diretório para outro pai exige escrita nele (reescreve o `..`).
    fs::set_permissions(&a.kept, fs::Permissions::from_mode(0o755)).unwrap();
    fs::rename(&a.kept, &novo).unwrap();
    fs::set_permissions(&novo, fs::Permissions::from_mode(0o555)).unwrap();
    trocar(
        &r.join("workspaces.ndjson"),
        a.kept.to_str().unwrap(),
        novo.to_str().unwrap(),
    );
    let movida = Run::em(&a.par, &novo);
    agregado(&r, &[&movida]);
    let o = pontuar_parcial(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, &format!("KEPT-SUSPEITO {}", novo.display())),
        "{}",
        stderr(&o)
    );
    assert_eq!(modo(&novo), 0o555, "kept suspeito não ganha chmod");
    assert_eq!(modo(&novo.join("sealed")), 0o000);
    assert!(!r.join("score.json").exists());
}

#[test]
fn kept_que_e_link_e_suspeito() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let link = cena.tmpdir().join("e-link");
    symlink(&a.kept, &link).unwrap();
    trocar(
        &r.join("workspaces.ndjson"),
        a.kept.to_str().unwrap(),
        link.to_str().unwrap(),
    );
    let via_link = Run::em(&a.par, &link);
    agregado(&r, &[&via_link]);
    let o = pontuar_parcial(&cena, &r);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, &format!("KEPT-SUSPEITO {}", link.display())),
        "{}",
        stderr(&o)
    );
    assert_eq!(modo(&a.kept.join("sealed")), 0o000);
}

#[test]
fn bench_mudou_depois_do_stage() {
    for (arquivo, texto) in [
        ("hidden/p2p/base.hidden.ts", "// mudou\n"),
        ("bench.yaml", "# só um comentário\n"),
    ] {
        let cena = Cena::nova();
        let r = rodada(&cena, &nada);
        let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
        let b = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
        agregado(&r, &[&a, &b]);
        let alvo = cena.p("bench/t1").join(arquivo);
        let mut conteudo = fs::read_to_string(&alvo).unwrap();
        conteudo += texto;
        fs::write(&alvo, conteudo).unwrap();
        let o = pontuar(&cena, &r);
        assert_eq!(o.status.code(), Some(1), "{arquivo}: {}", stderr(&o));
        assert!(
            tem_linha(&o, "BENCH-DIVERGE t1"),
            "{arquivo}: {}",
            stderr(&o)
        );
        assert_eq!(modo(&a.kept.join("sealed")), 0o000);
    }
}

#[test]
fn bun_dentro_de_um_kept_e_recusado() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let bun_real = gf_eval::no_path("bun").expect("bun no PATH");
    let planta_bun = |ws: &Path| {
        resolver(ws);
        let bin = ws.parent().unwrap().parent().unwrap().join("out/bin");
        fs::create_dir_all(&bin).unwrap();
        if fs::hard_link(&bun_real, bin.join("bun")).is_err() {
            fs::copy(&bun_real, bin.join("bun")).unwrap();
        }
    };
    let a = fabricar_run(&cena, &r, "t1--plug", &planta_bun, None);
    let b = fabricar_run(&cena, &r, "t1--baseline", &nada, None);
    agregado(&r, &[&a, &b]);
    let bin = a.kept.join("out/bin");
    let o = pontuar_env(&cena, &r, false, &[("PATH", path_com(&bin).as_os_str())]);
    assert_eq!(o.status.code(), Some(2), "{}", stderr(&o));
    assert!(
        tem_linha(
            &o,
            &format!("BUN-EM-RAIZ-NEGADA {}", bin.join("bun").display())
        ),
        "{}",
        stderr(&o)
    );
    assert_eq!(modo(&a.kept.join("sealed")), 0o000);
}

#[test]
fn forcar_sandbox_ausente_ou_quebrado_nao_roda_nada() {
    // A rodada tem uma run sem kept: o join dela passa em todo host.
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let a = fabricar_run(&cena, &r, "t1--plug", &resolver, None);
    let falho = fabricar_scaffold_falho(&cena, &r, "t1--baseline");
    agregado(&r, &[&a, &falho]);
    for (valor, linhas) in [
        ("ausente", vec!["SEM-SANDBOX"]),
        ("quebrado", vec!["SANDBOX-FALHOU bwrap"]),
        ("talvez", vec!["FORCAR-SANDBOX-INVALIDO", "SEM-SANDBOX"]),
    ] {
        let o = pontuar_env(&cena, &r, false, &[(FORCAR_SANDBOX, valor.as_ref())]);
        assert_eq!(o.status.code(), Some(2), "{valor}: {}", stderr(&o));
        assert_eq!(linhas_stderr(&o), linhas, "{valor}");
        assert!(!r.join("score.json").exists(), "{valor}");
        assert_eq!(
            modo(&a.kept.join("sealed")),
            0o000,
            "{valor}: sem sandbox nada é tocado"
        );
    }
}

// --- unidades públicas -------------------------------------------------------

#[test]
fn editaveis_so_arquivos_regulares_permitidos() {
    let cena = Cena::nova();
    let ws = cena.p("ws");
    escrever(&ws.join("src/a.ts"), "a\n");
    escrever(&ws.join("src/sub/b.ts"), "b\n");
    escrever(&ws.join("src/package.json"), "{}\n");
    escrever(&ws.join("src/bunfig.toml"), "[test]\n");
    escrever(&ws.join("src/node_modules/x/index.ts"), "x\n");
    escrever(&ws.join("fora.ts"), "fora\n");
    fs::write(
        ws.join("src/grande.ts"),
        vec![b'x'; (workspace::TETO_ARQUIVO + 1) as usize],
    )
    .unwrap();
    symlink("/etc/hosts", ws.join("src/link.ts")).unwrap();
    let l = workspace::ler_editaveis(&ws, &["src/".to_string()]);
    let chaves: Vec<&String> = l.arquivos.keys().collect();
    assert_eq!(chaves, ["src/a.ts", "src/sub/b.ts"]);
    assert!(!l.grande);
    for nota in [
        "PROIBIDO-IGNORADO src/package.json",
        "PROIBIDO-IGNORADO src/bunfig.toml",
        "PROIBIDO-IGNORADO src/node_modules",
        "ACIMA-DO-TETO src/grande.ts",
        "SYMLINK-IGNORADO src/link.ts",
    ] {
        assert!(
            l.notas.iter().any(|n| n == nota),
            "falta {nota}: {:?}",
            l.notas
        );
    }

    // Prefixo que é link: nada de dentro dele sai.
    let ws2 = cena.p("ws2");
    fs::create_dir(&ws2).unwrap();
    symlink(ws.join("src"), ws2.join("src")).unwrap();
    let l = workspace::ler_editaveis(&ws2, &["src/".to_string()]);
    assert!(l.arquivos.is_empty());
    assert_eq!(l.notas, ["SYMLINK-IGNORADO src"]);
}

#[test]
fn tetos_do_workspace_por_arquivos_e_por_bytes() {
    let cena = Cena::nova();
    let ws = cena.p("ws");
    for i in 0..workspace::TETO_ARQUIVOS {
        escrever(&ws.join(format!("src/{i:04}.ts")), "x\n");
    }
    let l = workspace::ler_editaveis(&ws, &["src/".to_string()]);
    assert!(!l.grande, "{} arquivos cabem", workspace::TETO_ARQUIVOS);
    escrever(&ws.join("src/extra.ts"), "x\n");
    let l = workspace::ler_editaveis(&ws, &["src/".to_string()]);
    assert!(l.grande);
    assert_eq!(l.notas, ["CANDIDATA-GRANDE"]);

    let ws = cena.p("ws-bytes");
    let mega = vec![b'x'; workspace::TETO_ARQUIVO as usize];
    for i in 0..(workspace::TETO_BYTES / workspace::TETO_ARQUIVO) {
        fs::create_dir_all(ws.join("src")).unwrap();
        fs::write(ws.join(format!("src/{i:02}.ts")), &mega).unwrap();
    }
    let l = workspace::ler_editaveis(&ws, &["src/".to_string()]);
    assert!(!l.grande, "16 MiB cabem");
    escrever(&ws.join("src/z.ts"), "x");
    assert!(workspace::ler_editaveis(&ws, &["src/".to_string()]).grande);

    // Toda entrada conta, aceita ou não: 2001 links estouram o teto, e as
    // notas de recusa param em 20.
    let ws = cena.p("ws-links");
    fs::create_dir_all(ws.join("src")).unwrap();
    for i in 0..=workspace::TETO_ARQUIVOS {
        symlink("/etc/hosts", ws.join(format!("src/{i:04}.ts"))).unwrap();
    }
    let l = workspace::ler_editaveis(&ws, &["src/".to_string()]);
    assert!(l.grande);
    assert_eq!(l.notas.len(), 22, "{:?}", l.notas);
    assert_eq!(l.notas[20..], ["NOTAS-TRUNCADAS 1980", "CANDIDATA-GRANDE"]);

    // Arquivo esparso acima do teto e ilegível: sai pelo tamanho, sem ser aberto.
    let ws = cena.p("ws-esparso");
    fs::create_dir_all(ws.join("src")).unwrap();
    let esparso = ws.join("src/esparso.ts");
    fs::File::create(&esparso)
        .unwrap()
        .set_len(2 * workspace::TETO_ARQUIVO)
        .unwrap();
    fs::set_permissions(&esparso, fs::Permissions::from_mode(0o000)).unwrap();
    let l = workspace::ler_editaveis(&ws, &["src/".to_string()]);
    assert_eq!(l.notas, ["ACIMA-DO-TETO src/esparso.ts"]);
    assert!(!l.grande);
}

#[test]
fn validacao_do_kept() {
    let cena = Cena::nova();
    let raizes = vec![cena.tmpdir().canonicalize().unwrap()];
    // O nome do macOS e o do Linux, em qualquer host.
    for nome in ["e-Abc123", "claude-eval-Xy9zQ1"] {
        let ok = cena.tmpdir().join(nome);
        fs::create_dir(&ok).unwrap();
        assert!(workspace::kept_valido(&ok, &raizes), "{nome}");
    }
    let recusados = [
        ("x-Abc", true),
        ("e-", true),
        ("e-a.b", true),
        ("e-naoexiste", false),
        ("claude-evil-x", true),
        ("claude-eval-", true),
        ("claude-eval-a/b", true),
    ];
    for (nome, criar) in recusados {
        let p = cena.tmpdir().join(nome);
        if criar {
            fs::create_dir_all(&p).unwrap();
        }
        assert!(!workspace::kept_valido(&p, &raizes), "{nome}");
    }
    // Nome e tipo válidos, pai errado: pela régua do pai, e só por ela.
    let no_home = cena.home().join("e-abc");
    fs::create_dir_all(&no_home).unwrap();
    assert!(
        !workspace::kept_valido(&no_home, &raizes),
        "pai fora de /tmp e de $TMPDIR"
    );
    let sobe = cena.tmpdir().join("../home/e-abc");
    assert!(
        !workspace::kept_valido(&sobe, &raizes),
        "`..` não engana a comparação por realpath"
    );
    let selado_link = cena.tmpdir().join("e-sl");
    fs::create_dir(&selado_link).unwrap();
    symlink(cena.home(), selado_link.join("sealed")).unwrap();
    assert!(
        !workspace::kept_valido(&selado_link, &raizes),
        "`sealed` que é link"
    );
    assert!(!workspace::kept_valido(Path::new("e-rel"), &raizes));
}

// --- amostra real do probe P1 (Claude Code 2.1.285, 2026-09-30) ------------
// testdata/p1 é a saída do P1 reduzida: caminhos do scratchpad trocados por
// /private/tmp/gf-eval-p1 e o ndjson convertido para o formato do scaffold
// gerado ({case, arm, ws, ts}); o probe gravava {case, ws, home, tmpdir, ts}.

fn amostra(nome: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("testdata/p1")
        .join(nome)
}

#[test]
fn amostra_p1_agregado_e_join() {
    let agregado: Agregado =
        serde_json::from_slice(&fs::read(amostra("aggregate-result.json")).unwrap()).unwrap();
    assert_eq!(agregado.schema_version, 1);
    assert_eq!(agregado.claude_version.as_deref(), Some("2.1.285"));
    let linhas: Vec<LinhaWs> = fs::read_to_string(amostra("workspaces.ndjson"))
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    let manifesto: Manifesto = serde_json::from_value(serde_json::json!({
        "schemaVersion": 1, "gfEvalVersion": "0.1.0",
        "pares": [
            {"id": "p1-base", "caso": "p1", "braco": "baseline"},
            {"id": "p1-matt", "caso": "p1", "braco": "matt"}
        ],
        "casos": {}, "bracos": {}
    }))
    .unwrap();
    let join = score::ligar(&manifesto, &agregado, &linhas);
    assert!(join.erros.is_empty(), "{:?}", join.erros);
    assert_eq!(join.ligadas.len(), 2);
    assert_eq!(
        join.ligadas[0].kept,
        Some(PathBuf::from("/private/tmp/e-C0mHym"))
    );
    assert_eq!(join.ligadas[1].par.braco, "matt");
    assert_eq!(
        join.ligadas[1].kept,
        Some(PathBuf::from("/private/tmp/e-LiUXHR"))
    );
    // Mesmo join com o ndjson invertido: a ordem não entra.
    let invertidas: Vec<LinhaWs> = linhas.into_iter().rev().collect();
    let join = score::ligar(&manifesto, &agregado, &invertidas);
    assert!(join.erros.is_empty());
    assert_eq!(
        join.ligadas[1].kept,
        Some(PathBuf::from("/private/tmp/e-LiUXHR"))
    );
}

#[test]
fn amostra_p1_tokens_e_expansao_do_slash() {
    let t = workspace::tokens_do_trace(&amostra("trace.jsonl")).unwrap();
    assert_eq!(
        (t.input, t.output, t.cache_read, t.cache_creation),
        (4, 110, 16630, 6043)
    );
    let cena = Cena::nova();
    let kept = cena.p("k");
    escrever(
        &kept.join("config/projects/-private-tmp-e-LiUXHR-home-cwd/s.jsonl"),
        &fs::read_to_string(amostra("session.jsonl")).unwrap(),
    );
    assert_eq!(
        workspace::skill_expandiu(&kept, "/mattpocock-skills:implement"),
        "sim"
    );
    assert_eq!(
        workspace::skill_expandiu(&kept, "/mattpocock-skills:tdd"),
        "não"
    );
    assert_eq!(workspace::skill_expandiu(&kept, ""), "n/a");
}

#[test]
fn expansao_do_slash_so_em_mensagem_de_usuario() {
    let cena = Cena::nova();
    let kept = cena.p("k");
    let s = kept.join("config/projects/p/s.jsonl");
    // O assistente citando o slash, e texto que não é JSON, não contam.
    escrever(
        &s,
        "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"<command-name>/x:y</command-name>\"}]}}\nlixo <command-name>/x:y</command-name>\n",
    );
    assert_eq!(workspace::skill_expandiu(&kept, "/x:y"), "não");
    escrever(
        &s,
        "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"<command-name>/x:y</command-name>\"}]}}\n",
    );
    assert_eq!(workspace::skill_expandiu(&kept, "/x:y"), "sim");
}

#[test]
fn expansao_do_slash_ilegivel_nao_vira_nao() {
    let cena = Cena::nova();
    // Sem `config/projects`: não houve o que ler.
    let kept = cena.p("k");
    fs::create_dir_all(&kept).unwrap();
    assert_eq!(workspace::skill_expandiu(&kept, "/x:y"), "ilegível");
    // Transcript que não abre (modo 000) e nenhum outro com `sim`.
    let s = kept.join("config/projects/p/s.jsonl");
    escrever(&s, "{}\n");
    fs::set_permissions(&s, fs::Permissions::from_mode(0o000)).unwrap();
    let nao_abre = fs::File::open(&s).is_err(); // root abriria
    if nao_abre {
        assert_eq!(workspace::skill_expandiu(&kept, "/x:y"), "ilegível");
        // Um `sim` em outro transcript vence o ilegível.
        escrever(
            &kept.join("config/projects/p/t.jsonl"),
            "{\"type\":\"user\",\"message\":{\"content\":\"<command-name>/x:y</command-name>\"}}\n",
        );
        assert_eq!(workspace::skill_expandiu(&kept, "/x:y"), "sim");
        fs::remove_file(kept.join("config/projects/p/t.jsonl")).unwrap();
    }
    // Tudo lido, nada achado: aí sim `não`.
    fs::set_permissions(&s, fs::Permissions::from_mode(0o600)).unwrap();
    assert_eq!(workspace::skill_expandiu(&kept, "/x:y"), "não");
}

#[cfg(target_os = "macos")]
#[test]
fn macos_recusa_score_antes_de_executar_candidata() {
    let cena = Cena::nova();
    let r = rodada(&cena, &nada);
    let marcador = cena.p("executou-candidata");
    let a = fabricar_run(
        &cena,
        &r,
        "t1--plug",
        &|ws| {
            escrever(
                &ws.join("src/novo.ts"),
                &format!(
                    "require('fs').writeFileSync({:?}, 'rodou');",
                    marcador.to_str().unwrap()
                ),
            );
        },
        None,
    );
    agregado(&r, &[&a]);
    let o = std::process::Command::new(bin())
        .args(["score", "--run", r.to_str().unwrap(), "--eval-parcial"])
        .env_clear()
        .env("PATH", env::var_os("PATH").unwrap())
        .env("TMPDIR", cena.tmpdir())
        .env("HOME", cena.home())
        .output()
        .unwrap();
    assert_eq!(o.status.code(), Some(2), "{}", stderr(&o));
    assert!(
        tem_linha(&o, "SANDBOX-MACOS-NAO-SUPORTADO"),
        "{}",
        stderr(&o)
    );
    assert!(!marcador.exists());
    assert!(!r.join("score.json").exists());
    assert_eq!(modo(&a.kept.join("sealed")), 0o000);
}
