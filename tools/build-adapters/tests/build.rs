use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
    sync::atomic::{AtomicUsize, Ordering},
};

const HOSTS: [&str; 5] = ["claude", "pi", "codex", "cursor", "agy"];

fn build(root: &Path, check: bool) -> Result<(), String> {
    let mut command = Command::new(env!("CARGO_BIN_EXE_gf-build"));
    command.arg("--root").arg(root);
    if check {
        command.arg("--check");
    }
    let output = command.output().unwrap();
    if output.status.success() {
        Ok(())
    } else {
        Err(format!(
            "{}{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        ))
    }
}

static NEXT: AtomicUsize = AtomicUsize::new(0);
struct Fixture(PathBuf);
impl Fixture {
    fn new() -> Self {
        let root = std::env::temp_dir().join(format!(
            "gf-build-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&root).unwrap();
        let fixture = Self(root);
        fixture.put("package.json", "{\"version\":\"0.8.0\"}\n");
        fixture.put("scripts/shared.sh", "#!/bin/sh\nprintf shared\n");
        fixture.put("references/shared.md", "Referência compartilhada\n");
        for host in HOSTS {
            let template =
                Path::new(env!("CARGO_MANIFEST_DIR")).join(format!("../../plugins/{host}/host.md"));
            fixture.put(
                &format!("plugins/{host}/host.md"),
                &fs::read_to_string(template).unwrap(),
            );
            let relative = match host {
                "pi" => "package.json".to_string(),
                "agy" => "plugin.json".to_string(),
                _ => format!(".{host}-plugin/plugin.json"),
            };
            fixture.put(
                &format!("plugins/{host}/{relative}"),
                if host == "agy" {
                    "{\"name\":\"groundfast\",\"version\":\"0.1.0\"}"
                } else {
                    "{\"name\":\"groundfast\",\"version\":\"0.1.0\",\"description\":\"Fixture\",\"author\":{\"name\":\"Groundfast\"}}"
                },
            );
        }
        fixture.put(".claude-plugin/marketplace.json", "{\"name\":\"fixture\",\"plugins\":[{\"name\":\"groundfast\",\"version\":\"0.1.0\"},{\"name\":\"other\",\"version\":\"9.0.0\"}]}");
        for n in 0..10 {
            fixture.put(&format!("skills/skill-{n}/SKILL.md"), &format!("---\nname: skill-{n}\ndescription: Exercita a geração quando solicitado.\nmetadata:\n  invocation: {}\n  bootstrap: state.sh\n  argument-hint: '[issue]'\n---\n# Corpo canônico\n\nLeia references/local.md.\n", if n % 2 == 0 { "user" } else { "model" }));
            fixture.put(
                &format!("skills/skill-{n}/scripts/state.sh"),
                "#!/bin/sh\nprintf state\n",
            );
            fixture.put(
                &format!("skills/skill-{n}/scripts/state.test.sh"),
                "não distribuir\n",
            );
            fixture.put(
                &format!("skills/skill-{n}/scripts/nested/testdata/secret.txt"),
                "não distribuir\n",
            );
            fixture.put(
                &format!("skills/skill-{n}/references/local.md"),
                "Conteúdo local\n",
            );
            fixture.put(&format!("skills/skill-{n}/assets/icon.svg"), "<svg/>\n");
        }
        fixture
    }
    fn put(&self, relative: &str, content: &str) {
        let path = self.0.join(relative);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, content).unwrap();
    }
    fn read(&self, relative: &str) -> String {
        fs::read_to_string(self.0.join(relative)).unwrap()
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}
fn front(text: &str) -> serde_yaml::Value {
    serde_yaml::from_str(
        text.strip_prefix("---\n")
            .unwrap()
            .split_once("\n---\n")
            .unwrap()
            .0,
    )
    .unwrap()
}

#[test]
fn ten_skills_five_hosts_translation_versions_and_idempotence() {
    let f = Fixture::new();
    assert!(build(&f.0, true).is_err());
    assert!(!f.0.join("plugins/claude/skills").exists());
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
    for host in HOSTS {
        assert_eq!(
            fs::read_dir(f.0.join(format!("plugins/{host}/skills")))
                .unwrap()
                .count(),
            10
        );
        assert!(
            f.0.join(format!("plugins/{host}/scripts/shared.sh"))
                .is_file()
        );
        assert!(
            f.0.join(format!("plugins/{host}/references/shared.md"))
                .is_file()
        );
        for n in 0..10 {
            let dir = format!("plugins/{host}/skills/skill-{n}");
            let text = f.read(&format!("{dir}/SKILL.md"));
            let fields = front(&text);
            assert_eq!(fields["name"].as_str(), Some(format!("skill-{n}").as_str()));
            assert_eq!(fields["metadata"]["bootstrap"].as_str(), Some("state.sh"));
            assert!(text.ends_with("# Corpo canônico\n\nLeia references/local.md.\n"));
            assert!(text.contains("/scripts/state.sh") || text.contains("`scripts/state.sh`"));
            assert_eq!(
                fields["disable-model-invocation"].as_bool(),
                if n % 2 == 0 && ["claude", "pi", "cursor"].contains(&host) {
                    Some(true)
                } else {
                    None
                }
            );
            assert_eq!(
                fields["argument-hint"].as_str(),
                if host == "claude" {
                    Some("[issue]")
                } else {
                    None
                }
            );
            assert_eq!(
                fields["description"]
                    .as_str()
                    .unwrap()
                    .starts_with("Use somente"),
                host == "agy" && n % 2 == 0
            );
            let policy = f.0.join(format!("{dir}/agents/openai.yaml"));
            assert_eq!(policy.exists(), host == "codex" && n % 2 == 0);
            if policy.exists() {
                assert!(
                    fs::read_to_string(policy)
                        .unwrap()
                        .contains("allow_implicit_invocation: false")
                );
            }
            assert!(!f.0.join(format!("{dir}/scripts/state.test.sh")).exists());
            assert!(!f.0.join(format!("{dir}/scripts/nested/testdata")).exists());
            assert_eq!(f.read(&format!("{dir}/assets/icon.svg")), "<svg/>\n");
        }
    }
    let manifest: serde_json::Value =
        serde_json::from_str(&f.read("plugins/pi/package.json")).unwrap();
    assert_eq!(manifest["version"], "0.8.0");
    assert_eq!(manifest["description"], "Fixture");
    let market: serde_json::Value =
        serde_json::from_str(&f.read(".claude-plugin/marketplace.json")).unwrap();
    assert_eq!(market["plugins"][0]["version"], "0.8.0");
    assert_eq!(market["plugins"][1]["version"], "9.0.0");
    let agy: serde_json::Value = serde_json::from_str(&f.read("plugins/agy/plugin.json")).unwrap();
    assert_eq!(
        agy["$schema"],
        "https://antigravity.google/schemas/v1/plugin.json"
    );
    assert!(agy.get("version").is_none());
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
}

#[test]
fn detects_and_repairs_drift_obsolete_files_and_policy() {
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    f.put("plugins/pi/skills/skill-0/SKILL.md", "edição manual\n");
    f.put("plugins/codex/skills/obsolete/nested/old.txt", "velho\n");
    f.put("plugins/agy/references/stale.md", "velho\n");
    f.put("plugins/pi/keep.txt", "não gerado\n");
    let canonical = f
        .read("skills/skill-0/SKILL.md")
        .replace("invocation: user", "invocation: model");
    f.put("skills/skill-0/SKILL.md", &canonical);
    assert!(build(&f.0, true).is_err());
    assert_eq!(
        f.read("plugins/pi/skills/skill-0/SKILL.md"),
        "edição manual\n"
    );
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
    assert!(!f.0.join("plugins/codex/skills/obsolete").exists());
    assert!(
        !f.0.join("plugins/codex/skills/skill-0/agents/openai.yaml")
            .exists()
    );
    assert!(!f.0.join("plugins/agy/references/stale.md").exists());
    assert_eq!(f.read("plugins/pi/keep.txt"), "não gerado\n");
}

#[test]
fn repairs_file_occupying_skill_directory() {
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    fs::remove_dir_all(f.0.join("plugins/pi/skills/skill-0")).unwrap();
    f.put("plugins/pi/skills/skill-0", "sou um arquivo\n");
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
    assert!(f.0.join("plugins/pi/skills/skill-0/SKILL.md").is_file());
}

#[test]
fn repairs_directory_occupying_skill_file() {
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    let skill = f.0.join("plugins/pi/skills/skill-0/SKILL.md");
    fs::remove_file(&skill).unwrap();
    fs::create_dir(&skill).unwrap();
    fs::write(skill.join("junk.txt"), "lixo\n").unwrap();
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
    assert!(skill.is_file());
}

#[test]
fn stamps_groundfast_marketplace_version_when_missing() {
    let f = Fixture::new();
    f.put(
        ".claude-plugin/marketplace.json",
        "{\"name\":\"fixture\",\"plugins\":[{\"name\":\"groundfast\"},{\"name\":\"other\",\"version\":\"9.0.0\"}]}",
    );
    build(&f.0, false).unwrap();
    let market: serde_json::Value =
        serde_json::from_str(&f.read(".claude-plugin/marketplace.json")).unwrap();
    assert_eq!(market["plugins"][0]["version"], "0.8.0");
    assert_eq!(market["plugins"][1]["version"], "9.0.0");
}

#[test]
fn rejects_invalid_canonical_input_before_writing() {
    // Limites de description: 1024 no canônico, e 1024 também depois do prefixo
    // que o agy põe em skill só-usuário.
    let long = format!(
        "---\nname: skill-0\ndescription: {}\n---\ncorpo\n",
        "x".repeat(1025)
    );
    let agy_long = format!(
        "---\nname: skill-0\ndescription: {}\nmetadata:\n  invocation: user\n---\ncorpo\n",
        "x".repeat(1000)
    );
    for invalid in [
        long.as_str(),
        agy_long.as_str(),
        "---\nname: skill-0\ndescription: '  '\n---\ncorpo\n",
        "---\nname: skill-0\ndescription: ok\nmetadata:\n  argument-hint: \"a\\nb\"\n---\ncorpo\n",
        // Teste não vai para o adaptador: o bootstrap apontaria para o nada.
        "---\nname: skill-0\ndescription: ok\nmetadata:\n  bootstrap: state.test.sh\n---\ncorpo\n",
        "---\nname: skill-0\ndescription: ok\nunknown: true\n---\ncorpo\n",
        "---\nname: other\ndescription: ok\n---\ncorpo\n",
        "---\nname: skill-0\ndescription: ok\n---\n$ARGUMENTS\n",
        "---\nname: skill-0\ndescription: ok\n---\n${CLAUDE_SKILL_DIR}\n",
        "---\nname: skill-0\ndescription: ok\n---\n!`evil`\n",
        "---\nname: skill-0\ndescription: ok\n---\nrode /groundfast:pr\n",
        "---\nname: skill-0\ndescription: ok\n---\nveja /pr-review-toolkit:review-pr\n",
        "---\nname: skill-0\ndescription: ok\n---\no caractere ` e /groundfast:pr e ``x``\n",
        "---\nname: skill-0\ndescription: ok\n---\n```\n    ```\n```\n/groundfast:pr\n```\n",
        "---\nname: skill-0\ndescription: ok\n---\n```\nx\n   ```\n/groundfast:pr\n",
        "---\nname: skill-0\ndescription: ok\n---\n` a ``` /groundfast:pr\n\n`c`\n",
        "---\nname: skill-0\ndescription: ok\n---\n1. item\n\n   ```\n   x\n      ```\n/groundfast:pr\n",
        "---\nname: skill-0\ndescription: ok\n---\n```x` y\n/groundfast:pr\n",
        "---\nname: skill-0\ndescription: ok\n---\nescape \\` e /groundfast:pr e `x`\n",
        "---\nname: skill-0\ndescription: ok\n---\nx `a\n```\nc\n```\n/groundfast:pr `\n",
        "---\nname: skill-0\ndescription: ok\n---\no `\n```\nc\n```\np `\nq ` /groundfast:pr `\n",
        "---\nname: skill-0\ndescription: ok\n---\n`a\n\u{a0}\nb` /groundfast:pr `c`\n",
        "---\nname: skill-0\ndescription: ok\n---\n# `a\n- /groundfast:pr `\n",
        "---\nname: skill-0\ndescription: ok\n---\n- rode `x\n- depois /groundfast:pr e `y`\n",
        "---\nname: skill-0\ndescription: ok\n---\n# t `\na `b\nc` /groundfast:pr `d`\n",
        "---\nname: skill-0\ndescription: ok\n---\n- x `\n- a `b\n  c` /groundfast:pr `d`\n",
        "---\nname: skill-0\ndescription: ok\n---\nx `\r\r/groundfast:pr `\n",
        "---\nname: skill-0\ndescription: ok\n---\nx `\n***\n/groundfast:pr `\n",
        "---\nname: skill-0\ndescription: ok\n---\n```\nx\n```\u{a0}\n```\n/groundfast:pr\n```\n",
        "---\nname: skill-0\ndescription: ok\nmetadata:\n  invocation: invalid\n---\ncorpo\n",
        "---\nname: skill-0\ndescription: ok\nmetadata:\n  bootstrap: '../escape.sh'\n---\ncorpo\n",
    ] {
        let f = Fixture::new();
        f.put("skills/skill-0/SKILL.md", invalid);
        assert!(build(&f.0, false).is_err(), "{invalid}");
        assert!(!f.0.join("plugins/claude/skills").exists());
    }

    let f = Fixture::new();
    fs::remove_dir_all(f.0.join("skills")).unwrap();
    fs::create_dir(f.0.join("skills")).unwrap();
    assert!(build(&f.0, false).is_err(), "catálogo vazio deveria falhar");
}

#[test]
fn host_command_in_code_is_mention_not_invocation() {
    let f = Fixture::new();
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: ok\n---\nuse `/groundfast:pr` e\n```\n/pr-review-toolkit:review-pr\n```\n",
    );
    build(&f.0, false).expect("menção em span/fence é permitida");

    let f = Fixture::new();
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: ok\n---\nuse `` a ` /groundfast:pr `` e\n```\n/groundfast:pr\n   ```\n",
    );
    build(&f.0, false).expect("span duplo com crase dentro e fence fechado com 3 espaços");

    let f = Fixture::new();
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: ok\n---\nbarra dupla \\\\`/groundfast:pr` e ~~~ com `~~~x` dentro\n~~~sh `x`\n/groundfast:pr\n~~~\n",
    );
    build(&f.0, false).expect("\\\\ antes da crase não escapa; info string de ~~~ aceita crase");

    let f = Fixture::new();
    f.put("references/shared.md", "rode /groundfast:pr\n");
    assert!(
        build(&f.0, false).is_err(),
        "comando de host em references/ canônico deveria falhar"
    );
}

#[test]
fn rejects_bad_templates_and_overrides_before_writing() {
    for (path, content) in [
        ("plugins/agy/host.md", "{{#bootstrap}}\nunclosed\n"),
        ("plugins/agy/host.md", "{{missing}}\n"),
        ("plugins/agy/host.md", "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n"),
        ("plugins/agy/host.md", "   \n"),
        // Aninhado: fechar só o de dentro deixaria o de fora aberto sem ninguém ver.
        (
            "plugins/agy/host.md",
            "{{#bootstrap}}\n{{#invocation}}\nx\n{{/invocation}}\n",
        ),
        (
            "plugins/agy/host.md",
            "{{#bootstrap}}\nx\n{{/invocation}}\n",
        ),
        ("plugins/agy/overrides/skill-0.yml", "allowed-tools: Read\n"),
        ("plugins/agy/overrides/skill-0.yaml", "name: malicious\n"),
        (
            "plugins/claude/overrides/skill-0.yaml",
            "argument-hint: x\n",
        ),
        (
            "plugins/claude/overrides/skill-0.yaml",
            "disable-model-invocation: false\n",
        ),
        ("plugins/agy/overrides/absent.yaml", "allowed-tools: Read\n"),
        ("plugins/agy/plugin.json", "invalid json"),
        ("package.json", "{\"version\":\" \"}"),
        (
            "plugins/cursor/.cursor-plugin/plugin.json",
            "{\"name\":\"groundfast\"}",
        ),
    ] {
        let f = Fixture::new();
        f.put(path, content);
        assert!(build(&f.0, false).is_err(), "{path}: {content}");
        assert!(!f.0.join("plugins/claude/skills").exists());
    }
    // Manifest de host ausente não é "nada a carimbar": o adaptador sairia sem ele.
    let f = Fixture::new();
    fs::remove_file(f.0.join("plugins/claude/.claude-plugin/plugin.json")).unwrap();
    assert!(
        build(&f.0, false).is_err(),
        "manifest de host ausente deveria falhar"
    );

    let f = Fixture::new();
    f.put(
        "plugins/claude/overrides/skill-0.yaml",
        "allowed-tools: 'Bash(git status:*)'\n",
    );
    build(&f.0, false).unwrap();
    assert_eq!(
        front(&f.read("plugins/claude/skills/skill-0/SKILL.md"))["allowed-tools"].as_str(),
        Some("Bash(git status:*)")
    );
}

#[cfg(unix)]
#[test]
fn rejects_source_destination_and_manifest_symlinks() {
    use std::os::unix::fs::symlink;
    for relative in [
        "skills/skill-0/references/link",
        "plugins/pi/skills",
        "plugins/pi/overrides",
        ".agents",
    ] {
        let f = Fixture::new();
        symlink(f.0.join("references"), f.0.join(relative)).unwrap();
        assert!(build(&f.0, false).is_err(), "{relative}");
        assert_eq!(f.read("references/shared.md"), "Referência compartilhada\n");
        assert!(!f.0.join("plugins/claude/skills").exists());
    }
}

#[cfg(unix)]
#[test]
fn checks_executable_modes() {
    use std::os::unix::fs::PermissionsExt;
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    let script = f.0.join("plugins/pi/scripts/shared.sh");
    assert_ne!(
        fs::metadata(&script).unwrap().permissions().mode() & 0o111,
        0
    );
    fs::set_permissions(&script, fs::Permissions::from_mode(0o644)).unwrap();
    assert!(build(&f.0, true).is_err());
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
}

#[test]
fn cli_check_on_missing_canonical_tree_fails() {
    let result = std::process::Command::new(env!("CARGO_BIN_EXE_gf-build"))
        .args([
            "--root",
            Path::new(env!("CARGO_MANIFEST_DIR")).to_str().unwrap(),
            "--check",
        ])
        .output()
        .unwrap();
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("canônico ausente"));
}

#[test]
fn cli_check_detects_manual_edit_without_writing() {
    let f = Fixture::new();
    let run = |check: bool| {
        let mut command = std::process::Command::new(env!("CARGO_BIN_EXE_gf-build"));
        command.arg("--root").arg(&f.0);
        if check {
            command.arg("--check");
        }
        command.output().unwrap()
    };
    assert!(run(false).status.success());
    assert!(run(true).status.success());
    f.put("plugins/claude/skills/skill-0/SKILL.md", "editado à mão\n");
    assert!(!run(true).status.success());
    assert_eq!(
        f.read("plugins/claude/skills/skill-0/SKILL.md"),
        "editado à mão\n"
    );
    assert!(run(false).status.success());
    assert!(run(true).status.success());
}

#[test]
fn installed_host_validators_accept_generated_fixture() {
    let f = Fixture::new();
    f.put("plugins/codex/.codex-plugin/plugin.json", r#"{
        "name": "groundfast", "version": "0.1.0", "description": "Fixture",
        "skills": "./skills/", "author": {"name": "Groundfast"},
        "interface": {"displayName": "Groundfast", "shortDescription": "Build fixture",
          "longDescription": "Static fixture for adapter validation.", "developerName": "Groundfast",
          "category": "Developer tools", "capabilities": ["skills"], "defaultPrompt": ["Use the fixture skill."]}
    }"#);
    f.put(
        ".agents/plugins/marketplace.json",
        r#"{"name": "fixture", "plugins": [{"name": "groundfast", "source": {"source": "local", "path": "./plugins/codex"}}]}"#,
    );
    build(&f.0, false).unwrap();
    let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("validate-hosts.sh");
    let result = std::process::Command::new("bash")
        .arg(script)
        .arg(&f.0)
        .output()
        .unwrap();
    println!("{}", String::from_utf8_lossy(&result.stdout));
    eprintln!("{}", String::from_utf8_lossy(&result.stderr));
    assert!(
        result.status.success(),
        "validadores dos hosts reprovaram a fixture"
    );
}

#[test]
fn rejects_yaml_scalar_coercion() {
    let f = Fixture::new();
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: 123\n---\nCorpo\n",
    );
    assert!(
        build(&f.0, false).is_err(),
        "description numérica não é string"
    );
}

#[test]
fn rejects_description_truncated_by_yaml_comment() {
    // ` #` num scalar plain abre comentário YAML: o resto da description some.
    let f = Fixture::new();
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: Cuida do PR. Use ao dizer \"cuida do PR #N\" ou \"babysit\".\n---\nCorpo\n",
    );
    let err = build(&f.0, false).unwrap_err();
    assert!(err.contains("description plain com"), "{err}");
    assert!(!f.0.join("plugins/claude/skills").exists());

    // Entre aspas o mesmo texto é um valor só e passa.
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: 'Cuida do PR. Use ao dizer \"cuida do PR #N\" ou \"babysit\".'\n---\nCorpo\n",
    );
    build(&f.0, false).unwrap();

    // Plain multilinha sem ` #` é válido; com ` #` na continuação, o resto some.
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: Cuida do PR\n  e segue o CI.\n---\nCorpo\n",
    );
    build(&f.0, false).unwrap();
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: Cuida do PR\n  ao dizer \"PR #N\".\n---\nCorpo\n",
    );
    let err = build(&f.0, false).unwrap_err();
    assert!(err.contains("description plain com"), "{err}");

    // ` #` em bloco `>-`/`|`, e `#` colado em `PR#12` (sem espaço) não abrem comentário.
    for ok in [
        "description: \"Cuida do PR #N\"\n",
        "description: >-\n  Cuida do PR\n  ao dizer PR #N.\n",
        "description: |\n  Cuida do PR #N\n",
        "description: Cuida do PR#12 agora\n",
    ] {
        f.put(
            "skills/skill-0/SKILL.md",
            &format!("---\nname: skill-0\n{ok}---\nCorpo\n"),
        );
        build(&f.0, false).unwrap_or_else(|e| panic!("{ok}: {e}"));
    }

    // Valor que começa com `#` é todo comentário (null): o YAML já o recusa antes da checagem.
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: #N bug\n---\nCorpo\n",
    );
    assert!(build(&f.0, false).is_err());

    // Tab antes do `#` também abre comentário.
    f.put(
        "skills/skill-0/SKILL.md",
        "---\nname: skill-0\ndescription: Cuida do PR\t#N\n---\nCorpo\n",
    );
    let err = build(&f.0, false).unwrap_err();
    assert!(err.contains("description plain com"), "{err}");
}

#[cfg(unix)]
#[test]
fn refuses_hardlinked_output_without_touching_external_file() {
    let f = Fixture::new();
    let outside = Fixture::new();
    f.put("plugins/pi/skills/skill-0/placeholder", "placeholder");
    fs::hard_link(
        outside.0.join("references/shared.md"),
        f.0.join("plugins/pi/skills/skill-0/SKILL.md"),
    )
    .unwrap();
    let result = build(&f.0, false);
    assert_eq!(
        outside.read("references/shared.md"),
        "Referência compartilhada\n",
        "build escreveu fora da raiz via hardlink"
    );
    assert!(result.is_err());
}

#[test]
fn missing_shared_source_cannot_erase_generated_files() {
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    fs::remove_file(f.0.join("references/shared.md")).unwrap();
    fs::remove_dir(f.0.join("references")).unwrap();
    assert!(build(&f.0, false).is_err());
    assert_eq!(
        f.read("plugins/pi/references/shared.md"),
        "Referência compartilhada\n"
    );

    // `scripts/` não passa pelo walk de markdown: só a guarda de diretório o protege.
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    fs::remove_file(f.0.join("scripts/shared.sh")).unwrap();
    fs::remove_dir(f.0.join("scripts")).unwrap();
    assert!(build(&f.0, false).is_err());
    assert_eq!(
        f.read("plugins/pi/scripts/shared.sh"),
        "#!/bin/sh\nprintf shared\n"
    );
}

#[test]
fn check_detects_empty_obsolete_directories() {
    let f = Fixture::new();
    build(&f.0, false).unwrap();
    fs::create_dir(f.0.join("plugins/pi/skills/orphan")).unwrap();
    assert!(build(&f.0, true).is_err());
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
    assert!(!f.0.join("plugins/pi/skills/orphan").exists());
}

#[test]
fn check_requires_empty_shared_output_directories() {
    let f = Fixture::new();
    fs::remove_file(f.0.join("references/shared.md")).unwrap();
    build(&f.0, false).unwrap();
    fs::remove_dir(f.0.join("plugins/pi/references")).unwrap();
    assert!(build(&f.0, true).is_err());
    build(&f.0, false).unwrap();
    build(&f.0, true).unwrap();
}

#[test]
fn claude_override_emits_quoted_variants_for_skill_dir_scripts() {
    let f = Fixture::new();
    f.put(
        "plugins/claude/overrides/skill-0.yaml",
        "allowed-tools: Read, Bash(${CLAUDE_SKILL_DIR}/scripts/state.sh:*), Bash(GROUNDFAST_WAIT_BG=1 ${CLAUDE_SKILL_DIR}/scripts/state.sh:*), Bash(git status:*)\n",
    );
    build(&f.0, false).unwrap();
    let generated = f.read("plugins/claude/skills/skill-0/SKILL.md");
    assert!(
        generated.contains("Bash(${CLAUDE_SKILL_DIR}/scripts/state.sh:*)"),
        "{generated}"
    );
    assert!(
        generated.contains("Bash(\"${CLAUDE_SKILL_DIR}/scripts/state.sh\":*)"),
        "{generated}"
    );
    assert!(
        generated.contains("Bash(GROUNDFAST_WAIT_BG=1 \"${CLAUDE_SKILL_DIR}/scripts/state.sh\":*)"),
        "{generated}"
    );
    build(&f.0, true).unwrap();
}
