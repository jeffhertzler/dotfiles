import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, mkdtempSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const sourceRoot = fileURLToPath(new URL("..", import.meta.url));
const piJob = join(sourceRoot, "dot_local", "bin", "executable_pi-job");
const shellRouter = join(sourceRoot, "dot_config", "shell", "pi.sh");
const jqPath = spawnSync("bash", ["-c", "command -v jq"], { encoding: "utf8" }).stdout.trim();

function executable(path: string, body: string) {
  writeFileSync(path, `#!/usr/bin/env bash\nset -euo pipefail\n${body}`, { mode: 0o755 });
  chmodSync(path, 0o755);
}

function createHarness(t: test.TestContext, continueOnError: boolean, delayedAgentReady = false) {
  const root = mkdtempSync(join(tmpdir(), "pi-job-test-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const home = join(root, "home");
  const bin = join(root, "bin");
  const jobs = join(root, "jobs");
  const job = join(jobs, "staged");
  const state = join(root, "state");
  const cwd = join(root, "cwd");
  const log = join(root, "herdr.log");
  mkdirSync(home, { recursive: true });
  mkdirSync(bin, { recursive: true });
  assert.ok(jqPath, "pi-job tests require jq");
  symlinkSync(jqPath, join(bin, "jq"));
  mkdirSync(job, { recursive: true });
  mkdirSync(cwd, { recursive: true });
  const config = join(root, "config");
  mkdirSync(join(config, "shell"), { recursive: true });
  writeFileSync(join(config, "shell", "pi.sh"), readFileSync(shellRouter));
  executable(join(bin, "pi-bolt"), "exit 0\n");

  executable(
    join(bin, "systemd-analyze"),
    `exit 0\n`,
  );
  executable(
    join(bin, "herdr"),
    `
printf '%q ' "$@" >> "$PI_JOB_TEST_LOG"
printf '\\n' >> "$PI_JOB_TEST_LOG"
args=("$@")
if [[ \${args[0]:-} == --session ]]; then args=("\${args[@]:2}"); fi
case "\${args[0]:-} \${args[1]:-}" in
  "status server") printf '%s\\n' '{"running":true}' ;;
  "workspace list")
    if [[ \${PI_JOB_TEST_EXISTING_WORKSPACE:-0} == 1 ]]; then
      printf '%s\\n' '{"result":{"workspaces":[{"workspace_id":"w1","label":"Scheduled"}]}}'
    else
      printf '%s\\n' '{"result":{"workspaces":[]}}'
    fi
    ;;
  "tab create") printf '%s\\n' '{"result":{"root_pane":{"pane_id":"w1:p1"}}}' ;;
  "workspace create") printf '%s\\n' '{"result":{"workspace":{"workspace_id":"w1"},"tab":{"tab_id":"w1:t1"},"root_pane":{"pane_id":"w1:p1"}}}' ;;
  "tab rename") printf '%s\\n' '{"result":{"type":"ok"}}' ;;
  "agent start")
    if [[ \${PI_JOB_TEST_DELAYED_READY:-0} == 1 ]]; then
      printf '%s\\n' '{"result":{"agent":{"agent_status":"idle","interactive_ready":true,"revision":0,"state_change_seq":8}}}'
    else
      printf '%s\\n' '{"result":{"agent":{"agent_status":"idle","interactive_ready":true,"revision":1,"state_change_seq":8,"agent_session":{"value":"session.jsonl"}}}}'
    fi
    ;;
  "agent get")
    : > "$PI_JOB_TEST_READY_FILE"
    printf '%s\\n' '{"result":{"agent":{"agent_status":"idle","interactive_ready":true,"revision":1,"state_change_seq":8,"agent_session":{"value":"session.jsonl"}}}}'
    ;;
  "agent prompt")
    if [[ \${PI_JOB_TEST_DELAYED_READY:-0} == 1 && ! -e $PI_JOB_TEST_READY_FILE ]]; then
      printf '%s\\n' '{"error":{"code":"agent_prompt_stalled","message":"agent prompt produced no observed state change within 5000 ms"}}' >&2
      exit 1
    fi
    printf '%s\\n' '{"result":{"agent":{"agent_status":"idle"}}}'
    ;;
  *) printf 'unexpected fake herdr invocation: %s\\n' "\${args[*]}" >&2; exit 2 ;;
esac
`,
  );
  const external = join(bin, "external-step");
  executable(
    external,
    `
printf 'external stdout; HERDR_ENV=%s; PI_HERDR_HARNESS=%s; PWD=%s\\n' "\${HERDR_ENV-unset}" "\${PI_HERDR_HARNESS-unset}" "$PWD"
printf 'external stderr\\n' >&2
exit 23
`,
  );

  writeFileSync(join(job, "prompt.md"), "Run phase one.");
  writeFileSync(join(job, "prompt.after.md"), "Run phase two and report.");
  writeFileSync(
    join(job, "job.json"),
    JSON.stringify({
      calendar: "daily",
      cwd,
      topology: "tab",
      workspaceLabel: "Scheduled",
      tabLabel: "staged",
      herdrSession: "default",
      timeoutMs: 60_000,
      steps: [
        { type: "prompt", promptFile: "prompt.md" },
        {
          type: "exec",
          argv: [external],
          timeoutMs: 10_000,
          continueOnError,
        },
        { type: "prompt", promptFile: "prompt.after.md" },
      ],
    }),
  );

  const env = {
    ...process.env,
    HOME: home,
    HERDR_ENV: "1",
    HERDR_PANE_ID: "caller-pane",
    PATH: `${bin}:/usr/bin:/bin`,
    PI_HERDR_HARNESS: "pi",
    PI_JOB_CONFIG_DIR: jobs,
    PI_JOB_STATE_DIR: state,
    PI_JOB_TEST_LOG: log,
    PI_JOB_TEST_READY_FILE: join(root, "agent-ready"),
    PI_JOB_TEST_DELAYED_READY: delayedAgentReady ? "1" : "0",
    XDG_CONFIG_HOME: config,
  };
  return { env, log, bin, config };
}

function promptCalls(log: string) {
  return readFileSync(log, "utf8")
    .split("\n")
    .filter((line) => line.includes("agent prompt"));
}

test("runs prompt and external-command steps in one retained agent", (t) => {
  const harness = createHarness(t, true);
  const result = spawnSync("bash", [piJob, "run", "staged"], {
    encoding: "utf8",
    env: harness.env,
  });

  assert.equal(result.status, 0, result.stderr || result.stdout);
  const calls = promptCalls(harness.log);
  assert.equal(calls.length, 2);
  assert.match(calls[0], /Run\\ phase\\ one/);
  assert.match(calls[1], /Run phase two and report/);
  assert.match(calls[1], /External command step 2/);
  assert.match(calls[1], /exit status: 23/);
  assert.match(calls[1], /external stdout/);
  assert.match(calls[1], /HERDR_ENV=unset/);
  assert.match(calls[1], /PI_HERDR_HARNESS=unset/);
  assert.match(calls[1], new RegExp(`PWD=\\${join(harness.env.PI_JOB_CONFIG_DIR!, "..", "cwd")}`));
  assert.match(calls[1], /external stderr/);
  assert.match(readFileSync(harness.log, "utf8"), /agent get/);
});

test("stops after a failed external command unless configured to continue", (t) => {
  const harness = createHarness(t, false);
  const result = spawnSync("bash", [piJob, "run", "staged"], {
    encoding: "utf8",
    env: harness.env,
  });

  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /external command step 2 failed with exit status 23/);
  assert.equal(promptCalls(harness.log).length, 1);
});

test("waits for a newly started Pi agent to finish initializing before prompting", (t) => {
  const harness = createHarness(t, true, true);
  const result = spawnSync("bash", [piJob, "run", "staged"], {
    encoding: "utf8",
    env: harness.env,
  });

  assert.equal(result.status, 0, result.stderr || result.stdout);
  const calls = readFileSync(harness.log, "utf8").split("\n");
  const ready = calls.findIndex((line) => line.includes("agent get"));
  const prompted = calls.findIndex((line) => line.includes("agent prompt"));
  assert.ok(ready >= 0, "expected the runner to inspect agent readiness");
  assert.ok(ready < prompted, "expected readiness inspection before the first prompt");
});

test("new scheduled workspaces opt into Bolt while retaining managed Herdr startup", (t) => {
  const harness = createHarness(t, true);
  const result = spawnSync("bash", [piJob, "run", "staged"], { encoding: "utf8", env: harness.env });
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const log = readFileSync(harness.log, "utf8");
  assert.match(log, /workspace create .*--env PI_SCHEDULED_JOB=1 --env PI_HERDR_HARNESS=pi-bolt --no-focus/);
  assert.match(log, /agent start .*--kind pi --pane/);
});

test("tabs in an existing Scheduled workspace also opt into Bolt", (t) => {
  const harness = createHarness(t, true);
  const result = spawnSync("bash", [piJob, "run", "staged"], {
    encoding: "utf8",
    env: { ...harness.env, PI_JOB_TEST_EXISTING_WORKSPACE: "1" },
  });
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const log = readFileSync(harness.log, "utf8");
  assert.match(log, /tab create .*--env PI_SCHEDULED_JOB=1 --env PI_HERDR_HARNESS=pi-bolt --no-focus/);
  assert.equal(log.includes("workspace create"), false);
});

test("missing Bolt fails before creating a Herdr destination", (t) => {
  const harness = createHarness(t, true);
  rmSync(join(harness.bin, "pi-bolt"));
  const result = spawnSync("bash", [piJob, "run", "staged"], { encoding: "utf8", env: harness.env });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /required command is unavailable: pi-bolt/);
  assert.equal(readFileSyncSafe(harness.log), "");
});

test("missing managed shell routing fails instead of scheduling stock Pi", (t) => {
  const harness = createHarness(t, true);
  rmSync(join(harness.config, "shell", "pi.sh"));
  const result = spawnSync("bash", [piJob, "run", "staged"], { encoding: "utf8", env: harness.env });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Pi-Bolt jobs require the managed shell router/);
  assert.equal(readFileSyncSafe(harness.log), "");
});

function readFileSyncSafe(path: string): string {
  try { return readFileSync(path, "utf8"); } catch (error: any) {
    if (error.code === "ENOENT") return "";
    throw error;
  }
}
