// Server adapter checks: `Server.lean` (proved routes, hand-written preloads, caching, SSE) with
// `browser.test.mjs`, and `CollectServer.lean` (SSR collect mode over loopback HTTP) with
// `collect.test.mjs`.
//
// PostgreSQL: `LEANDB_PG_URL` (a database the checks may write to; they create and drop only
// their own `lr3_*` schemas) or `LEANREACT_TEST_PG_URL` (a disposable database). With neither,
// when Docker is running, a temporary `postgres:16-alpine` container is started and removed
// afterwards (`LEANREACT_TEST_DOCKER=0` opts out). The SQLite checks always run.
import {copyFile, mkdir, readFile, writeFile} from 'node:fs/promises';
import {createServer} from 'node:net';
import {resolve, join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from 'esbuild';
import {capture, run} from '../../scripts/process.mjs';

const cwd = fileURLToPath(new URL('../../', import.meta.url));
const browserDir = resolve(cwd, '.lake/leanreact-browser');
const out = join(browserDir, 'Wave4Pages.server');
const collectOut = join(browserDir, 'CollectFixture.server');
const env = {...process.env, LEAN_NUM_THREADS: '2'};
const sleep = ms => new Promise(done => setTimeout(done, ms));
await mkdir(out, {recursive: true});
await mkdir(collectOut, {recursive: true});
const config = join(out, 'server-check.lakefile.toml');
// Link the pinned crypto and SQLite FFI in fixture executables using the existing workspace.
await writeFile(config, `${await readFile(resolve(cwd, 'lakefile.toml'), 'utf8')}
[[lean_exe]]
name = "leanreact_server_checks"
srcDir = "tests/server"
root = "Server"

[[lean_exe]]
name = "leanreact_collect_checks"
srcDir = "tests/server"
root = "CollectServer"
`);

function freePort() {
  return new Promise((done, fail) => {
    const server = createServer();
    server.once('error', fail);
    server.listen(0, '127.0.0.1', () => {
      const {port} = server.address();
      server.close(() => done(port));
    });
  });
}

/** A temporary PostgreSQL 16, or null when Docker is not running. */
async function dockerPostgres() {
  if (process.env.LEANREACT_TEST_DOCKER === '0') return null;
  const info = await capture('docker', ['info', '--format', '{{.ServerVersion}}']).catch(() => ({code: 1}));
  if (info.code !== 0) return null;
  const name = `leanreact-lr3-pg-${process.pid}-${Date.now()}`;
  const port = await freePort();
  const started = await capture('docker', ['run', '-d', '--rm', '--name', name,
    '-e', 'POSTGRES_PASSWORD=leanreact', '-e', 'POSTGRES_DB=leanreact',
    '-p', `127.0.0.1:${port}:5432`, 'postgres:16-alpine']);
  if (started.code !== 0) {
    console.warn(`SKIP live PostgreSQL: docker could not start postgres:16-alpine\n${started.output}`);
    return null;
  }
  const stop = async () => {
    const removed = await capture('docker', ['rm', '-f', name]);
    console.log(`docker rm -f ${name}: ${removed.code === 0 ? 'removed' : removed.output.trim()}`);
  };
  try {
    // Over TCP inside the container: the entrypoint's init server listens on the socket only.
    for (let attempt = 0; ; attempt++) {
      const ready = await capture('docker', ['exec', name, 'psql', '-U', 'postgres', '-h', '127.0.0.1',
        '-d', 'leanreact', '-tAc', 'select 1']);
      if (ready.code === 0 && ready.output.trim() === '1') break;
      if (attempt > 120) throw new Error(`postgres:16-alpine did not become ready:\n${ready.output}`);
      await sleep(500);
    }
  } catch (error) {
    await stop();
    throw error;
  }
  console.log(`live PostgreSQL 16: container ${name} on 127.0.0.1:${port}`);
  return {url: `postgresql://postgres:leanreact@127.0.0.1:${port}/leanreact`, stop};
}

const runtime = {
  'actions.mjs': 'engine/runtime/actions.mjs',
  'leanjs-react.mjs': 'engine/adapters/leanjs-react.mjs',
  'leanjs-contract.mjs': 'engine/adapters/leanjs-contract.mjs',
  'Fetch.mjs': '.lake/packages/leanapi/LeanContract/Fetch.mjs',
  'Codecs.mjs': '.lake/packages/leanapi/LeanContract/Codecs.mjs',
};

/** Bundle the browser entry staged in `directory` for Node (`test-browser.mjs`). */
async function bundle(directory) {
  await copyFile(resolve(cwd, 'adapters/server/browser/App.mjs'), join(directory, 'entry.mjs'));
  await copyFile(resolve(cwd, 'adapters/server/browser/CodeEditor.mjs'), join(directory, 'CodeEditor.mjs'));
  await build({
    entryPoints: [join(directory, 'entry.mjs')],
    outfile: join(directory, 'test-browser.mjs'),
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
}

const given = process.env.LEANDB_PG_URL ?? process.env.LEANREACT_TEST_PG_URL;
const docker = given ? null : await dockerPostgres();
const postgresUrl = given ?? docker?.url;
const cleanup = async () => { await docker?.stop(); };
for (const signal of ['SIGINT', 'SIGTERM'])
  process.once(signal, () => { cleanup().finally(() => process.exit(130)); });
try {
  await run('lake', [`--file=${config}`, 'build', 'leanreact_server_checks', 'leanreact_collect_checks'], {cwd, env});

  // Server.lean writes into the default schema, so it uses only a disposable database.
  const disposable = docker?.url ?? process.env.LEANREACT_TEST_PG_URL;
  await run('lake', [`--file=${config}`, 'exe', 'leanreact_server_checks', out, ...(disposable ? [disposable] : [])],
    {cwd, env});
  await bundle(out);
  await run(process.execPath, ['--test', 'tests/server/browser.test.mjs'], {cwd, env});

  const collect = resolve(cwd, '.lake/build/bin/leanreact_collect_checks');
  await run(collect, ['emit', collectOut], {cwd, env});
  await run(collect, ['native', collectOut], {cwd, env});
  if (postgresUrl) await run(collect, ['native', collectOut, postgresUrl], {cwd, env});
  else console.log('SKIP live PostgreSQL: set LEANDB_PG_URL or start Docker');
  await bundle(collectOut);
  await run(process.execPath, ['--test', '--test-concurrency=1', 'tests/server/collect.test.mjs'],
    {cwd, env: {...env, ...(postgresUrl ? {LEANREACT_COLLECT_PG_URL: postgresUrl} : {})}});
} finally {
  await cleanup();
}
