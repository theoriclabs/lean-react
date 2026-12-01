// The `tests/domain` Lean modules that generators and checks import, compiled into a build directory
// of the caller's choosing. Shared by `tests/domain/check.mjs`, `scripts/check-determinism.mjs` (a
// private directory per gate run) and `scripts/build-declarative.mjs` (the browser E2E).
import { mkdir } from 'node:fs/promises';
import path from 'node:path';
import { capture, run } from '../../scripts/process.mjs';
import { projectRoot } from '../../scripts/build.mjs';

/** The `lake build` targets the `tests/domain` modules import. */
export const domainTargets = ['LeanReact', 'LeanReact.Compiler', 'LeanReactDomain', 'LeanContract.Browser',
  'LeanContract.Generate', 'TestsCore.PostPart1', 'LeanApi.Core.Memory'];

/** The golden spec (`tsim-app/spec/`), compiled as `spec.*`, in import order. */
export const specModules = ['Domain', 'Schema', 'Views', 'Api', 'Pages/FrontPage', 'Pages/Playground'];

/** Lake's `LEAN_PATH` with `build` in front, and the pinned `lean` binary: unlike elan's `lean`
proxy, it needs no `lean-toolchain` in the working directory, so generators can run anywhere. */
export async function leanEnvironment(build) {
  const read = async name => {
    const { code, output } = await capture('lake', ['env', 'printenv', name], { cwd: projectRoot });
    const value = output.trim().split('\n').at(-1)?.trim() ?? '';
    if (code !== 0 || !value) throw new Error(`lake env printenv ${name} failed:\n${output}`);
    return value;
  };
  const base = await read('LEAN_PATH');
  return { lean: await read('LEAN'), env: { ...process.env, LEAN_PATH: `${build}${path.delimiter}${base}` } };
}

/** `tests/domain/<module>.lean` → `<build>/tests/domain/<module>.olean`, in the given order. */
export async function compileDomain(build, modules, { lean, env }) {
  await mkdir(path.join(build, 'tests/domain'), { recursive: true });
  for (const module of modules)
    await run(lean, ['-o', path.join(build, `tests/domain/${module}.olean`), `tests/domain/${module}.lean`],
      { cwd: projectRoot, env });
}

/** The golden spec and `tests/domain/Declarative.lean`, whose native checks (URL binding, cursor
reset, SSR collect mode, sections, sign-in, drafts) run while it compiles. Returns their verdict. */
export async function compileGolden(build, { lean, env }) {
  await mkdir(path.join(build, 'spec/Pages'), { recursive: true });
  for (const module of specModules)
    await run(lean, ['-o', path.join(build, `spec/${module}.olean`), `tests/domain/golden/spec/${module}.lean`],
      { cwd: projectRoot, env, stdio: ['ignore', 'ignore', 'inherit'] });
  await mkdir(path.join(build, 'tests/domain'), { recursive: true });
  // `#leanreact_check` also prints LeanJS's informational recursion notes; keep only the verdict.
  const declarative = await capture(lean, ['-o', path.join(build, 'tests/domain/Declarative.olean'),
    'tests/domain/Declarative.lean'], { cwd: projectRoot, env });
  const verdict = declarative.output.split('\n').filter(line => /^(PASS|FAIL)|: error/.test(line)).join('\n');
  if (declarative.code !== 0)
    throw new Error(`tests/domain/Declarative.lean failed:\n${verdict || declarative.output.split('\n').slice(-40).join('\n')}`);
  return verdict;
}
