use anyhow::{Context, Result, bail};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::{Path, PathBuf},
};
use walkdir::WalkDir;

pub(crate) struct Output {
    bytes: Vec<u8>,
    executable: bool,
}
impl Output {
    pub fn text(text: String) -> Self {
        Self {
            bytes: text.into_bytes(),
            executable: false,
        }
    }
}

/// Recusa links em qualquer componente, inclusive link quebrado no destino.
pub(crate) fn safe_path(root: &Path, path: &Path) -> Result<()> {
    let relative = path.strip_prefix(root).context("caminho fora da raiz")?;
    let mut current = root.to_path_buf();
    for component in relative.components() {
        if !matches!(component, std::path::Component::Normal(_)) {
            bail!("componente de caminho inválido");
        }
        current.push(component);
        match fs::symlink_metadata(&current) {
            Ok(meta) if meta.file_type().is_symlink() => {
                bail!("symlink recusado: {}", current.display())
            }
            Ok(meta) => {
                if !meta.is_file() && !meta.is_dir() {
                    bail!("arquivo especial recusado: {}", current.display());
                }
                #[cfg(unix)]
                {
                    use std::os::unix::fs::MetadataExt;
                    if meta.is_file() && meta.nlink() > 1 {
                        bail!("hardlink recusado: {}", current.display());
                    }
                }
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::NotFound | std::io::ErrorKind::NotADirectory
                ) => {}
            Err(error) => return Err(error.into()),
        }
    }
    Ok(())
}

fn excluded(path: &Path) -> bool {
    path.components().any(|part| part.as_os_str() == "testdata")
        || path
            .file_name()
            .is_some_and(|name| name.to_string_lossy().ends_with(".test.sh"))
}

pub(crate) fn collect_tree(
    root: &Path,
    source: &Path,
    dest: &Path,
    outputs: &mut BTreeMap<PathBuf, Output>,
) -> Result<()> {
    safe_path(root, source)?;
    if !source.exists() {
        return Ok(());
    }
    if !source.is_dir() {
        bail!("esperado diretório: {}", source.display());
    }
    for entry in WalkDir::new(source).follow_links(false) {
        let entry = entry?;
        let relative = entry.path().strip_prefix(source)?;
        if excluded(relative) {
            continue;
        }
        safe_path(root, entry.path())?;
        if entry.file_type().is_dir() {
            continue;
        }
        if !entry.file_type().is_file() {
            bail!("arquivo especial recusado: {}", entry.path().display());
        }
        let executable =
            entry.path().extension().is_some_and(|ext| ext == "sh") || is_executable(entry.path())?;
        outputs.insert(
            dest.join(relative),
            Output {
                bytes: fs::read(entry.path())?,
                executable,
            },
        );
    }
    Ok(())
}

#[cfg(unix)]
fn is_executable(path: &Path) -> Result<bool> {
    use std::os::unix::fs::PermissionsExt;
    Ok(fs::metadata(path)?.permissions().mode() & 0o111 != 0)
}
#[cfg(not(unix))]
fn is_executable(_path: &Path) -> Result<bool> {
    Ok(false)
}

pub(crate) fn reconcile(
    root: &Path,
    outputs: BTreeMap<PathBuf, Output>,
    managed: &[PathBuf],
    check: bool,
) -> Result<()> {
    let mut existing = BTreeSet::new();
    let mut directories = Vec::new();
    let mut missing_trees = Vec::new();
    for tree in managed {
        safe_path(root, tree)?;
        if !tree.exists() {
            missing_trees.push(tree);
            continue;
        }
        if !tree.is_dir() {
            bail!("destino não é diretório: {}", tree.display());
        }
        for entry in WalkDir::new(tree).follow_links(false) {
            let entry = entry?;
            safe_path(root, entry.path())?;
            if entry.file_type().is_dir() {
                directories.push(entry.into_path());
            } else if entry.file_type().is_file() {
                existing.insert(entry.into_path());
            } else {
                bail!("destino especial recusado: {}", entry.path().display());
            }
        }
    }
    let obsolete: Vec<_> = existing
        .iter()
        .filter(|p| !outputs.contains_key(*p))
        .collect();
    let mut changed = Vec::new();
    for (path, output) in &outputs {
        safe_path(root, path)?;
        let differs = match fs::read(path) {
            Ok(bytes) => {
                bytes != output.bytes || cfg!(unix) && is_executable(path)? != output.executable
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::NotFound
                        | std::io::ErrorKind::IsADirectory
                        | std::io::ErrorKind::NotADirectory
                ) =>
            {
                true
            }
            Err(error) => return Err(error.into()),
        };
        if differs {
            changed.push(path);
        }
    }
    if check {
        for path in &changed {
            println!("DRIFT {}", path.strip_prefix(root)?.display());
        }
        for path in &obsolete {
            println!("OBSOLETO {}", path.strip_prefix(root)?.display());
        }
        for tree in &missing_trees {
            println!("AUSENTE {}/", tree.strip_prefix(root)?.display());
        }
        let mut empty_dirs = 0usize;
        for path in &directories {
            if !managed.contains(path) && fs::read_dir(path)?.next().is_none() {
                println!("OBSOLETO {}/", path.strip_prefix(root)?.display());
                empty_dirs += 1;
            }
        }
        if !changed.is_empty()
            || !obsolete.is_empty()
            || !missing_trees.is_empty()
            || empty_dirs != 0
        {
            bail!(
                "gerado divergente: {} alterados, {} obsoletos, {} diretórios ausentes",
                changed.len(),
                obsolete.len() + empty_dirs,
                missing_trees.len()
            );
        }
        println!("gf-build: {} arquivos em dia", outputs.len());
        return Ok(());
    }
    // Somente arquivos inventariados dentro das três árvores geradas; nunca rm -rf.
    // Limpa obsoletos antes de gravar: arquivo→dir (ou o inverso) falha se o
    // caminho antigo ainda ocupar o destino.
    for path in obsolete {
        fs::remove_file(path)?;
    }
    directories.sort_by_key(|p| std::cmp::Reverse(p.components().count()));
    for path in directories {
        if !managed.contains(&path) && fs::read_dir(&path)?.next().is_none() {
            fs::remove_dir(path)?;
        }
    }
    for path in changed {
        let output = &outputs[path];
        fs::create_dir_all(path.parent().context("destino sem pai")?)?;
        fs::write(path, &output.bytes)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(
                path,
                fs::Permissions::from_mode(if output.executable { 0o755 } else { 0o644 }),
            )?;
        }
    }
    for tree in managed {
        fs::create_dir_all(tree)?;
    }
    println!("gf-build: {} arquivos gerados", outputs.len());
    Ok(())
}
