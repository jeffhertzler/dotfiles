import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import test, { type TestContext } from "node:test";
import { installHerdrSubagent, type HerdrClient } from "../dot_pi/agent/extensions/herdr-subagent/index.ts";
import { detectHarness, requireHarness } from "../dot_pi/agent/extensions/herdr-subagent/harness.ts";

function fixture(t: TestContext) {
  const root = mkdtempSync(join(tmpdir(), "herdr-harness-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const bolt = join(root, "compiled-pi");
  const stock = join(root, "node");
  const bun = join(root, "bun");
  const routingFile = join(root, "pi.sh");
  for (const [file, version] of [[bolt, "1.7.0 (Pi-Bolt 1.4.0, linux-x64-jit, JIT on)"], [stock, "v26.14.0"], [bun, "1.3.0"]]) {
    writeFileSync(file, `#!/bin/sh\nprintf '%s\\n' '${version}'\n`, { mode: 0o700 });
  }
  writeFileSync(routingFile, "# managed shell routing fixture\n");
  symlinkSync(bolt, join(root, "pi-bolt"));
  symlinkSync(bolt, join(root, "host-link"));
  return { root, bolt, stock, bun, routingFile, artifactRoot: join(root, "tasks") };
}

function context() {
  return {
    cwd: "/repo",
    model: { provider: "provider", id: "model" },
    thinkingLevel: "high",
    modelRegistry: { find: () => ({ provider: "provider", id: "model" }) },
    isIdle: () => true,
    sessionManager: {
      getSessionId: () => "parent",
      getLeafId: () => "entry",
      getBranch: () => [{ id: "entry" }],
      getEntries: () => [],
    },
    ui: { setWidget() {} },
  };
}

// Exercise the production Herdr client: only its external CLI transport is fake.
// Tab env is remembered by pane, just as the destination interactive shell does.
function transport() {
  const calls: string[][] = [];
  const tabs = new Map<string, { pane: string; env: Record<string, string> }>();
  const launches: Array<{ args: string[]; env: Record<string, string> }> = [];
  let running = true;
  let nextTab = 0;
  const ok = (result: unknown = {}) => ({ code: 0, stderr: "", stdout: JSON.stringify({ result }) });
  const missing = (code: string) => ({ code: 1, stderr: JSON.stringify({ error: { code } }), stdout: "" });
  return {
    calls, tabs, launches,
    interrupt() { running = false; },
    async exec(command: string, args: string[]) {
      assert.equal(command, "herdr", "no alternate launcher or shell execution");
      calls.push(args);
      const [resource, action] = args;
      if (resource === "tab" && action === "create") {
        const tab = `w1:t${++nextTab}`;
        const pane = `w1:p${nextTab}`;
        const env: Record<string, string> = {};
        for (let i = 0; i < args.length; i++) {
          if (args[i] !== "--env") continue;
          const assignment = args[++i];
          const equals = assignment.indexOf("=");
          env[assignment.slice(0, equals)] = assignment.slice(equals + 1);
        }
        tabs.set(tab, { pane, env });
        return ok({ tab: { tab_id: tab }, root_pane: { pane_id: pane } });
      }
      if (resource === "tab" && action === "get") return tabs.has(args[2]) ? ok() : missing("tab_not_found");
      if (resource === "tab" && action === "close") { tabs.delete(args[2]); return ok(); }
      if (resource === "agent" && action === "get") return running ? ok() : missing("agent_not_found");
      if (resource === "agent" && action === "start") {
        const pane = args[args.indexOf("--pane") + 1];
        const tab = [...tabs.values()].find((tab) => tab.pane === pane);
        assert.ok(tab);
        launches.push({ args, env: tab.env });
        running = true;
      }
      return ok();
    },
  };
}

function install(t: TestContext, files: ReturnType<typeof fixture>, cli: ReturnType<typeof transport>, execPath: string, marker = "pi-bolt", routingFile: string | null = files.routingFile, herdr?: HerdrClient, extraEnv: Record<string, string> = {}) {
  const tools = new Map<string, any>();
  const handlers = new Map<string, any>();
  const messages: any[] = [];
  const pi = {
    events: { emit() {} },
    registerTool(tool: any) { tools.set(tool.name, tool); },
    registerCommand() {},
    on(event: string, handler: any) { handlers.set(event, handler); },
    getActiveTools: () => ["read", "bash", "subagent"],
    getAllTools: () => ["read", "bash", "subagent"].map((name) => ({ name })),
    sendMessage(message: unknown) { messages.push(message); },
    exec: cli.exec,
  };
  installHerdrSubagent(pi, {
    artifactRoot: files.artifactRoot, ...(routingFile === null ? {} : { routingFile }), herdr,
    host: { execPath },
    env: { PATH: files.root, HERDR_ENV: "1", HERDR_WORKSPACE_ID: "w1", PI_HERDR_HARNESS: marker, ...extraEnv },
    pollIntervalMs: 5, livenessIntervalMs: 5,
  });
  const ctx = context();
  const shutdown = () => handlers.get("session_shutdown")?.({}, ctx);
  t.after(shutdown);
  return { tools, handlers, messages, shutdown, ctx };
}

async function launch(agent: ReturnType<typeof install>) {
  return agent.tools.get("subagent").execute("launch", { name: "Child", task: "Do the Task." }, undefined, undefined, agent.ctx);
}

async function interrupted(agent: ReturnType<typeof install>) {
  const deadline = Date.now() + 1000;
  while (!agent.messages.some((message) => message.customType === "subagent_interrupted")) {
    if (Date.now() > deadline) throw new Error("Task did not become interrupted");
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
}

function manifest(files: ReturnType<typeof fixture>, id: string) {
  return JSON.parse(readFileSync(join(files.artifactRoot, id, "task.json"), "utf8"));
}

test("host detection uses the actual runtime's product metadata, never Bun or argv alone", (t) => {
  const files = fixture(t);
  assert.equal(detectHarness({ execPath: files.stock }), "pi");
  assert.equal(detectHarness({ execPath: files.bun }), "pi");
  assert.equal(detectHarness({ execPath: join(files.root, "host-link") }), "pi-bolt");
});

test("PATH resolution skips non-executable names before the installed Bolt binary", (t) => {
  const files = fixture(t);
  const shadow = join(files.root, "shadow");
  mkdirSync(shadow);
  writeFileSync(join(shadow, "pi-bolt"), "not executable", { mode: 0o600 });
  const path = `${shadow}${delimiter}${files.root}`;
  assert.equal(detectHarness({ execPath: files.bolt }), "pi-bolt");
  requireHarness("pi-bolt", path);
});

for (const scenario of [
  { name: "stock", host: "stock", marker: "pi", expected: "pi" },
  { name: "stock overriding inherited Bolt marker", host: "stock", marker: "pi-bolt", expected: "pi" },
  { name: "generic Bun overriding inherited Bolt marker", host: "bun", marker: "pi-bolt", expected: "pi" },
  { name: "stock ignoring invalid inherited marker", host: "stock", marker: "invalid", expected: "pi" },
  { name: "Bolt overriding inherited stock marker", host: "bolt", marker: "pi", expected: "pi-bolt" },
  { name: "Bolt with spoofed --herdr-pi argv", host: "bolt", marker: "pi-bolt", expected: "pi-bolt" },
] as const) {
  test(`the real client routes ${scenario.name} through managed Herdr`, async (t) => {
    const files = fixture(t);
    const cli = transport();
    // Compatibility mode hides the product in argv; actual execPath must win.
    const argv = process.argv;
    process.argv = [files.stock, "/embedded/pi.ts", "--herdr-pi"];
    t.after(() => { process.argv = argv; });
    const agent = install(t, files, cli, files[scenario.host], scenario.marker);
    const result = await launch(agent);
    assert.equal(cli.launches.length, 1);
    const { args, env } = cli.launches[0];
    assert.equal(env.PI_HERDR_HARNESS, scenario.expected);
    assert.equal(env.PI_HERDR_SUBAGENT, "1");
    assert.equal(env.PI_HERDR_SUBAGENT_DEPTH, "1");
    assert.match(env.PI_HERDR_SUBAGENT_TOKEN, /^[a-f0-9]{32}$/);
    assert.equal(manifest(files, result.details.id).harness, scenario.expected);
    assert.equal(args[args.indexOf("--kind") + 1], "pi");
    assert.equal(args[args.indexOf("--session-id") + 1], result.details.id);
    assert.equal(args[args.indexOf("--model") + 1], "provider/model");
    assert.equal(args[args.indexOf("--thinking") + 1], "high");
    assert.equal(args[args.indexOf("--tools") + 1], "read,bash,finish_task,request_attention");
    assert.match(args[args.indexOf("--append-system-prompt") + 1], /durable Task/);
    assert.equal(args.includes("--herdr-pi"), false, "only the shell wrapper adds compatibility flags");
    assert.deepEqual(cli.calls.map((args) => args.slice(0, 2)), [["tab", "create"], ["agent", "start"], ["agent", "prompt"]]);
    const create = cli.calls[0];
    assert.equal(create[create.indexOf("--cwd") + 1], "/repo");
    assert.match(cli.calls[2][3], /^\[\[pi-subagent-parent:[a-f0-9]{32}\]\]\nDo the Task\.$/);
  });
}

test("a detected Bolt parent fails before creating resources when Bolt becomes unavailable", async (t) => {
  const files = fixture(t);
  const cli = transport();
  const agent = install(t, files, cli, files.bolt);
  rmSync(join(files.root, "pi-bolt"));
  await assert.rejects(launch(agent), /available executable pi-bolt.*refusing to fall back/);
  assert.deepEqual(cli.calls, []);
  assert.equal(existsSync(files.artifactRoot), false);
});

test("a non-executable Bolt install fails closed rather than falling back", async (t) => {
  const files = fixture(t);
  chmodSync(files.bolt, 0o600);
  const cli = transport();
  const agent = install(t, files, cli, files.bolt);
  await assert.rejects(launch(agent), /Cannot identify the parent Pi harness/);
  assert.deepEqual(cli.calls, []);
  assert.throws(() => requireHarness("pi-bolt", files.root), /available executable pi-bolt/);
});

test("a Bolt host started by absolute path still fails closed when PATH lacks Bolt at initialization", async (t) => {
  const files = fixture(t);
  rmSync(join(files.root, "pi-bolt"));
  assert.equal(detectHarness({ execPath: files.bolt }), "pi-bolt");
  const cli = transport();
  const agent = install(t, files, cli, files.bolt);
  await assert.rejects(launch(agent), /available executable pi-bolt.*refusing to fall back/);
  assert.deepEqual(cli.calls, []);
  assert.equal(existsSync(files.artifactRoot), false);
});

test("a running older Bolt remains Bolt when PATH selects a different installation", async (t) => {
  const files = fixture(t);
  const other = join(files.root, "new-bolt");
  writeFileSync(other, "#!/bin/sh\nprintf '%s\\n' '1.8.0 (Pi-Bolt 1.5.0, linux-x64-jit)'\n", { mode: 0o700 });
  rmSync(join(files.root, "pi-bolt"));
  symlinkSync(other, join(files.root, "pi-bolt"));
  const cli = transport();
  const agent = install(t, files, cli, files.bolt);
  const result = await launch(agent);
  assert.equal(cli.launches[0].env.PI_HERDR_HARNESS, "pi-bolt");
  assert.equal(manifest(files, result.details.id).harness, "pi-bolt");
});

test("unknown runtime identity blocks new children without guessing stock Pi", async (t) => {
  const files = fixture(t);
  const unknown = join(files.root, "unknown-runtime");
  writeFileSync(unknown, "#!/bin/sh\nprintf '%s\\n' 'unrecognized product'\n", { mode: 0o700 });
  const cli = transport();
  const agent = install(t, files, cli, unknown);
  assert.ok(agent.tools.has("subagent_wait"), "saved Result retrieval must remain available");
  await assert.rejects(launch(agent), /Unrecognized parent runtime version/);
  assert.deepEqual(cli.calls, []);
  assert.equal(existsSync(files.artifactRoot), false);
});

test("the real Bolt client requires the managed routing file before creating resources", async (t) => {
  const files = fixture(t);
  const cli = transport();
  const agent = install(t, files, cli, files.bolt, "pi", join(files.root, "missing-pi.sh"));
  await assert.rejects(launch(agent), /requires managed shell routing.*deploy shell routing before the extension/);
  assert.deepEqual(cli.calls, []);
  assert.equal(existsSync(files.artifactRoot), false);
  const stock = install(t, files, cli, files.stock, "pi-bolt", join(files.root, "missing-pi.sh"));
  await launch(stock);
  assert.equal(cli.launches[0].env.PI_HERDR_HARNESS, "pi");
});

test("the production routing preflight honors XDG_CONFIG_HOME", async (t) => {
  const files = fixture(t);
  const cli = transport();
  const configHome = join(files.root, "custom-config");
  mkdirSync(join(configHome, "shell"), { recursive: true });
  writeFileSync(join(configHome, "shell", "pi.sh"), "# routing fixture\n");
  const agent = install(t, files, cli, files.bolt, "pi", null, undefined, {
    HOME: join(files.root, "unused-home"), XDG_CONFIG_HOME: configHome,
  });
  await launch(agent);
  assert.equal(cli.launches[0].env.PI_HERDR_HARNESS, "pi-bolt");
});

test("injected clients can launch Bolt without a real managed home routing file", async (t) => {
  const files = fixture(t);
  const requests: any[] = [];
  const herdr: HerdrClient = {
    async createTab(request) { requests.push(request); return { tabId: "w1:t1", paneId: "w1:p1" }; },
    async startAgent() {},
    async promptAgent() {},
    async getAgentPresence() { return "present"; },
    async getTabPresence() { return "present"; },
    async stopAgent() {},
    async focusTab() {},
    async closeTab() {},
  };
  const agent = install(t, files, transport(), files.bolt, "pi", join(files.root, "missing-pi.sh"), herdr);
  await launch(agent);
  assert.equal(requests[0].env.PI_HERDR_HARNESS, "pi-bolt");
});

for (const selected of ["pi", "pi-bolt"] as const) {
  for (const missingTab of [false, true]) {
    test(`recovery preserves ${selected} under the opposite host (${missingTab ? "reopened" : "existing"} tab)`, async (t) => {
      const files = fixture(t);
      const cli = transport();
      const first = install(t, files, cli, selected === "pi" ? files.stock : files.bolt);
      const result = await launch(first);
      const original = manifest(files, result.details.id);
      first.shutdown();
      cli.interrupt();
      if (missingTab) cli.tabs.clear();
      const resumed = install(t, files, cli, selected === "pi" ? files.bolt : files.stock);
      await resumed.handlers.get("session_start")({ reason: "startup" }, resumed.ctx);
      await interrupted(resumed);
      await resumed.tools.get("subagent_send").execute("resume", { id: result.details.id, message: "Continue." });
      assert.equal(cli.launches.length, 2);
      assert.equal(cli.launches[1].env.PI_HERDR_HARNESS, selected);
      assert.deepEqual(cli.launches[1].args.slice(cli.launches[1].args.indexOf("--") + 1), cli.launches[0].args.slice(cli.launches[0].args.indexOf("--") + 1));
      const saved = manifest(files, result.details.id);
      assert.equal(saved.harness, selected);
      assert.equal(saved.token, original.token);
      assert.equal(saved.status, "working");
      assert.equal(cli.calls.filter((args) => args[0] === "tab" && args[1] === "create").length, missingTab ? 2 : 1);
    });
  }
}

test("legacy Tasks resume in a stock-routed new tab without closing the old terminal", async (t) => {
  const files = fixture(t);
  const cli = transport();
  const first = install(t, files, cli, files.stock);
  const result = await launch(first);
  first.shutdown();
  const saved = manifest(files, result.details.id);
  delete saved.harness;
  writeFileSync(join(files.artifactRoot, result.details.id, "task.json"), JSON.stringify(saved));
  cli.interrupt();
  // Legacy tab may have inherited a Bolt marker or now contain user work.
  cli.tabs.get(result.details.tabId)!.env.PI_HERDR_HARNESS = "pi-bolt";
  const resumed = install(t, files, cli, files.bolt);
  await resumed.handlers.get("session_start")({}, resumed.ctx);
  await interrupted(resumed);
  await resumed.tools.get("subagent_send").execute("resume", { id: result.details.id, message: "Continue." });
  assert.equal(cli.launches[1].env.PI_HERDR_HARNESS, "pi");
  assert.equal(manifest(files, result.details.id).harness, "pi");
  assert.equal(cli.calls.some((args) => args[0] === "tab" && args[1] === "close"), false);
  assert.ok(cli.tabs.has(result.details.tabId), "the existing terminal must stay intact");
});

test("recovery fails closed if a persisted Bolt Task no longer has Bolt available", async (t) => {
  const files = fixture(t);
  const cli = transport();
  const first = install(t, files, cli, files.bolt);
  const result = await launch(first);
  first.shutdown();
  cli.interrupt();
  cli.tabs.clear();
  rmSync(join(files.root, "pi-bolt"));
  const resumed = install(t, files, cli, files.stock);
  await resumed.handlers.get("session_start")({}, resumed.ctx);
  await interrupted(resumed);
  const calls = cli.calls.length;
  await assert.rejects(resumed.tools.get("subagent_send").execute("resume", { id: result.details.id, message: "Continue." }), /refusing to fall back to stock Pi/);
  assert.equal(cli.launches.length, 1);
  assert.deepEqual(cli.calls.slice(calls).map((args) => args.slice(0, 2)), [["agent", "get"]]);
  assert.equal(manifest(files, result.details.id).harness, "pi-bolt");
  assert.equal(manifest(files, result.details.id).status, "interrupted");
});
