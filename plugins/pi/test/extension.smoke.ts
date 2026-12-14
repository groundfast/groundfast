// Smoke da extensão Pi, rodado pelo test.sh (`bun plugins/pi/test/extension.smoke.ts`).
// Carrega a extensão com um ExtensionAPI falso duas vezes: no catálogo gerado real e numa
// cópia com skills quebradas de propósito. Fora de `files`, não vai para o npm.
import { strict as assert } from "node:assert";
import { spawnSync } from "node:child_process";
import {
	chmodSync,
	cpSync,
	mkdirSync,
	mkdtempSync,
	readdirSync,
	rmSync,
	symlinkSync,
	writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
const pkg = join(dirname(fileURLToPath(import.meta.url)), "..");

// Fakes mínimos: só o que a extensão usa. A extensão é importada por caminho dinâmico,
// então o contrato com o Pi real fica com o typecheck dela, não com este arquivo.
type Completion = { value: string; label: string };

type FakeContext = {
	cwd: string;
	hasUI: boolean;
	isIdle: () => boolean;
	ui: { notify: (message: string, level: string) => void };
};

type FakeCommand = {
	description?: string;
	getArgumentCompletions?: (prefix: string) => Completion[] | null;
	handler: (args: string, ctx: FakeContext) => Promise<void>;
};

// Só o campo de entrada que a extensão lê.
type ToolInput = { command: string };
type ToolCall = { type: "tool_call"; toolCallId: string; toolName: string; input: ToolInput };
type ToolCallResult = { block?: boolean; reason?: string } | undefined;

type Harness = {
	commands: Map<string, FakeCommand>;
	sent: string[];
	notes: string[];
	ctx: FakeContext;
	start: () => Promise<void>;
	toolCall: (toolName: string, input: ToolInput, cwd: string) => Promise<ToolCallResult>;
};

async function load(root: string, cwd: string): Promise<Harness> {
	const commands = new Map<string, FakeCommand>();
	const sent: string[] = [];
	const notes: string[] = [];
	const starts: Array<() => Promise<void>> = [];
	const toolCalls: Array<(e: ToolCall, c: FakeContext) => Promise<ToolCallResult>> = [];
	const ctx: FakeContext = {
		cwd,
		hasUI: true,
		isIdle: () => true,
		ui: { notify: (message, level) => void notes.push(`${level}: ${message}`) },
	};
	const api = {
		// `any`: o fake aceita o handler de qualquer evento; o contrato com o Pi real é do typecheck da extensão.
		on: (event: string, handler: (e: any, c: FakeContext) => Promise<any>) => {
			if (event === "session_start") starts.push(() => handler({ type: "session_start" }, ctx));
			if (event === "tool_call") toolCalls.push(handler);
		},
		registerCommand: (name: string, options: FakeCommand) => void commands.set(name, options),
		sendUserMessage: (text: string) => void sent.push(text),
	};
	const extension = await import(join(root, "extensions", "index.ts"));
	extension.default(api);
	return {
		commands,
		sent,
		notes,
		ctx,
		start: async () => {
			for (const run of starts) await run();
		},
		// O primeiro handler que bloqueia decide, como no Pi.
		toolCall: async (toolName, input, callCwd) => {
			for (const handler of toolCalls) {
				const result = await handler({ type: "tool_call", toolCallId: "t1", toolName, input }, { ...ctx, cwd: callCwd });
				if (result?.block) return result;
			}
			return undefined;
		},
	};
}

const scratch = mkdtempSync(join(tmpdir(), "gf-pi-smoke-"));
try {
	// 1. Catálogo real: todo diretório de skills/ vira comando, sem aviso.
	const real = await load(pkg, scratch);
	await real.start();
	const dirs = readdirSync(join(pkg, "skills"), { withFileTypes: true })
		.filter((entry) => entry.isDirectory())
		.map((entry) => entry.name)
		.sort();
	assert.deepEqual([...real.commands.keys()].sort(), dirs, "cada skill gerada vira comando");
	assert.deepEqual(real.notes, [], "catálogo real sem aviso de skill inválida");
	const ship = real.commands.get("ship");
	assert.deepEqual(ship?.getArgumentCompletions?.("r"), [{ value: "railway", label: "railway" }]);
	assert.equal(real.commands.get("babysit")?.getArgumentCompletions, undefined);
	for (const [name, command] of real.commands) {
		assert.match(command.description ?? "", /\S[.!?]?$/, `${name}: descrição não vazia`);
	}

	// 1b. Trava do diagrama: o `tool_call` do bash bloqueia `gh pr create` de 3 arquivos sem diagrama,
	// com o motivo do script real, e deixa passar o resto.
	const git = (cwd: string, ...args: string[]) => {
		const run = spawnSync("git", args, {
			cwd,
			encoding: "utf8",
			env: {
				...process.env,
				GIT_CONFIG_GLOBAL: "/dev/null",
				GIT_CONFIG_NOSYSTEM: "1",
				GIT_AUTHOR_NAME: "t",
				GIT_AUTHOR_EMAIL: "t@t",
				GIT_COMMITTER_NAME: "t",
				GIT_COMMITTER_EMAIL: "t@t",
			},
		});
		assert.equal(run.status, 0, `git ${args.join(" ")}: ${run.stderr}`);
	};
	const origin = join(scratch, "origin.git");
	const repo = join(scratch, "repo");
	git(scratch, "init", "-q", "--bare", "-b", "main", origin);
	git(scratch, "clone", "-q", origin, repo);
	writeFileSync(join(repo, "README"), "base\n");
	git(repo, "add", "README");
	git(repo, "commit", "-qm", "base");
	git(repo, "push", "-q", "origin", "main");
	git(repo, "switch", "-qc", "feat");
	for (const name of ["a", "b", "c"]) writeFileSync(join(repo, name), `${name}\n`);
	git(repo, "add", "a", "b", "c");
	git(repo, "commit", "-qm", "abc");
	const semDiagrama = "gh pr create --title t --body 'sem diagrama aqui'";
	const blocked = await real.toolCall("bash", { command: semDiagrama }, repo);
	assert.equal(blocked?.block, true, "gh pr create de 3 arquivos sem diagrama é bloqueado");
	assert.match(blocked?.reason ?? "", /^DIAGRAMA ausente: PR com 3 arquivos/, "o motivo é o do script");
	assert.equal(
		await real.toolCall("bash", { command: "gh pr create --title t --body 'diagrama: pulado: render-falhou'" }, repo),
		undefined,
		"com o motivo de pulo aceito, passa",
	);
	assert.equal(await real.toolCall("bash", { command: "bun test" }, repo), undefined, "outro comando passa");
	assert.equal(await real.toolCall("grep", { command: semDiagrama }, repo), undefined, "só o bash é julgado");

	// 2. Cópia com fixtures: bootstrap stub, pipeline filtra argv, falhas viram aviso.
	const fake = join(scratch, "pkg");
	mkdirSync(join(fake, "skills"), { recursive: true });
	cpSync(join(pkg, "extensions"), join(fake, "extensions"), { recursive: true });
	symlinkSync(join(pkg, "node_modules"), join(fake, "node_modules"));
	const skill = (dir: string, front: string, script?: [string, string]) => {
		mkdirSync(join(fake, "skills", dir, "scripts"), { recursive: true });
		writeFileSync(join(fake, "skills", dir, "SKILL.md"), `---\n${front}\n---\n\ncorpo de ${dir}\n`);
		if (script) {
			const path = join(fake, "skills", dir, "scripts", script[0]);
			writeFileSync(path, `#!/usr/bin/env bash\n${script[1]}\n`);
			chmodSync(path, 0o755);
		}
	};
	skill("pipeline", "name: pipeline\ndescription: Fila. Resto.\nmetadata:\n  bootstrap: issue-queue.sh", [
		"issue-queue.sh",
		'printf "ARG<%s>\\n" "$@"',
	]);
	skill("pr", "name: pr\ndescription: Abre PR.\nmetadata:\n  bootstrap: state.sh", ["state.sh", 'printf "ARG<%s>\\n" "$@"; echo parcial; exit 3']);
	skill("fuga", "name: fuga\ndescription: X.\nmetadata:\n  bootstrap: ../x.sh");
	skill("troca", "name: outra\ndescription: X.");
	skill("yaml", "name: [");
	skill("numero", "name: numero\ndescription: 42");
	skill("branco", "name: branco\ndescription: '   '");
	// Corpo com `$ARGUMENTS` literal: o argumento só entra no bloco Argumentos, cercado.
	mkdirSync(join(fake, "skills", "eco"), { recursive: true });
	writeFileSync(join(fake, "skills", "eco", "SKILL.md"), "---\nname: eco\ndescription: Eco.\n---\n\nantes $ARGUMENTS depois\n");

	const fx = await load(fake, scratch);
	await fx.start();
	assert.deepEqual([...fx.commands.keys()].sort(), ["eco", "pipeline", "pr"]);
	assert.equal(fx.notes.length, 1, "um aviso agregado no session_start");
	for (const bad of ["fuga:", "troca:", "yaml:", "numero:", "branco:"]) {
		assert.ok(fx.notes[0]?.includes(bad), `aviso cita ${bad}`);
	}
	assert.equal(fx.commands.get("pipeline")?.description, "Fila.");

	await fx.commands.get("pipeline")?.handler("3 #7 acme/x --rm -rf #0", fx.ctx);
	assert.deepEqual(fx.sent[0]?.match(/ARG<[^>]*>/g), ["ARG<#7>", "ARG<acme/x>"], "pipeline repassa só #N e owner/name");

	fx.notes.length = 0;
	await fx.commands.get("pr")?.handler("titulo qualquer", fx.ctx);
	const prompt = fx.sent[1] ?? "";
	assert.equal(prompt.match(/ARG<[^>]+>/g), null, "fora do pipeline o bootstrap não recebe argumentos");
	assert.ok(prompt.includes("(bootstrap falhou: exit 3; saída possivelmente parcial)"), "falha marcada no estado injetado");
	assert.ok(prompt.includes("parcial") && prompt.includes("corpo de pr"), "saída e corpo seguem no prompt");
	assert.ok(!prompt.includes("\nname: pr"), "frontmatter não vaza para o prompt");
	assert.equal(fx.notes.length, 1, "falha do bootstrap vira aviso");

	await fx.commands.get("eco")?.handler("a $' b", fx.ctx);
	const eco = fx.sent[2] ?? "";
	assert.ok(eco.includes("antes $ARGUMENTS depois"), "corpo segue literal, sem substituição");
	assert.ok(eco.includes("```\na $' b\n```"), "argumento chega cercado no bloco Argumentos");

	// A cópia não tem `scripts/pr-diagram-gate.sh`: trava quebrada não bloqueia nem lança.
	assert.equal(await fx.toolCall("bash", { command: semDiagrama }, repo), undefined, "sem o script, a trava falha aberta");

	console.log(
		"ok extension.smoke: catálogo real, trava do diagrama, completions, filtro do pipeline, falhas avisadas, corpo literal",
	);
} finally {
	rmSync(scratch, { recursive: true, force: true });
}
