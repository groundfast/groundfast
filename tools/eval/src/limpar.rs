//! `limpar`: apaga os kept que a rodada deixou. O kept guarda o home
//! temporário da sessão avaliada, então sai assim que o score terminou de ler,
//! e só a raiz que o join confirma: o kept de cada run ligada e a raiz de cada
//! run sem kept, pela linha `ws` que o nosso scaffold escreveu no ndjson (fora
//! do alcance do agente). Raiz que só a linha `  kept temp: ` do `eval.log`
//! cita fica no disco.

use crate::{Exit, OK, QUEBRADO, Saida, score, token, tree, uma_linha, workspace};
use std::{
    collections::BTreeSet,
    fs,
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

/// Exit 0 limpo; 1 com join quebrado, raiz recusada, não corroborada ou que
/// não saiu. Com `manter`, ou com o join quebrado, nada é apagado e cada raiz
/// sai como `TEMP-MANTIDO`.
pub fn limpar(dir: &Path, manter: bool) -> Result<Exit, Saida> {
    let mut raizes = BTreeSet::new();
    let quebrado = match score::carregar_rodada(dir) {
        Err(_) => true,
        Ok(rodada) => {
            let join = score::ligar(&rodada.manifesto, &rodada.agregado, &rodada.linhas);
            score::anunciar(&join.erros);
            raizes.extend(join.ligadas.iter().filter_map(|l| l.kept.clone()));
            raizes.extend(join.sem_kept.iter().cloned());
            !join.erros.is_empty()
        }
    };
    let mut rc = if quebrado { QUEBRADO } else { OK };
    for k in raizes_do_log(dir).difference(&raizes) {
        token(&["TEMP-NAO-CORROBORADO", &k.display().to_string()]);
        rc = QUEBRADO;
    }
    let manter = manter || quebrado;
    if manter {
        token(&["TEMPS-MANTIDOS"]);
    }
    let validas = workspace::raizes_tmp();
    for k in &raizes {
        let nome = k.display().to_string();
        if !workspace::kept_valido(k, &validas) {
            token(&["TEMP-RECUSADO", &nome]);
            rc = QUEBRADO;
        } else if manter {
            token(&["TEMP-MANTIDO", &nome]);
        } else if remover(k) {
            println!("TEMP-REMOVIDO {}", uma_linha(&nome));
        } else {
            token(&["TEMP-FALHOU", &nome]);
            rc = QUEBRADO;
        }
    }
    Ok(rc)
}

fn raizes_do_log(dir: &Path) -> BTreeSet<PathBuf> {
    fs::read_to_string(dir.join("eval.log"))
        .unwrap_or_default()
        .lines()
        .filter_map(|l| l.strip_prefix("  kept temp: "))
        .map(PathBuf::from)
        .collect()
}

/// `uchg` no macOS barra a remoção até de quem é dono. O `chflags` roda antes
/// de liberar os modos e de novo depois, porque um diretório `000` esconde o
/// que tem embaixo.
fn remover(raiz: &Path) -> bool {
    for _ in 0..2 {
        soltar_flags(raiz);
        tree::remover(raiz);
        if fs::symlink_metadata(raiz).is_err() {
            return true;
        }
    }
    false
}

fn soltar_flags(raiz: &Path) {
    if cfg!(target_os = "macos") {
        let _ = Command::new("/usr/bin/chflags")
            .args(["-R", "nouchg"])
            .arg(raiz)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn remocao_sem_permissao_no_pai_falha_sem_apagar() {
        // Testa a falha de I/O sem chmod em /tmp, raiz compartilhada do sistema.
        let t = tree::Temp::novo("gf-eval-permissao").unwrap();
        let kept = t.path.join("e-proprio");
        fs::create_dir(&kept).unwrap();
        fs::set_permissions(&t.path, fs::Permissions::from_mode(0o555)).unwrap();
        let root = fs::write(t.path.join("sonda"), "").is_ok();
        let saiu = remover(&kept);
        fs::set_permissions(&t.path, fs::Permissions::from_mode(0o700)).unwrap();
        if root {
            return;
        } // Root ignora o modo 555: não é prova de recusa.
        assert!(!saiu);
        assert!(kept.is_dir());
    }
}
