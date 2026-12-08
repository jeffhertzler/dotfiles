import { execFileSync } from "node:child_process";
import { accessSync, constants, statSync } from "node:fs";
import { delimiter, join } from "node:path";

export const HARNESS_ENV = "PI_HERDR_HARNESS";
export type Harness = "pi" | "pi-bolt";

export interface HostInfo {
  execPath: string;
}

function executableFile(path: string): boolean {
  try {
    if (!statSync(path).isFile()) return false;
    accessSync(path, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

// Resolve a launch command independently of identifying the running parent.
// Shells skip non-executable PATH entries.
function findBolt(path: string): string | undefined {
  for (const directory of path.split(delimiter)) {
    const candidate = join(directory || ".", "pi-bolt");
    if (executableFile(candidate)) return candidate;
  }
  return undefined;
}

export function detectHarness(host: HostInfo): Harness {
  // Neither SDK exports a distinguishing APP_NAME, and argv can be spoofed.
  // Ask the actual runtime, not the possibly different pi-bolt on today's PATH.
  // Bolt --version exits before loading extensions; Node/Bun --version only
  // prints runtime metadata. No session or provider request is started.
  let version: string;
  try {
    version = execFileSync(host.execPath, ["--version"], {
      encoding: "utf8", timeout: 5_000, maxBuffer: 4_096,
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
  } catch (cause) {
    throw new Error("Cannot identify the parent Pi harness from its runtime; refusing to guess stock Pi", { cause });
  }
  if (/\bPi-Bolt\s+\d+\./.test(version)) return "pi-bolt";
  if (/^v?\d+\.\d+\.\d+(?:[-+][\w.-]+)?$/.test(version)) return "pi";
  throw new Error("Unrecognized parent runtime version; refusing to guess the Pi harness");
}

export function requireHarness(harness: Harness, path: string): void {
  if (harness === "pi") return;
  const bolt = findBolt(path);
  if (!bolt || !executableFile(bolt)) {
    throw new Error("Pi-Bolt subagent requires an available executable pi-bolt on PATH; refusing to fall back to stock Pi");
  }
}
