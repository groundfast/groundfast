//! Braços: `evals/arms/<nome>/arm.yaml`. O checkout de um braço `git` mora em
//! `evals/arms/.cache/<nome>` (gitignored), escrito pelo `fetch-arms.sh`.

use crate::eh_slug;
use anyhow::{Context, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::{
    fs,
    path::{Path, PathBuf},
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Git,
    Baseline,
}

impl Kind {
    pub fn nome(self) -> &'static str {
        match self {
            Kind::Git => "git",
            Kind::Baseline => "baseline",
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Plugin {
    pub name: String,
    pub version: String,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Arm {
    pub name: String,
    pub kind: Kind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repo: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sha: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub plugin: Option<Plugin>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub license: Option<String>,
    /// Slash que abre o prompt deste braço; vazio no baseline.
    pub invoke: String,
}

impl Arm {
    pub fn cache(&self, arms: &Path) -> PathBuf {
        arms.join(".cache").join(&self.name)
    }
}

/// Campo que vai para TSV e para argv de `git fetch`: sem espaço nem controle.
fn campo_limpo(texto: &str) -> bool {
    !texto.is_empty() && !texto.chars().any(|c| c.is_whitespace() || c.is_control())
}

pub fn carregar(arms: &Path, nome: &str) -> Result<Arm> {
    let caminho = arms.join(nome).join("arm.yaml");
    let texto =
        fs::read_to_string(&caminho).with_context(|| format!("lendo {}", caminho.display()))?;
    let arm: Arm = serde_yaml::from_str(&texto).context("arm.yaml fora do formato")?;
    ensure!(
        arm.name == nome,
        "name {} diverge do diretório {nome}",
        arm.name
    );
    ensure!(eh_slug(&arm.name), "name fora do padrão");
    match arm.kind {
        Kind::Baseline => {
            ensure!(arm.invoke.is_empty(), "baseline não tem invoke");
            ensure!(
                arm.repo.is_none() && arm.sha.is_none() && arm.plugin.is_none(),
                "baseline não tem repo, sha nem plugin"
            );
        }
        Kind::Git => {
            let repo = arm.repo.as_deref().context("git sem repo")?;
            ensure!(campo_limpo(repo), "repo fora do padrão");
            let sha = arm.sha.as_deref().context("git sem sha")?;
            ensure!(
                sha.len() == 40
                    && sha
                        .bytes()
                        .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()),
                "sha precisa ter 40 hex minúsculos"
            );
            let plugin = arm.plugin.as_ref().context("git sem plugin")?;
            ensure!(
                campo_limpo(&plugin.name) && campo_limpo(&plugin.version),
                "plugin fora do padrão"
            );
            ensure!(arm.license.is_some(), "git sem license");
            ensure!(
                arm.invoke.starts_with('/') && campo_limpo(&arm.invoke),
                "invoke de braço git é um slash sem espaço"
            );
        }
    }
    Ok(arm)
}

/// Todos os braços do diretório, ordenados por nome. `.cache` fica de fora.
pub fn todos(arms: &Path) -> Result<Vec<Arm>> {
    let mut nomes: Vec<String> = fs::read_dir(arms)
        .with_context(|| format!("lendo {}", arms.display()))?
        .flatten()
        .filter(|e| e.path().join("arm.yaml").is_file())
        .filter_map(|e| e.file_name().to_str().map(String::from))
        .filter(|n| !n.starts_with('.'))
        .collect();
    nomes.sort();
    if nomes.is_empty() {
        bail!("nenhum arm.yaml em {}", arms.display());
    }
    nomes.iter().map(|n| carregar(arms, n)).collect()
}

/// Linhas `nome\tkind\trepo\tsha` para o bash não precisar ler YAML.
pub fn tsv(arms: &[Arm]) -> String {
    arms.iter()
        .map(|a| {
            format!(
                "{}\t{}\t{}\t{}\n",
                a.name,
                a.kind.nome(),
                a.repo.as_deref().unwrap_or(""),
                a.sha.as_deref().unwrap_or("")
            )
        })
        .collect()
}
