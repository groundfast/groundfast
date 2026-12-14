//! `report.md` da rodada: cabeçalho com versões e pins, e uma linha por par.

use crate::score::Score;
use std::{collections::BTreeMap, path::Path};

/// `n/d` quando não há valor (c = 0, nenhuma run com custo).
fn ou_nd<T>(v: Option<T>, fmt: impl FnOnce(T) -> String) -> String {
    v.map_or_else(|| "n/d".to_string(), fmt)
}

fn fmt_opt(v: Option<f64>, casas: usize) -> String {
    ou_nd(v, |x| format!("{x:.casas$}"))
}

fn fmt_pct(v: Option<f64>) -> String {
    ou_nd(v, |x| format!("{:.0}%", x * 100.0))
}

fn fmt_usd(v: Option<f64>) -> String {
    ou_nd(v, |x| format!("${x:.2}"))
}

fn fmt_mapa(m: &BTreeMap<String, u32>) -> String {
    m.iter()
        .map(|(k, v)| format!("{k}×{v}"))
        .collect::<Vec<_>>()
        .join(" ")
}

fn linha(celulas: &[String]) -> String {
    format!("| {} |\n", celulas.join(" | "))
}

const COLUNAS: [&str; 16] = [
    "caso",
    "braço",
    "n",
    "resolvidos",
    "pass@1",
    "pass^n",
    "F2P médio",
    "P2P",
    "desfechos",
    "skill expandiu",
    "custo médio",
    "custo/resolvido",
    "duração média (s)",
    "turnos médios",
    "tokens médios in/out/cache-r/cache-w",
    "aviso",
];

pub(crate) fn relatorio(rodada: &Path, s: &Score) -> String {
    let mut r = String::from("# gf-eval score\n\n");
    r += &format!("- Rodada: `{}`\n", rodada.display());
    r += &format!(
        "- Claude Code `{}` · modelo `{}` · sandbox `{}` · gf-eval `{}`\n",
        s.claude_version.as_deref().unwrap_or("?"),
        s.modelo.as_deref().unwrap_or("?"),
        s.sandbox,
        s.gf_eval_version
    );
    if s.partial {
        r += &format!(
            "- **Parcial** (`{}`): deixe esta rodada fora de séries históricas.\n",
            s.partial_reason.as_deref().unwrap_or("?")
        );
    } else {
        r += "- Parcial: não\n";
    }
    for nota in &s.notas {
        r += &format!("- Nota: `{nota}`\n");
    }
    for (nome, arm) in &s.pins.bracos {
        match (&arm.plugin, &arm.sha) {
            (Some(p), Some(sha)) => {
                r += &format!(
                    "- Pin `{nome}`: `{}@{}` em `{}` @ `{}`\n",
                    p.name,
                    p.version,
                    arm.repo.as_deref().unwrap_or("?"),
                    sha
                );
            }
            _ => r += &format!("- Pin `{nome}`: sem plugin (baseline)\n"),
        }
    }
    for (caso, hash) in &s.pins.fixtures {
        r += &format!("- Fixture `{caso}`: `{hash}`\n");
    }
    r += "\nA nota é dos testes ocultos, rodados pelo `gf-eval score` fora da sessão avaliada. O score dos graders do eval é só indicador de comportamento.\n\n";
    r += &linha(&COLUNAS.map(String::from));
    r += &linha(&COLUNAS.map(|_| "---".to_string()));
    for a in &s.agregados {
        let tokens = ou_nd(a.tokens_medios.as_ref(), |t| {
            format!(
                "{:.0}/{:.0}/{:.0}/{:.0}",
                t.input, t.output, t.cache_read, t.cache_creation
            )
        });
        let aviso = if a.n_pequeno {
            "n < 3: sinal direcional, não conclusão"
        } else {
            ""
        };
        r += &linha(&[
            a.caso.clone(),
            a.braco.clone(),
            a.n.to_string(),
            a.c.to_string(),
            fmt_opt(a.pass_at_1, 2),
            fmt_opt(a.pass_hat_n, 2),
            fmt_pct(a.f2p_medio),
            fmt_pct(a.p2p_taxa),
            fmt_mapa(&a.desfechos),
            fmt_mapa(&a.skill_expandiu),
            fmt_usd(a.custo_medio_usd),
            fmt_usd(a.custo_por_resolvido_usd),
            fmt_opt(a.duracao_media_s, 0),
            fmt_opt(a.turnos_medio, 1),
            tokens,
            aviso.to_string(),
        ]);
    }
    r
}

/// Uma linha por par no stdout do `score`: `<caso> <braço> n=… resolvidos=… desfechos=…`.
pub(crate) fn resumo(s: &Score) -> String {
    s.agregados
        .iter()
        .map(|a| {
            let desfechos: Vec<String> = a
                .desfechos
                .iter()
                .map(|(d, q)| format!("{d}:{q}"))
                .collect();
            format!(
                "{} {} n={} resolvidos={} desfechos={}\n",
                a.caso,
                a.braco,
                a.n,
                a.c,
                desfechos.join(",")
            )
        })
        .collect()
}
