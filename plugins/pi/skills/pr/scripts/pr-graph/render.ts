// bun render.ts <graph.json> <out-dir> [<diff-redigido>] — valida o documento PR Lens e grava um SVG por lens.
// Stdout é contrato com pr-graph.sh: `OK` + um caminho de SVG por linha (0), com `SEMCODIGO <causa>` como
// última linha quando há `files` e nenhuma seção sai (`host-nao-github` · `repo-invalido`) · `INVALIDO` + linhas (1) ·
// `NADA` (3) · `FALHOU <causa>` (4: qualquer outro erro, inclusive de leitura e escrita).
// Além dos SVGs grava `<out-dir>/codigo.md` ("Código por componente": os `files` dos nós, até 40) quando há
// `files`, o host é github.com e owner/name servem de segmento de URL; só no caminho de sucesso, antes do OK.
// Com o diff já redigido (3º argumento, unified diff de base..head), cada arquivo cujos hunks cruzam a faixa
// `startLine`-`endLine` sai como link + bloco ```diff (80 linhas por arquivo, 600 no total); sem hunk na faixa
// (ou sem diff) sai o permalink cru, que o GitHub expande como trecho de código.
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import {
  graphContentHash,
  PrLensRenderError,
  render,
  renderAssetFileName,
} from "@coldtea/pr-lens-renderer";
import { safeParseGraphDoc } from "@coldtea/pr-lens-schema";

const [input, outDir, diffFile] = process.argv.slice(2);
if (!input || !outDir) {
  console.error("uso: bun render.ts <graph.json> <out-dir> [<diff-redigido>]");
  process.exit(2);
}

let text: string;
try {
  text = readFileSync(input, "utf8");
} catch (error) {
  const code = error instanceof Error && "code" in error ? String(error.code) : "desconhecida";
  console.log(`FALHOU leitura ${code}`);
  process.exit(4);
}

let raw: unknown;
try {
  raw = JSON.parse(text);
} catch (error) {
  console.log("INVALIDO");
  console.log(`json: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
}

const parsed = safeParseGraphDoc(raw);
if (!parsed.ok) {
  console.log("INVALIDO");
  for (const issue of parsed.error.issues) console.log(`${issue.path}: ${issue.message}`);
  process.exit(1);
}

function failed(error: Error): never {
  console.error(error.stack);
  const cause = error instanceof PrLensRenderError ? error.code : error.message;
  console.log(`FALHOU ${cause.split("\n")[0]?.slice(0, 120)}`);
  process.exit(4);
}

const doc = parsed.value;
const written: string[] = [];
try {
  const hash = graphContentHash(doc);
  for (const lens of doc.lenses) {
    try {
      const { svg } = render(doc, { lens, theme: "neutral" });
      const file = join(outDir, renderAssetFileName({ lens, theme: "neutral", view: undefined }, hash));
      writeFileSync(file, svg);
      written.push(file);
    } catch (error) {
      // Lens `data-flow` sem `flows` no documento não é defeito: fica sem SVG.
      if (!(error instanceof PrLensRenderError && error.code === "NO_FLOW_IN_SCOPE")) throw error;
      console.error(`AVISO lens-sem-svg ${lens}`);
    }
  }
} catch (error) {
  failed(error instanceof Error ? error : new Error(String(error)));
}

if (written.length === 0) {
  console.log("NADA");
  process.exit(3);
}

const MAX_LINKS = 40;
const MAX_DIFF_FILE = 80;
const MAX_DIFF_TOTAL = 600;
const MAX_DIFF_COLS = 500;
const MAX_DIFF_CHARS = 40000;
const esc = (t: string) => t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

type Hunk = { oldStart: number; oldCount: number; newStart: number; newCount: number; lines: string[] };
type FileDiff = { oldPath?: string; newPath?: string; hunks: Hunk[] };

// Caminho de `--- `/`+++ ` de `git diff` com prefixos a/ e b/ fixos; `/dev/null` é ausência.
function diffPath(raw: string): string | undefined {
  let p = raw.replace(/\t.*$/, "");
  if (p.startsWith('"') && p.endsWith('"') && p.length > 1) {
    p = p.slice(1, -1).replace(/\\(["\\tn])/g, (_, c: string) => (c === "t" ? "\t" : c === "n" ? "\n" : c));
  }
  return p === "/dev/null" ? undefined : p.slice(2);
}

// Parse de unified diff: o contador de cada hunk decide onde ele acaba, então uma linha `--- x` removida
// dentro do hunk não vira cabeçalho de arquivo.
function parseDiff(text: string): FileDiff[] {
  const files: FileDiff[] = [];
  let cur: FileDiff | undefined;
  let hunk: Hunk | undefined;
  let oldLeft = 0;
  let newLeft = 0;
  for (const line of text.split("\n")) {
    if (line.startsWith("\\")) continue;
    if (hunk && (oldLeft > 0 || newLeft > 0)) {
      const c = line[0];
      if (c === " " || c === "+" || c === "-") {
        if (c !== "+") oldLeft--;
        if (c !== "-") newLeft--;
        hunk.lines.push(line);
        continue;
      }
    }
    hunk = undefined;
    if (line.startsWith("diff --git ")) {
      cur = { hunks: [] };
      files.push(cur);
    } else if (cur && line.startsWith("--- ")) cur.oldPath = diffPath(line.slice(4));
    else if (cur && line.startsWith("+++ ")) cur.newPath = diffPath(line.slice(4));
    else if (cur && line.startsWith("@@ ")) {
      const m = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/.exec(line);
      if (!m) continue;
      hunk = {
        oldStart: Number(m[1]),
        oldCount: m[2] === undefined ? 1 : Number(m[2]),
        newStart: Number(m[3]),
        newCount: m[4] === undefined ? 1 : Number(m[4]),
        lines: [line],
      };
      oldLeft = hunk.oldCount;
      newLeft = hunk.newCount;
      cur.hunks.push(hunk);
    }
  }
  return files;
}

const fileDiffs = diffFile ? parseDiff(readFileSync(diffFile, "utf8")) : [];

// Hunks do lado `side` com linha alterada em [start, end]; sem faixa, todos. O cabeçalho do hunk não decide:
// as linhas de contexto (-U3) e os hunks fundidos puxariam mudança de outro componente. Lado head: `+` na
// faixa, ou remoção cuja posição (a linha nova em que ela ocorre) cai na faixa. Lado base: `-` na faixa.
function hunksIn(fd: FileDiff, side: "base" | "head", start?: number, end?: number): Hunk[] {
  if (start === undefined) return fd.hunks;
  const hi = Math.max(end ?? start, start);
  return fd.hunks.filter((h) => {
    let oldNo = h.oldStart;
    let newNo = h.newCount === 0 ? h.newStart + 1 : h.newStart;
    for (const line of h.lines.slice(1)) {
      const mark = line[0];
      if (side === "head" && mark !== " " && newNo >= start && newNo <= hi) return true;
      if (side === "base" && mark === "-" && oldNo >= start && oldNo <= hi) return true;
      if (mark !== "+") oldNo++;
      if (mark !== "-") newNo++;
    }
    return false;
  });
}

const urlSeg = (seg: string) => encodeURIComponent(seg).replace(/[!'()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
// Texto de link: todo ASCII de pontuação, menos `/.-`, escapado com barra; espaço em branco vira espaço.
const linkText = (t: string) => t.replace(/\s+/g, " ").replace(/[!-,:-@[-`{-~]/g, "\\$&");

type Codigo = { md?: string; sem?: string };

function codigoMd(): Codigo {
  const { repo, base, head } = doc.provenance;
  if (repo.host && repo.host !== "github.com") return { sem: "host-nao-github" };
  // owner e name entram na URL como segmentos: fora do alfabeto do GitHub, ou `.`/`..`, não há permalink.
  for (const part of [repo.owner, repo.name]) {
    if (!/^[A-Za-z0-9._-]+$/.test(part) || part === "." || part === "..") return { sem: "repo-invalido" };
  }
  const prefix = `https://github.com/${urlSeg(repo.owner)}/${urlSeg(repo.name)}/blob`;
  const blocks: string[] = [];
  let links = 0;
  let total = 0;
  let diffLines = 0;
  let diffChars = 0;
  for (const node of doc.nodes) {
    const files = node.files ?? [];
    total += files.length;
    const room = MAX_LINKS - links;
    if (room <= 0 || files.length === 0) continue;
    const items: string[] = [];
    for (const f of files.slice(0, room)) {
      // `revision` diz a que lado do diff as linhas se referem; sem ela, nó removido aponta a base.
      const side = f.revision ?? (node.delta === "removed" ? "base" : "head");
      const sha = side === "base" ? base.sha : head.sha;
      const path = f.path.split("/").map(urlSeg).join("/");
      const anchor =
        f.startLine === undefined
          ? ""
          : f.endLine === undefined || f.endLine === f.startLine
            ? `#L${f.startLine}`
            : `#L${f.startLine}-L${f.endLine}`;
      const url = `${prefix}/${sha}/${path}${anchor}`;
      const fd = fileDiffs.find((d) => (side === "base" ? d.oldPath : d.newPath) === f.path);
      const flat = fd ? hunksIn(fd, side, f.startLine, f.endLine).flatMap((h) => h.lines) : [];
      const allowed = Math.min(MAX_DIFF_FILE, MAX_DIFF_TOTAL - diffLines);
      // O corpo do PR tem teto de 65536 caracteres: linha larga é cortada, e o bloco que estoura o orçamento vira permalink.
      const shown = flat.slice(0, Math.max(allowed, 0)).map((l) => (l.length > MAX_DIFF_COLS ? `${l.slice(0, MAX_DIFF_COLS)}…` : l));
      if (flat.length > shown.length) shown.push(`… ${flat.length - shown.length} linhas cortadas`);
      const chars = shown.reduce((n, l) => n + l.length + 1, 0);
      if (flat.length === 0 || allowed <= 0 || diffChars + chars > MAX_DIFF_CHARS) {
        items.push(url);
        continue;
      }
      diffLines += Math.min(flat.length, allowed);
      diffChars += chars;
      // Cerca mais longa que qualquer sequência de crases do conteúdo.
      const longest = Math.max(0, ...shown.map((l) => Math.max(0, ...(l.match(/`+/g) ?? []).map((r) => r.length))));
      const fence = "`".repeat(Math.max(3, longest + 1));
      items.push(`[${linkText(f.path + anchor)}](${url})\n${fence}diff\n${shown.join("\n")}\n${fence}`);
    }
    links += items.length;
    // Label é texto do agente: numa linha só e em <code>, não vira menção, imagem nem bloco markdown.
    const label = esc(node.label.replace(/\s+/g, " ").trim());
    blocks.push(`<details><summary><code>${label}</code> · ${node.delta}</summary>\n\n${items.join("\n\n")}\n\n</details>`);
  }
  if (links === 0) return {};
  const parts = ["### Código por componente", ...blocks];
  if (total > links) parts.push(`+${total - links} arquivos fora da lista`);
  return { md: `${parts.join("\n\n")}\n` };
}

let semCodigo: string | undefined;
try {
  const { md, sem } = codigoMd();
  if (md !== undefined) writeFileSync(join(outDir, "codigo.md"), md);
  // `files` sem seção é aviso ao /pr; grafo sem `files` não tem o que avisar.
  else if (sem && doc.nodes.some((n) => (n.files ?? []).length > 0)) semCodigo = sem;
} catch (error) {
  failed(error instanceof Error ? error : new Error(String(error)));
}
console.log(["OK", ...written, ...(semCodigo ? [`SEMCODIGO ${semCodigo}`] : [])].join("\n"));
