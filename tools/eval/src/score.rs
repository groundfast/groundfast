//! `score`: a nota que vale. Lê o manifesto do stage, o `workspaces.ndjson`
//! que os scaffolds escreveram e o `aggregate-result.json` do eval; liga cada
//! run ao seu workspace pela raiz `<kept>`; monta a árvore candidata (fixture
//! mais os prefixos `editable` do workspace) e roda cada teste oculto sob o
//! sandbox do SO.
//!
//! Tudo que não roda código do agente (manifesto, bench, join, régua do kept)
//! vem antes do sandbox: um host sem sandbox ainda acusa a rodada quebrada.

use crate::{
    Exit, OK, QUEBRADO, Saida, USO, VERSAO,
    arms::Arm,
    bench::{self, Caso, Oculto, Tipo},
    recusa, relatorio,
    runner::{Isolamento, Resultado, Runner},
    stage::{Manifesto, Par},
    token,
    tree::Arvore,
    uma_linha, verify,
    workspace::{self, Tokens, dir_real},
};
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap, HashSet},
    env, fs,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    time::Duration,
};

/// Desfecho do `error` que o eval escreveu. As formas vêm do binário do
/// Claude Code 2.1.286: `scaffold failed (exit <N>): <stderr>`,
/// `run could not start (<causa>) — see the debug log` (a run caiu antes do
/// scaffold), o texto inteiro `timed out after <N>s` e, quando o agente
/// termina mal, `exit <N>: <mensagem>`, com `Reached maximum number of turns
/// (<N>)` no limite de turnos e o erro da API ou do plano no limite de uso.
/// Todo padrão é ancorado no começo, e o que não casa vira `erro-infra`:
/// `scaffold failed` e `run could not start` inclusive, mesmo quando o texto
/// deles cita um timeout.
fn mapear_erro(erro: &str) -> &'static str {
    let segundos = erro
        .strip_prefix("timed out after ")
        .and_then(|r| r.strip_suffix('s'));
    if segundos.is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())) {
        return "timeout";
    }
    if let Some(msg) = mensagem_de_saida(erro) {
        if msg.starts_with("Reached maximum number of turns (") {
            return "max-turns";
        }
        if msg.starts_with("You've hit your") || msg.contains("\"type\":\"rate_limit_error\"") {
            return "rate-limit";
        }
    }
    "erro-infra"
}

/// `exit <código>: <mensagem>` → `<mensagem>`.
fn mensagem_de_saida(erro: &str) -> Option<&str> {
    let (codigo, msg) = erro.strip_prefix("exit ")?.split_once(": ")?;
    (!codigo.is_empty() && codigo.bytes().all(|b| b.is_ascii_digit())).then_some(msg)
}

/// Um token por run. O que os testes dizem vale até o `error` explicar um
/// fim anormal: aí o motivo do erro substitui, menos quando resolveu.
fn desfecho(
    f2p_ok: bool,
    p2p_ok: bool,
    sem_mudanca: bool,
    ws_ausente: bool,
    erro: Option<&str>,
) -> &'static str {
    if f2p_ok && p2p_ok && !ws_ausente {
        return "resolvido";
    }
    if let Some(e) = erro {
        return mapear_erro(e);
    }
    if ws_ausente {
        return "erro-infra";
    }
    if sem_mudanca {
        return "sem-mudanca";
    }
    if !p2p_ok {
        return "regressao";
    }
    "incompleto"
}

/// pass@k = 1 − C(n−c,k)/C(n,k): chance de ao menos um acerto em k tentativas.
fn pass_at_k(n: u32, c: u32, k: u32) -> Option<f64> {
    if n == 0 || k == 0 || k > n || c > n {
        return None;
    }
    if n - c < k {
        return Some(1.0);
    }
    let razao: f64 = (0..k)
        .map(|i| f64::from(n - c - i) / f64::from(n - i))
        .product();
    Some(1.0 - razao)
}

/// pass^k = C(c,k)/C(n,k): chance de acertar as k tentativas.
fn pass_hat_k(n: u32, c: u32, k: u32) -> Option<f64> {
    if n == 0 || k == 0 || k > n || c > n {
        return None;
    }
    if c < k {
        return Some(0.0);
    }
    Some(
        (0..k)
            .map(|i| f64::from(c - i) / f64::from(n - i))
            .product(),
    )
}

// --- entradas -------------------------------------------------------------

/// Linha que o scaffold gerado escreve. Formato nosso: campo a mais é erro.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct LinhaWs {
    pub case: String,
    pub arm: String,
    pub ws: String,
    pub ts: String,
}

/// `aggregate-result.json` schemaVersion 1. Formato do eval: a doc manda
/// ignorar campo desconhecido, então nada de `deny_unknown_fields` aqui.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Agregado {
    pub schema_version: u32,
    #[serde(default)]
    pub claude_version: Option<String>,
    #[serde(default)]
    pub cost_usd: Option<f64>,
    #[serde(default)]
    pub partial: Option<bool>,
    #[serde(default)]
    pub partial_reason: Option<String>,
    #[serde(default)]
    pub suite: Option<SuiteAg>,
    #[serde(default)]
    pub cases: Vec<CasoAg>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SuiteAg {
    #[serde(default)]
    pub model_override: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct CasoAg {
    pub name: String,
    #[serde(default)]
    pub arms: ArmsAg,
}

#[derive(Debug, Default, Deserialize)]
pub struct ArmsAg {
    #[serde(default)]
    pub with: Vec<RunAg>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RunAg {
    #[serde(default)]
    pub trace_path: Option<String>,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub turns: Option<u32>,
    #[serde(default)]
    pub cost_usd: Option<f64>,
    #[serde(default)]
    pub duration_seconds: Option<f64>,
}

// --- saída ----------------------------------------------------------------

#[derive(Debug, Serialize)]
pub(crate) struct Contagem {
    pub verdes: u32,
    pub total: u32,
    pub vermelhos: Vec<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct RunScore {
    pub caso: String,
    pub braco: String,
    pub run: usize,
    /// `null` na run sem kept (scaffold falho).
    pub kept: Option<String>,
    pub desfecho: String,
    pub error: Option<String>,
    pub cost_usd: Option<f64>,
    pub duration_seconds: Option<f64>,
    pub turns: Option<u32>,
    pub tokens: Option<Tokens>,
    pub skill_expandiu: String,
    /// Os ocultos rodaram sobre a candidata. `false` (sem kept, sem workspace,
    /// candidata que não deu para pontuar): `f2p` e `p2p` não medem nada e
    /// ficam fora das médias.
    pub pontuada: bool,
    pub f2p: Contagem,
    pub p2p: Contagem,
    pub notas: Vec<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Agregados {
    pub caso: String,
    pub braco: String,
    pub n: u32,
    pub c: u32,
    pub pass_at_1: Option<f64>,
    pub pass_hat_n: Option<f64>,
    pub f2p_medio: Option<f64>,
    pub p2p_taxa: Option<f64>,
    pub custo_medio_usd: Option<f64>,
    /// `null` com c = 0: o report mostra `n/d`.
    pub custo_por_resolvido_usd: Option<f64>,
    pub duracao_media_s: Option<f64>,
    pub turnos_medio: Option<f64>,
    pub tokens_medios: Option<TokensMedios>,
    pub desfechos: BTreeMap<String, u32>,
    pub skill_expandiu: BTreeMap<String, u32>,
    pub n_pequeno: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct TokensMedios {
    pub input: f64,
    pub output: f64,
    pub cache_read: f64,
    pub cache_creation: f64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Score {
    pub schema_version: u32,
    pub gf_eval_version: String,
    pub claude_version: Option<String>,
    pub modelo: Option<String>,
    pub partial: bool,
    pub partial_reason: Option<String>,
    pub custo_total_usd: Option<f64>,
    pub sandbox: String,
    pub pins: Pins,
    /// Causas da rodada que não a quebram: `SEM-LINHA-NDJSON` e, com eval
    /// parcial, `PAR-SEM-RUN`.
    pub notas: Vec<String>,
    pub runs: Vec<RunScore>,
    pub agregados: Vec<Agregados>,
}

#[derive(Debug, Serialize)]
pub(crate) struct Pins {
    pub bracos: BTreeMap<String, Arm>,
    pub fixtures: BTreeMap<String, String>,
}

// --- join -----------------------------------------------------------------

/// Uma run do eval ligada ao workspace que o scaffold dela registrou.
pub struct Ligada<'a> {
    pub par: &'a Par,
    pub run: usize,
    /// `None`: o eval não guardou trace nem kept (`tracePath: ""` com `error`),
    /// o que ele faz quando o scaffold falha ou a run nem começa.
    pub kept: Option<PathBuf>,
    pub dados: &'a RunAg,
}

pub struct Join<'a> {
    pub ligadas: Vec<Ligada<'a>>,
    /// Raízes das linhas do ndjson que as runs sem kept consumiram.
    pub sem_kept: Vec<PathBuf>,
    /// Causas que não quebram o join (`SEM-LINHA-NDJSON`), um token cada.
    pub notas: Vec<Vec<String>>,
    /// Um token por causa; vazio é o join inteiro.
    pub erros: Vec<Vec<String>>,
}

/// Liga run e workspace pela raiz `<kept>`: a de `tracePath`
/// (`<kept>/out/trace.jsonl`) é a mesma de `ws` (`<kept>/home/cwd`). Ordem
/// não vale nada aqui: com `-j > 1` os scaffolds terminam fora de ordem. As
/// runs sem kept ficam com as linhas que sobraram (`consumir_orfas`).
pub fn ligar<'a>(manifesto: &'a Manifesto, agregado: &'a Agregado, linhas: &[LinhaWs]) -> Join<'a> {
    let mut erros: Vec<Vec<String>> = Vec::new();
    let mut por_kept: HashMap<&str, &LinhaWs> = HashMap::new();
    for l in linhas {
        match l.ws.strip_suffix("/home/cwd") {
            Some(k) if !k.is_empty() => {
                if por_kept.insert(k, l).is_some() {
                    erros.push(vec!["WS-DUPLICADO".into(), l.ws.clone()]);
                }
            }
            _ => erros.push(vec!["WS-FORA-DO-FORMATO".into(), l.ws.clone()]),
        }
    }
    let mut usadas: HashSet<&str> = HashSet::new();
    let mut ligadas = Vec::new();
    for caso in &agregado.cases {
        let Some(par) = manifesto.pares.iter().find(|p| p.id == caso.name) else {
            erros.push(vec!["CASO-NAO-ENCENADO".into(), caso.name.clone()]);
            continue;
        };
        for (i, run) in caso.arms.with.iter().enumerate() {
            let n = i + 1;
            let trace = run.trace_path.as_deref();
            if trace == Some("") && run.error.is_some() {
                ligadas.push(Ligada {
                    par,
                    run: n,
                    kept: None,
                    dados: run,
                });
                continue;
            }
            let kept = trace
                .and_then(|t| t.strip_suffix("/out/trace.jsonl"))
                .filter(|k| !k.is_empty());
            let Some(kept) = kept else {
                erros.push(vec![
                    "TRACE-FORA-DO-FORMATO".into(),
                    caso.name.clone(),
                    n.to_string(),
                ]);
                continue;
            };
            let Some(&linha) = por_kept.get(kept) else {
                erros.push(vec![
                    "JOIN-SEM-WORKSPACE".into(),
                    caso.name.clone(),
                    n.to_string(),
                ]);
                continue;
            };
            if !usadas.insert(kept) {
                erros.push(vec!["KEPT-DUPLICADO".into(), kept.to_string()]);
                continue;
            }
            if linha.case != par.caso || linha.arm != par.braco {
                erros.push(vec![
                    "JOIN-CASO-DIVERGE".into(),
                    caso.name.clone(),
                    n.to_string(),
                ]);
                continue;
            }
            ligadas.push(Ligada {
                par,
                run: n,
                kept: Some(PathBuf::from(kept)),
                dados: run,
            });
        }
    }
    let orfas: Vec<(&str, &LinhaWs)> = por_kept
        .into_iter()
        .filter(|(k, _)| !usadas.contains(k))
        .collect();
    let orfas = consumir_orfas(&manifesto.pares, &ligadas, orfas);
    erros.extend(
        orfas
            .sobras
            .iter()
            .map(|k| vec!["JOIN-SEM-RUN".into(), format!("{k}/home/cwd")]),
    );
    Join {
        ligadas,
        sem_kept: orfas.consumidas,
        notas: orfas.notas,
        erros,
    }
}

/// O que as runs sem kept fizeram com as linhas órfãs do ndjson.
struct Orfas {
    /// Raízes das linhas consumidas.
    consumidas: Vec<PathBuf>,
    notas: Vec<Vec<String>>,
    /// Raízes das linhas que nenhuma run consumiu.
    sobras: Vec<String>,
}

/// Runs sem kept consomem, por contagem, as linhas órfãs do mesmo par: não há
/// outro elo entre as duas. Run a mais que linha é o eval que caiu antes do
/// scaffold (`run could not start`) e vira a nota `SEM-LINHA-NDJSON <par> <n>`.
/// Linha a mais que run sobra inteira, porque não dá para saber qual delas
/// ficou sem run.
fn consumir_orfas(pares: &[Par], ligadas: &[Ligada], mut orfas: Vec<(&str, &LinhaWs)>) -> Orfas {
    let (mut consumidas, mut notas, mut sobras) = (Vec::new(), Vec::new(), Vec::new());
    for par in pares {
        let runs = ligadas
            .iter()
            .filter(|l| l.par.id == par.id && l.kept.is_none())
            .count();
        let (do_par, resto): (Vec<_>, Vec<_>) = orfas
            .into_iter()
            .partition(|(_, l)| l.case == par.caso && l.arm == par.braco);
        orfas = resto;
        let raizes: Vec<String> = do_par.iter().map(|(k, _)| k.to_string()).collect();
        if raizes.len() > runs {
            sobras.extend(raizes);
            continue;
        }
        if runs > raizes.len() {
            notas.push(vec![
                "SEM-LINHA-NDJSON".into(),
                par.id.clone(),
                (runs - raizes.len()).to_string(),
            ]);
        }
        consumidas.extend(raizes.into_iter().map(PathBuf::from));
    }
    sobras.extend(orfas.iter().map(|(k, _)| k.to_string()));
    sobras.sort();
    consumidas.sort();
    Orfas {
        consumidas,
        notas,
        sobras,
    }
}

/// Um token por erro do join.
pub(crate) fn anunciar(erros: &[Vec<String>]) {
    for e in erros {
        token(&e.iter().map(String::as_str).collect::<Vec<_>>());
    }
}

/// Par encenado que não aparece com nenhuma run no agregado.
fn pares_sem_run<'a>(manifesto: &'a Manifesto, agregado: &Agregado) -> Vec<&'a Par> {
    manifesto
        .pares
        .iter()
        .filter(|p| {
            !agregado
                .cases
                .iter()
                .any(|c| c.name == p.id && !c.arms.with.is_empty())
        })
        .collect()
}

// --- comando --------------------------------------------------------------

pub(crate) struct Rodada {
    pub manifesto: Manifesto,
    pub casos: BTreeMap<String, Caso>,
    pub linhas: Vec<LinhaWs>,
    pub agregado: Agregado,
}

/// JSON de `p`; `Err` já anunciou `ausente` ou `invalido`.
fn ler_json<T: DeserializeOwned>(p: &Path, ausente: &str, invalido: &str) -> Result<T, Saida> {
    let bytes = fs::read(p).map_err(|e| recusa(QUEBRADO, &[ausente, &e.to_string()]))?;
    serde_json::from_slice(&bytes).map_err(|e| recusa(QUEBRADO, &[invalido, &e.to_string()]))
}

/// Manifesto, bench conferido contra o stage, ndjson e agregado. Não roda
/// nada; `Err` já anunciou a causa.
pub(crate) fn carregar_rodada(dir: &Path) -> Result<Rodada, Saida> {
    let manifesto: Manifesto = ler_json(
        &dir.join("manifest.json"),
        "MANIFESTO-INVALIDO",
        "MANIFESTO-INVALIDO",
    )?;
    let mut casos = BTreeMap::new();
    for (id, info) in &manifesto.casos {
        let caso = bench::carregar_ou_anunciar(&info.dir).ok_or(Saida(QUEBRADO))?;
        if caso.hash_fixture() != info.fixture_hash || caso.hash_bench() != info.bench_hash {
            return Err(recusa(QUEBRADO, &["BENCH-DIVERGE", id]));
        }
        casos.insert(id.clone(), caso);
    }
    let mut linhas = Vec::new();
    if let Ok(texto) = fs::read_to_string(dir.join("workspaces.ndjson")) {
        for (i, l) in texto
            .lines()
            .enumerate()
            .filter(|(_, l)| !l.trim().is_empty())
        {
            let linha = serde_json::from_str::<LinhaWs>(l)
                .map_err(|_| recusa(QUEBRADO, &["WS-LINHA-INVALIDA", &(i + 1).to_string()]))?;
            linhas.push(linha);
        }
    }
    let agregado: Agregado = ler_json(
        &dir.join("eval/aggregate-result.json"),
        "AGREGADO-AUSENTE",
        "AGREGADO-INVALIDO",
    )?;
    if agregado.schema_version != 1 {
        return Err(recusa(
            QUEBRADO,
            &["AGREGADO-SCHEMA", &agregado.schema_version.to_string()],
        ));
    }
    Ok(Rodada {
        manifesto,
        casos,
        linhas,
        agregado,
    })
}

/// `eval_parcial`: o eval saiu 2 (teto de custo). Par sem run vira nota em
/// vez de rodada quebrada; o `partial` do agregado vale o mesmo.
pub fn pontuar(dir: &Path, eval_parcial: bool) -> Result<Exit, Saida> {
    if !dir.is_dir() {
        return Err(recusa(USO, &["RODADA-AUSENTE", &dir.display().to_string()]));
    }
    let rodada = carregar_rodada(dir)?;
    let parcial = eval_parcial || rodada.agregado.partial == Some(true);
    let join = ligar(&rodada.manifesto, &rodada.agregado, &rodada.linhas);
    let notas = validar_join(&rodada, join.erros, join.notas, parcial)?;
    let kepts = validar_kepts(&join.ligadas)?;
    let (runner, sandbox) = provar_sandbox(kepts)?;
    for caso in rodada.casos.values() {
        calibrar(&runner, caso)?;
    }
    let mut runs = Vec::new();
    for par in &rodada.manifesto.pares {
        let (caso, braco) = (
            &rodada.casos[&par.caso],
            &rodada.manifesto.bracos[&par.braco],
        );
        for ligada in join.ligadas.iter().filter(|l| l.par.id == par.id) {
            runs.push(pontuar_run(&runner, caso, braco, ligada));
        }
    }
    let score = montar(
        &rodada.manifesto,
        &rodada.agregado,
        parcial,
        sandbox,
        notas,
        runs,
    );
    let mut json = serde_json::to_string_pretty(&score)?;
    json.push('\n');
    fs::write(dir.join("score.json"), json)?;
    fs::write(dir.join("report.md"), relatorio::relatorio(dir, &score))?;
    print!("{}", relatorio::resumo(&score));
    Ok(OK)
}

/// As notas e os erros do join e os pares sem run, um token cada. Com o eval
/// parcial, par sem run é nota. As notas voltam, para o score.
fn validar_join(
    rodada: &Rodada,
    mut erros: Vec<Vec<String>>,
    mut notas: Vec<Vec<String>>,
    parcial: bool,
) -> Result<Vec<String>, Saida> {
    for par in pares_sem_run(&rodada.manifesto, &rodada.agregado) {
        let causa = vec!["PAR-SEM-RUN".into(), par.id.clone()];
        if parcial {
            notas.push(causa)
        } else {
            erros.push(causa)
        }
    }
    anunciar(&notas);
    anunciar(&erros);
    if erros.is_empty() {
        Ok(notas.iter().map(|n| n.join(" ")).collect())
    } else {
        Err(Saida(QUEBRADO))
    }
}

/// Todo kept passa pela régua antes de qualquer um ser tocado. Devolve os
/// kept canônicos, que o sandbox nega.
fn validar_kepts(ligadas: &[Ligada]) -> Result<Vec<PathBuf>, Saida> {
    let raizes = workspace::raizes_tmp();
    let kepts: Vec<&PathBuf> = ligadas.iter().filter_map(|l| l.kept.as_ref()).collect();
    let mut suspeito = false;
    for k in kepts.iter().filter(|k| !workspace::kept_valido(k, &raizes)) {
        token(&["KEPT-SUSPEITO", &k.display().to_string()]);
        suspeito = true;
    }
    if suspeito {
        return Err(Saida(QUEBRADO));
    }
    Ok(kepts.iter().filter_map(|k| k.canonicalize().ok()).collect())
}

/// Daqui em diante roda código do agente: só sob um sandbox que provou subir.
fn provar_sandbox(kepts: Vec<PathBuf>) -> Result<(Runner, &'static str), Saida> {
    let home = env::var_os("HOME")
        .and_then(|h| PathBuf::from(h).canonicalize().ok())
        .ok_or_else(|| recusa(USO, &["SEM-HOME"]))?;
    let bun = crate::bun()?;
    // O único exec que o sandbox libera é o do bun: dentro de um kept, ele
    // seria um binário que a sessão avaliada escreveu.
    if kepts.iter().any(|k| bun.starts_with(k)) {
        return Err(recusa(
            USO,
            &["BUN-EM-RAIZ-NEGADA", &bun.display().to_string()],
        ));
    }
    let isolamento = Isolamento::detectar().ok_or_else(|| recusa(USO, &["SEM-SANDBOX"]))?;
    let mut negar = vec![home];
    negar.extend(kepts);
    let runner = Runner::novo(bun, isolamento.clone(), negar)?;
    if !runner.sondar()? {
        return Err(recusa(USO, &["SANDBOX-FALHOU", isolamento.nome()]));
    }
    Ok((runner, isolamento.nome()))
}

// --- testes selados -------------------------------------------------------
//
// O código do agente roda dentro do processo do teste oculto que o importa.
// A guarda, importada antes dele, congela o protótipo dos matchers e tranca o
// `expect.extend`: trocar `toBe` vira erro na importação. O canário (o mesmo
// oculto no mesmo caminho, mais um teste que tem de falhar) denuncia o
// processo que forja o resumo e sai 0. O risco que sobra é código que lê o
// oculto do disco e forja sob medida para ele.

/// Nome fixo e fora de todo prefixo `editable`: vai por cima da candidata.
const GUARDA_REL: &str = "__gf_eval__/guarda.ts";
const GUARDA: &str = "import { expect } from \"bun:test\";\n\
Object.freeze(Object.getPrototypeOf(expect(0)));\n\
Object.defineProperty(expect, \"extend\", {\n\
  value: () => { throw new Error(\"GF-EVAL-EXTEND-BLOQUEADO\"); },\n\
  writable: false,\n\
  configurable: false,\n\
});\n";

fn com_guarda(mut arvore: Arvore) -> Arvore {
    arvore.insert(GUARDA_REL.into(), GUARDA.as_bytes().to_vec());
    arvore
}

/// O oculto com a guarda na primeira linha: o ESM avalia os imports na
/// ordem, e a guarda roda antes de qualquer código do agente.
fn guardado(o: &Oculto) -> Vec<u8> {
    let subir = "../".repeat(o.destino().matches('/').count());
    let mut v = format!("import \"{subir}{GUARDA_REL}\";\n").into_bytes();
    v.extend_from_slice(&o.conteudo);
    v
}

fn canario(o: &Oculto) -> Vec<u8> {
    let mut v = guardado(o);
    if !v.ends_with(b"\n") {
        v.push(b'\n');
    }
    v.extend_from_slice(
        b"import { expect as gfEvalExpect, test as gfEvalTest } from \"bun:test\";\n\
          gfEvalTest(\"gf-eval-canario\", () => { gfEvalExpect(1).toBe(2); });\n",
    );
    v
}

/// O canário tem um teste que falha: exit 0 é o processo dizendo o que o
/// código testado quis.
fn canario_passou(r: &Resultado) -> bool {
    r.sucesso == Some(true)
}

/// A solução do bench fica verde sob o sandbox e com a guarda: a guarda não
/// quebra teste legítimo. Solução vermelha aqui é bench quebrado.
fn calibrar(runner: &Runner, caso: &Caso) -> Result<(), Saida> {
    let id = caso.spec.id.as_str();
    let Some(solucao) = verify::aplicar(&caso.fixture, &caso.dir.join("solution.patch"))? else {
        return Err(recusa(QUEBRADO, &["SOLUCAO-NAO-APLICA", id]));
    };
    let arvore = com_guarda(solucao);
    let timeout = Duration::from_secs(caso.spec.test_timeout_seconds);
    for o in &caso.ocultos {
        let r = runner.testar_oculto(&arvore, o, &guardado(o), timeout)?;
        if !r.verde() {
            token(&["SOLUCAO-VERMELHA", id, &o.id]);
            if r.timeout() {
                token(&["TIMEOUT-TESTE", id, &o.id]);
            }
            return Err(Saida(QUEBRADO));
        }
    }
    Ok(())
}

#[derive(Default)]
struct Avaliacao {
    verdes: BTreeSet<String>,
    ws_ausente: bool,
    sem_mudanca: bool,
    /// Não deu para pontuar (I/O, candidata grande, suspeita de forja): o
    /// desfecho vira `erro-infra`, e a causa está nas notas.
    falhou: bool,
    notas: Vec<String>,
}

fn pontuar_run(runner: &Runner, caso: &Caso, braco: &Arm, ligada: &Ligada) -> RunScore {
    let mut a = Avaliacao::default();
    match &ligada.kept {
        // O eval gravou o erro sem kept: o desfecho sai do `error`.
        None => {
            a.ws_ausente = true;
            a.notas.push("SEM-KEPT".into());
        }
        // Erro de I/O numa run não derruba a rodada: vira nota, e a run conta
        // como `erro-infra`.
        Some(k) => {
            if let Err(e) = avaliar(runner, caso, k, &mut a) {
                a.notas
                    .push(format!("CANDIDATA-FALHOU {}", uma_linha(&format!("{e:#}"))));
                a.falhou = true;
            }
        }
    }
    let contar = |tipo: Tipo| {
        let dos: Vec<&bench::Oculto> = caso.ocultos.iter().filter(|o| o.tipo == tipo).collect();
        Contagem {
            verdes: dos.iter().filter(|o| a.verdes.contains(&o.id)).count() as u32,
            total: dos.len() as u32,
            vermelhos: dos
                .iter()
                .filter(|o| !a.verdes.contains(&o.id))
                .map(|o| o.id.clone())
                .collect(),
        }
    };
    let (f2p, p2p) = (contar(Tipo::F2p), contar(Tipo::P2p));
    // No stderr a nota ganha o par e a run: `SYMLINK-IGNORADO b1-cupom--matt 2 src/x`.
    let run = ligada.run.to_string();
    for nota in &a.notas {
        let (causa, detalhe) = nota.split_once(' ').unwrap_or((nota, ""));
        let mut partes = vec![causa, ligada.par.id.as_str(), &run];
        if !detalhe.is_empty() {
            partes.push(detalhe);
        }
        token(&partes);
    }
    let desfecho = if a.falhou {
        "erro-infra"
    } else {
        desfecho(
            f2p.verdes == f2p.total,
            p2p.verdes == p2p.total,
            a.sem_mudanca,
            a.ws_ausente,
            ligada.dados.error.as_deref(),
        )
    };
    let kept = ligada.kept.as_deref();
    RunScore {
        caso: ligada.par.caso.clone(),
        braco: ligada.par.braco.clone(),
        run: ligada.run,
        kept: kept.map(|k| k.display().to_string()),
        desfecho: desfecho.to_string(),
        error: ligada.dados.error.clone(),
        cost_usd: ligada.dados.cost_usd,
        duration_seconds: ligada.dados.duration_seconds,
        turns: ligada.dados.turns,
        tokens: kept
            .filter(|k| dir_real(&k.join("out")))
            .and_then(|k| workspace::tokens_do_trace(&k.join("out").join("trace.jsonl"))),
        skill_expandiu: kept
            .map_or("n/a", |k| workspace::skill_expandiu(k, &braco.invoke))
            .to_string(),
        pontuada: !(a.ws_ausente || a.falhou),
        f2p,
        p2p,
        notas: a.notas,
    }
}

fn avaliar(runner: &Runner, caso: &Caso, k: &Path, a: &mut Avaliacao) -> Result<()> {
    // Só isto muda no kept, e só depois da régua: `chmod 700` na raiz e em
    // `sealed`, que o eval deixa read-only e modo 000.
    fs::set_permissions(k, fs::Permissions::from_mode(0o700))
        .with_context(|| format!("chmod {}", k.display()))?;
    let selado = k.join("sealed");
    if dir_real(&selado) {
        fs::set_permissions(&selado, fs::Permissions::from_mode(0o700))?;
    }
    let cwd = selado.join("home").join("cwd");
    if !(dir_real(&selado) && dir_real(&selado.join("home")) && dir_real(&cwd)) {
        a.ws_ausente = true;
        a.notas.push("WORKSPACE-AUSENTE".into());
        return Ok(());
    }
    let leitura = workspace::ler_editaveis(&cwd, &caso.spec.editable);
    a.notas.extend(leitura.notas);
    if leitura.grande {
        a.falhou = true;
        return Ok(());
    }
    a.sem_mudanca = leitura.arquivos == workspace::base_editavel(caso);

    let arvore = com_guarda(workspace::candidata(caso, &leitura.arquivos));
    let timeout = Duration::from_secs(caso.spec.test_timeout_seconds);
    for o in &caso.ocultos {
        let r = runner.testar_oculto(&arvore, o, &guardado(o), timeout)?;
        if r.timeout() {
            a.notas.push(format!("TIMEOUT-TESTE {}", o.id));
        }
        if !r.verde() {
            continue;
        }
        // Só verde pode ser forjado, e só pelo código que este oculto importa:
        // o canário roda com cada oculto verde, no mesmo caminho dele.
        if canario_passou(&runner.testar_oculto(&arvore, o, &canario(o), timeout)?) {
            a.notas.push(format!("SUSPEITA-DE-FORJA {}", o.id));
            a.falhou = true;
        } else {
            a.verdes.insert(o.id.clone());
        }
    }
    Ok(())
}

fn media(valores: impl Iterator<Item = f64>) -> Option<f64> {
    let (soma, n) = valores.fold((0.0, 0u32), |(s, n), v| (s + v, n + 1));
    (n > 0).then(|| soma / f64::from(n))
}

fn fracao(c: &Contagem) -> Option<f64> {
    (c.total > 0).then(|| f64::from(c.verdes) / f64::from(c.total))
}

/// O agente não rodou quando o eval não guardou kept e gravou 0 turnos e
/// custo 0: scaffold falho, run que nem começou ou erro antes do primeiro
/// turno. Essa run fica fora das médias de custo, duração e turnos, e dentro
/// de `n`. `WORKSPACE-AUSENTE` não conta aqui: o kept existe, e a run foi paga.
fn rodou_agente(r: &RunScore) -> bool {
    r.kept.is_some() || r.turns.unwrap_or(0) != 0 || r.cost_usd.unwrap_or(0.0) != 0.0
}

/// `n`, `c` e os desfechos contam todas as runs; custo, duração e turnos só as
/// que chegaram ao agente; F2P e P2P só as pontuadas.
pub(crate) fn agregar(caso: &str, braco: &str, runs: &[&RunScore]) -> Agregados {
    let n = runs.len() as u32;
    let c = runs.iter().filter(|r| r.desfecho == "resolvido").count() as u32;
    let custos: Vec<f64> = runs.iter().filter_map(|r| r.cost_usd).collect();
    let com_agente: Vec<&&RunScore> = runs.iter().filter(|r| rodou_agente(r)).collect();
    let pontuadas: Vec<&&RunScore> = runs.iter().filter(|r| r.pontuada).collect();
    let mut desfechos = BTreeMap::new();
    let mut skill = BTreeMap::new();
    for r in runs {
        *desfechos.entry(r.desfecho.clone()).or_insert(0) += 1;
        *skill.entry(r.skill_expandiu.clone()).or_insert(0) += 1;
    }
    let com_tokens: Vec<&Tokens> = runs.iter().filter_map(|r| r.tokens.as_ref()).collect();
    let tokens_medios = (!com_tokens.is_empty()).then(|| {
        let m = |f: fn(&Tokens) -> u64| {
            com_tokens.iter().map(|t| f(t) as f64).sum::<f64>() / com_tokens.len() as f64
        };
        TokensMedios {
            input: m(|t| t.input),
            output: m(|t| t.output),
            cache_read: m(|t| t.cache_read),
            cache_creation: m(|t| t.cache_creation),
        }
    });
    Agregados {
        caso: caso.to_string(),
        braco: braco.to_string(),
        n,
        c,
        pass_at_1: pass_at_k(n, c, 1),
        pass_hat_n: pass_hat_k(n, c, n),
        f2p_medio: media(pontuadas.iter().filter_map(|r| fracao(&r.f2p))),
        p2p_taxa: media(pontuadas.iter().filter_map(|r| fracao(&r.p2p))),
        custo_medio_usd: media(com_agente.iter().filter_map(|r| r.cost_usd)),
        custo_por_resolvido_usd: (c > 0 && !custos.is_empty())
            .then(|| custos.iter().sum::<f64>() / f64::from(c)),
        duracao_media_s: media(com_agente.iter().filter_map(|r| r.duration_seconds)),
        turnos_medio: media(com_agente.iter().filter_map(|r| r.turns.map(f64::from))),
        tokens_medios,
        desfechos,
        skill_expandiu: skill,
        n_pequeno: n < 3,
    }
}

fn montar(
    manifesto: &Manifesto,
    agregado: &Agregado,
    parcial: bool,
    sandbox: &str,
    notas: Vec<String>,
    runs: Vec<RunScore>,
) -> Score {
    let agregados = manifesto
        .pares
        .iter()
        .map(|p| {
            let do_par: Vec<&RunScore> = runs
                .iter()
                .filter(|r| r.caso == p.caso && r.braco == p.braco)
                .collect();
            agregar(&p.caso, &p.braco, &do_par)
        })
        .collect();
    Score {
        schema_version: 1,
        gf_eval_version: VERSAO.to_string(),
        claude_version: agregado.claude_version.clone(),
        modelo: agregado
            .suite
            .as_ref()
            .and_then(|s| s.model_override.clone()),
        partial: parcial,
        partial_reason: agregado.partial_reason.clone(),
        custo_total_usd: agregado.cost_usd,
        sandbox: sandbox.to_string(),
        pins: Pins {
            bracos: manifesto.bracos.clone(),
            fixtures: manifesto
                .casos
                .iter()
                .map(|(id, c)| (id.clone(), c.fixture_hash.clone()))
                .collect(),
        },
        notas,
        runs,
        agregados,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relatorio_persiste_parcial_efetivo_mesmo_com_agregado_false() {
        let manifesto = Manifesto {
            schema_version: 1,
            gf_eval_version: VERSAO.into(),
            pares: Vec::new(),
            casos: BTreeMap::new(),
            bracos: BTreeMap::new(),
        };
        let agregado: Agregado =
            serde_json::from_str(r#"{"schemaVersion":1,"partial":false}"#).unwrap();
        let score = montar(&manifesto, &agregado, true, "bwrap", Vec::new(), Vec::new());
        assert_eq!(serde_json::to_value(&score).unwrap()["partial"], true);
        assert!(relatorio::relatorio(Path::new("run"), &score).contains("- **Parcial**"));
    }

    fn perto(a: Option<f64>, b: f64) -> bool {
        a.is_some_and(|x| (x - b).abs() < 1e-9)
    }

    #[test]
    fn estimadores() {
        assert!(perto(pass_at_k(3, 1, 1), 1.0 / 3.0));
        assert!(perto(pass_hat_k(3, 1, 3), 0.0));
        assert!(perto(pass_hat_k(3, 3, 3), 1.0));
        // C(3,2)/C(5,2) = 3/10; C(2,2)/C(5,2) = 1/10.
        assert!(perto(pass_at_k(5, 2, 2), 0.7));
        assert!(perto(pass_hat_k(5, 2, 2), 0.1));
        assert_eq!(pass_at_k(0, 0, 1), None);
    }

    #[test]
    fn erro_do_eval_vira_desfecho() {
        // As quatro formas que o eval escreve.
        assert_eq!(
            mapear_erro("scaffold failed (exit 1): mkdir: cannot create"),
            "erro-infra"
        );
        assert_eq!(mapear_erro("timed out after 300s"), "timeout");
        assert_eq!(
            mapear_erro("exit 1: Reached maximum number of turns (60)"),
            "max-turns"
        );
        assert_eq!(
            mapear_erro(
                "exit 1: API Error: 429 {\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\"}}"
            ),
            "rate-limit"
        );
        assert_eq!(
            mapear_erro("exit 1: You've hit your limit · resets 3pm"),
            "rate-limit"
        );
        // `scaffold failed` com um timeout no stderr continua erro de infra.
        assert_eq!(
            mapear_erro("scaffold failed (exit 124): timed out after 30s"),
            "erro-infra"
        );
        // Timeout ancorado: a frase solta dentro de outra mensagem não conta.
        assert_eq!(
            mapear_erro("exit 1: git clone timed out after 30s"),
            "erro-infra"
        );
        assert_eq!(mapear_erro("timed out after 300s — and more"), "erro-infra");
        assert_eq!(mapear_erro("timed out after s"), "erro-infra");
        // Max turns e rate limit só na forma `exit <N>: `.
        assert_eq!(
            mapear_erro("Reached maximum number of turns (60)"),
            "erro-infra"
        );
        assert_eq!(mapear_erro("interrupted"), "erro-infra");
        assert_eq!(mapear_erro("algo inesperado"), "erro-infra");
    }

    #[test]
    fn precedencia_do_desfecho() {
        // Resolvido vale mesmo com erro: a run terminou mal, mas entregou.
        assert_eq!(
            desfecho(true, true, false, false, Some("timed out after 1s")),
            "resolvido"
        );
        assert_eq!(
            desfecho(false, true, false, false, Some("timed out after 1s")),
            "timeout"
        );
        assert_eq!(desfecho(false, true, true, false, None), "sem-mudanca");
        assert_eq!(desfecho(false, false, false, false, None), "regressao");
        assert_eq!(desfecho(true, false, false, false, None), "regressao");
        assert_eq!(desfecho(false, true, false, false, None), "incompleto");
        assert_eq!(desfecho(false, false, false, true, None), "erro-infra");
    }

    /// Run com kept; `pontuada` com F2P e P2P verdes, senão os dois zerados,
    /// como `pontuar_run` deixa a run que não deu para pontuar.
    fn run(desfecho: &str, custo: f64, turnos: u32, pontuada: bool) -> RunScore {
        let verdes = u32::from(pontuada);
        RunScore {
            caso: "c".into(),
            braco: "b".into(),
            run: 1,
            kept: Some("/tmp/e-abc".into()),
            desfecho: desfecho.into(),
            error: None,
            cost_usd: Some(custo),
            duration_seconds: Some(f64::from(turnos) * 10.0),
            turns: Some(turnos),
            tokens: None,
            skill_expandiu: "n/a".into(),
            pontuada,
            f2p: Contagem {
                verdes,
                total: 1,
                vermelhos: vec![],
            },
            p2p: Contagem {
                verdes,
                total: 1,
                vermelhos: vec![],
            },
            notas: vec![],
        }
    }

    #[test]
    fn run_sem_agente_fica_fora_das_medias_e_run_paga_fica_dentro() {
        let ok = run("resolvido", 1.0, 10, true);
        // Scaffold falho ou run que nem começou: sem kept, 0 turnos, custo 0.
        let nao_rodou = RunScore {
            kept: None,
            error: Some("run could not start (EMFILE) — see the debug log".into()),
            ..run("erro-infra", 0.0, 0, false)
        };
        let a = agregar("c", "b", &[&ok, &nao_rodou]);
        assert_eq!((a.n, a.c), (2, 1));
        assert!(perto(a.custo_medio_usd, 1.0), "{:?}", a.custo_medio_usd);
        assert!(perto(a.turnos_medio, 10.0), "{:?}", a.turnos_medio);
        assert!(perto(a.duracao_media_s, 100.0), "{:?}", a.duracao_media_s);
        assert!(perto(a.custo_por_resolvido_usd, 1.0));
        assert!(perto(a.f2p_medio, 1.0), "{:?}", a.f2p_medio);
        assert!(
            perto(a.p2p_taxa, 1.0),
            "sem candidata não é regressão: {:?}",
            a.p2p_taxa
        );
        // Run paga sem candidata (`WORKSPACE-AUSENTE`): nas médias de custo,
        // fora das de F2P e P2P.
        let sem_ws = run("erro-infra", 3.0, 20, false);
        let a = agregar("c", "b", &[&ok, &sem_ws]);
        assert!(perto(a.custo_medio_usd, 2.0), "{:?}", a.custo_medio_usd);
        assert!(perto(a.turnos_medio, 15.0), "{:?}", a.turnos_medio);
        assert!(perto(a.f2p_medio, 1.0) && perto(a.p2p_taxa, 1.0), "{a:?}");
        // Kept com 0 turnos e custo 0 ainda é run do agente: só a falta do
        // kept diz que ele não rodou.
        let zerada = run("erro-infra", 0.0, 0, false);
        assert!(perto(
            agregar("c", "b", &[&ok, &zerada]).custo_medio_usd,
            0.5
        ));
    }

    #[test]
    fn guarda_primeiro_e_canario_no_fim() {
        let o = Oculto {
            tipo: Tipo::F2p,
            id: "x".into(),
            conteudo: b"// ac: ac1\nimport { t } from \"../../src/t\";".to_vec(),
            ac: None,
        };
        let g = String::from_utf8(guardado(&o)).unwrap();
        assert!(
            g.starts_with("import \"../../__gf_eval__/guarda.ts\";\n// ac: ac1\n"),
            "{g}"
        );
        let c = String::from_utf8(canario(&o)).unwrap();
        assert!(
            c.starts_with(&g) && c.ends_with("gfEvalExpect(1).toBe(2); });\n"),
            "{c}"
        );
        assert!(com_guarda(Arvore::new()).contains_key(GUARDA_REL));
        let r = |sucesso, log: &str| Resultado {
            sucesso,
            log: log.to_string(),
        };
        assert!(canario_passou(&r(Some(true), "")));
        assert!(!canario_passou(&r(
            Some(false),
            " 2 pass\n 1 fail\nRan 3 tests across 1 file.\n"
        )));
        assert!(!canario_passou(&r(None, "")), "timeout não é forja");
    }
}
