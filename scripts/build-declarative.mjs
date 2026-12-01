// Builds the browser E2E of the LR-2 declarative pages (`tests/browser/declarative.spec.mjs`):
// compiles the golden spec and `tests/domain/Declarative.lean` (running its native checks), runs
// `tests/domain/GenerateDeclarative.lean` (LeanJS `declarative.mjs`, the `tsim` client, the view
// fixtures), then bundles `tests/browser/declarative/main.mjs` into
// `tests/browser/generated/declarative/app.js` for `tests/browser/declarative/server.mjs`.
//   node scripts/build-declarative.mjs [--no-compile]   (--no-compile only re-bundles)
import { build } from 'esbuild';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { run } from './process.mjs';
import { projectRoot } from './build.mjs';
import { compileGolden, domainTargets, leanEnvironment } from '../tests/domain/build.mjs';

// `adapters/server/browser/CodeEditor.mjs` is written to be staged beside a `runtime/` copy of the
// adapter; here that is the adapter itself, so the widget registers in the app's foreign registry.
const stagedRuntime = {
  name: 'staged-runtime',
  setup(builder) {
    builder.onResolve({ filter: /^\.\/runtime\/leanjs-react\.mjs$/ }, () =>
      ({ path: path.join(projectRoot, 'engine/adapters/leanjs-react.mjs') }));
  },
};

export async function buildDeclarative({ compile = true } = {}) {
  if (compile) {
    await run('lake', ['build', ...domainTargets], { cwd: projectRoot });
    const domainBuild = path.join(projectRoot, 'tests/domain/.build');
    const toolchain = await leanEnvironment(domainBuild);
    console.log(await compileGolden(domainBuild, toolchain));
    await run(toolchain.lean, ['--run', 'tests/domain/GenerateDeclarative.lean'],
      { cwd: projectRoot, env: toolchain.env, stdio: ['ignore', 'ignore', 'inherit'] });
  }
  await build({
    absWorkingDir: projectRoot,
    entryPoints: ['tests/browser/declarative/main.mjs'],
    outfile: 'tests/browser/generated/declarative/app.js',
    bundle: true,
    format: 'esm',
    platform: 'browser',
    sourcemap: true,
    target: ['es2022'],
    plugins: [stagedRuntime],
    logLevel: 'info',
  });
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { await buildDeclarative({ compile: !process.argv.includes('--no-compile') }); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
