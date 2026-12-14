// Driver CDP do /blueprint polish, chamado só pelo polish.sh (que acha o Chrome, valida o logo,
// copia as folhas e publica a saída). Sem dependência: Bun.spawn e Bun.file nativos.
// Uso: bun --no-install polish.ts <chrome> <work> <saida> <pdf|svg|png> <logo|-> <projeto> <rev> <data> <folha.md>...
//   pdf: <saida> é o arquivo PDF. svg/png: <saida> é um diretório novo, com NN-<título>.<ext> por folha.
//   <logo>: PNG ou JPEG já validado pelo polish.sh (bytes iniciais e teto), ou `-` para nenhum.
// O CDP vai por --remote-debugging-pipe (fds 3 e 4 do Chrome, mensagens separadas por \0): nenhuma
// porta TCP aberta, nenhum outro processo local conversa com este Chrome.
// Cada bloco ```mermaid de cada folha.md vira uma folha do Ferroprint publicado, num contexto de
// browser novo, com toda requisição fora de bjarneo.github.io bloqueada (stderr: AVISO bloqueado):
// OPEN do .mmd → JSON exportado pelo app → carimbo no meta → OPEN do JSON → JSON de novo (o carimbo
// e o logo precisam voltar) → PNG ou SVG, conferido pela assinatura. No PDF, os PNGs e as tabelas
// Evidências viram uma página HTML impressa pelo mesmo Chrome (Page.printToPDF), gravada em <saida>.
// O logo entra como data URL em `files` com `meta.logo`, dentro do JSON que o Chrome abre pelo CDP.
// Toda espera é por sinal (MutationObserver, evento CDP), com teto; nunca por tempo fixo. Pronto =
// botões SVG e PNG e o status SAVED.
// Ambiente (só para teste e smoke): GROUNDFAST_POLISH_TETO_MS troca o teto de 30 s;
// GROUNDFAST_POLISH_DEBUG=<dir> grava ali o carimbo-<n>.json reexportado pelo app (meta, nomes das
// folhas e o data URL do logo, ou null).
// Stdout, uma linha:
//   OK <n folhas>                                                                    exit 0
//   FALHOU timeout-pronto | download-vazio | assinatura-inválida | folha-recusada |
//          carimbo-recusado | logo-recusado | impressao-falhou | chrome-falhou |
//          erro-interno                                                            exit 1
//   PULADO sem-rede | sem-folhas                                                     exit 3
import { mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const APP = "https://bjarneo.github.io/ferroprint/";
const HOST_APP = "bjarneo.github.io";
const tetoEnv = Number(process.env.GROUNDFAST_POLISH_TETO_MS);
const TETO_MS = Number.isFinite(tetoEnv) && tetoEnv > 0 ? tetoEnv : 30_000;
const CDP_MS = 2 * TETO_MS;
const DEBUG = process.env.GROUNDFAST_POLISH_DEBUG ?? "";
const AUTOR = "groundfast blueprint";
// Id do logo em `files`: o app aceita /^[a-z0-9]{1,16}$/ (cleanDoc).
const LOGO_ID = "logo";
// Causas que uma nova tentativa da folha pode curar (rede oscilando, app montando devagar).
const TRANSITORIAS = new Set(["timeout-pronto", "download-vazio"]);
const PULADOS = new Set(["sem-rede", "sem-folhas"]);
// Erro do CDP quando a página navega no meio de uma avaliação: o app ainda não está pronto.
const NAVEGOU = /navigated or closed|context was destroyed|Cannot find context/;

class Falha extends Error {
  readonly token: string;
  constructor(token: string) {
    super(token);
    this.token = token;
  }
}

type Valor = string | number | boolean | string[] | Params | Params[];
type Params = {
  [chave: string]: Valor;
};
type Resultado = {
  targetId?: string;
  sessionId?: string;
  browserContextId?: string;
  errorText?: string;
  data?: string;
  result?: { value?: string | boolean; objectId?: string };
  exceptionDetails?: { text?: string };
};
type Evento = {
  guid?: string;
  state?: string;
  requestId?: string;
  request?: { url?: string };
};
type Mensagem = {
  id?: number;
  method?: string;
  sessionId?: string;
  result?: Resultado;
  error?: { message?: string };
  params?: Evento;
};
type Espera = {
  ok: (r: Resultado) => void;
  erro: (e: Falha) => void;
};
type Ouvinte = (m: Mensagem) => void;
type Queda = (e: Falha) => void;

type Folha = {
  titulo: string;
  mermaid: string;
  linhas: string[][];
};
type Carimbo = {
  projeto: string;
  rev: string;
  data: string;
  // data URL do logo, ou "" sem logo.
  logo: string;
};
type Formato = "pdf" | "svg" | "png";
type Botao = "PNG" | "SVG";
type FerroMeta = {
  project?: string;
  drawnBy?: string;
  date?: string;
  rev?: string;
  logo?: string;
};
type FerroFolha = {
  name?: string;
};
type FerroDoc = {
  meta?: FerroMeta;
  sheets?: FerroFolha[];
  files?: { [id: string]: string };
};

function prazo<T>(p: Promise<T>, ms: number, token: string): Promise<T> {
  let t: ReturnType<typeof setTimeout> | undefined;
  const limite = new Promise<T>((_, rej) => {
    t = setTimeout(() => rej(new Falha(token)), ms);
  });
  return Promise.race([p, limite]).finally(() => clearTimeout(t));
}

// CDP pelo pipe. Fechou (Chrome caiu): toda espera pendente, de resposta ou de evento, sai na hora
// com chrome-falhou, e todo send novo também.
class Cdp {
  private seq = 0;
  private aberto = true;
  private readonly pendentes = new Map<number, Espera>();
  private readonly ouvintes = new Map<Ouvinte, Queda | undefined>();
  private readonly escrita: Bun.FileSink;

  constructor(paraChrome: number, doChrome: number) {
    this.escrita = Bun.file(paraChrome).writer();
    this.le(doChrome)
      .catch(() => undefined)
      .finally(() => this.fecha());
  }

  private async le(fd: number): Promise<void> {
    const dec = new TextDecoder();
    let buf = "";
    for await (const pedaco of Bun.file(fd).stream()) {
      buf += dec.decode(pedaco, { stream: true });
      for (let i = buf.indexOf("\0"); i >= 0; i = buf.indexOf("\0")) {
        this.recebe(JSON.parse(buf.slice(0, i)));
        buf = buf.slice(i + 1);
      }
    }
  }

  private recebe(m: Mensagem): void {
    if (m.id === undefined) {
      for (const f of this.ouvintes.keys()) f(m);
      return;
    }
    const w = this.pendentes.get(m.id);
    if (!w) return;
    this.pendentes.delete(m.id);
    if (!m.error) w.ok(m.result ?? {});
    else w.erro(new Falha(NAVEGOU.test(m.error.message ?? "") ? "timeout-pronto" : "chrome-falhou"));
  }

  private fecha(): void {
    this.aberto = false;
    const queda = new Falha("chrome-falhou");
    for (const w of this.pendentes.values()) w.erro(queda);
    this.pendentes.clear();
    for (const q of this.ouvintes.values()) q?.(queda);
    this.ouvintes.clear();
  }

  send(method: string, params: Params, sessionId?: string): Promise<Resultado> {
    if (!this.aberto) return Promise.reject(new Falha("chrome-falhou"));
    const id = ++this.seq;
    const p = new Promise<Resultado>((ok, erro) => this.pendentes.set(id, { ok, erro }));
    try {
      this.escrita.write(JSON.stringify(sessionId ? { id, method, params, sessionId } : { id, method, params }) + "\0");
      this.escrita.flush();
    } catch {
      this.pendentes.delete(id);
      return Promise.reject(new Falha("chrome-falhou"));
    }
    return prazo(p, CDP_MS, "chrome-falhou");
  }

  // Ouve eventos; `queda` é chamada se o Chrome cair antes de `sair()`.
  on(f: Ouvinte, queda?: Queda): () => boolean {
    this.ouvintes.set(f, queda);
    return () => this.ouvintes.delete(f);
  }
}

// Separa cada bloco mermaid de uma folha.md e a tabela Evidências que vem depois dele. Bloco sem
// cerca de fechamento não conta (o polish.sh só olha a de abertura).
function folhas(md: string): Folha[] {
  const linhas = md.split("\n");
  const h1 = linhas.find((l) => l.startsWith("# "));
  const base = h1 ? h1.slice(2).trim() : "Arquitetura";
  const blocos: { ini: number; fim: number }[] = [];
  for (let i = 0; i < linhas.length; i++) {
    if (linhas[i].trim() !== "```mermaid") continue;
    let j = i + 1;
    while (j < linhas.length && linhas[j].trim() !== "```") j++;
    if (j >= linhas.length) break;
    blocos.push({ ini: i, fim: j });
    i = j;
  }
  return blocos.map((b, k) => {
    const ate = k + 1 < blocos.length ? blocos[k + 1].ini : linhas.length;
    const tabela = linhas.slice(b.fim + 1, ate).filter((l) => l.startsWith("|"));
    return {
      titulo: blocos.length > 1 ? `${base} (${k + 1}/${blocos.length})` : base,
      mermaid: linhas.slice(b.ini + 1, b.fim).join("\n") + "\n",
      // Cabeçalho e separador (`| :-- |`) saem; o resto é Elemento, Evidência, Trecho.
      linhas: tabela.slice(2).map(celulas),
    };
  });
}

// Desfaz o formato da tabela do render.sh: `|` escapado e code span com cerca de crases.
function celulas(linha: string): string[] {
  const partes: string[] = [];
  let atual = "";
  for (let i = 0; i < linha.length; i++) {
    if (linha[i] === "\\" && linha[i + 1] === "|") {
      atual += "|";
      i++;
    } else if (linha[i] === "|") {
      partes.push(atual);
      atual = "";
    } else atual += linha[i];
  }
  partes.push(atual);
  return partes.slice(1, -1).map((c) => {
    const t = c.trim();
    const m = t.match(/^(`+)([\s\S]*)\1$/);
    if (!m) return t;
    const dentro = m[2];
    return dentro.startsWith(" ") && dentro.endsWith(" ") && dentro.trim() ? dentro.slice(1, -1) : dentro;
  });
}

function html(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

// A única espera dentro da página: o predicado (fonte JS) roda a cada mutação do documento até
// devolver um valor verdadeiro; no teto, a espera devolve "timeout".
function espera(predicado: string): string {
  return `new Promise((res) => {
  const p = ${predicado};
  const v0 = p();
  if (v0) return res(v0);
  const mo = new MutationObserver(() => { const v = p(); if (v) { mo.disconnect(); clearTimeout(t); res(v); } });
  mo.observe(document, { subtree: true, childList: true, characterData: true, attributes: true });
  const t = setTimeout(() => { mo.disconnect(); res("timeout"); }, ${TETO_MS});
})`;
}

const PRONTO = espera(`() => {
  const b = [...document.querySelectorAll("button")].map((x) => x.textContent.trim());
  return b.includes("SVG") && b.includes("PNG") &&
    [...document.querySelectorAll("[role=status]")].some((x) => x.textContent.trim() === "SAVED") && "pronto";
}`);

// Aviso (toast) do app depois de um OPEN: "ok" ou "recusada".
function aviso(ok: RegExp, recusa: RegExp): string {
  return espera(`() => {
  const ok = new RegExp(${JSON.stringify(ok.source)}), recusa = new RegExp(${JSON.stringify(recusa.source)});
  for (const el of document.querySelectorAll(".toast")) {
    if (ok.test(el.textContent)) return "ok";
    if (recusa.test(el.textContent)) return "recusada";
  }
  return "";
}`);
}

class Aba {
  readonly cdp: Cdp;
  readonly sessao: string;
  constructor(cdp: Cdp, sessao: string) {
    this.cdp = cdp;
    this.sessao = sessao;
  }

  async avalia(expr: string): Promise<string | boolean | undefined> {
    const r = await this.cdp.send("Runtime.evaluate", { expression: expr, awaitPromise: true, returnByValue: true }, this.sessao);
    // Exceção na página (contexto destruído por navegação, DOM ainda montando): não está pronto.
    if (r.exceptionDetails) throw new Falha("timeout-pronto");
    return r.result?.value;
  }

  async pronto(): Promise<void> {
    if ((await this.avalia(PRONTO)) !== "pronto") throw new Falha("timeout-pronto");
  }

  async abre(arquivo: string, ok: RegExp, recusa: RegExp): Promise<void> {
    const r = await this.cdp.send(
      "Runtime.evaluate",
      { expression: `document.querySelector('input[type=file][accept*=".mmd"]')` },
      this.sessao,
    );
    const input = r.result?.objectId;
    if (!input) throw new Falha("timeout-pronto");
    // O observador entra antes do arquivo: o CDP processa os comandos em ordem.
    const v = this.avalia(aviso(ok, recusa));
    await this.cdp.send("DOM.setFileInputFiles", { files: [arquivo], objectId: input }, this.sessao);
    const fim = await v;
    if (fim === "recusada") throw new Falha("folha-recusada");
    if (fim !== "ok") throw new Falha("timeout-pronto");
  }

  // Clica um botão de export e devolve o arquivo baixado (nome = guid, em <dir>).
  async baixa(botao: string, dir: string): Promise<Uint8Array> {
    let guid = "";
    let sair = (): boolean => false;
    const fim = new Promise<string>((ok, erro) => {
      sair = this.cdp.on((m) => {
        if (m.method === "Browser.downloadWillBegin" && !guid) guid = m.params?.guid ?? "";
        if (m.method !== "Browser.downloadProgress" || !guid || m.params?.guid !== guid) return;
        if (m.params?.state === "completed") ok(join(dir, guid));
        if (m.params?.state === "canceled") erro(new Falha("download-vazio"));
      }, erro);
    });
    // Chrome que cai com o clique pendente rejeita `fim` antes do `prazo`: sem handler, a rejeição
    // solta derrubaria o processo antes do token. O `await` abaixo ainda a vê.
    fim.catch(() => undefined);
    try {
      const clicou = await this.avalia(
        `(() => { const b = [...document.querySelectorAll("button")].find((x) => x.textContent.trim() === ${JSON.stringify(botao)}); if (!b) return false; b.click(); return true; })()`,
      );
      if (clicou !== true) throw new Falha("timeout-pronto");
      const caminho = await prazo(fim, TETO_MS, "download-vazio");
      if (statSync(caminho).size === 0) throw new Falha("download-vazio");
      return readFileSync(caminho);
    } finally {
      sair();
    }
  }
}

async function aba(cdp: Cdp, contexto: string): Promise<Aba> {
  const t = await cdp.send("Target.createTarget", { url: "about:blank", browserContextId: contexto });
  const a = await cdp.send("Target.attachToTarget", { targetId: t.targetId ?? "", flatten: true });
  const s = new Aba(cdp, a.sessionId ?? "");
  await cdp.send("Page.enable", {}, s.sessao);
  return s;
}

// Trava de saída: na aba do app só passa o que é de bjarneo.github.io; o resto falha e fica no stderr.
async function trava(cdp: Cdp, a: Aba): Promise<() => boolean> {
  const sair = cdp.on((m) => {
    if (m.method !== "Fetch.requestPaused" || m.sessionId !== a.sessao) return;
    const requestId = m.params?.requestId ?? "";
    const url = m.params?.request?.url ?? "";
    let host = "";
    try {
      host = new URL(url).host;
    } catch {
      host = "";
    }
    if (host === HOST_APP) {
      cdp.send("Fetch.continueRequest", { requestId }, a.sessao).catch(() => undefined);
      return;
    }
    console.error(`AVISO bloqueado ${host || "url-invalida"}`);
    cdp.send("Fetch.failRequest", { requestId, errorReason: "BlockedByClient" }, a.sessao).catch(() => undefined);
  });
  await cdp.send("Fetch.enable", { patterns: [{ urlPattern: "*" }] }, a.sessao);
  return sair;
}

const PNG = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

// Assinatura do arquivo exportado: PNG magic, ou o SVG começando pela tag <svg.
function assinado(botao: Botao, b: Uint8Array): boolean {
  if (botao === "PNG") return b.length >= PNG.length && PNG.every((x, i) => b[i] === x);
  return /^\s*<svg[\s>]/.test(new TextDecoder().decode(b.subarray(0, 256)));
}

// Logo validado pelo polish.sh; o tipo do data URL sai do primeiro byte (0x89 PNG, 0xff JPEG).
function logoUrl(caminho: string): string {
  if (caminho === "-") return "";
  const b = readFileSync(caminho);
  const tipo = b[0] === 0x89 ? "png" : b[0] === 0xff ? "jpeg" : "";
  if (!tipo) throw new Falha("erro-interno");
  return `data:image/${tipo};base64,${b.toString("base64")}`;
}

// Nome do arquivo avulso: número da folha e o título em ASCII minúsculo, só [a-z0-9-].
function arquivo(titulo: string, n: number, ext: string): string {
  const slug = titulo
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .slice(0, 60)
    .replace(/^-+|-+$/g, "");
  return `${String(n).padStart(2, "0")}-${slug || "folha"}.${ext}`;
}

// Objeto JSON de verdade (não null, não array).
function objeto(x: FerroDoc | FerroMeta | FerroFolha | null | undefined): boolean {
  return x !== null && x !== undefined && Object(x) === x && !Array.isArray(x);
}

// JSON exportado pelo app: objeto, `meta` objeto ou ausente, `sheets` lista não vazia de objetos.
async function exportaJson(a: Aba, dir: string): Promise<FerroDoc> {
  const bytes = await a.baixa("JSON", dir);
  let doc: FerroDoc | null;
  try {
    doc = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    throw new Falha("assinatura-inválida");
  }
  const sheets = doc?.sheets;
  if (!doc || !objeto(doc) || (doc.meta !== undefined && !objeto(doc.meta))) throw new Falha("assinatura-inválida");
  if (!Array.isArray(sheets) || sheets.length === 0 || !sheets.every(objeto)) throw new Falha("assinatura-inválida");
  return doc;
}

async function desenha(cdp: Cdp, f: Folha, n: number, c: Carimbo, botao: Botao, work: string, tentativa: number): Promise<Uint8Array> {
  const dir = join(work, `dl-${n}-${tentativa}`);
  mkdirSync(dir);
  const ctx = (await cdp.send("Target.createBrowserContext", {})).browserContextId ?? "";
  let destrava = (): boolean => false;
  try {
    await cdp.send("Browser.setDownloadBehavior", { behavior: "allowAndName", downloadPath: dir, eventsEnabled: true, browserContextId: ctx });
    const a = await aba(cdp, ctx);
    destrava = await trava(cdp, a);
    const nav = await cdp.send("Page.navigate", { url: APP }, a.sessao);
    if (nav.errorText) throw new Falha("sem-rede");
    await a.pronto();

    const mmd = join(work, `folha-${n}.mmd`);
    writeFileSync(mmd, f.mermaid);
    // Contexto novo: o primeiro aviso é o do OPEN.
    await a.abre(mmd, /^Drew the Mermaid diagram/, /./);
    await a.pronto();

    const doc = await exportaJson(a, dir);
    const sheets = doc.sheets ?? [];
    // Carimbo pelo JSON que o próprio app exportou: o meta é refeito do zero, o resto segue. O logo
    // é um arquivo do projeto (`files`) apontado por `meta.logo`.
    const meta: FerroMeta = { project: c.projeto, rev: c.rev, date: c.data, drawnBy: AUTOR };
    if (c.logo) meta.logo = LOGO_ID;
    const carimbado: FerroDoc = { ...doc, meta, sheets: [{ ...sheets[0], name: f.titulo }, ...sheets.slice(1)] };
    if (c.logo) carimbado.files = { ...doc.files, [LOGO_ID]: c.logo };
    const json = join(work, `folha-${n}.ferroprint.json`);
    writeFileSync(json, JSON.stringify(carimbado));
    await a.abre(json, /as a new project/, /Could not read|as a new sheet/);
    await a.pronto();
    // O app valida o que entra (cleanDoc): o carimbo só vale se voltar no JSON que ele exporta.
    const volta = await exportaJson(a, dir);
    const m = volta.meta;
    if (m?.project !== c.projeto || m.rev !== c.rev || m.date !== c.data || m.drawnBy !== AUTOR) {
      throw new Falha("carimbo-recusado");
    }
    const logo = m.logo ? volta.files?.[m.logo] : undefined;
    if (c.logo && (m.logo !== LOGO_ID || logo !== c.logo)) throw new Falha("logo-recusado");
    if (DEBUG) {
      writeFileSync(join(DEBUG, `carimbo-${n}.json`), JSON.stringify({ meta: m, sheets: volta.sheets?.map((s) => s.name), logo: logo ?? null }));
    }

    const img = await a.baixa(botao, dir);
    if (!assinado(botao, img)) throw new Falha("assinatura-inválida");
    return img;
  } finally {
    destrava();
    // Limpeza: o contexto pode já ter morrido com o Chrome; a causa real é a que já foi lançada.
    await cdp.send("Target.disposeBrowserContext", { browserContextId: ctx }).catch(() => undefined);
  }
}

function pagina(fs: Folha[], pngs: Uint8Array[], c: Carimbo): string {
  const carimbo = `Projeto ${html(c.projeto)} · Revisão ${html(c.rev)} · Data ${html(c.data)} · Autor ${AUTOR}`;
  const secoes = fs.map((f, i) => {
    const linhas = f.linhas
      .map((l) => `<tr>${l.map((x, k) => (k === 0 ? `<td>${html(x)}</td>` : `<td><code>${html(x)}</code></td>`)).join("")}</tr>`)
      .join("\n");
    return `<section>
<h1>${html(f.titulo)}</h1>
<p class="carimbo">${carimbo}</p>
<img alt="${html(f.titulo)}" src="data:image/png;base64,${Buffer.from(pngs[i]).toString("base64")}">
<h2>Evidências</h2>
<table><thead><tr><th>Elemento</th><th>Evidência</th><th>Trecho</th></tr></thead>
<tbody>
${linhas}
</tbody></table>
</section>`;
  });
  return `<!doctype html>
<html lang="pt-BR"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
<title>${html(c.projeto)} · ${html(c.rev)}</title>
<style>
@page { size: A4; margin: 12mm; }
body { font: 9pt/1.35 -apple-system, "Helvetica Neue", Arial, sans-serif; color: #111; margin: 0; }
section + section { break-before: page; }
h1 { font-size: 13pt; margin: 0 0 2mm; }
h2 { font-size: 10pt; margin: 4mm 0 2mm; }
.carimbo { color: #444; margin: 0 0 3mm; }
img { display: block; width: 100%; max-height: 150mm; object-fit: contain; }
table { width: 100%; border-collapse: collapse; }
th, td { text-align: left; border-bottom: 0.3mm solid #ccc; padding: 1mm 2mm; vertical-align: top; overflow-wrap: anywhere; }
tr { break-inside: avoid; }
code { font: 8pt ui-monospace, Menlo, monospace; }
</style></head><body>
${secoes.join("\n")}
</body></html>
`;
}

async function imprime(cdp: Cdp, arquivo: string): Promise<Uint8Array> {
  const ctx = (await cdp.send("Target.createBrowserContext", {})).browserContextId ?? "";
  try {
    const a = await aba(cdp, ctx);
    let sair = (): boolean => false;
    const carregou = new Promise<void>((ok, erro) => {
      sair = cdp.on((m) => {
        if (m.method === "Page.loadEventFired" && m.sessionId === a.sessao) ok();
      }, erro);
    });
    carregou.catch(() => undefined); // mesmo motivo do `fim` em `baixa`
    try {
      // URL de arquivo de verdade: `#` ou `?` no TMPDIR não viram fragmento nem query.
      const nav = await cdp.send("Page.navigate", { url: pathToFileURL(arquivo).href }, a.sessao);
      // Com erro, o Chrome carrega a página de erro e dispara o load: ela nunca vira PDF.
      if (nav.errorText) throw new Falha("impressao-falhou");
      await prazo(carregou, TETO_MS, "timeout-pronto");
    } finally {
      sair();
    }
    const r = await cdp.send("Page.printToPDF", { printBackground: true, preferCSSPageSize: true }, a.sessao);
    const pdf = Buffer.from(r.data ?? "", "base64");
    if (pdf.subarray(0, 5).toString("latin1") !== "%PDF-") throw new Falha("assinatura-inválida");
    return pdf;
  } finally {
    await cdp.send("Target.disposeBrowserContext", { browserContextId: ctx }).catch(() => undefined);
  }
}

async function principal(args: string[]): Promise<number> {
  const [chromeBin, work, saida, fmt, logo, projeto, rev, data, ...mds] = args;
  if (fmt !== "pdf" && fmt !== "svg" && fmt !== "png") throw new Falha("erro-interno");
  const formato: Formato = fmt;
  const botao: Botao = formato === "svg" ? "SVG" : "PNG";
  const c: Carimbo = { projeto, rev, data, logo: logoUrl(logo) };
  const fs = mds.flatMap((m) => folhas(readFileSync(m, "utf8")));
  if (fs.length === 0) throw new Falha("sem-folhas");

  const perfil = join(work, "perfil");
  mkdirSync(perfil);
  const flags = [
    "--headless=new",
    "--remote-debugging-pipe",
    `--user-data-dir=${perfil}`,
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-extensions",
    "--disable-sync",
    "--disable-background-networking",
  ];
  // Chrome como root recusa abrir com sandbox; root só em runner efêmero (references/polish.md).
  if (process.getuid?.() === 0) flags.push("--no-sandbox");
  let chrome: Bun.Subprocess<"ignore", "ignore", "ignore">;
  try {
    chrome = Bun.spawn([chromeBin, ...flags, "about:blank"], { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
  } catch {
    // ENOEXEC, EACCES: o executável não é um Chrome que o sistema consiga abrir.
    throw new Falha("chrome-falhou");
  }
  // Sinal no Bun não deixa Chrome órfão.
  const mata = (): void => {
    chrome.kill(9);
    process.exit(1);
  };
  process.on("SIGINT", mata);
  process.on("SIGTERM", mata);
  try {
    const [paraChrome, doChrome] = chrome.stdio.slice(3);
    if (paraChrome === null || doChrome === null || paraChrome === undefined || doChrome === undefined) throw new Falha("chrome-falhou");
    const cdp = new Cdp(paraChrome, doChrome);
    await cdp.send("Browser.getVersion", {});
    const imgs: Uint8Array[] = [];
    for (let n = 0; n < fs.length; n++) {
      // Teto por espera e uma nova tentativa da folha inteira, num contexto novo.
      for (let tentativa = 1; ; tentativa++) {
        try {
          imgs.push(await desenha(cdp, fs[n], n + 1, c, botao, work, tentativa));
          break;
        } catch (e) {
          if (tentativa < 2 && e instanceof Falha && TRANSITORIAS.has(e.token)) continue;
          throw e;
        }
      }
    }
    if (formato === "pdf") {
      const pg = join(work, "polish.html");
      writeFileSync(pg, pagina(fs, imgs, c));
      writeFileSync(saida, await imprime(cdp, pg));
    } else {
      // Avulso: só depois de todas as folhas conferidas; o polish.sh publica o diretório inteiro.
      mkdirSync(saida);
      imgs.forEach((b, i) => writeFileSync(join(saida, arquivo(fs[i].titulo, i + 1, formato)), b));
    }
    return fs.length;
  } finally {
    chrome.kill();
    await prazo(chrome.exited, 5_000, "chrome-falhou").catch(() => chrome.kill(9));
  }
}

try {
  const n = await principal(process.argv.slice(2));
  console.log(`OK ${n}`);
  process.exit(0);
} catch (e) {
  if (e instanceof Falha) {
    console.log(`${PULADOS.has(e.token) ? "PULADO" : "FALHOU"} ${e.token}`);
    process.exit(PULADOS.has(e.token) ? 3 : 1);
  }
  console.error(e);
  console.log("FALHOU erro-interno");
  process.exit(1);
}
