//! Formato do bench: `evals/bench/<caso>/` com `bench.yaml`, `prompt.md`
//! (template com `{{invoke}}`), `fixture/`, `hidden/{f2p,p2p}/<id>.hidden.ts`,
//! `solution.patch`, `mutants/*.patch` e `graders/*.md`.
//!
//! O sufixo `.hidden.ts` existe para o `bun test` solto da raiz nunca achar um
//! oculto: ele só descobre `*.test.*`, `*_test.*`, `*.spec.*` e `*_spec.*`.

use crate::{Saida, USO, eh_slug, recusa, token, tree};
use anyhow::{Context, Result, bail, ensure};
use serde::Deserialize;
use std::{
    fs,
    path::{Path, PathBuf},
};

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Spec {
    pub id: String,
    pub title: String,
    pub arms: Vec<String>,
    pub execution: Execucao,
    /// Prefixos que o agente pode mudar. Só eles saem do workspace para a
    /// árvore candidata do `score`.
    pub editable: Vec<String>,
    pub test_timeout_seconds: u64,
    pub acs: Vec<Ac>,
    #[serde(default)]
    pub mutants: Vec<Mutante>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Execucao {
    pub max_turns: u32,
    pub timeout_seconds: u32,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Ac {
    pub id: String,
    pub priority: String,
    pub criterion: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Mutante {
    pub patch: String,
    pub kills: Vec<String>,
}

impl Mutante {
    pub fn nome(&self) -> &str {
        let base = self.patch.rsplit('/').next().unwrap_or(&self.patch);
        base.strip_suffix(".patch").unwrap_or(base)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tipo {
    F2p,
    P2p,
}

impl Tipo {
    pub fn nome(self) -> &'static str {
        match self {
            Tipo::F2p => "f2p",
            Tipo::P2p => "p2p",
        }
    }
}

pub struct Oculto {
    pub tipo: Tipo,
    pub id: String,
    pub conteudo: Vec<u8>,
    /// AC declarado na primeira linha (`// ac: <id>`); só F2P tem.
    pub ac: Option<String>,
}

impl Oculto {
    /// Onde o oculto entra na árvore em que roda: nome no padrão do `bun test`.
    pub fn destino(&self) -> String {
        format!("__hidden__/{}/{}.test.ts", self.tipo.nome(), self.id)
    }
}

pub struct Caso {
    pub dir: PathBuf,
    pub spec: Spec,
    /// O `bench.yaml` como está no disco: entra no hash do bench.
    yaml: Vec<u8>,
    pub fixture: tree::Arvore,
    pub ocultos: Vec<Oculto>,
    pub template: String,
    pub graders: tree::Arvore,
}

impl Caso {
    pub fn editavel(&self, rel: &str) -> bool {
        self.spec.editable.iter().any(|p| sob_prefixo(rel, p))
    }

    /// Os testes visíveis da fixture, pelo padrão de descoberta do `bun test`.
    pub fn visiveis(&self) -> Vec<String> {
        self.fixture
            .keys()
            .filter(|rel| eh_teste_bun(rel))
            .cloned()
            .collect()
    }

    pub fn hash_fixture(&self) -> String {
        hash_arvore(&self.fixture)
    }

    /// O que decide a nota além da fixture: os ocultos e o `bench.yaml`
    /// (`editable`, timeout, ACs). Muda entre `stage` e `score` = `BENCH-DIVERGE`.
    pub fn hash_bench(&self) -> String {
        let mut arvore: tree::Arvore = self
            .ocultos
            .iter()
            .map(|o| (o.destino(), o.conteudo.clone()))
            .collect();
        arvore.insert("bench.yaml".into(), self.yaml.clone());
        hash_arvore(&arvore)
    }
}

fn hash_arvore(arvore: &tree::Arvore) -> String {
    let mut partes: Vec<&[u8]> = Vec::new();
    for (rel, conteudo) in arvore {
        partes.extend([rel.as_bytes(), b"\0", conteudo.as_slice(), b"\0"]);
    }
    crate::fnv1a64(&partes)
}

fn sob_prefixo(rel: &str, prefixo: &str) -> bool {
    let p = prefixo.trim_end_matches('/');
    rel == p
        || rel
            .strip_prefix(p)
            .is_some_and(|resto| resto.starts_with('/'))
}

/// Padrões de descoberta do `bun test` (https://bun.com/docs/test/discovery).
fn eh_teste_bun(rel: &str) -> bool {
    if rel
        .split('/')
        .any(|c| c == "node_modules" || c.starts_with('.'))
    {
        return false;
    }
    let nome = rel.rsplit('/').next().unwrap_or(rel);
    let Some((base, ext)) = nome.rsplit_once('.') else {
        return false;
    };
    matches!(
        ext,
        "js" | "jsx" | "ts" | "tsx" | "mjs" | "cjs" | "mts" | "cts"
    ) && [".test", "_test", ".spec", "_spec"]
        .iter()
        .any(|s| base.ends_with(s))
}

/// Os casos do bench, na ordem do nome do diretório. `filtro` vazio = todos.
/// `Err` já anunciou a causa.
pub fn listar(bench: &Path, filtro: &[String]) -> Result<Vec<PathBuf>, Saida> {
    let mut dirs: Vec<PathBuf> = match fs::read_dir(bench) {
        Ok(it) => it
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.join("bench.yaml").is_file())
            .collect(),
        Err(_) => {
            return Err(recusa(
                USO,
                &["BENCH-AUSENTE", &bench.display().to_string()],
            ));
        }
    };
    dirs.sort();
    if dirs.is_empty() {
        return Err(recusa(USO, &["BENCH-VAZIO", &bench.display().to_string()]));
    }
    for id in filtro {
        if !dirs
            .iter()
            .any(|d| d.file_name().is_some_and(|n| n == id.as_str()))
        {
            return Err(recusa(USO, &["CASO-DESCONHECIDO", id]));
        }
    }
    Ok(dirs
        .into_iter()
        .filter(|d| {
            filtro.is_empty()
                || d.file_name()
                    .is_some_and(|n| filtro.iter().any(|f| n == f.as_str()))
        })
        .collect())
}

/// `carregar` com a causa anunciada: `HARDLINK-RECUSADO <caso> <rel>` ou
/// `BENCH-INVALIDO <caso> <motivo>`.
pub fn carregar_ou_anunciar(dir: &Path) -> Option<Caso> {
    match carregar(dir) {
        Ok(c) => Some(c),
        Err(e) => {
            let id = dir
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default();
            match e.downcast_ref::<tree::HardlinkRecusado>() {
                Some(h) => token(&["HARDLINK-RECUSADO", &id, &h.0]),
                None => token(&["BENCH-INVALIDO", &id, &format!("{e:#}")]),
            }
            None
        }
    }
}

/// `tree::ler` de uma pasta do caso; o hardlink recusado sai com o caminho
/// relativo ao caso (`fixture/src/x.ts`), não à pasta.
fn ler_pasta(dir: &Path, pasta: &str) -> Result<tree::Arvore> {
    tree::ler(&dir.join(pasta)).map_err(|e| match e.downcast::<tree::HardlinkRecusado>() {
        Ok(h) => tree::HardlinkRecusado(format!("{pasta}/{}", h.0)).into(),
        Err(e) => e.context(pasta.to_string()),
    })
}

pub fn carregar(dir: &Path) -> Result<Caso> {
    let dir = dir.canonicalize()?;
    let nome = dir
        .file_name()
        .and_then(|n| n.to_str())
        .context("nome do diretório")?
        .to_string();
    let yaml = fs::read(dir.join("bench.yaml")).context("lendo bench.yaml")?;
    let spec: Spec = serde_yaml::from_slice(&yaml).context("bench.yaml fora do formato")?;
    ensure!(
        spec.id == nome,
        "id {} diverge do diretório {nome}",
        spec.id
    );
    ensure!(eh_slug(&spec.id), "id fora do padrão");
    ensure!(!spec.arms.is_empty(), "arms vazio");
    for braco in &spec.arms {
        ensure!(eh_slug(braco), "braço fora do padrão: {braco}");
    }
    ensure!(!spec.editable.is_empty(), "editable vazio");
    for prefixo in &spec.editable {
        ensure!(
            tree::relativo_seguro(prefixo.trim_end_matches('/')),
            "editable fora do padrão: {prefixo}"
        );
    }
    ensure!(spec.test_timeout_seconds > 0, "test_timeout_seconds zero");
    for ac in &spec.acs {
        ensure!(eh_slug(&ac.id), "AC fora do padrão: {}", ac.id);
    }
    for m in &spec.mutants {
        ensure!(
            tree::relativo_seguro(&m.patch) && m.patch.ends_with(".patch"),
            "patch de mutante fora do padrão: {}",
            m.patch
        );
        ensure!(
            eh_slug(m.nome()),
            "nome de mutante fora do padrão: {}",
            m.patch
        );
    }

    let fixture = ler_pasta(&dir, "fixture")?;
    ensure!(!fixture.is_empty(), "fixture vazia");

    let mut ocultos = Vec::new();
    for tipo in [Tipo::F2p, Tipo::P2p] {
        let arquivos = ler_pasta(&dir, &format!("hidden/{}", tipo.nome()))?;
        for (rel, conteudo) in arquivos {
            let id = rel
                .strip_suffix(".hidden.ts")
                .filter(|id| eh_slug(id))
                .with_context(|| format!("oculto fora do padrão <id>.hidden.ts: {rel}"))?;
            if ocultos.iter().any(|o: &Oculto| o.id == id) {
                bail!("id de oculto repetido: {id}");
            }
            let ac = match tipo {
                Tipo::F2p => ac_declarado(&conteudo),
                Tipo::P2p => None,
            };
            ocultos.push(Oculto {
                tipo,
                id: id.to_string(),
                conteudo,
                ac,
            });
        }
    }

    let template = fs::read_to_string(dir.join("prompt.md")).context("lendo prompt.md")?;
    let graders = ler_pasta(&dir, "graders")?;
    ensure!(
        graders.keys().any(|g| g.ends_with(".md")),
        "sem grader: o eval não carrega caso sem graders/*.md"
    );

    Ok(Caso {
        dir,
        spec,
        yaml,
        fixture,
        ocultos,
        template,
        graders,
    })
}

/// `// ac: ac1` na primeira linha liga o F2P ao critério que ele prova.
fn ac_declarado(conteudo: &[u8]) -> Option<String> {
    let texto = std::str::from_utf8(conteudo).ok()?;
    let primeira = texto.lines().next()?.trim();
    let id = primeira
        .strip_prefix("//")?
        .trim()
        .strip_prefix("ac:")?
        .trim();
    eh_slug(id).then(|| id.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn descoberta_do_bun_nao_acha_oculto() {
        assert!(eh_teste_bun("src/carrinho.test.ts"));
        assert!(eh_teste_bun("a_spec.mjs"));
        assert!(!eh_teste_bun("hidden/f2p/ac1.hidden.ts"));
        assert!(!eh_teste_bun("node_modules/x/a.test.ts"));
        assert!(!eh_teste_bun("src/carrinho.ts"));
    }

    #[test]
    fn prefixo_editavel() {
        assert!(sob_prefixo("src/a.ts", "src/"));
        assert!(sob_prefixo("src/a.ts", "src"));
        assert!(!sob_prefixo("srcx/a.ts", "src/"));
        assert!(!sob_prefixo("bunfig.toml", "src/"));
    }

    #[test]
    fn ac_da_primeira_linha() {
        assert_eq!(ac_declarado(b"// ac: ac1\nimport x"), Some("ac1".into()));
        assert_eq!(ac_declarado(b"import x\n// ac: ac1"), None);
        assert_eq!(ac_declarado(b"// ac: AC 1\n"), None);
    }
}
