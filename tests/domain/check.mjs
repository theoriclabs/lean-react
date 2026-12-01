// Endpoint pages (`form`, `call`, `load`, `App`) over LeanAPI's `TestsCore.PostPart1` domain:
// compile the fixtures, check the rejected pages fail with their expected messages, generate the
// LeanJS module and client, then run the jsdom tests. LR-2: the golden spec (`golden/spec/`, the
// `tsim-app/spec/` modules as `spec.*`) and its declarative pages (`Declarative.lean`).
import { mkdir, readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { capture, run } from '../../scripts/process.mjs';
import { projectRoot } from '../../scripts/build.mjs';

const cwd = projectRoot;
const build = path.join(cwd, 'tests/domain/.build');
const workbenchOnly = process.argv.includes('--workbench');
await mkdir(path.join(build, 'tests/domain'), { recursive: true });
await run('lake', ['build', 'LeanReact', 'LeanReact.Compiler', 'LeanReactDomain', 'LeanContract.Browser', 'LeanContract.Generate',
  ...(workbenchOnly ? [] : ['TestsCore.PostPart1', 'LeanApi.Core.Memory'])], { cwd });
const base = (await capture('lake', ['env', 'printenv', 'LEAN_PATH'], { cwd })).output.trim();
const env = { ...process.env, LEAN_PATH: `${build}${path.delimiter}${base}` };
const lean = (args, options = {}) => run('lean', args, { cwd, env, ...options });

for (const module of ['Command', 'Widgets', 'Drafts', 'WidgetContract', 'Canonical', ...(workbenchOnly ? [] : ['SignUpEvolution', 'PostViews', 'Browser'])]) {
  await lean(['-o', path.join(build, `tests/domain/${module}.olean`), `tests/domain/${module}.lean`]);
}

await lean(['--run', 'tests/domain/GenerateWorkbench.lean']);
// LR-1: `useDraft` and the frozen leaf-widget contract (SSR markup and adapter layout fixtures).
await lean(['tests/domain/GenerateWidgets.lean']);
await run('node', ['--test', 'tests/domain/workbench.test.mjs', 'tests/domain/widgets.test.mjs'], { cwd });
if (workbenchOnly) process.exit(0);

// LR-2: the golden spec's modules compile as `spec.*`; `Declarative.lean` runs its native checks
// (URL binding, cursor reset, SSR collect mode, sections, sign-in) while it compiles.
await mkdir(path.join(build, 'spec/Pages'), { recursive: true });
for (const module of ['Domain', 'Schema', 'Views', 'Api', 'Pages/FrontPage', 'Pages/Playground']) {
  await lean(['-o', path.join(build, `spec/${module}.olean`), `tests/domain/golden/spec/${module}.lean`], { stdio: ['ignore', 'ignore', 'inherit'] });
}
// Its `#leanreact_check` also prints LeanJS's informational recursion notes; show only the verdict.
const declarative = await capture('lean', ['-o', path.join(build, 'tests/domain/Declarative.olean'), 'tests/domain/Declarative.lean'], { cwd, env });
const verdict = declarative.output.split('\n').filter(line => /^PASS|error|FAIL/.test(line)).join('\n');
if (declarative.code !== 0) throw new Error(`tests/domain/Declarative.lean failed:\n${verdict}`);
console.log(verdict);

const expected = JSON.parse(await readFile(path.join(cwd, 'tests/domain/negative/expected.json'), 'utf8'));
const negatives = (await readdir(path.join(cwd, 'tests/domain/negative'))).filter(name => name.endsWith('.lean'));
for (const file of negatives) {
  const name = file.slice(0, -'.lean'.length);
  if (!(name in expected)) throw new Error(`tests/domain/negative/${file} has no expected message`);
  const { code, output } = await capture('lean', [`tests/domain/negative/${file}`], { cwd, env });
  if (code === 0) throw new Error(`tests/domain/negative/${file} compiled; expected: ${expected[name]}`);
  if (!output.includes(expected[name])) throw new Error(`tests/domain/negative/${file} failed differently:\n${output}`);
}
console.log(`Domain page rejections: ${negatives.length} fixtures fail as expected.`);

await lean(['--run', 'tests/domain/Generate.lean'], { stdio: ['ignore', 'ignore', 'inherit'] });
await lean(['--run', 'tests/domain/GenerateDeclarative.lean'], { stdio: ['ignore', 'ignore', 'ignore'] });
await run('node', ['--test', 'tests/domain/app.test.mjs', 'tests/domain/browser.test.mjs', 'tests/domain/declarative.test.mjs'], { cwd });
