//! Árvores de arquivos em memória e diretórios temporários próprios.

use anyhow::{Context, Result, bail, ensure};
use std::{
    collections::BTreeMap,
    ffi::{CString, OsString, c_char},
    fmt, fs,
    io::{self, Read},
    os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::{MetadataExt, PermissionsExt},
    },
    path::{Component, Path, PathBuf},
};
use walkdir::{WalkDir, os::unix::MetadataExt as _};

/// Caminho relativo → conteúdo. Ordenado para o hash e o scaffold saírem estáveis.
pub type Arvore = BTreeMap<String, Vec<u8>>;

/// Diretório temporário nosso, em `/tmp`, removido no drop. O caminho já sai
/// canônico: o perfil do sandbox casa por realpath.
pub struct Temp {
    pub path: PathBuf,
}

unsafe extern "C" {
    fn mkdtemp(template: *mut c_char) -> *mut c_char;
}

/// Raiz do sistema, independente do ambiente. Nenhum ancestral pode ser
/// substituído por outro usuário: dono root, sem escrita pública sem sticky bit.
pub(crate) fn raiz_temporaria() -> Result<PathBuf> {
    let raiz = Path::new("/tmp")
        .canonicalize()
        .context("resolvendo /tmp")?;
    for ancestral in raiz.ancestors() {
        let m = fs::symlink_metadata(ancestral)?;
        ensure!(
            m.is_dir() && m.uid() == 0 && (m.mode() & 0o022 == 0 || m.mode() & 0o1000 != 0),
            "raiz temporária insegura: {}",
            ancestral.display()
        );
    }
    Ok(raiz)
}

impl Temp {
    pub fn novo(prefixo: &str) -> Result<Temp> {
        ensure!(componente_seguro(prefixo), "prefixo temporário inválido");
        let modelo = raiz_temporaria()?.join(format!("{prefixo}-XXXXXX"));
        let mut bytes = CString::new(modelo.as_os_str().as_bytes())?.into_bytes_with_nul();
        // POSIX mkdtemp cria um nome único com mkdir(0700), sem abrir um nome
        // preexistente. O buffer é mutável, terminado em NUL e termina em XXXXXX.
        if unsafe { mkdtemp(bytes.as_mut_ptr().cast()) }.is_null() {
            return Err(io::Error::last_os_error()).context("criando temporário privado");
        }
        bytes.pop(); // mkdtemp altera apenas o nome, mantendo tamanho e NUL final.
        Ok(Temp {
            path: PathBuf::from(OsString::from_vec(bytes)),
        })
    }
}

impl Drop for Temp {
    fn drop(&mut self) {
        remover(&self.path);
    }
}

/// Remove uma árvore que o código testado pode ter deixado sem permissão
/// (`chmod 000` num diretório impede o `remove_dir_all`). Melhor esforço.
pub(crate) fn remover(raiz: &Path) {
    liberar(raiz);
    let _ = fs::remove_dir_all(raiz);
}

/// `chmod 700` em cada diretório antes de abri-lo: um diretório `000` só
/// mostra o conteúdo depois do chmod. Link não é seguido.
fn liberar(dir: &Path) {
    if !fs::symlink_metadata(dir).is_ok_and(|m| m.is_dir()) {
        return;
    }
    let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
    for entrada in fs::read_dir(dir).into_iter().flatten().flatten() {
        liberar(&entrada.path());
    }
}

/// Componente de caminho que o scaffold escreve entre aspas simples e o `bun`
/// resolve: letras, dígitos, `.`, `_` e `-`, sem `.`/`..`.
fn componente_seguro(c: &str) -> bool {
    !c.is_empty()
        && c != "."
        && c != ".."
        && c.bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

pub(crate) fn relativo_seguro(rel: &str) -> bool {
    !rel.is_empty() && rel.split('/').all(componente_seguro)
}

/// Arquivo da árvore com outro nome no disco (`nlink > 1`): o conteúdo muda
/// por fora dela, e o hash que o `stage` gravou deixa de valer.
#[derive(Debug)]
pub(crate) struct HardlinkRecusado(pub String);

impl fmt::Display for HardlinkRecusado {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "HARDLINK-RECUSADO {}", self.0)
    }
}

impl std::error::Error for HardlinkRecusado {}

/// Lê uma árvore nossa (fixture, cópia com patch aplicado). Link simbólico,
/// hardlink ou arquivo especial aqui é erro: essas árvores só têm o que nós
/// escrevemos.
pub fn ler(raiz: &Path) -> Result<Arvore> {
    let mut arvore = Arvore::new();
    for entrada in WalkDir::new(raiz).follow_links(false).sort_by_file_name() {
        let entrada = entrada.with_context(|| format!("percorrendo {}", raiz.display()))?;
        let tipo = entrada.file_type();
        if tipo.is_dir() {
            continue;
        }
        let rel = relativo(raiz, entrada.path())?;
        if !tipo.is_file() {
            bail!("{rel} não é arquivo regular");
        }
        if !relativo_seguro(&rel) {
            bail!("caminho fora do padrão: {rel}");
        }
        if entrada.metadata()?.nlink() > 1 {
            return Err(HardlinkRecusado(rel).into());
        }
        let conteudo = fs::read(entrada.path()).with_context(|| format!("lendo {rel}"))?;
        arvore.insert(rel, conteudo);
    }
    Ok(arvore)
}

pub fn relativo(raiz: &Path, p: &Path) -> Result<String> {
    let rel = p
        .strip_prefix(raiz)
        .with_context(|| format!("{} fora de {}", p.display(), raiz.display()))?;
    let mut partes = Vec::new();
    for c in rel.components() {
        match c {
            Component::Normal(s) => partes.push(
                s.to_str()
                    .with_context(|| format!("nome não UTF-8 em {}", p.display()))?
                    .to_string(),
            ),
            _ => bail!("componente inesperado em {}", p.display()),
        }
    }
    Ok(partes.join("/"))
}

/// Escreve a árvore em `destino`, que precisa ser novo.
pub(crate) fn escrever(destino: &Path, arvore: &Arvore) -> Result<()> {
    fs::create_dir_all(destino).with_context(|| format!("criando {}", destino.display()))?;
    for (rel, conteudo) in arvore {
        escrever_arquivo(&destino.join(rel), conteudo)?;
    }
    Ok(())
}

/// Escreve `conteudo` em `p`, criando os diretórios que faltam.
pub(crate) fn escrever_arquivo(p: &Path, conteudo: &[u8]) -> Result<()> {
    if let Some(pai) = p.parent() {
        fs::create_dir_all(pai).with_context(|| format!("criando {}", pai.display()))?;
    }
    fs::write(p, conteudo).with_context(|| format!("escrevendo {}", p.display()))
}

/// Lê no máximo `teto` bytes; acima disso devolve `None` em vez de truncar.
pub(crate) fn ler_com_teto(p: &Path, teto: u64) -> Result<Option<Vec<u8>>> {
    let arquivo = fs::File::open(p).with_context(|| format!("abrindo {}", p.display()))?;
    let mut conteudo = Vec::new();
    arquivo.take(teto + 1).read_to_end(&mut conteudo)?;
    if conteudo.len() as u64 > teto {
        return Ok(None);
    }
    Ok(Some(conteudo))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{env, process};

    #[test]
    fn temporarios_sao_unicos_privados_e_removidos_no_drop() {
        let a = Temp::novo("gf-eval-unico").unwrap();
        let b = Temp::novo("gf-eval-unico").unwrap();
        assert_ne!(a.path, b.path);
        assert_eq!(fs::metadata(&a.path).unwrap().mode() & 0o777, 0o700);
        assert_eq!(fs::metadata(&b.path).unwrap().mode() & 0o777, 0o700);
        let caminho = a.path.clone();
        fs::create_dir(caminho.join("selado")).unwrap();
        fs::set_permissions(caminho.join("selado"), fs::Permissions::from_mode(0o000)).unwrap();
        drop(a);
        assert!(!caminho.exists());
        assert!(b.path.is_dir());
        assert!(Temp::novo("../fora").is_err());
    }

    #[test]
    fn temp_nao_obedece_tmpdir() {
        const FILHO: &str = "GF_EVAL_TESTE_TMPDIR";
        if env::var_os(FILHO).is_some() {
            let t = Temp::novo("gf-eval-isolado").unwrap();
            assert_eq!(
                t.path.parent().unwrap(),
                Path::new("/tmp").canonicalize().unwrap()
            );
            return;
        }
        let falso = Temp::novo("gf-eval-tmpdir-falso").unwrap();
        let o = process::Command::new(env::current_exe().unwrap())
            .args([
                "--exact",
                "tree::tests::temp_nao_obedece_tmpdir",
                "--nocapture",
            ])
            .env_clear()
            .env(FILHO, "1")
            .env("TMPDIR", &falso.path)
            .output()
            .unwrap();
        assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stdout));
    }

    #[test]
    fn hardlink_e_recusado() {
        let t = Temp::novo("gf-eval-tree").unwrap();
        fs::write(t.path.join("a.ts"), "a\n").unwrap();
        assert_eq!(ler(&t.path).unwrap().len(), 1);
        fs::hard_link(t.path.join("a.ts"), t.path.join("b.ts")).unwrap();
        let e = ler(&t.path).unwrap_err();
        let h = e.downcast_ref::<HardlinkRecusado>().expect("erro tipado");
        assert_eq!(h.0, "a.ts");
    }

    #[test]
    fn caminho_seguro() {
        assert!(relativo_seguro("src/legado/relatorio.ts"));
        assert!(!relativo_seguro("src/../x"));
        assert!(!relativo_seguro("/etc/passwd"));
        assert!(!relativo_seguro("a b.ts"));
        assert!(!relativo_seguro("it's.ts"));
    }
}
