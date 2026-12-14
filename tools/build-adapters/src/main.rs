mod canonical;
mod files;
mod manifests;

use anyhow::{Context, Result, bail};
use canonical::{Skill, assert_markdown_trees, load_skills};
use clap::Parser;
use files::{Output, collect_tree, reconcile};
use std::{collections::BTreeMap, fs, path::Path, path::PathBuf};

const HOSTS: [&str; 5] = ["claude", "pi", "codex", "cursor", "agy"];

#[derive(Parser)]
#[command(about = "Gera adaptadores Groundfast; --check verifica sem escrever")]
struct Cli {
    /// Raiz com skills/, scripts/, references/ e plugins/<host>/host.md
    #[arg(long, default_value = ".")]
    root: PathBuf,
    /// Verifica conteúdo, permissões e arquivos obsoletos sem escrever
    #[arg(long)]
    check: bool,
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    build(&cli.root, cli.check)
}

/// Valida todas as entradas antes de qualquer escrita. Não executa scripts do repositório.
fn build(root: &Path, check: bool) -> Result<()> {
    let root = root.canonicalize()?;
    let skills = load_skills(&root)?;
    assert_markdown_trees(&root, &skills)?;
    for part in ["scripts", "references"] {
        let source = root.join(part);
        files::safe_path(&root, &source)?;
        if !source.is_dir() {
            bail!("diretório canônico obrigatório ausente: {part}/");
        }
    }
    let mut outputs = BTreeMap::new();
    let mut managed = Vec::new();
    for host in HOSTS {
        let plugin = root.join("plugins").join(host);
        files::safe_path(&root, &plugin.join("host.md"))?;
        let template = fs::read_to_string(plugin.join("host.md"))
            .with_context(|| format!("{host}: host.md ausente"))?;
        if template.trim().is_empty() || template.lines().count() > 10 {
            bail!("{host}: host.md precisa ter de 1 a 10 linhas");
        }
        for part in ["skills", "scripts", "references"] {
            let dest = plugin.join(part);
            files::safe_path(&root, &dest)?;
            managed.push(dest);
        }
        validate_overrides(&root, &plugin, &skills)?;
        for skill in &skills {
            let dest = plugin.join("skills").join(&skill.front.name);
            let front = canonical::host_front(&root, host, skill)?;
            let preamble = render_preamble(&template, &skill.front.metadata)?;
            outputs.insert(
                dest.join("SKILL.md"),
                Output::text(format!(
                    "---\n{front}---\n\n{}\n\n{}",
                    preamble.trim_end(),
                    skill.body
                )),
            );
            for part in ["scripts", "references", "assets"] {
                collect_tree(&root, &skill.dir.join(part), &dest.join(part), &mut outputs)?;
            }
            if host == "codex"
                && skill
                    .front
                    .metadata
                    .get("invocation")
                    .is_some_and(|v| v == "user")
            {
                outputs.insert(
                    dest.join("agents/openai.yaml"),
                    Output::text(canonical::codex_agent_yaml(skill)?),
                );
            }
        }
        for part in ["scripts", "references"] {
            collect_tree(&root, &root.join(part), &plugin.join(part), &mut outputs)?;
        }
    }
    manifests::stamp(&root, &mut outputs)?;
    reconcile(&root, outputs, &managed, check)
}

fn validate_overrides(root: &Path, plugin: &Path, skills: &[Skill]) -> Result<()> {
    let path = plugin.join("overrides");
    files::safe_path(root, &path)?;
    if !path.exists() {
        return Ok(());
    }
    for entry in fs::read_dir(path)? {
        let entry = entry?;
        let path = entry.path();
        files::safe_path(root, &path)?;
        let name = path
            .file_stem()
            .and_then(|v| v.to_str())
            .context("override sem nome UTF-8")?;
        if !path.is_file()
            || path.extension().is_none_or(|v| v != "yaml")
            || !skills.iter().any(|s| s.front.name == name)
        {
            bail!("override desconhecido: {}", path.display());
        }
    }
    Ok(())
}

/// Subconjunto deliberado: blocos condicionais não aninhados e placeholders de metadata.
fn render_preamble(template: &str, metadata: &BTreeMap<String, String>) -> Result<String> {
    let mut out = String::new();
    let mut enabled = true;
    let mut block: Option<&str> = None;
    for line in template.lines() {
        if let Some(key) = line.strip_prefix("{{#").and_then(|s| s.strip_suffix("}}")) {
            if block.is_some() || !["bootstrap", "argument-hint", "invocation"].contains(&key) {
                bail!("bloco inválido: {line}");
            }
            block = Some(key);
            enabled = metadata.contains_key(key);
        } else if let Some(key) = line.strip_prefix("{{/").and_then(|s| s.strip_suffix("}}")) {
            if block != Some(key) {
                bail!("fechamento inválido: {line}");
            }
            block = None;
            enabled = true;
        } else if enabled {
            let mut remaining = line;
            while let Some(start) = remaining.find("{{") {
                out.push_str(&remaining[..start]);
                let rest = &remaining[start + 2..];
                let end = rest.find("}}").context("placeholder sem fechamento")?;
                let key = &rest[..end];
                let value = metadata
                    .get(key)
                    .with_context(|| format!("placeholder ausente: {key}"))?;
                out.push_str(value);
                remaining = &rest[end + 2..];
            }
            out.push_str(remaining);
            out.push('\n');
        }
    }
    if block.is_some() {
        bail!("bloco sem fechamento");
    }
    Ok(out)
}
