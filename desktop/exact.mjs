import { resolve } from 'node:path';
import { existsSync } from 'node:fs';
import { spawnSync } from 'node:child_process';

const sdk = resolve(process.env.EXACT3 || '../../exact3');
const cli = ['release', 'debug']
  .map((mode) => resolve(sdk, 'target', mode, 'exact'))
  .find(existsSync);
if (!cli) throw Error('Build the Exact 3 CLI first. See README.md.');
const result = await Bun.build({
  entrypoints: ['./worker.ts'],
  outdir: './dist',
  naming: 'mail.js',
  target: 'browser',
  format: 'iife',
  minify: true,
});
if (!result.success) throw new AggregateError(result.logs);
function run(binary, args) {
  const child = spawnSync(binary, args, { stdio: 'inherit' });
  if (child.error) throw child.error;
  if (child.status !== 0) process.exit(child.status ?? 1);
}
const args = process.argv.slice(2);
if (args[0] === 'run') {
  run(cli, ['build', 'macos', '--release', '--profile', 'direct']);
  run('open', ['.exact/build/macos/Miwa.app']);
} else run(cli, args);
