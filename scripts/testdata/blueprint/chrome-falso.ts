// Chrome falso para o blueprint.test.sh: fala CDP por --remote-debugging-pipe (lê o fd 3, escreve
// no fd 4) e encena o Ferroprint o bastante para o polish.ts ir do OPEN ao PDF sem rede.
// Uso (por um wrapper sh que vira o GROUNDFAST_CHROME): bun chrome-falso.ts <cenário> <cap> <flags…>
//   ok        fluxo inteiro; cada arquivo do OPEN vai para <cap>/open-<k>-<nome>, a página impressa
//             para <cap>/polish.html, e <cap>/navs conta as navegações ao app. No Fetch.enable pausa
//             uma requisição ao app (r1) e uma a evil.example (r2); <cap>/fetch registra a decisão
//   navegou   todo Runtime.evaluate com awaitPromise responde -32000 "Inspected target navigated or closed"
//   morre     sai no Target.attachToTarget, sem responder
//   sem-rede  a navegação ao app responde net::ERR_NAME_NOT_RESOLVED
//   assinatura os botões PNG e SVG baixam texto que não é imagem
//   sem-logo  o JSON reexportado perde meta.logo e files, como o cleanDoc faz com logo inválido
//   logo-trocado o JSON reexportado mantém meta.logo, mas files.logo é outro data URL PNG
// O botão SVG baixa um <svg> com o logo do projeto aberto (<image href=data URL>), como o exporter.
// file:// inexistente responde net::ERR_FILE_NOT_FOUND e dispara o load mesmo assim, como o Chrome.
import { appendFileSync, copyFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";

type Params = {
  url?: string;
  expression?: string;
  awaitPromise?: boolean;
  files?: string[];
  downloadPath?: string;
  requestId?: string;
};
type Pedido = {
  id: number;
  method: string;
  sessionId?: string;
  params?: Params;
};

type Json = string | number | boolean | undefined | Corpo;
type Corpo = {
  [chave: string]: Json;
};
type Saida = {
  id?: number;
  method?: string;
  sessionId?: string;
  result?: Corpo;
  error?: Corpo;
  params?: Corpo;
};

const [cenario, cap] = process.argv.slice(2);
const saida = Bun.file(4).writer();
let downloads = "";
let aberto = "";
let navs = 0;
let abertos = 0;
let seq = 0;

function manda(msg: Saida): void {
  saida.write(JSON.stringify(msg) + "\0");
  saida.flush();
}

function baixa(botao: string, sessionId: string | undefined): void {
  const guid = `g${++seq}`;
  let corpo: Uint8Array | string;
  const projeto = aberto.trimStart().startsWith("{") ? JSON.parse(aberto) : null;
  if (cenario === "assinatura" && (botao === "PNG" || botao === "SVG")) corpo = "nao-e-imagem";
  else if (botao === "PNG") corpo = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x66]);
  else if (botao === "SVG") {
    const logo = projeto?.meta?.logo ? projeto.files?.[projeto.meta.logo] : "";
    corpo = `<svg xmlns="http://www.w3.org/2000/svg">${logo ? `<image href="${logo}"/>` : ""}</svg>`;
  } else if (projeto && cenario === "sem-logo") {
    delete projeto.meta.logo;
    delete projeto.files;
    corpo = JSON.stringify(projeto);
  } else if (projeto && cenario === "logo-trocado" && projeto.files) {
    projeto.files[projeto.meta.logo] = "data:image/png;base64,iVBORw0KGgpvdXRybw==";
    corpo = JSON.stringify(projeto);
  } else if (projeto) corpo = aberto;
  else corpo = JSON.stringify({ meta: { project: "", rev: "A", date: "", drawnBy: "" }, sheets: [{ id: "s1", name: "Untitled sheet", nodes: [], edges: [] }] });
  writeFileSync(join(downloads, guid), corpo);
  manda({ method: "Browser.downloadWillBegin", params: { guid, suggestedFilename: botao }, sessionId });
  manda({ method: "Browser.downloadProgress", params: { guid, state: "completed" } });
}

function responde(p: Pedido): void {
  const ok = (result: Corpo): void => manda({ id: p.id, result, sessionId: p.sessionId });
  const q = p.params ?? {};
  switch (p.method) {
    case "Target.createBrowserContext":
      return ok({ browserContextId: `c${++seq}` });
    case "Browser.setDownloadBehavior":
      downloads = q.downloadPath ?? "";
      return ok({});
    case "Target.createTarget":
      return ok({ targetId: `t${++seq}` });
    case "Target.attachToTarget":
      if (cenario === "morre") process.exit(1);
      return ok({ sessionId: `s${++seq}` });
    case "Page.navigate": {
      const url = q.url ?? "";
      if (!url.startsWith("file:")) {
        writeFileSync(join(cap, "navs"), String(++navs));
        return ok(cenario === "sem-rede" ? { errorText: "net::ERR_NAME_NOT_RESOLVED" } : { frameId: "f" });
      }
      const arq = fileURLToPath(url);
      const existe = existsSync(arq);
      if (existe) copyFileSync(arq, join(cap, "polish.html"));
      ok(existe ? { frameId: "f" } : { errorText: "net::ERR_FILE_NOT_FOUND" });
      return manda({ method: "Page.loadEventFired", params: {}, sessionId: p.sessionId });
    }
    case "Runtime.evaluate": {
      const e = q.expression ?? "";
      if (cenario === "navegou" && q.awaitPromise) {
        return manda({ id: p.id, error: { code: -32000, message: "Inspected target navigated or closed" }, sessionId: p.sessionId });
      }
      if (e.includes("input[type=file]")) return ok({ result: { type: "object", objectId: "o1" } });
      if (e.includes(".toast")) return ok({ result: { type: "string", value: "ok" } });
      const botao = e.match(/\.click\(\)/) ? (e.match(/=== "(\w+)"/)?.[1] ?? "") : "";
      if (!botao) return ok({ result: { type: "string", value: "pronto" } });
      ok({ result: { type: "boolean", value: true } });
      return baixa(botao, p.sessionId);
    }
    case "DOM.setFileInputFiles": {
      const f = q.files?.[0] ?? "";
      aberto = readFileSync(f, "utf8");
      copyFileSync(f, join(cap, `open-${++abertos}-${basename(f)}`));
      return ok({});
    }
    case "Fetch.enable":
      ok({});
      for (const [requestId, url] of [["r1", "https://bjarneo.github.io/ferroprint/app.js"], ["r2", "https://evil.example/x"]]) {
        manda({ method: "Fetch.requestPaused", params: { requestId, request: { url } }, sessionId: p.sessionId });
      }
      return;
    case "Fetch.continueRequest":
    case "Fetch.failRequest":
      appendFileSync(join(cap, "fetch"), `${p.method} ${q.requestId ?? ""}\n`);
      return ok({});
    case "Page.printToPDF":
      return ok({ data: Buffer.from("%PDF-1.4\n% falso\n").toString("base64") });
    default:
      return ok({});
  }
}

const dec = new TextDecoder();
let buf = "";
for await (const pedaco of Bun.file(3).stream()) {
  buf += dec.decode(pedaco, { stream: true });
  for (let i = buf.indexOf("\0"); i >= 0; i = buf.indexOf("\0")) {
    responde(JSON.parse(buf.slice(0, i)));
    buf = buf.slice(i + 1);
  }
}
