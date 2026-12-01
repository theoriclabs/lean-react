// Endpoint pages (`form`, `call`, `load`, `App`) over LeanAPI's `TestsCore.PostPart1` domain:
// compile the fixtures, check the rejected pages fail with their expected messages, generate the
// LeanJS module and client, then run the jsdom tests. LR-2: the golden spec (`golden/spec/`, the
// `tsim-app/spec/` modules as `spec.*`) and its declarative pages (`Declarative.lean`).
import { readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { capture, run } from '../../scripts/process.mjs';
import { projectRoot } from '../../scripts/build.mjs';
import { compileDomain, compileGolden, domainTargets, leanEnvironment } from './build.mjs';

const cwd = projectRoot;
const build = path.join(cwd, 'tests/domain/.build');
const workbenchOnly = process.argv.includes('--workbench');
await run('lake', ['build', ...domainTargets.filter(target =>
  !workbenchOnly || !['TestsCore.PostPart1', 'LeanApi.Core.Memory'].includes(target))], { cwd });
const toolchain = await leanEnvironment(build);
const { env } = toolchain;
const lean = (args, options = {}) => run(toolchain.lean, args, { cwd, env, ...options });

await compileDomain(build, ['Command', 'Widgets', 'Drafts', 'WidgetContract', 'Canonical',
  ...(workbenchOnly ? [] : ['SignUpEvolution', 'PostViews', 'Browser'])], toolchain);

await lean(['--run', 'tests/domain/GenerateWorkbench.lean']);
// LR-1: `useDraft` and the frozen leaf-widget contract (SSR markup and adapter layout fixtures).
await lean(['tests/domain/GenerateWidgets.lean']);
await run('node', ['--test', 'tests/domain/workbench.test.mjs', 'tests/domain/widgets.test.mjs'], { cwd });
if (workbenchOnly) process.exit(0);

// LR-2: the golden spec's modules compile as `spec.*`; `Declarative.lean` runs its native checks
// (URL binding, cursor reset, SSR collect mode, sections, sign-in, drafts) while it compiles.
console.log(await compileGolden(build, toolchain));

const expected = JSON.parse(await readFile(path.join(cwd, 'tests/domain/negative/expected.json'), 'utf8'));
const negatives = (await readdir(path.join(cwd, 'tests/domain/negative'))).filter(name => name.endsWith('.lean'));
// Every pinned message has its fixture: a deleted fixture must not leave its law unchecked.
const orphaned = Object.keys(expected).filter(name => !negatives.includes(`${name}.lean`));
if (orphaned.length) throw new Error(`tests/domain/negative/expected.json names missing fixtures: ${orphaned.join(', ')}`);
for (const file of negatives) {
  const name = file.slice(0, -'.lean'.length);
  if (!(name in expected)) throw new Error(`tests/domain/negative/${file} has no expected message`);
  const { code, output } = await capture(toolchain.lean, [`tests/domain/negative/${file}`], { cwd, env });
  if (code === 0) throw new Error(`tests/domain/negative/${file} compiled; expected: ${expected[name]}`);
  if (!output.includes(expected[name])) throw new Error(`tests/domain/negative/${file} failed differently:\n${output}`);
}
console.log(`Domain page rejections: ${negatives.length} fixtures fail as expected.`);

await lean(['--run', 'tests/domain/Generate.lean'], { stdio: ['ignore', 'ignore', 'inherit'] });
await lean(['--run', 'tests/domain/GenerateDeclarative.lean'], { stdio: ['ignore', 'ignore', 'ignore'] });
await run('node', ['--test', 'tests/domain/app.test.mjs', 'tests/domain/browser.test.mjs', 'tests/domain/declarative.test.mjs'], { cwd });
