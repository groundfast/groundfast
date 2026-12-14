use anyhow::{Context, Result, ensure};
use clap::{Parser, Subcommand};
use gf_wrap_eval::{Case, Response, Tally, Verdict, judge, load_corpus, request};
use serde_json::json;
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
};

#[derive(Parser)]
#[command(
    about = "Experimento read-only; este binário nunca altera memória nem chama rede (o envio é o observe.sh, à parte)"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}
#[derive(Subcommand)]
enum Command {
    /// Valida corpus e produz payloads sem rótulos de referência. Diretório deve ser novo.
    Prepare { corpus: PathBuf, requests: PathBuf },
    /// Compara respostas arquivadas aos rótulos. Arquivo ausente/inválido entra em `failures`,
    /// sai do relatório com `"action": null` e faz a rodada inteira falhar: não é medida.
    Replay { corpus: PathBuf, responses: PathBuf },
}

fn bounded_file(path: &Path, max: u64) -> Result<String> {
    let read = || -> Result<String> {
        let file = File::open(path)?;
        ensure!(file.metadata()?.is_file(), "entrada não é arquivo regular");
        let mut text = String::new();
        file.take(max + 1).read_to_string(&mut text)?;
        ensure!(text.len() as u64 <= max, "arquivo excede orçamento");
        Ok(text)
    };
    read().with_context(|| format!("lendo {}", path.display()))
}

fn corpus(path: &Path) -> Result<Vec<Case>> {
    load_corpus(&bounded_file(path, 1024 * 1024)?)
}

fn prepare(cases: &[Case], dir: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.create(dir).with_context(|| {
        format!(
            "o diretório {} precisa ser novo; remova-o antes de repetir",
            dir.display()
        )
    })?;
    for case in cases {
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let write = || -> Result<()> {
            let mut file = options.open(dir.join(format!("{}.json", case.input.id)))?;
            file.write_all(serde_json::to_string(&request(&case.input))?.as_bytes())?;
            Ok(())
        };
        write().with_context(|| {
            format!(
                "caso {}; payload parcial em {}, remova o diretório antes de repetir",
                case.input.id,
                dir.display()
            )
        })?;
    }
    println!(
        "{} payloads preparados; nenhum envio realizado",
        cases.len()
    );
    Ok(())
}

/// Percorre os casos e devolve os contadores junto dos relatórios por caso.
/// Separado de `replay` porque é aqui que mora a única lógica com invariante:
/// `replay` só imprime, e uma função que imprime não se afirma em teste.
fn score(cases: &[Case], dir: &Path) -> (Tally, Vec<serde_json::Value>) {
    let mut reports = Vec::new();
    let mut tally = Tally::default();
    for case in cases {
        let parsed =
            bounded_file(&dir.join(format!("{}.json", case.input.id)), 65536).and_then(|text| {
                serde_json::from_str::<Response>(&text).context("resposta fora do contrato")
            });
        let (action, reason, model, signals, error) = match parsed {
            Ok(response) => {
                let verdict = judge(&case.input, &response);
                // Baseline e resultado entram na mesma chamada: separá-los já
                // deixou todo agregado em zero com a suíte verde.
                tally.record_case(case, Some((verdict, &response.usage)));
                let signals = json!({
                    "support":response.answers.support.choice(),
                    "support_confidence":response.answers.support.confidence(),
                    "eligible":response.answers.eligible.noul,
                    "relation":response.answers.relation.choice(),
                    "relation_confidence":response.answers.relation.confidence(),
                    "utility":response.answers.utility.score(),
                    "utility_confidence":response.answers.utility.confidence()
                });
                (
                    json!(verdict.action),
                    verdict.reason,
                    Some(response.model),
                    signals,
                    None,
                )
            }
            Err(e) => {
                // A causa exata é o que distingue rede, arquivo ausente e schema.
                eprintln!("{}: {:#}", case.input.id, e);
                tally.record_case(case, None);
                // Sem ação: `review` aqui faria quem agregasse `reports[].action`
                // contar queda de rede como incerteza do modelo, discordando do
                // `reviews` do mesmo JSON.
                (
                    json!(null),
                    Verdict::failure().reason,
                    None,
                    json!(null),
                    Some(format!("{e:#}")),
                )
            }
        };
        reports.push(json!({"id":case.input.id, "destination":case.input.destination,
            "provenance":case.input.provenance, "protection":case.input.protection, "expected":case.labels.expected,
            "baseline_current":case.labels.baseline_current, "baseline_rubric":case.labels.baseline_rubric,
            "action":action, "reason":reason, "model":model, "signals":signals, "error":error}));
    }
    (tally, reports)
}

fn replay(cases: &[Case], dir: &Path) -> Result<()> {
    let (tally, reports) = score(cases, dir);
    println!(
        "{}",
        serde_json::to_string_pretty(&json!({
            "scope":"fixed-candidate exploratory comparison; not end-to-end host evaluation",
            "cases":cases.len(), "valid_responses":tally.valid(), "failures":tally.failures(),
            "label_matches":{"current_snapshot":tally.match_current(),"rubric_snapshot":tally.match_rubric(),"jev":tally.match_jev()},
            "jev_note":"label_matches.jev conta só respostas válidas; falhas estão em failures",
            "by_provenance":tally.by_provenance(),
            "learned_gate":{"rubric_only":tally.learned_rubric(),"rubric_plus_jev":tally.learned_model()},
            "learned_gate_note":"só destinos Learned; asked = candidatos que chegam ao multi-select (retain+review), hidden = expected retain/review calado",
            "retained":tally.retained(),"correct_retained":tally.correct_retained(),
            "critical_omissions":tally.critical_omissions(),"reviews":tally.reviews(),
            "input_tokens":tally.input_tokens(),"output_tokens":tally.output_tokens(),"reports":reports
        }))?
    );
    // O relatório sai de qualquer jeito, mas uma rodada com caso faltando não é
    // resultado: os agregados saem com denominadores diferentes e quem encadeia
    // `replay && publica` publica ruído com cara de medição. A causa de cada
    // falha já foi para o stderr, caso a caso.
    ensure!(
        tally.failures() == 0,
        "{} de {} casos sem resposta válida; repita a rodada antes de usar estes números",
        tally.failures(),
        cases.len()
    );
    Ok(())
}

fn main() -> Result<()> {
    match Cli::parse().command {
        Command::Prepare {
            corpus: path,
            requests,
        } => prepare(&corpus(&path)?, &requests),
        Command::Replay {
            corpus: path,
            responses,
        } => replay(&corpus(&path)?, &responses),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use gf_wrap_eval::Action;

    fn corpus_cases() -> Vec<Case> {
        corpus(Path::new("testdata/corpus.json")).unwrap()
    }

    /// Caminho de trabalho do teste, ainda não criado. `/tmp` é compartilhado e
    /// um nome previsível pode ser pré-criado como symlink por outro usuário:
    /// quem cria usa `fs::create_dir`, que falha em cima do que já existe, e
    /// nunca a variante recursiva, que seguiria o link.
    fn scratch(tag: &str) -> PathBuf {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("relógio antes da época")
            .as_nanos();
        std::env::temp_dir().join(format!("wrap-eval-{tag}-{}-{unique}", std::process::id()))
    }

    fn valid_response_body() -> serde_json::Value {
        json!({"model":"test", "usage":{"input_tokens":3,"output_tokens":5}, "answers":{
            "support":{"type":"choice","choice":"supports","confidence":1.0,
                "probabilities":{"supports":1.0,"contradicts":0.0,"insufficient":0.0}},
            "relation":{"type":"choice","choice":"new","confidence":1.0,
                "probabilities":{"new":1.0,"duplicate":0.0,"conflict":0.0}},
            "eligible":{"type":"noul","noul":1.0},
            "utility":{"type":"score","score":3.0,"confidence":1.0,
                "probabilities":{"0":0.0,"1":0.0,"2":0.0,"3":1.0},
                "legend":{"0":"none","1":"little","2":"useful","3":"essential"}}}})
    }

    /// O relatório é o produto do binário, e `score` é quem o alimenta: a
    /// extração do `Tally` para a lib já deixou os agregados zerados uma vez
    /// porque nada aqui chamava os métodos.
    #[test]
    fn baselines_are_counted_even_when_every_response_is_missing() {
        let cases = corpus_cases();
        let (tally, reports) = score(&cases, Path::new("/nonexistent-wrap-eval-responses"));
        assert_eq!(tally.failures(), cases.len());
        assert_eq!(tally.valid(), 0);
        assert_eq!(reports.len(), cases.len());
        // Baseline não depende de resposta: zero aqui significa contador órfão.
        let expected_rubric = cases
            .iter()
            .filter(|c| c.labels.baseline_rubric == c.labels.expected)
            .count();
        assert_eq!(tally.match_rubric(), expected_rubric);
        // Um baseline que copia o gabarito acerta tudo por construção e não
        // mede nada: a régua escrita precisa errar em algum caso do corpus.
        assert!(
            expected_rubric > 0 && expected_rubric < cases.len(),
            "baseline_rubric sem contraste: {expected_rubric}/{}",
            cases.len()
        );
        assert_eq!(
            tally.match_current(),
            cases
                .iter()
                .filter(|c| c.labels.baseline_current == c.labels.expected)
                .count()
        );
        // Falha de serviço não é acerto nem omissão do modelo, e não sai como
        // ação nenhuma no relatório rico.
        assert_eq!(tally.match_jev(), 0);
        assert_eq!(tally.critical_omissions(), 0);
        assert!(tally.by_provenance().is_empty());
        assert!(reports.iter().all(|r| r["action"].is_null()));
    }

    #[test]
    fn a_valid_response_feeds_the_model_counters() {
        let dir = scratch("score");
        fs::create_dir(&dir).unwrap();
        let cases = corpus_cases();
        let case = &cases[0];
        fs::write(
            dir.join(format!("{}.json", case.input.id)),
            serde_json::to_string(&valid_response_body()).unwrap(),
        )
        .unwrap();
        let (tally, _) = score(&cases, &dir);
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(tally.valid(), 1);
        assert_eq!(tally.failures(), cases.len() - 1);
        assert_eq!(tally.processed(), cases.len());
        assert_eq!(tally.input_tokens(), 3);
        assert_eq!(tally.output_tokens(), 5);
        // A resposta é retain: exatamente um contador de ação se move, e a
        // proveniência do caso entra no mapa — zero aqui é `record` órfão.
        assert_eq!(tally.retained(), 1);
        assert_eq!(tally.reviews() + tally.critical_omissions(), 0);
        assert_eq!(tally.by_provenance().len(), 1);
        assert_eq!(
            tally.match_jev(),
            usize::from(case.labels.expected == Action::Retain)
        );
    }

    /// Uma rodada incompleta tem agregados com denominadores diferentes: quem
    /// encadeia `replay && publica` precisa parar antes de publicar.
    #[test]
    fn replay_refuses_a_round_with_missing_responses() {
        let dir = scratch("replay-gate");
        fs::create_dir(&dir).unwrap();
        let cases = corpus_cases();
        fs::write(
            dir.join(format!("{}.json", cases[0].input.id)),
            serde_json::to_string(&valid_response_body()).unwrap(),
        )
        .unwrap();
        let partial = replay(&cases, &dir);
        fs::remove_dir_all(&dir).unwrap();
        let err = format!("{:#}", partial.unwrap_err());
        assert!(
            err.contains("sem resposta válida"),
            "erro inesperado: {err}"
        );
    }

    /// `prepare` promete diretório novo, payload por caso e modo restrito. As
    /// três promessas estão no `--help` e no texto do erro, e nenhuma delas se
    /// verifica sozinha.
    #[test]
    fn prepare_writes_one_unlabeled_payload_per_case_into_a_fresh_dir() {
        let dir = scratch("prepare");
        let cases = corpus_cases();
        prepare(&cases, &dir).unwrap();
        for case in &cases {
            let written = fs::read_to_string(dir.join(format!("{}.json", case.input.id))).unwrap();
            assert!(!written.contains("baseline_"), "rótulo vazou no payload");
            assert!(!written.contains("\"expected\""), "rótulo vazou no payload");
        }
        assert_eq!(fs::read_dir(&dir).unwrap().count(), cases.len());
        // Repetir sobre o mesmo diretório misturaria payload de outra rodada
        // com o desta, e o replay pontuaria os dois como se fossem um.
        let again = prepare(&cases, &dir);
        assert!(again.is_err(), "diretório existente deveria recusar");

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |p: &Path| fs::metadata(p).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode(&dir), 0o700, "diretório da rodada não é privado");
            assert_eq!(
                mode(&dir.join(format!("{}.json", cases[0].input.id))),
                0o600,
                "payload não é privado"
            );
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    /// O teto por arquivo é a única defesa contra um JSON enorme entrar na
    /// pontuação; sem ele, o caso vira `valid` em vez de falha.
    #[test]
    fn bounded_file_refuses_oversized_and_non_regular_entries() {
        let dir = scratch("bounded");
        fs::create_dir(&dir).unwrap();
        let big = dir.join("big.json");
        fs::write(&big, "x".repeat(101)).unwrap();
        assert!(bounded_file(&big, 100).is_err(), "teto não foi aplicado");
        assert!(bounded_file(&big, 101).is_ok());
        assert!(
            bounded_file(&dir, 1024).is_err(),
            "diretório não é arquivo regular"
        );
        fs::remove_dir_all(&dir).unwrap();
    }
}
