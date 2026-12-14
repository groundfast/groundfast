//! `verify-bench`: confere que cada tarefa está correta antes de gastar
//! dinheiro. Na árvore nua, F2P vermelho e P2P verde; com a solução, tudo
//! verde; com cada mutante, todo id de `kills` vermelho e nenhum P2P vermelho
//! (`MUTANTE-DERRUBA-P2P`: um mutante que quebra a compilação derruba tudo e
//! não mede nada). Roda só código nosso (fixture, solução, mutantes), por isso
//! dispensa sandbox.

use crate::{
    Exit, OK, QUEBRADO,
    bench::{Caso, Oculto, Tipo},
    runner::{Resultado, Runner},
    token,
    tree::{self, Arvore},
};
use anyhow::{Context, Result};
use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
    time::Duration,
};

pub fn verificar(runner: &Runner, casos: &[Caso]) -> Result<Exit> {
    let mut quebrado = false;
    for caso in casos {
        quebrado |= verificar_caso(runner, caso)?;
    }
    Ok(if quebrado { QUEBRADO } else { OK })
}

/// Um token por causa, cada um numa linha. Devolve `true` se o caso quebrou.
fn verificar_caso(runner: &Runner, caso: &Caso) -> Result<bool> {
    let id = caso.spec.id.as_str();
    let mut quebrou = false;
    // `TIMEOUT-TESTE` acompanha a falha que o timeout explica.
    let mut falha = |partes: &[&str], r: Option<&Resultado>| {
        quebrou = true;
        let mut linha = vec![partes[0], id];
        linha.extend(&partes[1..]);
        token(&linha);
        if r.is_some_and(Resultado::timeout) {
            token(&["TIMEOUT-TESTE", id, partes[partes.len() - 1]]);
        }
    };
    conferir_formato(caso, &mut falha);

    let timeout = Duration::from_secs(caso.spec.test_timeout_seconds);
    let base = &caso.fixture;
    for (rel, r) in visiveis_vermelhos(runner, caso, base, timeout)? {
        falha(&["VISIVEL-VERMELHO-NA-BASE", &rel], Some(&r));
    }
    for (o, r) in rodar_ocultos(runner, caso, base, timeout)? {
        match (o.tipo, r.verde()) {
            (Tipo::F2p, true) => falha(&["F2P-VERDE-NA-BASE", &o.id], None),
            (Tipo::P2p, false) => falha(&["P2P-VERMELHO-NA-BASE", &o.id], Some(&r)),
            _ => {}
        }
    }

    let Some(solucao) = aplicar(base, &caso.dir.join("solution.patch"))? else {
        falha(&["SOLUCAO-NAO-APLICA"], None);
        return Ok(true);
    };
    for (rel, r) in visiveis_vermelhos(runner, caso, &solucao, timeout)? {
        falha(&["SOLUCAO-VERMELHA", &rel], Some(&r));
    }
    for (o, r) in rodar_ocultos(runner, caso, &solucao, timeout)? {
        if !r.verde() {
            falha(&["SOLUCAO-VERMELHA", &o.id], Some(&r));
        }
    }

    for m in &caso.spec.mutants {
        let nome = m.nome();
        let Some(mutante) = aplicar(&solucao, &caso.dir.join(&m.patch))? else {
            falha(&["MUTANTE-NAO-APLICA", nome], None);
            continue;
        };
        let vermelhos_com_r: Vec<(&Oculto, Resultado)> =
            rodar_ocultos(runner, caso, &mutante, timeout)?
                .into_iter()
                .filter(|(_, r)| !r.verde())
                .collect();
        let vermelhos: Vec<String> = vermelhos_com_r.iter().map(|(o, _)| o.id.clone()).collect();
        // Mutante que não derruba nada é um teste que não mede o que diz
        // medir; um mutante idêntico à solução tem de cair aqui.
        if vermelhos.is_empty() {
            falha(&["MUTANTE-SOBREVIVEU", nome], None);
            continue;
        }
        // P2P é comportamento que o mutante não pode tocar: vermelho aqui é
        // mutante quebrado (sintaxe, import), não uma falha que ele provoca.
        for (o, r) in vermelhos_com_r.iter().filter(|(o, _)| o.tipo == Tipo::P2p) {
            falha(&["MUTANTE-DERRUBA-P2P", nome, &o.id], Some(r));
        }
        // Id desconhecido já saiu como `KILL-DESCONHECIDO`.
        for alvo in m
            .kills
            .iter()
            .filter(|k| caso.ocultos.iter().any(|o| &o.id == *k))
        {
            if !vermelhos.contains(alvo) {
                falha(&["MUTANTE-ERROU-ALVO", nome, alvo], None);
            }
        }
    }
    Ok(quebrou)
}

/// ACs, F2P e `kills` que se apontam: cada AC com um F2P, cada F2P com um AC,
/// cada mutante com `kills` de ids que existem. Não roda teste.
fn conferir_formato(caso: &Caso, falha: &mut dyn FnMut(&[&str], Option<&Resultado>)) {
    for ac in &caso.spec.acs {
        if !caso
            .ocultos
            .iter()
            .any(|o| o.tipo == Tipo::F2p && o.ac.as_deref() == Some(ac.id.as_str()))
        {
            falha(&["AC-SEM-F2P", &ac.id], None);
        }
    }
    for o in caso.ocultos.iter().filter(|o| o.tipo == Tipo::F2p) {
        let aponta =
            o.ac.as_deref()
                .is_some_and(|ac| caso.spec.acs.iter().any(|a| a.id == ac));
        if !aponta {
            falha(&["F2P-SEM-AC", &o.id], None);
        }
    }
    for m in &caso.spec.mutants {
        if m.kills.is_empty() {
            falha(&["KILLS-VAZIO", m.nome()], None);
        }
        for alvo in m
            .kills
            .iter()
            .filter(|k| !caso.ocultos.iter().any(|o| &o.id == *k))
        {
            falha(&["KILL-DESCONHECIDO", m.nome(), alvo], None);
        }
    }
}

fn visiveis_vermelhos(
    runner: &Runner,
    caso: &Caso,
    arvore: &Arvore,
    timeout: Duration,
) -> Result<Vec<(String, Resultado)>> {
    let mut vermelhos = Vec::new();
    for rel in caso.visiveis() {
        let r = runner.testar(arvore, &rel, timeout)?;
        if !r.verde() {
            vermelhos.push((rel, r));
        }
    }
    Ok(vermelhos)
}

fn rodar_ocultos<'a>(
    runner: &Runner,
    caso: &'a Caso,
    arvore: &Arvore,
    timeout: Duration,
) -> Result<Vec<(&'a Oculto, Resultado)>> {
    caso.ocultos
        .iter()
        .map(|o| Ok((o, runner.testar_oculto(arvore, o, &o.conteudo, timeout)?)))
        .collect()
}

/// Aplica o patch com `git apply` numa cópia e devolve a árvore resultante;
/// `None` se não aplica. Patch vazio é um mutante idêntico ao ponto de
/// partida: aplica sem mudar nada, e o mutante tem de sobreviver.
pub(crate) fn aplicar(arvore: &Arvore, patch: &Path) -> Result<Option<Arvore>> {
    let texto = match fs::read(patch) {
        Ok(t) => t,
        Err(_) => return Ok(None),
    };
    if texto.iter().all(u8::is_ascii_whitespace) {
        return Ok(Some(arvore.clone()));
    }
    let temp = tree::Temp::novo("gf-eval-patch")?;
    let dir = temp.path.join("arvore");
    tree::escrever(&dir, arvore)?;
    // Fora de repositório o `git apply` age como `patch`; o teto impede que
    // ele suba até achar um repositório acima do temp.
    let status = Command::new("git")
        .args(["apply", "--whitespace=nowarn"])
        .arg(patch)
        .current_dir(&dir)
        .env("GIT_CEILING_DIRECTORIES", &temp.path)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .context("rodando git apply")?;
    if !status.success() {
        return Ok(None);
    }
    Ok(Some(tree::ler(&dir).context("lendo árvore com patch")?))
}
