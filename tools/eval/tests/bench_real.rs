//! O bench versionado: `bench.yaml` e `arm.yaml` carregam, e o grader
//! `ran-tests` casa o `tool_use` de Bash com `bun test` no formato do trace
//! (JSON compacto, aspas internas escapadas). O regex roda no motor de
//! JavaScript do `bun`, o mesmo tipo de regex que o grader do eval usa.

mod comum;

use comum::raiz_repo;
use std::process::Command;

fn padrao() -> String {
    let texto =
        std::fs::read_to_string(raiz_repo().join("evals/bench/b1-cupom/graders/ran-tests.md"))
            .unwrap();
    let frontmatter = texto.split("---").nth(1).unwrap();
    let v: serde_yaml::Value = serde_yaml::from_str(frontmatter).unwrap();
    assert_eq!(v["type"], serde_yaml::Value::from("regex"));
    assert_eq!(v["target"], serde_yaml::Value::from("trace"));
    v["pattern"].as_str().unwrap().to_string()
}

fn casa(linhas: &[&str]) -> Vec<bool> {
    let o = Command::new(gf_eval::no_path("bun").expect("bun no PATH"))
        .args([
            "-e",
            "const re = new RegExp(process.env.P); for (const l of JSON.parse(process.env.L)) console.log(re.test(l) ? 1 : 0);",
        ])
        .env("P", padrao())
        .env("L", serde_json::to_string(linhas).unwrap())
        .output()
        .unwrap();
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));
    String::from_utf8(o.stdout)
        .unwrap()
        .lines()
        .map(|l| l == "1")
        .collect()
}

#[test]
fn grader_casa_bash_com_bun_test() {
    let sim = [
        r#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"bun test","description":"roda"},"caller":{"type":"direct"}}]}}"#,
        r#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"cd \"src\" && bun test ./cupom.test.ts"}}]}}"#,
        r#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t3","name":"Bash","input":{"description":"roda \"tudo\"","timeout":60000,"command":"bun test 2>&1 | tail"}}]}}"#,
    ];
    assert_eq!(casa(&sim), [true, true, true]);
}

#[test]
fn grader_nao_casa_outro_comando_nem_outra_ferramenta() {
    let nao = [
        r#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"bun run build","description":"depois bun test"}}]}}"#,
        r#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"/w/bun test.md"}}]}}"#,
        r#"{"type":"assistant","message":{"content":[{"type":"text","text":"vou rodar bun test"}]}}"#,
    ];
    assert_eq!(casa(&nao), [false, false, false]);
}

#[test]
fn bracos_versionados_carregam() {
    let arms = gf_eval::arms::todos(&raiz_repo().join("evals/arms")).unwrap();
    let matt = arms.iter().find(|a| a.name == "matt").unwrap();
    assert_eq!(
        matt.sha.as_deref(),
        Some("6acc160e4e0cd062dbbbd7a1b26ae92855edf07e")
    );
    assert_eq!(matt.invoke, "/mattpocock-skills:implement");
    let plugin = matt.plugin.as_ref().unwrap();
    assert_eq!(
        (plugin.name.as_str(), plugin.version.as_str()),
        ("mattpocock-skills", "1.2.3")
    );
    assert!(
        arms.iter()
            .any(|a| a.name == "baseline" && a.invoke.is_empty())
    );
}
