import assert from "node:assert/strict";
import childProcess, { spawnSync } from "node:child_process";
import { EventEmitter } from "node:events";
import { syncBuiltinESMExports } from "node:module";
import { PassThrough } from "node:stream";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

import atuinPiExtension from "../dot_pi/agent/extensions/atuin.ts";

type Handler = (event: any, ctx: any) => unknown;

const managedExtension = new URL("../dot_pi/agent/extensions/atuin.ts", import.meta.url);

function createHarness() {
	const calls: Array<{ command: string; args: string[]; options: unknown }> = [];
	const handlers = new Map<string, Handler[]>();
	const pi = {
		async exec(command: string, args: string[], options: unknown) {
			calls.push({ command, args, options });
			return args[1] === "start"
				? { code: 0, stdout: "history-id\n", stderr: "", killed: false }
				: { code: 0, stdout: "", stderr: "", killed: false };
		},
		on(event: string, handler: Handler) {
			handlers.set(event, [...(handlers.get(event) ?? []), handler]);
		},
	};

	atuinPiExtension(pi as any);
	return { calls, handlers };
}

test("managed extension matches Atuin with a portable executable path", (t) => {
	if (process.platform === "win32") {
		t.skip("Native Atuin can write to the real Windows profile. Run this check in WSL.");
		return;
	}
	const home = mkdtempSync(join(tmpdir(), "atuin-pi-extension-test-"));
	t.after(() => rmSync(home, { recursive: true, force: true }));

	const mise = spawnSync("mise", ["which", "atuin"], { encoding: "utf8" });
	const atuin = mise.status === 0 ? mise.stdout.trim() : "atuin";
	const result = spawnSync(atuin, ["setup", "--only", "--agent-history", "--agents", "pi"], {
		encoding: "utf8",
		env: { ...process.env, HOME: home, USERPROFILE: home },
	});
	assert.equal(result.status, 0, result.stderr || result.stdout);

	// Upstream embeds the installer machine's absolute path. Chezmoi's shared
	// snapshot intentionally resolves the mise-managed executable through PATH.
	const generated = readFileSync(join(home, ".pi", "agent", "extensions", "atuin.ts"), "utf8")
		.replace(/\/\/ Replaced with atuin's absolute path[^\n]*\n\/\/ the shell's PATH\.\nconst ATUIN = "[^"\n]+";\n/, "")
		.replace(/\bATUIN, /g, '"atuin", ')
		.replace(/\bATUIN,\n/g, '"atuin",\n');
	assert.equal(
		readFileSync(managedExtension, "utf8"),
		generated,
		"Atuin's bundled pi extension changed; regenerate the managed snapshot and review the diff",
	);
});

test("records a pi bash command with its cwd and exit code", async () => {
	const { calls, handlers } = createHarness();
	const context = { cwd: "/repo/worktree" };

	await handlers.get("tool_call")?.[0]?.(
		{
			toolName: "bash",
			toolCallId: "call-1",
			input: { command: "npm test" },
		},
		context,
	);
	await handlers.get("tool_execution_end")?.[0]?.(
		{
			toolCallId: "call-1",
			isError: true,
			result: { content: [{ type: "text", text: "Command exited with code 7" }] },
		},
		context,
	);

	assert.deepEqual(calls, [
		{
			command: "atuin",
			args: ["history", "start", "--author", "pi", "--author-kind", "agent", "--", "npm test"],
			options: { cwd: "/repo/worktree", timeout: 10_000 },
		},
		{
			command: "atuin",
			args: ["history", "end", "history-id", "--exit", "7"],
			options: { cwd: "/repo/worktree", timeout: 10_000 },
		},
	]);
});

test("ignores non-bash tools", async () => {
	const { calls, handlers } = createHarness();

	await handlers.get("tool_call")?.[0]?.(
		{
			toolName: "read",
			toolCallId: "call-2",
			input: { path: "README.md" },
		},
		{ cwd: "/repo" },
	);

	assert.deepEqual(calls, []);
});

test("records structured and bracketed failure statuses from the bundled hook", async () => {
	for (const [result, expected] of [
		[{ details: { exitCode: 9 } }, "9"],
		[{ details: { timedOut: true, exitCode: 1 } }, "124"],
		[{ content: [{ type: "text", text: "[Command cancelled] by user" }] }, "130"],
		[{ content: [{ type: "text", text: "[Command aborted]" }] }, "130"],
		[{ content: [{ type: "text", text: "[Command timed out]" }] }, "124"],
		[{ content: [{ type: "text", text: "Command timed out after 5 seconds" }] }, "124"],
	] as const) {
		const { calls, handlers } = createHarness();
		const context = { cwd: "/repo" };
		await handlers.get("tool_call")?.[0]?.(
			{ toolName: "bash", toolCallId: "failure", input: { command: "test" } }, context,
		);
		await handlers.get("tool_execution_end")?.[0]?.(
			{ toolCallId: "failure", isError: true, result }, context,
		);
		assert.deepEqual(calls[1].args, ["history", "end", "history-id", "--exit", expected]);
	}
});

test("reports session identity before startup completes without changing sharing settings", async (t) => {
	const child = Object.assign(new EventEmitter(), { stdin: new PassThrough(), kill: () => true });
	const spawn = t.mock.method(childProcess, "spawn", () => child);
	syncBuiltinESMExports();
	t.after(() => { spawn.mock.restore(); syncBuiltinESMExports(); });
	const { handlers, calls } = createHarness();
	const handler = handlers.get("session_start")?.[0];
	assert.ok(handler, "Atuin session-start hook is registered");

	let settled = false;
	const pending = Promise.resolve(handler({}, {
		cwd: "/repo/path with spaces",
		sessionManager: { getSessionId: () => "session-id" },
	})).then(() => { settled = true; });
	await Promise.resolve();
	assert.equal(settled, false, "waits for Atuin to hear the session event");
	assert.deepEqual(spawn.mock.calls[0].arguments, [
		"atuin", ["hook", "pi"],
		{ cwd: "/repo/path with spaces", stdio: ["pipe", "ignore", "ignore"] },
	]);
	assert.deepEqual(JSON.parse(child.stdin.read().toString()), {
		hook_event_name: "SessionStart", session_id: "session-id", cwd: "/repo/path with spaces",
	});
	assert.deepEqual(calls, [], "does not run setup or share commands");
	child.emit("close", 0);
	await pending;
});

test("an unavailable Atuin never blocks session startup", async (t) => {
	const child = Object.assign(new EventEmitter(), { stdin: new PassThrough(), kill: () => true });
	const spawn = t.mock.method(childProcess, "spawn", () => child);
	syncBuiltinESMExports();
	t.after(() => { spawn.mock.restore(); syncBuiltinESMExports(); });
	const { handlers } = createHarness();
	const handler = handlers.get("session_start")?.[0];
	assert.ok(handler);
	const pending = handler({}, { cwd: "/repo", sessionManager: { getSessionId: () => "id" } });
	child.emit("error", new Error("ENOENT"));
	await pending;
});
