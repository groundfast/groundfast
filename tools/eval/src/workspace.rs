//! O que sai do kept de uma run: a raiz validada, os prefixos `editable` do
//! workspace, o uso de tokens do trace e se o slash expandiu.
//!
//! O kept guarda o home temporário da sessão avaliada (`.aws/`, `.config/`,
//! `.gitconfig`). Daqui só saem os prefixos `editable` de `cwd`, e nada roda
//! dentro dele: o próprio eval avisa que git ali carrega config do agente.

use crate::{
    bench::Caso,
    token,
    tree::{self, Arvore},
};
use std::{
    fs,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
};
use walkdir::WalkDir;

/// Teto por arquivo lido do workspace.
pub const TETO_ARQUIVO: u64 = 1024 * 1024;
/// Tetos do que sai de um workspace inteiro: acima deles a run não é
/// pontuada (`CANDIDATA-GRANDE`, desfecho `erro-infra`). Toda entrada
/// visitada conta, aceita ou não, e todo byte lido.
pub const TETO_BYTES: u64 = 16 * 1024 * 1024;
pub const TETO_ARQUIVOS: usize = 2000;
/// Notas de recusa por arquivo; as que passam disso viram `NOTAS-TRUNCADAS <n>`.
const TETO_NOTAS: usize = 20;

/// Como o `claude plugin eval` 2.1.286 nomeia o kept em `$TMPDIR`:
/// `e-XXXXXX` no macOS, `claude-eval-XXXXXX` no Linux.
const PREFIXOS_KEPT: [&str; 2] = ["e-", "claude-eval-"];

/// `<kept>` só é tocado se o nome for um dos `PREFIXOS_KEPT` mais um sufixo
/// alfanumérico, se for diretório de verdade (não link) e filho direto de
/// `/tmp`, comparado por realpath. `TMPDIR` não autoriza caminhos para chmod/remoção.
pub fn kept_valido(k: &Path, raizes_tmp: &[PathBuf]) -> bool {
    let nome_ok = k.file_name().and_then(|n| n.to_str()).is_some_and(|n| {
        PREFIXOS_KEPT.iter().any(|p| {
            n.strip_prefix(p)
                .is_some_and(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric()))
        })
    });
    if !nome_ok || !k.is_absolute() || !dir_real(k) {
        return false;
    }
    // `sealed` que é link faria o chmod do score mudar o modo do alvo.
    let selado = k.join("sealed");
    if fs::symlink_metadata(&selado).is_ok() && !dir_real(&selado) {
        return false;
    }
    let pai = k.parent().and_then(|p| p.canonicalize().ok());
    pai.is_some_and(|p| raizes_tmp.contains(&p))
}

/// Raiz inválida não some em silêncio: sem ela todo kept vira recusado, e a
/// causa real (`/tmp` inseguro) sai uma vez, como `RAIZ-TMP-INSEGURA`.
pub fn raizes_tmp() -> Vec<PathBuf> {
    raizes_de(tree::raiz_temporaria(), |causa| {
        token(&["RAIZ-TMP-INSEGURA", causa]);
    })
}

fn raizes_de(raiz: anyhow::Result<PathBuf>, avisar: impl FnOnce(&str)) -> Vec<PathBuf> {
    match raiz {
        Ok(raiz) => vec![raiz],
        Err(e) => {
            avisar(&format!("{e:#}"));
            Vec::new()
        }
    }
}

pub(crate) fn dir_real(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok_and(|m| m.file_type().is_dir())
}

fn arquivo_real(p: &Path) -> bool {
    fs::symlink_metadata(p).is_ok_and(|m| m.file_type().is_file())
}

pub struct Leitura {
    pub arquivos: Arvore,
    pub notas: Vec<String>,
    /// Passou de `TETO_BYTES` ou `TETO_ARQUIVOS`: a leitura parou ali.
    pub grande: bool,
}

/// Só arquivos regulares sob os prefixos `editable`. Link é ignorado (o alvo
/// pode ser o home selado); `bunfig.toml`, `package.json` e `node_modules`
/// nunca entram, porque mudariam como o `bun` carrega os ocultos. O tamanho
/// vem do `lstat`: arquivo acima do teto nem é aberto.
pub fn ler_editaveis(cwd: &Path, editaveis: &[String]) -> Leitura {
    let mut arquivos = Arvore::new();
    let mut recusas = Vec::new();
    let (mut entradas, mut bytes) = (0usize, 0u64);
    let mut grande = false;
    'prefixos: for prefixo in editaveis {
        let Some(atual) = prefixo_sem_link(cwd, prefixo, &mut recusas) else {
            continue;
        };
        let mut it = WalkDir::new(&atual)
            .follow_links(false)
            .follow_root_links(false)
            .sort_by_file_name()
            .into_iter();
        while let Some(entrada) = it.next() {
            if entrada.as_ref().map_or(true, |e| e.depth() > 0) {
                entradas += 1;
            }
            if entradas > TETO_ARQUIVOS {
                grande = true;
                break 'prefixos;
            }
            let entrada = match entrada {
                Ok(e) => e,
                Err(e) => {
                    let rel = e
                        .path()
                        .and_then(|p| tree::relativo(cwd, p).ok())
                        .unwrap_or_default();
                    recusas.push(format!("ILEGIVEL-IGNORADO {rel}"));
                    continue;
                }
            };
            let rel = match triar(&entrada, cwd) {
                Triagem::Ler(rel) => rel,
                Triagem::Descer => continue,
                Triagem::Pular(nota) => {
                    recusas.push(nota);
                    continue;
                }
                Triagem::PularDir(nota) => {
                    recusas.push(nota);
                    it.skip_current_dir();
                    continue;
                }
            };
            match tree::ler_com_teto(entrada.path(), TETO_ARQUIVO) {
                Ok(Some(conteudo)) => {
                    bytes += conteudo.len() as u64;
                    arquivos.insert(rel, conteudo);
                }
                Ok(None) => {
                    bytes += TETO_ARQUIVO + 1;
                    recusas.push(format!("ACIMA-DO-TETO {rel}"));
                }
                Err(_) => recusas.push(format!("ILEGIVEL-IGNORADO {rel}")),
            }
            if bytes > TETO_BYTES {
                grande = true;
                break 'prefixos;
            }
        }
    }
    let omitidas = recusas.len().saturating_sub(TETO_NOTAS);
    recusas.truncate(TETO_NOTAS);
    if omitidas > 0 {
        recusas.push(format!("NOTAS-TRUNCADAS {omitidas}"));
    }
    if grande {
        recusas.push("CANDIDATA-GRANDE".into());
    }
    Leitura {
        arquivos,
        notas: recusas,
        grande,
    }
}

/// O que o walk de um prefixo `editable` faz com uma entrada.
enum Triagem {
    /// Arquivo regular permitido, pelo caminho relativo a `cwd`.
    Ler(String),
    /// Diretório comum: o walk desce nele.
    Descer,
    /// Fica fora da candidata, com a nota.
    Pular(String),
    /// Diretório que fica fora com tudo que tem dentro, com a nota.
    PularDir(String),
}

fn triar(entrada: &walkdir::DirEntry, cwd: &Path) -> Triagem {
    let tipo = entrada.file_type();
    let Ok(rel) = tree::relativo(cwd, entrada.path()) else {
        let nota = "NOME-INVALIDO-IGNORADO".to_string();
        return if tipo.is_dir() {
            Triagem::PularDir(nota)
        } else {
            Triagem::Pular(nota)
        };
    };
    let nome = entrada.file_name();
    if tipo.is_dir() {
        return if nome == "node_modules" {
            Triagem::PularDir(format!("PROIBIDO-IGNORADO {rel}"))
        } else {
            Triagem::Descer
        };
    }
    if tipo.is_symlink() {
        return Triagem::Pular(format!("SYMLINK-IGNORADO {rel}"));
    }
    if !tipo.is_file() {
        return Triagem::Pular(format!("NAO-REGULAR-IGNORADO {rel}"));
    }
    if nome == "bunfig.toml" || nome == "package.json" {
        return Triagem::Pular(format!("PROIBIDO-IGNORADO {rel}"));
    }
    if entrada.metadata().map_or(true, |m| m.len() > TETO_ARQUIVO) {
        return Triagem::Pular(format!("ACIMA-DO-TETO {rel}"));
    }
    Triagem::Ler(rel)
}

/// O caminho do prefixo em `cwd`, desde que nenhum componente seja link (o
/// alvo pode ser o home selado) e que ele exista; senão `None`, com nota
/// quando for link.
fn prefixo_sem_link(cwd: &Path, prefixo: &str, notas: &mut Vec<String>) -> Option<PathBuf> {
    let mut atual = cwd.to_path_buf();
    for parte in prefixo.trim_end_matches('/').split('/') {
        atual.push(parte);
        let m = fs::symlink_metadata(&atual).ok()?;
        if m.file_type().is_symlink() {
            notas.push(format!(
                "SYMLINK-IGNORADO {}",
                tree::relativo(cwd, &atual).unwrap_or_default()
            ));
            return None;
        }
    }
    Some(atual)
}

/// Fixture base com o subtree editável trocado pelo do workspace: arquivo que
/// o agente apagou some também da candidata.
pub(crate) fn candidata(caso: &Caso, editaveis: &Arvore) -> Arvore {
    let mut arvore: Arvore = caso
        .fixture
        .iter()
        .filter(|(rel, _)| !caso.editavel(rel))
        .map(|(r, c)| (r.clone(), c.clone()))
        .collect();
    arvore.extend(editaveis.iter().map(|(r, c)| (r.clone(), c.clone())));
    arvore
}

pub(crate) fn base_editavel(caso: &Caso) -> Arvore {
    caso.fixture
        .iter()
        .filter(|(rel, _)| caso.editavel(rel))
        .map(|(r, c)| (r.clone(), c.clone()))
        .collect()
}

#[derive(Debug, Clone, Default, serde::Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Tokens {
    pub input: u64,
    pub output: u64,
    pub cache_read: u64,
    pub cache_creation: u64,
}

/// Uso de tokens da linha `type: result`, a última do `trace.jsonl`.
pub fn tokens_do_trace(trace: &Path) -> Option<Tokens> {
    if !arquivo_real(trace) {
        return None;
    }
    let leitor = BufReader::new(fs::File::open(trace).ok()?);
    let ultima = leitor
        .lines()
        .map_while(Result::ok)
        .filter(|l| !l.trim().is_empty())
        .last()?;
    let v: serde_json::Value = serde_json::from_str(&ultima).ok()?;
    if v.get("type")?.as_str()? != "result" {
        return None;
    }
    let u = v.get("usage")?;
    let campo = |nome: &str| u.get(nome).and_then(serde_json::Value::as_u64).unwrap_or(0);
    Some(Tokens {
        input: campo("input_tokens"),
        output: campo("output_tokens"),
        cache_read: campo("cache_read_input_tokens"),
        cache_creation: campo("cache_creation_input_tokens"),
    })
}

/// `sim` quando uma mensagem de usuário do transcript da sessão traz
/// `<command-name><invoke></command-name>` no conteúdo
/// (`<kept>/config/projects/*/*.jsonl`, que o eval não sela); `n/a` no
/// baseline; `ilegível` quando faltou diretório ou algum transcript não abriu
/// e nenhum outro deu `sim` (não dá para dizer que não expandiu sem ter lido
/// tudo). Texto do assistente ou de ferramenta citando o slash não conta.
pub fn skill_expandiu(kept: &Path, invoke: &str) -> &'static str {
    if invoke.is_empty() {
        return "n/a";
    }
    let alvo = format!("<command-name>{invoke}</command-name>");
    let projetos = kept.join("config").join("projects");
    if !dir_real(&kept.join("config")) || !dir_real(&projetos) {
        return "ilegível";
    }
    let transcripts = WalkDir::new(&projetos)
        .min_depth(2)
        .max_depth(2)
        .follow_links(false)
        .into_iter()
        .flatten()
        .filter(|e| e.file_type().is_file() && e.path().extension().is_some_and(|x| x == "jsonl"));
    let mut ilegivel = false;
    for t in transcripts {
        let Ok(f) = fs::File::open(t.path()) else {
            ilegivel = true;
            continue;
        };
        let expandiu = BufReader::new(f)
            .lines()
            .map_while(Result::ok)
            .filter_map(|l| serde_json::from_str::<serde_json::Value>(&l).ok())
            .any(|v| mensagem_de_usuario_com(&v, &alvo));
        if expandiu {
            return "sim";
        }
    }
    if ilegivel { "ilegível" } else { "não" }
}

/// `{"type":"user","message":{"content": <texto ou blocos {type:text,text}>}}`.
fn mensagem_de_usuario_com(v: &serde_json::Value, alvo: &str) -> bool {
    if v.get("type").and_then(|t| t.as_str()) != Some("user") {
        return false;
    }
    match v.pointer("/message/content") {
        Some(serde_json::Value::String(s)) => s.contains(alvo),
        Some(serde_json::Value::Array(blocos)) => blocos.iter().any(|b| {
            b.get("type").and_then(|t| t.as_str()) == Some("text")
                && b.get("text")
                    .and_then(|t| t.as_str())
                    .is_some_and(|t| t.contains(alvo))
        }),
        _ => false,
    }
}

#[cfg(test)]
mod testes {
    use super::*;

    #[test]
    fn raiz_insegura_e_anunciada_com_a_causa() {
        let mut causa = None;
        let raizes = raizes_de(
            Err(anyhow::anyhow!("raiz temporária insegura: /tmp")),
            |c| {
                causa = Some(c.to_string());
            },
        );
        assert!(raizes.is_empty());
        assert_eq!(causa.as_deref(), Some("raiz temporária insegura: /tmp"));
    }

    #[test]
    fn raiz_valida_nao_avisa() {
        let raizes = raizes_de(Ok(PathBuf::from("/tmp")), |_| panic!("avisou à toa"));
        assert_eq!(raizes, [PathBuf::from("/tmp")]);
    }
}
