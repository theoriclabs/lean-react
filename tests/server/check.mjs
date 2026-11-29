import {copyFile, mkdir, readFile, writeFile} from 'node:fs/promises';
import {resolve, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from 'esbuild';
import {run} from '../../scripts/process.mjs';

const cwd = fileURLToPath(new URL('../../', import.meta.url));
const out = resolve(cwd, '.lake/leanreact-browser/Wave4Pages.server');
const env = {...process.env, LEAN_NUM_THREADS: '2'};
await mkdir(out, {recursive: true});
const config = join(out, 'server-check.lakefile.toml');
// Link the pinned crypto and SQLite FFI in a fixture executable using the existing workspace.
await writeFile(config, `${await readFile(resolve(cwd, 'lakefile.toml'), 'utf8')}
[[lean_exe]]
name = "leanreact_server_checks"
srcDir = "tests/server"
root = "Server"
`);
await run('lake', [`--file=${config}`, 'exe', 'leanreact_server_checks', out], {cwd, env});

await copyFile(resolve(cwd, 'adapters/server/browser/App.mjs'), join(out, 'entry.mjs'));
try {
  await copyFile(resolve(cwd, 'adapters/server/browser/CodeEditor.mjs'), join(out, 'CodeEditor.mjs'));
} catch (error) {
  if (error.code !== 'ENOENT') throw error;
  // The isolated server track can verify the generated entry before the widget track lands.
  await writeFile(join(out, 'CodeEditor.mjs'), 'export function registerCodeEditor() {}\n');
}
const runtime = {
  'actions.mjs': 'engine/runtime/actions.mjs',
  'leanjs-react.mjs': 'engine/adapters/leanjs-react.mjs',
  'leanjs-contract.mjs': 'engine/adapters/leanjs-contract.mjs',
  'Fetch.mjs': '.lake/packages/leanapi/LeanContract/Fetch.mjs',
  'Codecs.mjs': '.lake/packages/leanapi/LeanContract/Codecs.mjs',
};
await build({
  entryPoints: [join(out, 'entry.mjs')],
  outfile: join(out, 'test-browser.mjs'),
  bundle: true,
  platform: 'node',
  format: 'esm',
  external: ['react', 'react-dom/client'],
  plugins: [{
    name: 'fixture-runtime',
    setup(build) {
      build.onResolve({filter: /^\.\/runtime\//}, ({path}) => {
        const file = runtime[path.slice('./runtime/'.length)];
        if (file) return {path: resolve(cwd, file)};
      });
    },
  }],
});
await run(process.execPath, ['--test', 'tests/server/browser.test.mjs'], {cwd, env});
