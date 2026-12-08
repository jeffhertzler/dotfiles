// Standalone maintenance entry point; no Pi runtime, credentials, or model needed.
import { homedir } from 'node:os';
import { join } from 'node:path';
import { readRetentionDays, sweepSubagentRetention } from './retention.ts';

const args = process.argv.slice(2);
if (args.length > 1 || (args.length === 1 && !['--apply', '--dry-run'].includes(args[0]))) {
  console.error('Usage: node prune.mjs [--dry-run | --apply]');
  process.exitCode = 2;
} else {
  try {
    const agentDir = process.env.PI_CODING_AGENT_DIR ?? join(homedir(), '.pi', 'agent');
    const artifactRoot = join(agentDir, 'subagents');
    const retentionDays = readRetentionDays(artifactRoot);
    const dryRun = args[0] !== '--apply';
    const result = sweepSubagentRetention({
      artifactRoot, sessionRoot: join(agentDir, 'sessions'), retentionDays, dryRun, now: Date.now(),
    });
    console.log(`${dryRun ? 'Preview' : 'Cleanup'}: retentionDays=${retentionDays}, eligible=${result.eligible.length}, expired=${result.expired.length}, warnings=${result.warnings.length}`);
    for (const warning of result.warnings) console.error(warning);
    if (result.warnings.length) process.exitCode = 1;
  } catch (error) {
    console.error(`Subagent retention failed: ${error.message}`);
    process.exitCode = 1;
  }
}
