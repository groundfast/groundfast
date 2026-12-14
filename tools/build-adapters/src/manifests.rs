use crate::files::{Output, safe_path};
use anyhow::{Context, Result, bail};
use serde::Deserialize;
use serde_json::Value;
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
};

const AGY_SCHEMA: &str = "https://antigravity.google/schemas/v1/plugin.json";

#[derive(Deserialize)]
struct Package {
    version: String,
}

pub(crate) fn stamp(root: &Path, outputs: &mut BTreeMap<PathBuf, Output>) -> Result<()> {
    safe_path(root, &root.join("package.json"))?;
    let package: Package = serde_json::from_slice(&fs::read(root.join("package.json"))?)?;
    if package.version.trim().is_empty() {
        bail!("package.json: version vazia");
    }
    for relative in [
        "plugins/claude/.claude-plugin/plugin.json",
        "plugins/pi/package.json",
        "plugins/codex/.codex-plugin/plugin.json",
        "plugins/cursor/.cursor-plugin/plugin.json",
        "plugins/agy/plugin.json",
        ".claude-plugin/marketplace.json",
        ".agents/plugins/marketplace.json",
        ".cursor-plugin/marketplace.json",
    ] {
        let path = root.join(relative);
        safe_path(root, &path)?;
        let bytes = match fs::read(&path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                if relative.starts_with("plugins/") {
                    bail!("manifest ausente: {relative}");
                }
                continue;
            }
            Err(error) => return Err(error.into()),
        };
        let mut manifest: Value =
            serde_json::from_slice(&bytes).with_context(|| relative.to_string())?;
        let object = manifest
            .as_object_mut()
            .context("manifest deve ser objeto JSON")?;
        if relative.ends_with("marketplace.json") {
            let entries = object
                .get_mut("plugins")
                .and_then(Value::as_array_mut)
                .context("marketplace sem plugins array")?;
            for entry in entries {
                let entry = entry
                    .as_object_mut()
                    .context("entrada de marketplace não é objeto")?;
                if entry.get("name").and_then(Value::as_str) == Some("groundfast") {
                    entry.insert("version".into(), Value::String(package.version.clone()));
                }
            }
        } else if relative.ends_with("agy/plugin.json") {
            // O schema publicado do Antigravity fecha propriedades e não declara `version`: sai `version`, entra `$schema`.
            object.remove("version");
            object.insert("$schema".into(), Value::String(AGY_SCHEMA.into()));
        } else if object.contains_key("version") {
            object.insert("version".into(), Value::String(package.version.clone()));
        } else {
            bail!("manifest sem version: {relative}");
        }
        let mut rendered = serde_json::to_string_pretty(&manifest)?;
        rendered.push('\n');
        outputs.insert(path, Output::text(rendered));
    }
    Ok(())
}
