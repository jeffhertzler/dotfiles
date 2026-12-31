import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const routing = fileURLToPath(new URL("../dot_config/shell/pi.sh", import.meta.url));

for (const shell of ["bash", "zsh"]) {
  function run(t: test.TestContext, entry: string, args: string[], harness?: string, exitCode = "0") {
    const root = mkdtempSync(join(tmpdir(), "shell-pi-test-"));
    t.after(() => rmSync(root, { recursive: true, force: true }));
    const bin = join(root, "bin");
    const log = join(root, "argv");
    mkdirSync(bin);
    for (const name of ["pi", "pi-bolt"]) {
      writeFileSync(join(bin, name), `#!/usr/bin/env bash\nprintf '%s\\0' '${name}' "$@" > "$PI_SHELL_TEST_LOG"\nexit "$PI_SHELL_TEST_EXIT"\n`, { mode: 0o755 });
    }
    const env: NodeJS.ProcessEnv = { ...process.env, HOME: root, ZDOTDIR: root, PATH: `${bin}:${process.env.PATH}`, PI_SHELL_TEST_LOG: log, PI_SHELL_TEST_EXIT: exitCode };
    delete env.BASH_ENV;
    delete env.PI_HERDR_HARNESS;
    if (harness !== undefined) env.PI_HERDR_HARNESS = harness;
    const result = spawnSync(shell, ["-f", "-c", `source "$1"; source "$1"; shift; ${entry} "$@"`, "shell-pi-test", routing, ...args], { env, encoding: "utf8" });
    const invoked = result.status === 0 || exitCode !== "0" ? readFileSync(log, "utf8").split("\0").slice(0, -1) : [];
    return { ...result, invoked };
  }

  test(`${shell}: pb starts Bolt with Herdr compatibility and preserves exact arguments`, (t) => {
    const args = ["--model", "cursor/gemini-4-neon", "--", "spaces; $(not-a-command)", "", "--herdr-pi"];
    const result = run(t, "pb", args);
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(result.invoked, ["pi-bolt", "--herdr-pi", ...args]);
  });

  test(`${shell}: pi-bolt adds the session flag just like pb unless already supplied`, (t) => {
    for (const args of [[], ["--name", "my session"]]) {
      const result = run(t, "pi-bolt", args);
      assert.equal(result.status, 0, result.stderr);
      assert.deepEqual(result.invoked, ["pi-bolt", "--herdr-pi", ...args]);
    }
    const explicit = run(t, "pi-bolt", ["--herdr-pi", "--resume"]);
    assert.deepEqual(explicit.invoked, ["pi-bolt", "--herdr-pi", "--resume"]);
  });

  test(`${shell}: pb and pi-bolt preserve management subcommands`, (t) => {
    for (const args of [["update", "--extensions"], ["auth", "check", "--provider", "cursor"], ["compile", "--status"]]) {
      for (const entry of ["pb", "pi-bolt"]) {
        const result = run(t, entry, args);
        assert.equal(result.status, 0, result.stderr);
        assert.deepEqual(result.invoked, ["pi-bolt", ...args]);
      }
    }
  });

  for (const harness of [undefined, "pi"]) {
    test(`${shell}: ordinary pi stays stock (harness=${harness})`, (t) => {
      const result = run(t, "'pi'", ["--name", "stock child"], harness);
      assert.equal(result.status, 0, result.stderr);
      assert.deepEqual(result.invoked, ["pi", "--name", "stock child"]);
    });
  }

  test(`${shell}: Herdr's quoted pi command routes only an opted-in pane to Bolt`, (t) => {
    const result = run(t, "'pi'", ["--session-id", "child-session", "--tools", "read,bash"], "pi-bolt");
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(result.invoked, ["pi-bolt", "--herdr-pi", "--session-id", "child-session", "--tools", "read,bash"]);
  });

  test(`${shell}: routed pi management commands still work`, (t) => {
    const result = run(t, "pi", ["update", "--models"], "pi-bolt");
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(result.invoked, ["pi-bolt", "update", "--models"]);
  });

  test(`${shell}: piue always updates stock Pi extensions, even in a Bolt-marked pane`, (t) => {
    const common = readFileSync(new URL("../dot_config/shell/common.sh.tmpl", import.meta.url), "utf8");
    const alias = common.split("\n").find((line) => line.startsWith("alias piue="));
    assert.ok(alias, "the managed shell defines piue");
    const setup = shell === "bash" ? "shopt -s expand_aliases; " : "";
    const entry = `${setup}${alias}; function invoke_piue() { eval 'piue "$@"'; }; invoke_piue`;
    const result = run(t, entry, [], "pi-bolt");
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(result.invoked, ["pi", "update", "--extensions"]);
  });

  test(`${shell}: command pi remains an explicit stock escape hatch`, (t) => {
    const result = run(t, "command pi", ["--version"], "pi-bolt");
    assert.equal(result.status, 0, result.stderr);
    assert.deepEqual(result.invoked, ["pi", "--version"]);
  });

  test(`${shell}: unknown harness markers fail instead of starting the wrong agent`, (t) => {
    const result = run(t, "pi", [], "unknown");
    assert.equal(result.status, 2);
    assert.match(result.stderr, /PI_HERDR_HARNESS/);
    assert.deepEqual(result.invoked, []);
  });

  test(`${shell}: the wrapper preserves the executable's failure status`, (t) => {
    const result = run(t, "pb", ["--version"], undefined, "23");
    assert.equal(result.status, 23, result.stderr);
    assert.deepEqual(result.invoked, ["pi-bolt", "--herdr-pi", "--version"]);
  });
}
