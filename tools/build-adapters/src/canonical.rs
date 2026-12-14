use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_yaml::{Mapping, Value};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Front {
    pub name: String,
    pub description: String,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub metadata: BTreeMap<String, String>,
}

pub(crate) struct Skill {
    pub dir: PathBuf,
    pub front: Front,
    pub body: String,
}

fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && !name.starts_with('-')
        && !name.ends_with('-')
        && !name.contains("--")
        && name
            .bytes()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == b'-')
}

/// Um scalar plain corta no ` #` (ou `\t#`): o YAML lê o resto como comentário e a description
/// perde, em silêncio, tudo depois (`"cuida do PR #N"` virava `"cuida do PR`). Olha a
/// linha `description:` e as continuações indentadas; entre aspas ou em bloco passa.
fn assert_description_not_truncated(path: &Path, raw: &str) -> Result<()> {
    let mut lines = raw.lines().skip_while(|l| !l.starts_with("description:"));
    let Some(first) = lines.next() else {
        return Ok(());
    };
    let value = first["description:".len()..].trim_start();
    if value.starts_with(['"', '\'', '|', '>']) {
        return Ok(());
    }
    let continuation = lines.take_while(|l| l.starts_with([' ', '\t']));
    if std::iter::once(value)
        .chain(continuation)
        .any(|l| l.contains(" #") || l.contains("\t#"))
    {
        bail!(
            "{}: description plain com ` #`: o YAML corta o resto como comentário; ponha entre aspas",
            path.display()
        );
    }
    Ok(())
}

pub(crate) fn load_skills(root: &Path) -> Result<Vec<Skill>> {
    let source = root.join("skills");
    super::files::safe_path(root, &source)?;
    let mut skills = Vec::new();
    for entry in fs::read_dir(&source)
        .context("skills/ canônico ausente; migre o catálogo antes de gerar")?
    {
        let dir = entry?.path();
        super::files::safe_path(root, &dir)?;
        if !dir.is_dir() {
            bail!("entrada inesperada em skills/: {}", dir.display());
        }
        let path = dir.join("SKILL.md");
        super::files::safe_path(root, &path)?;
        let text = fs::read_to_string(&path)?.replace("\r\n", "\n");
        let rest = text
            .strip_prefix("---\n")
            .context("SKILL.md sem frontmatter inicial")?;
        let (raw, body) = rest
            .split_once("\n---\n")
            .context("frontmatter sem fechamento")?;
        // Value preserva os tipos YAML; deserializar String direto aceitaria números/booleanos.
        let parsed: Value =
            serde_yaml::from_str(raw).with_context(|| path.display().to_string())?;
        let front: Front =
            serde_yaml::from_value(parsed).with_context(|| path.display().to_string())?;
        if !valid_name(&front.name) || dir.file_name().and_then(|n| n.to_str()) != Some(&front.name)
        {
            bail!(
                "{}: name inválido ou diferente do diretório",
                path.display()
            );
        }
        assert_description_not_truncated(&path, raw)?;
        if front.description.trim().is_empty() || front.description.chars().count() > 1024 {
            bail!("{}: description deve ter 1–1024 caracteres", front.name);
        }
        assert_skill_tokens(&path, body)?;
        assert_host_commands(&path, body)?;
        for (key, value) in &front.metadata {
            match key.as_str() {
                "invocation" if ["user", "model"].contains(&value.as_str()) => {}
                "argument-hint" if !value.contains(['\n', '\r']) => {}
                "bootstrap"
                    if !value.is_empty()
                        && value
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
                        && value != "."
                        && value != ".." =>
                {
                    let script = dir.join("scripts").join(value);
                    super::files::safe_path(root, &script)?;
                    if !script.is_file() || value.ends_with(".test.sh") {
                        bail!("bootstrap ausente ou excluído: {}", script.display());
                    }
                }
                _ => bail!("{}: metadata inválido: {key}", front.name),
            }
        }
        skills.push(Skill {
            dir,
            front,
            body: body.into(),
        });
    }
    if skills.is_empty() {
        bail!("catálogo canônico vazio");
    }
    skills.sort_by(|a, b| a.front.name.cmp(&b.front.name));
    Ok(skills)
}

fn assert_skill_tokens(path: &Path, body: &str) -> Result<()> {
    for forbidden in ["$ARGUMENTS", "${CLAUDE_", "!`"] {
        if body.contains(forbidden) {
            bail!("{}: corpo não neutro: {forbidden}", path.display());
        }
    }
    Ok(())
}

/// Invocação namespaced de host fora de fence/span. Menção em code span passa.
fn assert_host_commands(path: &Path, body: &str) -> Result<()> {
    // CR sozinho também é fim de linha no CommonMark; `lines()` só quebra em `\n`.
    let plain = strip_markdown_code(&body.replace("\r\n", "\n").replace('\r', "\n"));
    for cmd in ["/groundfast:", "/pr-review-toolkit:"] {
        if plain.contains(cmd) {
            bail!(
                "{}: comando de host no corpo canônico: {cmd}",
                path.display()
            );
        }
    }
    Ok(())
}

/// `references/` da raiz e de cada skill — o mesmo contrato de prosa neutra.
pub(crate) fn assert_markdown_trees(root: &Path, skills: &[Skill]) -> Result<()> {
    walk_md(root, &root.join("references"))?;
    for skill in skills {
        let refs = skill.dir.join("references");
        if refs.is_dir() {
            walk_md(root, &refs)?;
        }
    }
    Ok(())
}

fn walk_md(root: &Path, dir: &Path) -> Result<()> {
    super::files::safe_path(root, dir)?;
    for entry in walkdir::WalkDir::new(dir).follow_links(false) {
        let entry = entry?;
        if !entry.file_type().is_file() {
            continue;
        }
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("md") {
            continue;
        }
        super::files::safe_path(root, path)?;
        let text = fs::read_to_string(path)?;
        assert_host_commands(path, &text)?;
    }
    Ok(())
}

/// Span não atravessa bloco (CommonMark): uma crase solta não pode fechar numa
/// crase de outro bloco e calar o meio. Bloco aqui é o que a linha em branco
/// separa, mais a linha que abre heading ATX, item de lista ou citação (o
/// heading é uma linha só). O comando é procurado por bloco e linha a linha: um
/// span que atravessa linhas e cita comando reprova, falso positivo, a direção
/// segura. Fora do modelo: continuação preguiçosa e coluna de container.
fn strip_markdown_code(text: &str) -> String {
    let fenced = strip_fences(text);
    let mut out = String::new();
    let mut block = String::new();
    for line in fenced.lines() {
        // Em branco é só espaço ou tab: NBSP continua o parágrafo.
        let opens = opens_block(line);
        if line.trim_matches([' ', '\t']).is_empty() || opens.is_some() {
            out.push_str(&strip_inline_spans(&block));
            out.push('\n');
            block.clear();
        }
        if !line.trim_matches([' ', '\t']).is_empty() {
            block.push_str(line);
            block.push('\n');
        }
        if opens == Some(true) {
            out.push_str(&strip_inline_spans(&block));
            out.push('\n');
            block.clear();
        }
    }
    out.push_str(&strip_inline_spans(&block));
    for line in fenced.lines() {
        out.push_str(&strip_inline_spans(line));
        out.push('\n');
    }
    out
}

fn strip_fences(text: &str) -> String {
    let mut out = String::new();
    let mut lines = text.lines();
    while let Some(line) = lines.next() {
        if let Some((indent, ch, n)) = fence_open(line) {
            loop {
                match lines.next() {
                    Some(close) if fence_close(close, indent, ch, n) => break,
                    Some(_) => continue,
                    None => break,
                }
            }
            // A fence separa blocos: sem a linha no lugar, o texto de antes e o
            // de depois viravam um parágrafo só.
            out.push('\n');
            continue;
        }
        out.push_str(line);
        out.push('\n');
    }
    out
}

/// Linha que abre bloco: `Some(true)` para heading ATX (uma linha só),
/// `Some(false)` para item de lista ou citação, que seguem até a próxima quebra.
fn opens_block(line: &str) -> Option<bool> {
    let t = line.trim_start_matches(' ');
    if line.len() - t.len() > 3 {
        return None;
    }
    let b = t.as_bytes();
    let ends_marker = |at: usize| matches!(b.get(at), None | Some(b' ' | b'\t'));
    let hashes = run_len(t, b'#');
    if (1..=6).contains(&hashes) && ends_marker(hashes) {
        return Some(true);
    }
    if b.first() == Some(&b'>') {
        return Some(false);
    }
    let digits = b.iter().take_while(|c| c.is_ascii_digit()).count();
    let marker = if (1..=9).contains(&digits) && matches!(b.get(digits), Some(b'.' | b')')) {
        digits + 1
    } else if matches!(b.first(), Some(b'-' | b'*' | b'+')) {
        1
    } else {
        return None;
    };
    ends_marker(marker).then_some(false)
}

fn fence_open(line: &str) -> Option<(usize, char, usize)> {
    let indent = line.len() - line.trim_start_matches(' ').len();
    if indent > 3 {
        return None;
    }
    let trimmed = &line[indent..];
    let ch = trimmed.chars().next()?;
    if ch != '`' && ch != '~' {
        return None;
    }
    let n = run_len(trimmed, ch as u8);
    // Info string de fence de crases não pode ter crase: `` ```x` y `` é span, não fence.
    if ch == '`' && trimmed[n..].contains('`') {
        return None;
    }
    (n >= 3).then_some((indent, ch, n))
}

/// Até 3 espaços além da indentação de quem abriu: dentro de item de lista o
/// fence inteiro anda junto com o conteúdo do item.
fn fence_close(line: &str, open_indent: usize, ch: char, n: usize) -> bool {
    let indent = line.len() - line.trim_start_matches(' ').len();
    if indent > open_indent + 3 {
        return false;
    }
    let trimmed = &line[indent..];
    let m = run_len(trimmed, ch as u8);
    // Depois do fechamento, só espaço ou tab (CommonMark): NBSP não fecha.
    m >= n && trimmed[m..].chars().all(|c| c == ' ' || c == '\t')
}

/// Span fecha só numa sequência de exatamente `n` crases (CommonMark): o prefixo
/// de uma sequência maior não fecha, e a crase solta fica como texto.
fn strip_inline_spans(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    while let Some(start) = rest.find('`') {
        // Número ímpar de `\` antes: a primeira crase é texto escapado, não abre span.
        let slashes = rest[..start]
            .bytes()
            .rev()
            .take_while(|b| *b == b'\\')
            .count();
        if slashes % 2 == 1 {
            out.push_str(&rest[..=start]);
            rest = &rest[start + 1..];
            continue;
        }
        out.push_str(&rest[..start]);
        let n = run_len(&rest[start..], b'`');
        let after = &rest[start + n..];
        if let Some(end) = closing_run(after, n) {
            rest = &after[end + n..];
        } else {
            out.push_str(&rest[start..start + n]);
            rest = after;
        }
    }
    out.push_str(rest);
    out
}

fn run_len(s: &str, ch: u8) -> usize {
    s.bytes().take_while(|b| *b == ch).count()
}

/// Posição da primeira sequência de exatamente `n` crases em `s`.
fn closing_run(s: &str, n: usize) -> Option<usize> {
    let mut i = 0;
    while let Some(off) = s[i..].find('`') {
        let at = i + off;
        let m = run_len(&s[at..], b'`');
        if m == n {
            return Some(at);
        }
        i = at + m;
    }
    None
}

pub(crate) fn host_front(root: &Path, host: &str, skill: &Skill) -> Result<String> {
    let mut front = serde_yaml::to_value(&skill.front)?
        .as_mapping()
        .context("frontmatter não é mapa")?
        .clone();
    let user = skill
        .front
        .metadata
        .get("invocation")
        .is_some_and(|v| v == "user");
    if user && ["claude", "pi", "cursor"].contains(&host) {
        front.insert(
            Value::String("disable-model-invocation".into()),
            Value::Bool(true),
        );
    }
    if host == "claude"
        && let Some(hint) = skill.front.metadata.get("argument-hint")
    {
        front.insert(
            Value::String("argument-hint".into()),
            Value::String(hint.clone()),
        );
    }
    if host == "agy" && user {
        let description = format!(
            "Use somente quando o usuário pedir /{} explicitamente. {}",
            skill.front.name, skill.front.description
        );
        if description.chars().count() > 1024 {
            bail!(
                "{}: description agy excede 1024 após prefixo",
                skill.front.name
            );
        }
        front.insert(
            Value::String("description".into()),
            Value::String(description),
        );
    }
    let override_path = root
        .join("plugins")
        .join(host)
        .join("overrides")
        .join(format!("{}.yaml", skill.front.name));
    super::files::safe_path(root, &override_path)?;
    match fs::read_to_string(&override_path) {
        Ok(raw) => {
            let extra: Mapping = serde_yaml::from_str(&raw)?;
            for (key, value) in extra {
                let name = key.as_str().context("override precisa de chaves string")?;
                if [
                    "name",
                    "description",
                    "metadata",
                    "disable-model-invocation",
                    "argument-hint",
                ]
                .contains(&name)
                {
                    bail!("override tenta substituir campo gerado: {name}");
                }
                let value = if host == "claude" && name == "allowed-tools" {
                    match value {
                        Value::String(s) => Value::String(expand_claude_quoted_skill_tools(&s)),
                        other => other,
                    }
                } else {
                    value
                };
                front.insert(key, value);
            }
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    Ok(serde_yaml::to_string(&front)?)
}

/// Emite, ao lado de cada regra `Bash(<prefix>${CLAUDE_SKILL_DIR}/<path>:*)` sem aspas,
/// a variante citada `Bash(<prefix>"${CLAUDE_SKILL_DIR}/<path>":*)` para caminhos com espaço
/// (ex.: `Library/Application Support` no perfil do Orca, T130/#270).
fn expand_claude_quoted_skill_tools(raw: &str) -> String {
    const MARKER: &str = "${CLAUDE_SKILL_DIR}/";
    let mut out: Vec<String> = Vec::new();
    let push_unique = |list: &mut Vec<String>, entry: String| {
        if !list.contains(&entry) {
            list.push(entry);
        }
    };
    for part in raw.split(',') {
        let item = part.trim();
        if item.is_empty() {
            continue;
        }
        push_unique(&mut out, item.to_string());
        if let Some(inner) = item
            .strip_prefix("Bash(")
            .and_then(|s| s.strip_suffix(":*)"))
            && let Some(idx) = inner.find(MARKER)
        {
            let prefix = &inner[..idx];
            let path = &inner[idx..];
            if prefix.is_empty() || prefix.ends_with(' ') {
                let quoted = match path.split_once(' ') {
                    Some((script, rest)) => format!("Bash({prefix}\"{script}\" {rest}:*)"),
                    None => format!("Bash({prefix}\"{path}\":*)"),
                };
                push_unique(&mut out, quoted);
            }
        }
    }
    out.join(", ")
}

/// Manifesto mínimo que o validador oficial do Codex aceita para skill só-usuário.
pub(crate) fn codex_agent_yaml(skill: &Skill) -> Result<String> {
    let mut interface = Mapping::new();
    interface.insert(
        Value::String("display_name".into()),
        Value::String(skill.front.name.clone()),
    );
    interface.insert(
        Value::String("short_description".into()),
        Value::String(skill.front.description.clone()),
    );
    let mut policy = Mapping::new();
    policy.insert(
        Value::String("allow_implicit_invocation".into()),
        Value::Bool(false),
    );
    let mut root = Mapping::new();
    root.insert(Value::String("interface".into()), Value::Mapping(interface));
    root.insert(Value::String("policy".into()), Value::Mapping(policy));
    Ok(serde_yaml::to_string(&Value::Mapping(root))?)
}

#[cfg(test)]
mod tests {
    use super::expand_claude_quoted_skill_tools;

    #[test]
    fn expands_unquoted_claude_skill_dir_rules_with_and_without_env_prefix() {
        let input = "Read, Bash(${CLAUDE_SKILL_DIR}/scripts/a.sh:*), Bash(${CLAUDE_SKILL_DIR}/scripts/b.sh sub:*), Bash(GROUNDFAST_WAIT_BG=1 ${CLAUDE_SKILL_DIR}/scripts/wait.sh:*), Bash(${CLAUDE_SKILL_DIR}/../../scripts/mem-avail.sh:*), Bash(git status:*)";
        let got = expand_claude_quoted_skill_tools(input);
        assert_eq!(
            got,
            concat!(
                "Read, ",
                "Bash(${CLAUDE_SKILL_DIR}/scripts/a.sh:*), ",
                "Bash(\"${CLAUDE_SKILL_DIR}/scripts/a.sh\":*), ",
                "Bash(${CLAUDE_SKILL_DIR}/scripts/b.sh sub:*), ",
                "Bash(\"${CLAUDE_SKILL_DIR}/scripts/b.sh\" sub:*), ",
                "Bash(GROUNDFAST_WAIT_BG=1 ${CLAUDE_SKILL_DIR}/scripts/wait.sh:*), ",
                "Bash(GROUNDFAST_WAIT_BG=1 \"${CLAUDE_SKILL_DIR}/scripts/wait.sh\":*), ",
                "Bash(${CLAUDE_SKILL_DIR}/../../scripts/mem-avail.sh:*), ",
                "Bash(\"${CLAUDE_SKILL_DIR}/../../scripts/mem-avail.sh\":*), ",
                "Bash(git status:*)"
            )
        );
        // Idempotente se já vier com variante citada.
        assert_eq!(expand_claude_quoted_skill_tools(&got), got);
    }
}
