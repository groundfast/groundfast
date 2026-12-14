//! gf-eval: bench comparativo de skills sobre o `claude plugin eval`.
//!
//! Este crate nunca chama rede nem `claude`. A corrida online é o `run.sh`, e o
//! checkout dos braços é o `fetch-arms.sh`, ambos atrás de `--authorize-network`.
//! Aqui mora o que dá para provar offline: conferir o bench (`verify-bench`),
//! gerar a suíte (`stage`), pontuar a rodada pelos testes ocultos (`score`) e
//! apagar os kept que o join confirma (`limpar`).

pub mod arms;
pub mod bench;
pub mod limpar;
mod relatorio;
pub mod runner;
pub mod score;
pub mod stage;
pub mod tree;
pub mod verify;
pub mod workspace;

use std::{
    env,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
};

/// Versão gravada no manifesto e no score, para uma rodada dizer quem a pontuou.
pub const VERSAO: &str = env!("CARGO_PKG_VERSION");

/// Saída de subcomando: o `main` só traduz em código de saída.
pub type Exit = i32;
pub const OK: Exit = 0;
pub const QUEBRADO: Exit = 1;
pub const USO: Exit = 2;
pub const PULADO: Exit = 3;

/// Saída antecipada de subcomando com o código já anunciado por token. Pelo
/// `?`, erro de I/O vira `ERRO <causa>` e exit 1.
#[derive(Debug)]
pub struct Saida(pub Exit);

impl From<anyhow::Error> for Saida {
    fn from(e: anyhow::Error) -> Saida {
        token(&["ERRO", &format!("{e:#}")]);
        Saida(QUEBRADO)
    }
}

impl From<std::io::Error> for Saida {
    fn from(e: std::io::Error) -> Saida {
        anyhow::Error::from(e).into()
    }
}

impl From<serde_json::Error> for Saida {
    fn from(e: serde_json::Error) -> Saida {
        anyhow::Error::from(e).into()
    }
}

/// Escreve um token de causa no stderr, uma linha por causa. Texto vindo de
/// fora (caminho, id, mensagem) não pode quebrar nem reordenar a linha:
/// controle e marca bidi viram `?`.
pub fn token(partes: &[&str]) {
    let linha: Vec<String> = partes.iter().map(|p| uma_linha(p)).collect();
    eprintln!("{}", linha.join(" "));
}

/// Anuncia a causa e devolve a saída com o código dela.
pub fn recusa(codigo: Exit, partes: &[&str]) -> Saida {
    token(partes);
    Saida(codigo)
}

pub(crate) fn uma_linha(texto: &str) -> String {
    texto
        .chars()
        .map(|c| if c.is_control() || bidi(c) { '?' } else { c })
        .collect()
}

/// Embeddings, overrides e isolates bidi (U+202A–U+202E, U+2066–U+2069):
/// não são `is_control`, mas fazem o terminal exibir a linha em outra ordem.
fn bidi(c: char) -> bool {
    matches!(c, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}')
}

/// Nome de caso, braço, AC ou teste: minúsculas, dígitos e hífen. É o que entra
/// sem escape no `case.yaml`, no JSON do scaffold e no nome de diretório.
pub(crate) fn eh_slug(texto: &str) -> bool {
    !texto.is_empty()
        && !texto.starts_with('-')
        && texto
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

/// Primeiro executável com esse nome no `PATH`, já resolvido pelo realpath.
pub fn no_path(nome: &str) -> Option<PathBuf> {
    let path = env::var_os("PATH")?;
    env::split_paths(&path)
        .map(|dir| dir.join(nome))
        .find(|p| executavel(p))
        .and_then(|p| p.canonicalize().ok())
}

/// O `bun` do PATH, ou `PULADO sem bun` (exit 3): sem ele nenhum teste roda.
pub fn bun() -> Result<PathBuf, Saida> {
    no_path("bun").ok_or_else(|| recusa(PULADO, &["PULADO", "sem", "bun"]))
}

fn executavel(p: &Path) -> bool {
    p.metadata()
        .map(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        .unwrap_or(false)
}

/// FNV-1a de 64 bits: detector de deriva entre `stage` e `score`, não
/// assinatura. A lista de deps não tem hash criptográfico, e o bench é nosso.
pub(crate) fn fnv1a64(partes: &[&[u8]]) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for parte in partes {
        for &b in parte.iter() {
            h ^= u64::from(b);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    }
    format!("fnv1a64:{h:016x}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slug_recusa_o_que_escaparia_no_yaml_ou_no_shell() {
        assert!(eh_slug("b1-cupom"));
        assert!(!eh_slug("B1"));
        assert!(!eh_slug("a b"));
        assert!(!eh_slug("a'b"));
        assert!(!eh_slug("-x"));
        assert!(!eh_slug(""));
    }

    #[test]
    fn token_nao_quebra_nem_reordena_linha() {
        assert_eq!(uma_linha("a\nb\tc"), "a?b?c");
        assert_eq!(uma_linha("x\u{202E}y\u{2066}z\u{2069}"), "x?y?z?");
        assert_eq!(uma_linha("\u{202A}\u{202D}ok"), "??ok");
        // Fora das faixas: acento e travessão passam.
        assert_eq!(uma_linha("ação — ok"), "ação — ok");
    }

    #[test]
    fn fnv_conhecido() {
        // Vetor de referência do FNV-1a 64: "a" → af63dc4c8601ec8c.
        assert_eq!(fnv1a64(&[b"a"]), "fnv1a64:af63dc4c8601ec8c");
    }
}
