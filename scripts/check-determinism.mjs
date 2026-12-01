// LeanJS determinism gate (THE-293). Compiles representative LeanReact modules twice, each run in a
// separate Lean process writing into its own temporary directory, and requires every emitted file
// (`.mjs`, `.manifest.json`, `.d.ts`, generated clients and fixtures) to have the same SHA-256 in
// both runs. Any differing byte fails with the file, both hashes and the first differing lines.
//
// The second run uses one Lean thread (`LEAN_NUM_THREADS=1`), the first Lean's default, so output
// may not depend on scheduling either. Generators write relative to their working directory, so
// nothing in the checkout is touched; the `tests/domain` modules they import are compiled into a
// private build directory first.
//
//   node scripts/check-determinism.mjs [--keep]       (--keep leaves the temporary directories)
//   node scripts/check-determinism.mjs --compare A B  (only compare two existing output trees)
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, readdir, readFile, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { capture, run } from './process.mjs';
import { projectRoot } from './build.mjs';
import { compileDomain, compileGolden, domainTargets, leanEnvironment } from '../tests/domain/build.mjs';

/** Each generator, how it runs, and the emitted files it must produce (so a run cannot pass empty). */
const generators = [
  { name: 'tickets example (hooks, components, typed queries)', file: 'examples/lean/Examples/Generate.lean',
    args: ['-R', path.join(projectRoot, 'examples/lean')],
    emits: ['examples/generated/tickets.mjs', 'examples/generated/tickets.manifest.json'] },
  { name: 'endpoint pages over PostPart1 (form, call, load, App) and their client', file: 'tests/domain/Generate.lean',
    args: ['--run'],
    emits: ['tests/domain/generated/domain.mjs', 'tests/domain/generated/domain.manifest.json',
      'tests/domain/generated/post/operations.mjs', 'tests/domain/generated/post/manifest.json'] },
  { name: 'LR-1 useDraft probe, workbench and leaf widgets (CodeEditor, SplitPane, ProfilerViz)',
    file: 'tests/domain/GenerateWidgets.lean', args: [],
    emits: ['tests/domain/generated/widgets.mjs', 'tests/domain/generated/widgets.manifest.json'] },
  { name: 'LR-2 golden spec pages (useView, tabs, sortControl, filterBar, useDraft, useCommand) and the tsim client',
    file: 'tests/domain/GenerateDeclarative.lean', args: ['--run'],
    emits: ['tests/domain/generated/declarative.mjs', 'tests/domain/generated/declarative.manifest.json',
      'tests/domain/generated/tsim/operations.mjs', 'tests/domain/generated/tsim/manifest.json'] },
];
const runs = [{ label: 'A', threads: undefined }, { label: 'B', threads: '1' }];

async function files(directory, prefix = '') {
  const found = [];
  for (const entry of await readdir(path.join(directory, prefix), { withFileTypes: true })) {
    const relative = path.posix.join(prefix, entry.name);
    if (entry.isDirectory()) found.push(...await files(directory, relative));
    else if (entry.isFile()) found.push(relative);
  }
  return found.sort();
}

async function digests(directory) {
  const result = new Map();
  for (const file of await files(directory)) {
    const bytes = await readFile(path.join(directory, file));
    result.set(file, { bytes, sha256: createHash('sha256').update(bytes).digest('hex') });
  }
  return result;
}

/** The first differing line of two outputs, with a little context, as a unified-style excerpt. */
function difference(file, a, b) {
  let offset = 0;
  while (offset < a.length && offset < b.length && a[offset] === b[offset]) offset++;
  const left = a.toString('utf8').split('\n'), right = b.toString('utf8').split('\n');
  let line = 0;
  while (line < left.length && line < right.length && left[line] === right[line]) line++;
  const from = Math.max(0, line - 2);
  const clip = text => text.length > 240 ? `${text.slice(0, 240)}… (${text.length} chars)` : text;
  return [`--- run A/${file}`, `+++ run B/${file}`, `@@ first differing byte ${offset}, line ${line + 1} @@`,
    ...left.slice(from, line).map(text => `  ${clip(text)}`),
    ...left.slice(line, line + 3).map(text => `- ${clip(text)}`),
    ...right.slice(line, line + 3).map(text => `+ ${clip(text)}`)].join('\n');
}

/** Compare two output trees; returns the problems (none when every file has the same SHA-256). */
async function compare(left, right, expected = []) {
  const [a, b] = await Promise.all([digests(left), digests(right)]);
  const failures = expected.filter(file => !a.has(file)).map(file => `${file} was not emitted`);
  for (const file of [...new Set([...a.keys(), ...b.keys()])].sort()) {
    if (!a.has(file) || !b.has(file)) failures.push(`${file} was emitted only by run ${a.has(file) ? 'A' : 'B'}`);
    else if (a.get(file).sha256 !== b.get(file).sha256)
      failures.push(`${file}: sha256 ${a.get(file).sha256} (A) != ${b.get(file).sha256} (B)\n` +
        difference(file, a.get(file).bytes, b.get(file).bytes));
  }
  return { failures, digests: a };
}

function report({ failures, digests: emitted }, what) {
  if (failures.length) {
    console.error(`FAIL LeanJS determinism: ${failures.length} problem(s)\n\n${failures.join('\n\n')}`);
    process.exitCode = 1;
    return;
  }
  const width = Math.max(...[...emitted.keys()].map(file => file.length));
  for (const [file, { bytes, sha256 }] of emitted) console.log(`${sha256}  ${file.padEnd(width)}  ${bytes.length} bytes`);
  const names = [...emitted.keys()];
  const modules = names.filter(file => file.endsWith('.mjs')).length;
  const manifests = names.filter(file => file.endsWith('manifest.json')).length;
  console.log(`PASS LeanJS determinism: ${names.length} files (${modules} .mjs, ${manifests} manifests) byte-identical ${what}`);
}

const compareAt = process.argv.indexOf('--compare');
if (compareAt >= 0) {
  const [left, right] = process.argv.slice(compareAt + 1, compareAt + 3);
  if (!left || !right) throw new Error('usage: node scripts/check-determinism.mjs --compare A B');
  report(await compare(path.resolve(left), path.resolve(right)), `between ${left} and ${right}`);
} else {
  const keep = process.argv.includes('--keep');
  const scratch = await mkdtemp(path.join(os.tmpdir(), 'leanreact-determinism-'));
  try {
    const build = path.join(scratch, 'build');
    await run('lake', ['build', 'Examples', ...domainTargets], { cwd: projectRoot });
    const toolchain = await leanEnvironment(build);
    await compileDomain(build, ['PostViews', 'Browser', 'Drafts', 'WidgetContract'], toolchain);
    console.log(await compileGolden(build, toolchain));
    for (const { label, threads } of runs) {
      const directory = path.join(scratch, `run-${label}`);
      await mkdir(directory);
      const env = threads ? { ...toolchain.env, LEAN_NUM_THREADS: threads } : toolchain.env;
      for (const generator of generators) {
        const { code, output } = await capture(toolchain.lean, [...generator.args, path.join(projectRoot, generator.file)],
          { cwd: directory, env });
        if (code !== 0)
          throw new Error(`run ${label}: ${generator.file} failed (${code}):\n${output.split('\n').slice(-40).join('\n')}`);
      }
      console.log(`run ${label}: ${generators.length} generators into ${directory}${threads ? ` (LEAN_NUM_THREADS=${threads})` : ''}`);
    }
    report(await compare(path.join(scratch, 'run-A'), path.join(scratch, 'run-B'), generators.flatMap(g => g.emits)),
      `across 2 runs of ${generators.length} generators`);
  } finally {
    if (keep) console.log(`kept ${scratch}`);
    else await rm(scratch, { recursive: true, force: true });
  }
}
