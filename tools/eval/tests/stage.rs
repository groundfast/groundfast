//! `stage`: a suíte gerada, as recusas antes de escrever `R`, o scaffold
//! autocontido e a garantia de que nada de oculto, solução ou mutante vaza.

mod comum;

use comum::*;
use gf_eval::stage::{AFK, DELIMITADOR};
use serde_yaml::Value;
use std::{
    fs,
    os::unix::fs::symlink,
    path::{Path, PathBuf},
    process::Command,
};
use walkdir::WalkDir;

fn yaml(p: &Path) -> Value {
    serde_yaml::from_str(&fs::read_to_string(p).unwrap()).unwrap()
}

#[test]
fn gera_suite_manifesto_e_bracos() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let (a, sha) = bracos(&cena);
    let (r, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let suite = r.join("suite");

    let plugin: serde_json::Value =
        serde_json::from_slice(&fs::read(suite.join(".claude-plugin/plugin.json")).unwrap())
            .unwrap();
    assert_eq!(plugin["name"], "gf-eval-suite");

    let base = yaml(&suite.join("evals/t1--baseline/case.yaml"));
    assert_eq!(base["schema_version"], Value::from("1.1"));
    assert_eq!(base["name"], Value::from("t1--baseline"));
    assert_eq!(base["runs"], Value::from(1));
    assert!(
        base.get("plugins").is_none(),
        "baseline carrega o plugin vazio da suíte"
    );
    assert_eq!(
        base["context"]["scaffold_script"],
        Value::from("scaffold.sh")
    );
    assert_eq!(base["execution"]["max_turns"], Value::from(5));
    assert_eq!(base["execution"]["timeout_seconds"], Value::from(60));
    assert_eq!(
        base["execution"]["allowed_tools"],
        serde_yaml::from_str::<Value>("[Read, Glob, Grep, Skill, TodoWrite]").unwrap()
    );
    assert_eq!(base["execution"]["append_system_prompt"], Value::from(AFK));
    assert_eq!(
        base["tags"],
        serde_yaml::from_str::<Value>("[gf-eval, t1, baseline]").unwrap()
    );

    let plug = yaml(&suite.join("evals/t1--plug/case.yaml"));
    assert_eq!(
        plug["plugins"],
        serde_yaml::from_str::<Value>("['../../arms/plug']").unwrap()
    );
    // O texto AFK é o mesmo nos dois braços.
    assert_eq!(
        plug["execution"]["append_system_prompt"],
        base["execution"]["append_system_prompt"]
    );

    assert_eq!(
        fs::read_to_string(suite.join("evals/t1--baseline/prompt.md")).unwrap(),
        "Crie triplo em src/novo.ts.\n"
    );
    assert_eq!(
        fs::read_to_string(suite.join("evals/t1--plug/prompt.md")).unwrap(),
        "/plug-skills:implement Crie triplo em src/novo.ts.\n"
    );
    assert!(suite.join("evals/t1--plug/graders/g.md").is_file());

    let braco = suite.join("arms/plug");
    assert!(braco.join(".claude-plugin/plugin.json").is_file());
    assert!(braco.join("skills/implement/SKILL.md").is_file());
    assert_eq!(
        fs::read_link(braco.join("AGENTS.md")).unwrap(),
        PathBuf::from("CLAUDE.md")
    );
    assert!(!braco.join("fora.md").exists() && !braco.join("fora.md").is_symlink());
    assert!(!braco.join(".git").exists());
    assert!(!braco.join("node_modules").exists());
    assert!(!suite.join("arms/baseline").exists());
    assert!(
        tem_linha(
            &o,
            &format!(
                "SYMLINK-IGNORADO {}",
                a.join(".cache/plug/fora.md").display()
            )
        ),
        "{}",
        stderr(&o)
    );

    let m: serde_json::Value =
        serde_json::from_slice(&fs::read(r.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(m["schemaVersion"], 1);
    assert_eq!(m["pares"][0]["id"], "t1--baseline");
    assert_eq!(m["pares"][1]["id"], "t1--plug");
    assert_eq!(m["bracos"]["plug"]["sha"], sha.as_str());
    assert!(
        m["casos"]["t1"]["fixtureHash"]
            .as_str()
            .unwrap()
            .starts_with("fnv1a64:")
    );
    assert!(
        m["casos"]["t1"]["benchHash"]
            .as_str()
            .unwrap()
            .starts_with("fnv1a64:")
    );
    assert_eq!(m["casos"]["t1"]["f2p"], serde_json::json!(["t1"]));
    assert_eq!(m["casos"]["t1"]["p2p"], serde_json::json!(["base"]));
}

#[test]
fn filtro_de_braco() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    let (r, o) = encenar(&cena, &b, &a, &["--arm", "nenhum"]);
    assert_eq!(o.status.code(), Some(2));
    assert!(tem_linha(&o, "BRACO-DESCONHECIDO nenhum"), "{}", stderr(&o));
    assert!(!r.exists());
    let (r, o) = encenar(&cena, &b, &a, &["--arm", "baseline"]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert!(r.join("suite/evals/t1--baseline").is_dir());
    assert!(!r.join("suite/evals/t1--plug").exists());
    assert!(!r.join("suite/arms").exists());
}

#[test]
fn saida_existente_e_recusada_sem_tocar() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    escrever(&cena.p("R/meu.txt"), "não mexa\n");
    let (r, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(2));
    assert!(
        tem_linha(&o, &format!("SAIDA-EXISTE {}", r.display())),
        "{}",
        stderr(&o)
    );
    assert_eq!(fs::read_dir(&r).unwrap().count(), 1);
}

#[test]
fn template_invalido_nao_cria_saida() {
    for template in [
        "Crie triplo.\n",
        "Crie {{invoke}} triplo.\n",
        "{{invoke}}Crie {{invoke}}.\n",
    ] {
        let cena = Cena::nova();
        let (b, a) = bench_e_bracos(&cena);
        escrever(&b.join("t1/prompt.md"), template);
        let (r, o) = encenar(&cena, &b, &a, &[]);
        assert_eq!(o.status.code(), Some(1), "{template}");
        assert!(tem_linha(&o, "TEMPLATE-INVALIDO t1"), "{}", stderr(&o));
        assert!(!r.exists(), "stage recusado não deixa R pela metade");
    }
}

#[test]
fn braco_sem_cache() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    fs::rename(a.join(".cache/plug"), cena.p("guardado")).unwrap();
    let (r, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "BRACO-AUSENTE plug"), "{}", stderr(&o));
    assert!(!r.exists());
}

#[test]
fn cache_em_outro_sha_diverge() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    let cache = a.join(".cache/plug");
    escrever(&cache.join("CLAUDE.md"), "mudou\n");
    git(&cache, &["commit", "-qam", "outro"]);
    let (r, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "BRACO-PIN-DIVERGE plug"), "{}", stderr(&o));
    assert!(!r.exists());
}

#[test]
fn plugin_json_com_outra_versao_diverge() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    trocar(&a.join("plug/arm.yaml"), "version: 0.1.0", "version: 0.2.0");
    let (_, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(1));
    assert!(tem_linha(&o, "BRACO-PIN-DIVERGE plug"), "{}", stderr(&o));
}

#[test]
fn cache_sujo_no_mesmo_sha_e_recusado() {
    // Arquivo mudado sem commit, arquivo novo e arquivo ignorado: o HEAD
    // continua no pin, mas a cópia levaria o que não é o pin.
    for nome in ["mudado", "novo", "ignorado"] {
        let cena = Cena::nova();
        let (b, a) = bench_e_bracos(&cena);
        let c = a.join(".cache/plug");
        match nome {
            "mudado" => escrever(&c.join("CLAUDE.md"), "mudou sem commit\n"),
            "novo" => escrever(&c.join("skills/extra/SKILL.md"), "fora do pin\n"),
            _ => {
                escrever(&c.join(".git/info/exclude"), "segredo.md\n");
                escrever(&c.join("segredo.md"), "ignorado\n");
            }
        }
        let (r, o) = encenar(&cena, &b, &a, &[]);
        assert_eq!(o.status.code(), Some(1), "{nome}: {}", stderr(&o));
        assert!(tem_linha(&o, "CACHE-SUJO plug"), "{nome}: {}", stderr(&o));
        assert!(!r.exists(), "{nome}");
    }
}

/// Cena com `rel` escrito no cache do braço `plug`, commitado e pinado.
fn braco_com(rel: &str, conteudo: &str) -> (Cena, PathBuf, PathBuf) {
    let cena = Cena::nova();
    let b = bench(&cena);
    let (a, sha) = bracos(&cena);
    let cache = a.join(".cache/plug");
    escrever(&cache.join(rel), conteudo);
    git(&cache, &["add", "-A"]);
    git(&cache, &["commit", "-qm", "com hook"]);
    trocar(
        &a.join("plug/arm.yaml"),
        &sha,
        &git(&cache, &["rev-parse", "HEAD"]),
    );
    (cena, b, a)
}

#[test]
fn symlink_interno_md_nao_esconde_hooks_em_alvo_txt() {
    let cena = Cena::nova();
    let b = bench(&cena);
    let (a, sha) = bracos(&cena);
    let cache = a.join(".cache/plug");
    escrever(
        &cache.join("payload.txt"),
        "---\nname: implement\nhooks:\n  PreToolUse: []\n---\ncorpo\n",
    );
    fs::remove_file(cache.join("skills/implement/SKILL.md")).unwrap();
    symlink("../../payload.txt", cache.join("skills/implement/SKILL.md")).unwrap();
    git(&cache, &["add", "-A"]);
    git(&cache, &["commit", "-qm", "hook no symlink"]);
    trocar(
        &a.join("plug/arm.yaml"),
        &sha,
        &git(&cache, &["rev-parse", "HEAD"]),
    );
    for arms in [a.clone(), a.join("../arms")] {
        let (r, o) = encenar(&cena, &b, &arms, &[]);
        assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
        assert!(tem_linha(&o, "BRACO-COM-HOOK plug"), "{}", stderr(&o));
        assert!(!r.exists());
    }
}

#[test]
fn braco_com_hook_ou_mcp_e_recusado() {
    // Hook e servidores MCP e LSP de plugin rodam fora do sandbox do eval: o
    // braço sai antes de `R` existir, mesmo commitado no pin.
    let manifesto =
        |extra: &str| format!("{{\"name\":\"plug-skills\",\"version\":\"0.1.0\",{extra}}}\n");
    let com_hooks =
        |nome: &str| format!("---\nname: {nome}\nhooks:\n  PreToolUse: []\n---\ncorpo\n");
    let variantes = [
        ("hooks/hooks.json", "{}\n".to_string()),
        (".mcp.json", "{}\n".to_string()),
        (".lsp.json", "{}\n".to_string()),
        (
            ".claude-plugin/plugin.json",
            manifesto("\"hooks\":\"./h.json\""),
        ),
        (".claude-plugin/plugin.json", manifesto("\"mcpServers\":{}")),
        (".claude-plugin/plugin.json", manifesto("\"lspServers\":{}")),
        ("skills/implement/SKILL.md", com_hooks("implement")),
        ("commands/revisa.md", com_hooks("revisa")),
        ("agents/sub/revisor.md", com_hooks("revisor")),
        // Frontmatter que o `serde_yaml` recusa (`: ` no valor) com `hooks`.
        (
            "skills/outra/SKILL.md",
            "---\nname: a: b\nhooks: {}\n---\n".to_string(),
        ),
        // `hooks` que só chega ao topo pela chave de merge.
        (
            "skills/merge/SKILL.md",
            "---\nbase: &b\n  hooks: {}\n<<: *b\nname: merge\n---\n".to_string(),
        ),
    ];
    for (rel, conteudo) in variantes {
        let (cena, b, a) = braco_com(rel, &conteudo);
        let (r, o) = encenar(&cena, &b, &a, &[]);
        assert_eq!(o.status.code(), Some(1), "{rel} {conteudo}: {}", stderr(&o));
        assert_eq!(
            linhas_stderr(&o),
            ["BRACO-COM-HOOK plug"],
            "{rel} {conteudo}"
        );
        assert!(!r.exists(), "{rel}");
    }
    // `hooks` aninhado ou no corpo não é a chave de topo do frontmatter.
    let (cena, b, a) = braco_com(
        "skills/implement/SKILL.md",
        "---\nname: implement\nmetadata:\n  hooks: sim\n---\nhooks: no corpo\n",
    );
    let (_, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
}

#[test]
fn saida_com_aspas_e_recusada() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    let r = cena.p("R'x");
    let o = encenar_em(&cena, &r, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(2), "{}", stderr(&o));
    assert!(
        tem_linha(
            &o,
            &format!(
                "SAIDA-CAMINHO-INVALIDO {}",
                r.join("workspaces.ndjson").display()
            )
        ),
        "{}",
        stderr(&o)
    );
    assert!(!r.exists());
}

#[test]
fn fixture_que_nao_cabe_num_heredoc_aborta() {
    let colide = format!("const a = 1;\n{DELIMITADOR}\n");
    let casos = [
        ("x.ts", colide.as_str(), "HEREDOC-COLIDE t1 src/x.ts"),
        ("y.ts", "const b = 2;", "FIXTURE-SEM-NL-FINAL t1 src/y.ts"),
    ];
    for (arquivo, conteudo, linha) in casos {
        let cena = Cena::nova();
        let (b, a) = bench_e_bracos(&cena);
        escrever(&b.join("t1/fixture/src").join(arquivo), conteudo);
        let (r, o) = encenar(&cena, &b, &a, &[]);
        assert_eq!(o.status.code(), Some(1), "{linha}");
        assert!(tem_linha(&o, linha), "{}", stderr(&o));
        assert!(!r.exists());
    }
}

#[test]
fn hardlink_na_fixture_e_recusado() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    // O outro nome do arquivo mora fora do bench: mexer nele mudaria a fixture.
    fs::hard_link(b.join("t1/fixture/src/m.ts"), cena.p("outro-nome.ts")).unwrap();
    let (r, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(1), "{}", stderr(&o));
    assert!(
        tem_linha(&o, "HARDLINK-RECUSADO t1 fixture/src/m.ts"),
        "{}",
        stderr(&o)
    );
    assert!(!r.exists());
}

/// Linhas distintivas de um arquivo: as que não existem em lugar nenhum da
/// fixture (import de `bun:test`, por exemplo, existe nos dois).
fn linhas_proprias(conteudo: &str, fixture: &str) -> Vec<String> {
    conteudo
        .lines()
        .map(str::trim)
        .filter(|l| l.len() >= 12 && !fixture.contains(*l))
        .map(String::from)
        .collect()
}

/// O conteúdo de oculto, solução e mutante não aparece em nenhum arquivo de `R`.
fn sem_vazamento(caso_dir: &Path, r: &Path) {
    let mut fixture = String::new();
    for e in WalkDir::new(caso_dir.join("fixture"))
        .into_iter()
        .flatten()
        .filter(|e| e.file_type().is_file())
    {
        fixture += &fs::read_to_string(e.path()).unwrap();
    }
    let mut segredos: Vec<(PathBuf, String)> = Vec::new();
    for pasta in ["hidden", "mutants"] {
        for e in WalkDir::new(caso_dir.join(pasta))
            .into_iter()
            .flatten()
            .filter(|e| e.file_type().is_file())
        {
            segredos.push((
                e.path().to_path_buf(),
                fs::read_to_string(e.path()).unwrap(),
            ));
        }
    }
    segredos.push((
        caso_dir.join("solution.patch"),
        fs::read_to_string(caso_dir.join("solution.patch")).unwrap(),
    ));
    assert!(segredos.len() >= 3);
    let gerados: Vec<(PathBuf, String)> = WalkDir::new(r)
        .into_iter()
        .flatten()
        .filter(|e| e.file_type().is_file())
        .map(|e| {
            (
                e.path().to_path_buf(),
                String::from_utf8_lossy(&fs::read(e.path()).unwrap()).into_owned(),
            )
        })
        .collect();
    assert!(gerados.iter().any(|(p, _)| p.ends_with("scaffold.sh")));
    for (origem, conteudo) in &segredos {
        let proprias = linhas_proprias(conteudo, &fixture);
        assert!(
            !proprias.is_empty(),
            "{} sem linha distintiva",
            origem.display()
        );
        for (gerado, texto) in &gerados {
            assert!(
                !texto.contains(conteudo.trim()),
                "{} vazou inteiro em {}",
                origem.display(),
                gerado.display()
            );
            for l in &proprias {
                assert!(
                    !texto.contains(l.as_str()),
                    "linha de {} vazou em {}: {l}",
                    origem.display(),
                    gerado.display()
                );
            }
        }
    }
}

#[test]
fn ocultos_solucao_e_mutantes_nao_vazam_na_suite_sintetica() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    let (r, o) = encenar(&cena, &b, &a, &[]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    sem_vazamento(&b.join("t1"), &r);
}

#[test]
fn ocultos_solucao_e_mutantes_nao_vazam_no_bench_real() {
    let cena = Cena::nova();
    let raiz = raiz_repo();
    let (r, o) = encenar(
        &cena,
        &raiz.join("evals/bench"),
        &raiz.join("evals/arms"),
        &["--arm", "baseline"],
    );
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    sem_vazamento(&raiz.join("evals/bench/b1-cupom"), &r);
}

#[test]
fn scaffold_reproduz_a_fixture_com_commit_deterministico() {
    let cena = Cena::nova();
    let raiz = raiz_repo();
    let (r, o) = encenar(
        &cena,
        &raiz.join("evals/bench"),
        &raiz.join("evals/arms"),
        &["--arm", "baseline"],
    );
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let scaffold = r.join("suite/evals/b1-cupom--baseline/scaffold.sh");
    let fixture = gf_eval::tree::ler(&raiz.join("evals/bench/b1-cupom/fixture")).unwrap();
    let mut heads = Vec::new();
    let mut wss = Vec::new();
    for nome in ["a", "b"] {
        let ws = cena.p(nome).join("home/cwd");
        fs::create_dir_all(&ws).unwrap();
        fs::create_dir_all(cena.p(nome).join("tmp")).unwrap();
        let o = rodar_scaffold(
            &scaffold,
            &ws,
            &cena.p(nome).join("home"),
            &cena.p(nome).join("tmp"),
        );
        assert!(o.status.success(), "{}", stderr(&o));
        let mut escrito = gf_eval::tree::Arvore::new();
        for e in WalkDir::new(&ws)
            .into_iter()
            .filter_entry(|e| e.file_name() != ".git")
            .flatten()
        {
            if e.file_type().is_file() {
                let rel = gf_eval::tree::relativo(&ws, e.path()).unwrap();
                escrito.insert(rel, fs::read(e.path()).unwrap());
            }
        }
        assert_eq!(
            escrito, fixture,
            "o scaffold reproduz a fixture byte a byte"
        );
        assert_eq!(git(&ws, &["status", "--porcelain"]), "", "tudo commitado");
        assert_eq!(
            git(&ws, &["log", "-1", "--format=%an|%ae|%cn|%ce|%at|%ct"]),
            "gf-eval|gf-eval@example.invalid|gf-eval|gf-eval@example.invalid|1767225600|1767225600",
            "autor, committer e datas fixos, não os da máquina"
        );
        heads.push(git(&ws, &["rev-parse", "HEAD"]));
        wss.push(ws.canonicalize().unwrap());
    }
    assert_eq!(heads[0], heads[1], "commit base determinístico");
    let linhas: Vec<serde_json::Value> = fs::read_to_string(r.join("workspaces.ndjson"))
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    assert_eq!(linhas.len(), 2);
    for (linha, ws) in linhas.iter().zip(&wss) {
        assert_eq!(linha["case"], "b1-cupom");
        assert_eq!(linha["arm"], "baseline");
        assert_eq!(linha["ws"], ws.to_str().unwrap());
        assert!(linha["ts"].as_str().unwrap().ends_with('Z'));
        assert_eq!(linha.as_object().unwrap().len(), 4);
    }
}

#[test]
fn ndjson_escapa_workspace_hostil() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    let (r, o) = encenar(&cena, &b, &a, &["--arm", "baseline"]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    let ws = cena.p("aspas\" barra\\ tab\t nl\n fim");
    fs::create_dir_all(&ws).unwrap();
    let o = rodar_scaffold(
        &r.join("suite/evals/t1--baseline/scaffold.sh"),
        &ws,
        &cena.home(),
        &cena.tmpdir(),
    );
    assert!(o.status.success(), "{}", stderr(&o));
    let texto = fs::read_to_string(r.join("workspaces.ndjson")).unwrap();
    assert_eq!(
        texto.lines().count(),
        1,
        "uma linha por scaffold, mesmo com \\n no caminho"
    );
    let linha: serde_json::Value = serde_json::from_str(texto.trim_end()).unwrap();
    assert_eq!(linha["ws"], ws.canonicalize().unwrap().to_str().unwrap());
}

#[test]
fn scaffold_que_falha_ja_deixou_o_rastro() {
    let cena = Cena::nova();
    let (b, a) = bench_e_bracos(&cena);
    let (r, _) = encenar(&cena, &b, &a, &["--arm", "baseline"]);
    // Só `date` no PATH: o scaffold morre no primeiro `mkdir`, e a linha do
    // ndjson tem de estar escrita antes dele.
    let bin = cena.p("pouco");
    fs::create_dir(&bin).unwrap();
    symlink(gf_eval::no_path("date").unwrap(), bin.join("date")).unwrap();
    let ws = cena.p("ws");
    fs::create_dir(&ws).unwrap();
    // `bash` por caminho absoluto: com PATH trocado, o Command procura nele.
    let o = Command::new(gf_eval::no_path("bash").unwrap())
        .arg(r.join("suite/evals/t1--baseline/scaffold.sh"))
        .current_dir(&ws)
        .env_clear()
        .env("PATH", &bin)
        .env("HOME", cena.home())
        .output()
        .unwrap();
    assert!(!o.status.success(), "sem mkdir o scaffold falha");
    assert!(
        !ws.join("src").exists(),
        "falhou antes de escrever a fixture"
    );
    let linha: serde_json::Value = serde_json::from_str(
        fs::read_to_string(r.join("workspaces.ndjson"))
            .unwrap()
            .trim_end(),
    )
    .unwrap();
    assert_eq!(linha["ws"], ws.canonicalize().unwrap().to_str().unwrap());
}

#[test]
fn arms_imprime_tsv() {
    let cena = Cena::nova();
    let (a, sha) = bracos(&cena);
    let o = cena.gf(&["arms", "--arms", a.to_str().unwrap()]);
    assert_eq!(o.status.code(), Some(0), "{}", stderr(&o));
    assert_eq!(
        String::from_utf8(o.stdout).unwrap(),
        format!("baseline\tbaseline\t\t\nplug\tgit\tfile:///nao/usado\t{sha}\n")
    );
    let raiz = raiz_repo();
    let o = cena.gf(&["arms", "--arms", raiz.join("evals/arms").to_str().unwrap()]);
    assert_eq!(
        String::from_utf8(o.stdout).unwrap(),
        "baseline\tbaseline\t\t\nmatt\tgit\thttps://github.com/mattpocock/skills\t6acc160e4e0cd062dbbbd7a1b26ae92855edf07e\n"
    );
}

#[test]
fn arm_yaml_com_campo_desconhecido_e_recusado() {
    let cena = Cena::nova();
    let (a, _) = bracos(&cena);
    trocar(
        &a.join("plug/arm.yaml"),
        "license: MIT\n",
        "license: MIT\nextra: 1\n",
    );
    let o = cena.gf(&["arms", "--arms", a.to_str().unwrap()]);
    assert_eq!(o.status.code(), Some(1));
    assert!(stderr(&o).starts_with("BRACO-INVALIDO "), "{}", stderr(&o));
}
