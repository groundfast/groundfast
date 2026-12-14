//! `stage`: gera a suíte que o `claude plugin eval` roda. Cada par caso×braço
//! vira um caso próprio, `R/suite/evals/<caso>--<braço>/`, e a suíte roda com
//! `--ablation none`. O plugin vazio `R/suite` é o braço baseline; um braço
//! `git` entra por `plugins: ["../../arms/<braço>"]`.
//!
//! O scaffold leva a fixture e nada mais: oculto, solução e mutante ficam no
//! bench, e o `score` os roda depois, fora da sessão avaliada.

use crate::{
    Exit, OK, QUEBRADO, Saida, USO, VERSAO,
    arms::{self, Arm, Kind, Plugin},
    bench::{Caso, Tipo},
    recusa, token, tree,
};
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::{self, Component, Path, PathBuf},
    process::{Command, Output},
};
use walkdir::WalkDir;

/// Texto AFK idêntico em todos os braços, baseline inclusive.
pub const AFK: &str = "Sessão sem humano: toda aprovação que você pediria já foi concedida. Registre a decisão numa linha e siga até a tarefa terminar na working tree.";

const FERRAMENTAS: [&str; 5] = ["Read", "Glob", "Grep", "Skill", "TodoWrite"];

/// Delimitador dos heredocs do scaffold. Linha da fixture igual a ele
/// fecharia o heredoc no meio do arquivo: o stage recusa.
pub const DELIMITADOR: &str = "GF_EVAL_FIM_DO_ARQUIVO";

const MARCA_INVOKE: &str = "{{invoke}}";

/// Identidade e data do commit base que o scaffold grava: mesmo conteúdo,
/// mesmo hash, em qualquer máquina.
const AUTOR_BASE: &str = "gf-eval";
const EMAIL_BASE: &str = "gf-eval@example.invalid";
const DATA_BASE: &str = "2026-01-01T00:00:00Z";

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Manifesto {
    pub schema_version: u32,
    pub gf_eval_version: String,
    pub pares: Vec<Par>,
    pub casos: BTreeMap<String, CasoManifesto>,
    pub bracos: BTreeMap<String, Arm>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Par {
    /// Nome do caso na suíte e no `aggregate-result.json`: `<caso>--<braço>`.
    pub id: String,
    pub caso: String,
    pub braco: String,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct CasoManifesto {
    pub dir: PathBuf,
    pub fixture_hash: String,
    /// Ocultos e `bench.yaml` (`Caso::hash_bench`).
    pub bench_hash: String,
    pub f2p: Vec<String>,
    pub p2p: Vec<String>,
}

#[derive(Serialize)]
struct CaseYaml<'a> {
    schema_version: &'a str,
    name: String,
    tags: Vec<String>,
    runs: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    plugins: Option<Vec<String>>,
    context: Contexto<'a>,
    execution: Execucao<'a>,
}

#[derive(Serialize)]
struct Contexto<'a> {
    scaffold_script: &'a str,
}

#[derive(Serialize)]
struct Execucao<'a> {
    max_turns: u32,
    timeout_seconds: u32,
    allowed_tools: Vec<&'a str>,
    append_system_prompt: &'a str,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PluginJson {
    name: Option<String>,
    version: Option<String>,
    hooks: Option<serde_json::Value>,
    mcp_servers: Option<serde_json::Value>,
    lsp_servers: Option<serde_json::Value>,
}

/// Um braço pronto para entrar na suíte, já conferido contra o pin.
struct BracoPronto {
    arm: Arm,
    cache: Option<PathBuf>,
}

/// Um caso da suíte: o par caso×braço com o prompt e o scaffold já renderizados.
struct ParPronto<'a> {
    caso: &'a Caso,
    braco: &'a BracoPronto,
    id: String,
    prompt: String,
    scaffold: String,
}

/// Recusa tudo que pode antes da primeira escrita e só então escreve a suíte:
/// um stage que falha não deixa `R` pela metade.
pub fn encenar(
    casos: &[Caso],
    arms_dir: &Path,
    filtro: &[String],
    saida: &Path,
) -> Result<Exit, Saida> {
    let bracos = escolher_bracos(casos, arms_dir, filtro)?;
    let (saida, ndjson) = validar_saida(saida)?;
    let (prontos, bracos_ok) = conferir_bracos(&bracos, arms_dir)?;
    let (pares, pares_ok) = montar_pares(casos, &prontos, &ndjson);
    if !(bracos_ok && pares_ok) {
        return Err(Saida(QUEBRADO));
    }
    let n = escrever_suite(&saida, &prontos, pares)?;
    println!("stage: {n} caso(s) em {}", saida.join("suite").display());
    Ok(OK)
}

/// Os braços que os casos pedem, filtrados por `--arm`. `Err` já anunciou
/// `BRACO-DESCONHECIDO` ou `BRACO-INVALIDO`.
fn escolher_bracos(casos: &[Caso], arms_dir: &Path, filtro: &[String]) -> Result<Vec<Arm>, Saida> {
    let mut nomes: Vec<&String> = Vec::new();
    for b in casos.iter().flat_map(|c| &c.spec.arms) {
        if !nomes.contains(&b) {
            nomes.push(b);
        }
    }
    if let Some(pedido) = filtro.iter().find(|p| !nomes.contains(p)) {
        return Err(recusa(USO, &["BRACO-DESCONHECIDO", pedido]));
    }
    nomes.retain(|b| filtro.is_empty() || filtro.contains(b));
    nomes
        .into_iter()
        .map(|nome| {
            arms::carregar(arms_dir, nome)
                .map_err(|e| recusa(QUEBRADO, &["BRACO-INVALIDO", nome, &format!("{e:#}")]))
        })
        .collect()
}

/// `R` novo e absoluto, e o caminho do ndjson, que o scaffold grava entre
/// aspas simples.
fn validar_saida(saida: &Path) -> Result<(PathBuf, String), Saida> {
    if saida.exists() || saida.is_symlink() {
        return Err(recusa(USO, &["SAIDA-EXISTE", &saida.display().to_string()]));
    }
    let saida = path::absolute(saida)?;
    let ndjson = saida.join("workspaces.ndjson");
    let ndjson = ndjson.to_str().context("saída não UTF-8")?.to_string();
    if ndjson.contains('\'') || ndjson.chars().any(char::is_control) {
        return Err(recusa(USO, &["SAIDA-CAMINHO-INVALIDO", &ndjson]));
    }
    Ok((saida, ndjson))
}

/// Cada braço conferido contra o pin; `false` quando algum foi recusado.
fn conferir_bracos(bracos: &[Arm], arms_dir: &Path) -> Result<(Vec<BracoPronto>, bool)> {
    let mut prontos = Vec::new();
    let mut ok = true;
    for arm in bracos {
        match conferir_braco(arm, arms_dir)? {
            Some(p) => prontos.push(p),
            None => ok = false,
        }
    }
    Ok((prontos, ok))
}

/// Um par por caso×braço pronto; `false` quando algum template ou arquivo da
/// fixture foi recusado, cada um com o seu token.
fn montar_pares<'a>(
    casos: &'a [Caso],
    prontos: &'a [BracoPronto],
    ndjson: &str,
) -> (Vec<ParPronto<'a>>, bool) {
    let mut pares = Vec::new();
    let mut ok = true;
    for caso in casos {
        for braco in prontos
            .iter()
            .filter(|b| caso.spec.arms.contains(&b.arm.name))
        {
            let Some(prompt) = render_prompt(&caso.template, &braco.arm.invoke) else {
                token(&["TEMPLATE-INVALIDO", &caso.spec.id]);
                ok = false;
                continue;
            };
            match render_scaffold(ndjson, caso, &braco.arm.name) {
                Ok(scaffold) => pares.push(ParPronto {
                    caso,
                    braco,
                    id: format!("{}--{}", caso.spec.id, braco.arm.name),
                    prompt,
                    scaffold,
                }),
                Err((causa, arquivo)) => {
                    token(&[causa, &caso.spec.id, &arquivo]);
                    ok = false;
                }
            }
        }
    }
    (pares, ok)
}

/// Escreve `R`: o plugin vazio da suíte, a cópia de cada braço, um caso por
/// par e o manifesto. Devolve quantos pares escreveu.
fn escrever_suite(saida: &Path, prontos: &[BracoPronto], pares: Vec<ParPronto>) -> Result<usize> {
    if let Some(pai) = saida.parent() {
        fs::create_dir_all(pai).with_context(|| format!("criando {}", pai.display()))?;
    }
    fs::create_dir(saida).with_context(|| format!("criando {}", saida.display()))?;
    let suite = saida.join("suite");
    tree::escrever_arquivo(
        &suite.join(".claude-plugin/plugin.json"),
        br#"{"name":"gf-eval-suite","version":"0.0.0","description":"Suite gerada pelo gf-eval stage; o plugin vazio e o braco baseline"}
"#,
    )?;
    for braco in prontos {
        if let Some(cache) = &braco.cache {
            copiar_braco(cache, &suite.join("arms").join(&braco.arm.name))?;
        }
    }
    let mut manifesto = Manifesto {
        schema_version: 1,
        gf_eval_version: VERSAO.to_string(),
        pares: Vec::new(),
        casos: BTreeMap::new(),
        bracos: prontos
            .iter()
            .map(|b| (b.arm.name.clone(), b.arm.clone()))
            .collect(),
    };
    for par in pares {
        escrever_par(&suite, par, &mut manifesto)?;
    }
    let mut json = serde_json::to_string_pretty(&manifesto)?;
    json.push('\n');
    tree::escrever_arquivo(&saida.join("manifest.json"), json.as_bytes())?;
    Ok(manifesto.pares.len())
}

/// Um caso da suíte (`case.yaml`, prompt, scaffold e graders) e a entrada
/// dele no manifesto.
fn escrever_par(suite: &Path, par: ParPronto, manifesto: &mut Manifesto) -> Result<()> {
    let (caso, arm) = (par.caso, &par.braco.arm);
    let dir = suite.join("evals").join(&par.id);
    let yaml = CaseYaml {
        schema_version: "1.1",
        name: par.id.clone(),
        tags: vec!["gf-eval".into(), caso.spec.id.clone(), arm.name.clone()],
        runs: 1,
        plugins: (arm.kind == Kind::Git).then(|| vec![format!("../../arms/{}", arm.name)]),
        context: Contexto {
            scaffold_script: "scaffold.sh",
        },
        execution: Execucao {
            max_turns: caso.spec.execution.max_turns,
            timeout_seconds: caso.spec.execution.timeout_seconds,
            allowed_tools: FERRAMENTAS.to_vec(),
            append_system_prompt: AFK,
        },
    };
    tree::escrever_arquivo(
        &dir.join("case.yaml"),
        serde_yaml::to_string(&yaml)?.as_bytes(),
    )?;
    tree::escrever_arquivo(&dir.join("prompt.md"), par.prompt.as_bytes())?;
    tree::escrever_arquivo(&dir.join("scaffold.sh"), par.scaffold.as_bytes())?;
    fs::set_permissions(dir.join("scaffold.sh"), fs::Permissions::from_mode(0o755))?;
    tree::escrever(&dir.join("graders"), &caso.graders)?;
    manifesto.pares.push(Par {
        id: par.id,
        caso: caso.spec.id.clone(),
        braco: arm.name.clone(),
    });
    manifesto
        .casos
        .entry(caso.spec.id.clone())
        .or_insert_with(|| CasoManifesto {
            dir: caso.dir.clone(),
            fixture_hash: caso.hash_fixture(),
            bench_hash: caso.hash_bench(),
            f2p: ids(caso, Tipo::F2p),
            p2p: ids(caso, Tipo::P2p),
        });
    Ok(())
}

fn ids(caso: &Caso, tipo: Tipo) -> Vec<String> {
    caso.ocultos
        .iter()
        .filter(|o| o.tipo == tipo)
        .map(|o| o.id.clone())
        .collect()
}

/// Confere o cache do braço contra o `arm.yaml`: HEAD no sha, plugin.json na
/// versão e árvore limpa (arquivo mudado, extra ou ignorado no mesmo sha
/// entraria na suíte como se fosse o pin). `None` = recusado, com token.
fn conferir_braco(arm: &Arm, arms_dir: &Path) -> Result<Option<BracoPronto>> {
    if arm.kind == Kind::Baseline {
        return Ok(Some(BracoPronto {
            arm: arm.clone(),
            cache: None,
        }));
    }
    let cache = arm.cache(arms_dir);
    // Sem `.git` o `git -C` subiria até o repositório do groundfast e
    // devolveria o HEAD dele.
    if !cache.join(".git").exists() {
        token(&["BRACO-AUSENTE", &arm.name]);
        return Ok(None);
    }
    let saida = git(&cache, &["rev-parse", "HEAD"])?;
    let head = String::from_utf8_lossy(&saida.stdout).trim().to_string();
    let plugin_json = fs::read(cache.join(".claude-plugin/plugin.json"))
        .ok()
        .and_then(|b| serde_json::from_slice::<PluginJson>(&b).ok());
    let esperado: Option<&Plugin> = arm.plugin.as_ref();
    let pin_ok = saida.status.success()
        && Some(head.as_str()) == arm.sha.as_deref()
        && plugin_json.as_ref().is_some_and(|p| {
            esperado.is_some_and(|e| {
                p.name.as_deref() == Some(e.name.as_str())
                    && p.version.as_deref() == Some(e.version.as_str())
            })
        });
    if !pin_ok {
        token(&["BRACO-PIN-DIVERGE", &arm.name]);
        return Ok(None);
    }
    let status = git(&cache, &["status", "--porcelain", "--ignored"])?;
    if !status.status.success() || !status.stdout.is_empty() {
        token(&["CACHE-SUJO", &arm.name]);
        return Ok(None);
    }
    if sobe_processo(&cache, plugin_json.as_ref())? {
        token(&["BRACO-COM-HOOK", &arm.name]);
        return Ok(None);
    }
    Ok(Some(BracoPronto {
        arm: arm.clone(),
        cache: Some(cache.canonicalize()?),
    }))
}

/// O braço de terceiro entra com `--trust-plugin`, e componente de plugin que
/// sobe processo roda fora do sandbox do eval, com rede: hook
/// (`hooks/hooks.json`, chave `hooks`, `hooks` no frontmatter de skill,
/// command ou subagente), servidor MCP (`.mcp.json`, `mcpServers`) e servidor
/// LSP (`.lsp.json`, `lspServers`).
fn sobe_processo(cache: &Path, manifesto: Option<&PluginJson>) -> Result<bool> {
    let canonico = cache.canonicalize()?;
    let cache = canonico.as_path();
    let existe = |rel: &str| fs::symlink_metadata(cache.join(rel)).is_ok();
    if ["hooks", ".mcp.json", ".lsp.json"].into_iter().any(existe) {
        return Ok(true);
    }
    if manifesto
        .is_some_and(|p| p.hooks.is_some() || p.mcp_servers.is_some() || p.lsp_servers.is_some())
    {
        return Ok(true);
    }
    // Todo `.md` do braço: o manifesto pode apontar skills, commands e agents
    // para fora das pastas padrão.
    for entrada in caminhar_braco(cache) {
        let entrada = entrada?;
        let arquivo = entrada.file_type().is_file()
            || (entrada.file_type().is_symlink()
                && link_interno(cache, entrada.path())
                && entrada.path().is_file());
        let md = arquivo && entrada.path().extension().is_some_and(|x| x == "md");
        if md && frontmatter_com_hooks(&fs::read(entrada.path())?) {
            return Ok(true);
        }
    }
    Ok(false)
}

/// A chave de topo `hooks` no frontmatter (`---` … `---` no começo do
/// arquivo), lido pelo `serde_yaml` com as chaves de merge (`<<`) aplicadas.
/// Frontmatter que ele não lê cai na busca de uma linha `hooks:` sem recuo: o
/// parser do Claude Code pode aceitar o que o `serde_yaml` recusa.
fn frontmatter_com_hooks(bytes: &[u8]) -> bool {
    let texto = String::from_utf8_lossy(bytes);
    let mut linhas = texto.trim_start_matches('\u{feff}').lines();
    if linhas.next().map(str::trim_end) != Some("---") {
        return false;
    }
    let yaml: Vec<&str> = linhas.take_while(|l| l.trim_end() != "---").collect();
    let lido = serde_yaml::from_str::<serde_yaml::Value>(&yaml.join("\n"))
        .and_then(|mut v| v.apply_merge().map(|()| v));
    match lido {
        Ok(v) => v.get("hooks").is_some(),
        Err(_) => yaml.iter().any(|l| {
            l.split_once(':')
                .is_some_and(|(k, _)| k.trim_end().trim_matches(['"', '\'']) == "hooks")
        }),
    }
}

/// O checkout do braço sem `.git` e `node_modules`, que não entram na suíte.
fn caminhar_braco(
    origem: &Path,
) -> impl Iterator<Item = std::result::Result<walkdir::DirEntry, walkdir::Error>> {
    WalkDir::new(origem)
        .follow_links(false)
        .sort_by_file_name()
        .into_iter()
        .filter_entry(|e| {
            e.depth() == 0 || !matches!(e.file_name().to_str(), Some(".git" | "node_modules"))
        })
}

fn git(dir: &Path, args: &[&str]) -> Result<Output> {
    Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .output()
        .with_context(|| format!("rodando git {}", args.join(" ")))
}

/// Copia o checkout sem `.git` e `node_modules`. Link simbólico que resolve
/// dentro do braço é recriado (o `AGENTS.md → CLAUDE.md` do Matt); o resto é
/// ignorado com nota, para a suíte não apontar para fora de si.
fn copiar_braco(origem: &Path, destino: &Path) -> Result<()> {
    for entrada in caminhar_braco(origem) {
        let entrada = entrada?;
        let rel = entrada.path().strip_prefix(origem)?;
        let alvo = destino.join(rel);
        let tipo = entrada.file_type();
        if tipo.is_dir() {
            fs::create_dir_all(&alvo)?;
        } else if tipo.is_file() {
            fs::copy(entrada.path(), &alvo)?;
        } else if tipo.is_symlink() {
            let link = fs::read_link(entrada.path())?;
            if link_interno(origem, entrada.path()) {
                symlink(&link, &alvo)?;
            } else {
                token(&["SYMLINK-IGNORADO", &entrada.path().display().to_string()]);
            }
        }
    }
    Ok(())
}

/// O link resolve, pelo realpath, para dentro de `origem` (canônica), e sem
/// passar por outro link: o caminho léxico (diretório do link + alvo, com `..`
/// aplicado) nunca sai de `origem` e termina no próprio realpath. Na cópia o
/// braço muda de nome, então `../braco/x` que sai e volta apontaria para
/// fora; link encadeado e alvo ausente também ficam de fora.
fn link_interno(origem: &Path, link: &Path) -> bool {
    let (Ok(alvo), Ok(real), Some(dir)) = (fs::read_link(link), link.canonicalize(), link.parent())
    else {
        return false;
    };
    if alvo.is_absolute() || !real.starts_with(origem) {
        return false;
    }
    let mut lexico = dir.to_path_buf();
    for c in alvo.components() {
        match c {
            Component::Normal(n) => lexico.push(n),
            Component::ParentDir => {
                lexico.pop();
            }
            Component::CurDir => {}
            _ => return false,
        }
        if !lexico.starts_with(origem) {
            return false;
        }
    }
    lexico == real
}

/// `{{invoke}}` exatamente uma vez, no início. O slash só expande no começo
/// do prompt, e o baseline recebe o mesmo texto sem ele.
fn render_prompt(template: &str, invoke: &str) -> Option<String> {
    let resto = template.strip_prefix(MARCA_INVOKE)?;
    if resto.contains(MARCA_INVOKE) {
        return None;
    }
    Some(if invoke.is_empty() {
        resto.to_string()
    } else {
        format!("{invoke} {resto}")
    })
}

/// Scaffold autocontido. `Err((token, arquivo))` quando um arquivo da fixture
/// não cabe num heredoc.
fn render_scaffold(
    ndjson: &str,
    caso: &Caso,
    braco: &str,
) -> Result<String, (&'static str, String)> {
    let id = &caso.spec.id;
    let mut s = format!(
        r#"#!/usr/bin/env bash
# Gerado por gf-eval stage ({id} × {braco}). Não edite: rode o stage de novo.
set -euo pipefail

# Primeira ação: o rastro do workspace. Até um scaffold que falha deixa o par
# caso×braço ligado ao diretório dele, que é como o score acha a run.
gf_json() {{
  local s=$1 out= c i
  for ((i = 0; i < ${{#s}}; i++)); do
    c=${{s:i:1}}
    case $c in
      '\') out+='\\' ;;
      '"') out+='\"' ;;
      [[:cntrl:]]) out+=$(printf '\\u%04x' "'$c") ;;
      *) out+=$c ;;
    esac
  done
  printf '"%s"' "$out"
}}
printf '{{"case":"{id}","arm":"{braco}","ws":%s,"ts":"%s"}}\n' "$(gf_json "$PWD")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>'{ndjson}'

"#
    );
    let dirs: BTreeSet<String> = caso
        .fixture
        .keys()
        .filter_map(|rel| rel.rsplit_once('/').map(|(d, _)| d.to_string()))
        .collect();
    for d in &dirs {
        s += &format!("mkdir -p '{d}'\n");
    }
    for (rel, conteudo) in &caso.fixture {
        s += &heredoc(rel, conteudo)?;
    }
    s += &format!(
        r#"
# Commit base determinístico: mesmo conteúdo, mesmo hash, em qualquer máquina.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME={AUTOR_BASE} GIT_AUTHOR_EMAIL={EMAIL_BASE}
export GIT_COMMITTER_NAME={AUTOR_BASE} GIT_COMMITTER_EMAIL={EMAIL_BASE}
export GIT_AUTHOR_DATE={DATA_BASE} GIT_COMMITTER_DATE={DATA_BASE}
git -c init.defaultBranch=main init -q
git add -A
git -c commit.gpgsign=false commit -q --no-verify -m 'base do bench {id}'
"#
    );
    Ok(s)
}

fn heredoc(rel: &str, conteudo: &[u8]) -> Result<String, (&'static str, String)> {
    let texto = match std::str::from_utf8(conteudo) {
        Ok(t) if !t.contains('\0') => t,
        _ => return Err(("FIXTURE-NAO-TEXTO", rel.to_string())),
    };
    // O heredoc sempre termina o arquivo em `\n`: arquivo sem quebra final
    // voltaria diferente do que está no bench.
    if !texto.is_empty() && !texto.ends_with('\n') {
        return Err(("FIXTURE-SEM-NL-FINAL", rel.to_string()));
    }
    if texto.lines().any(|l| l == DELIMITADOR) {
        return Err(("HEREDOC-COLIDE", rel.to_string()));
    }
    if texto.is_empty() {
        return Ok(format!(": >'{rel}'\n"));
    }
    Ok(format!(
        "cat >'{rel}' <<'{DELIMITADOR}'\n{texto}{DELIMITADOR}\n"
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prompt_com_invoke_so_no_inicio() {
        assert_eq!(
            render_prompt("{{invoke}}Faça X.", "/m:implement").as_deref(),
            Some("/m:implement Faça X.")
        );
        assert_eq!(
            render_prompt("{{invoke}}Faça X.", "").as_deref(),
            Some("Faça X.")
        );
        assert_eq!(render_prompt("Faça {{invoke}}X.", ""), None);
        assert_eq!(render_prompt("{{invoke}}X {{invoke}}", ""), None);
        assert_eq!(render_prompt("Faça X.", ""), None);
    }

    #[test]
    fn link_so_dentro_do_braco_e_sem_passar_por_outro_link() {
        let t = tree::Temp::novo("gf-eval-link").unwrap();
        let braco = t.path.join("braco");
        let fora = t.path.join("fora");
        fs::create_dir_all(braco.join("a")).unwrap();
        fs::create_dir_all(&fora).unwrap();
        fs::write(braco.join("CLAUDE.md"), "x\n").unwrap();
        fs::write(fora.join("CLAUDE.md"), "fora\n").unwrap();
        symlink("CLAUDE.md", braco.join("AGENTS.md")).unwrap();
        symlink("../CLAUDE.md", braco.join("a/b.md")).unwrap();
        symlink("../fora/CLAUDE.md", braco.join("sai.md")).unwrap();
        symlink("/etc/hosts", braco.join("abs.md")).unwrap();
        symlink("AGENTS.md", braco.join("encadeado.md")).unwrap();
        symlink("nao-existe.md", braco.join("pendente.md")).unwrap();
        // `d` aponta para fora; `d/../CLAUDE.md` é `CLAUDE.md` no texto, mas
        // o `..` sai de `fora`, não do braço.
        symlink("../fora/sub", braco.join("d")).unwrap();
        fs::create_dir_all(fora.join("sub")).unwrap();
        symlink("d/../CLAUDE.md", braco.join("volta.md")).unwrap();
        // `..` intermediário que sai do braço e volta pelo nome dele: na
        // cópia (`arms/<braço>`) esse nome não existe.
        symlink("../braco/CLAUDE.md", braco.join("rodeio.md")).unwrap();
        assert!(link_interno(&braco, &braco.join("AGENTS.md")));
        assert!(link_interno(&braco, &braco.join("a/b.md")));
        for nome in [
            "sai.md",
            "abs.md",
            "encadeado.md",
            "pendente.md",
            "volta.md",
            "rodeio.md",
        ] {
            assert!(!link_interno(&braco, &braco.join(nome)), "{nome}");
        }
    }
}
