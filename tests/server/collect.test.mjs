// SSR collect mode over real loopback HTTP (THE-292, LR-3): `leanreact_collect_checks serve`
// (tests/server/CollectServer.lean) serves a declarative App with no hand-written preload, on
// SQLite and, when `LEANREACT_COLLECT_PG_URL` is set, on PostgreSQL. Pages are fetched over TCP
// with the gateway's identity headers, then hydrated in jsdom over the generated client, whose
// requests go back to the same server with the same headers.
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {readFile} from 'node:fs/promises';
import {createServer} from 'node:net';
import {fileURLToPath} from 'node:url';
import {after, before, describe, test} from 'node:test';
import {JSDOM} from 'jsdom';
import {act} from 'react';

const root = new URL('../../', import.meta.url);
const out = new URL('.lake/leanreact-browser/CollectFixture.server/', root);
const binary = fileURLToPath(new URL('.lake/build/bin/leanreact_collect_checks', root));
const {mountDomainApp} = await import(new URL('test-browser.mjs', out));

const backends = [{name: 'sqlite'}];
if (process.env.LEANREACT_COLLECT_PG_URL) backends.push({name: 'postgres', url: process.env.LEANREACT_COLLECT_PG_URL});

const identity = user => ({'x-gateway-secret': 'lr3-gateway-secret', 'x-gateway-user': user, 'x-gateway-allowed': 'true'});
const asha = identity('asha'), bo = identity('bo');
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

function freePort() {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const {port} = server.address();
      server.close(() => resolve(port));
    });
  });
}

async function startServer(backend) {
  const port = await freePort();
  const args = ['serve', fileURLToPath(out), String(port), ...(backend.url ? [backend.url] : [])];
  const child = spawn(binary, args, {stdio: ['ignore', 'pipe', 'pipe']});
  let log = '';
  child.stdout.on('data', chunk => { log += chunk; });
  child.stderr.on('data', chunk => { log += chunk; });
  const origin = `http://127.0.0.1:${port}`;
  for (let attempt = 0; ; attempt++) {
    if (child.exitCode !== null) throw new Error(`server exited (${child.exitCode}):\n${log}`);
    try {
      if ((await fetch(`${origin}/views/kernels`)).ok) break;
    } catch {}
    if (attempt > 600) throw new Error(`server did not start:\n${log}`);
    await sleep(100);
  }
  return {
    origin, log: () => log,
    async stop() {
      if (child.exitCode !== null) return;
      const exited = once(child, 'exit');
      child.kill('SIGTERM');
      const timer = setTimeout(() => child.kill('SIGKILL'), 10_000);
      await exited;
      clearTimeout(timer);
    },
  };
}

const markupOf = html => html.match(/<main id="root"[^>]*>([\s\S]*)<\/main>/)[1];
const bootstrapOf = html =>
  JSON.parse(html.match(/<script type="application\/json" id="leanapp-bootstrap">([\s\S]*?)<\/script>/)[1]);
const withBootstrap = (html, change) => html.replace(
  /(<script type="application\/json" id="leanapp-bootstrap">)([\s\S]*?)(<\/script>)/,
  (_, open, json, close) => open + JSON.stringify(change(JSON.parse(json))).replace(/</g, '\\u003c') + close);

for (const backend of backends) describe(`SSR collect mode on ${backend.name}`, () => {
  let server;
  before(async () => { server = await startServer(backend); });
  after(async () => { await server?.stop(); });

  const get = (path, headers = {}) => fetch(server.origin + path, {headers: {accept: 'text/html', ...headers}});

  /** Hydrate (or mount) `html` in jsdom; the generated client's requests reach the real server
  with `headers`, as a gateway in front of it would add them. */
  async function hydrate(t, path, html, headers = {}) {
    const {window} = new JSDOM(html, {url: server.origin + path, pretendToBeVisual: true});
    const {document} = window;
    const previous = {window: globalThis.window, document: globalThis.document,
      act: globalThis.IS_REACT_ACT_ENVIRONMENT, error: console.error, report: globalThis.reportError};
    const errors = [];
    Object.assign(globalThis, {window, document, IS_REACT_ACT_ENVIRONMENT: true});
    console.error = (...args) => errors.push(args.map(String).join(' '));
    globalThis.reportError = error => errors.push(String(error?.stack ?? error));
    window.addEventListener('error', event => errors.push(String(event.error ?? event.message)));
    const requests = [];
    const fetchImpl = async (url, init = {}) => {
      const target = new URL(url, server.origin);
      requests.push(`${init.method ?? 'GET'} ${target.pathname}${target.search}`);
      const merged = new Headers(init.headers);
      for (const [name, value] of Object.entries(headers)) merged.set(name, value);
      const {cache: _cache, ...rest} = init;
      return fetch(target, {...rest, headers: merged});
    };
    const serverRoot = document.querySelector('#root').firstElementChild;
    let app;
    t.after(async () => {
      if (app) await act(() => app.close());
      window.close();
      console.error = previous.error;
      globalThis.reportError = previous.report;
      Object.assign(globalThis, {window: previous.window, document: previous.document,
        IS_REACT_ACT_ENVIRONMENT: previous.act});
    });
    await act(() => { app = mountDomainApp({window, fetchImpl}); });
    await act(async () => { for (let i = 0; i < 4; i++) await sleep(0); });
    const waitFor = async (predicate, label) => {
      for (let attempt = 0; attempt < 200; attempt++) {
        if (predicate()) return;
        await act(async () => { await sleep(25); });
      }
      assert.fail(`timed out waiting for ${label}: ${document.querySelector('#root').textContent}`);
    };
    const press = async element => act(async () =>
      element.dispatchEvent(new window.MouseEvent('click', {bubbles: true})));
    return {app, window, document, requests, errors, serverRoot, waitFor, press};
  }

  const tab = (document, label) =>
    [...document.querySelectorAll('[role=group] button')].find(button => button.textContent === label);
  const rows = document => [...document.querySelectorAll('section[aria-label=Results] tbody tr')]
    .map(row => [...row.querySelectorAll('td')].map(cell => cell.textContent).join(' | '));

  test('/ renders the default tab and preloads every tab and the bank in one server render', async () => {
    const response = await get('/');
    const html = await response.text();
    assert.equal(response.status, 200);
    const markup = markupOf(html);
    assert.ok(html.includes('<main id="root" data-leanapp-rendered>'));
    assert.match(markup, /Flash attention.*seq 8k.*220.*FP8 GEMM.*4096x4096.*410/s);
    assert.ok(!markup.includes('b200') && !markup.includes('b300'), 'only the current tab is rendered');
    assert.match(markup, /<button aria-pressed="true"[^>]*>H200<\/button>/);
    const bootstrap = bootstrapOf(html);
    assert.equal(bootstrap.actor, null);
    assert.equal(bootstrap.preloaded.length, 4);
    const labels = bootstrap.preloaded.flatMap(entry => entry.value.rows.map(row => row.label ?? row.slug));
    for (const label of ['seq 8k', '4096x4096', 'seq 8k b200', '4096x4096 b200', '8192x8192 b300', 'flash-attn', 'gemm-fp8'])
      assert.ok(labels.includes(label), `preloaded ${label}`);
    // The same entries the in-process collect pass produced over the same routes.
    const native = JSON.parse(await readFile(new URL(`targets-${backend.name}.json`, out), 'utf8'));
    assert.deepEqual(bootstrap.preloaded.map(entry => [entry.key, entry.value]),
      native.entries.map(entry => [entry.key, entry.value]));
    // Every read is a `.public` view and the request is anonymous: the shell's public policy.
    assert.equal(response.headers.get('cache-control'), 'public, max-age=60');
    assert.match(response.headers.get('vary') ?? '', /x-gateway-user/);
    const etag = response.headers.get('etag');
    assert.ok(etag);
    assert.equal((await get('/', {'if-none-match': etag})).status, 304);
  });

  test('a signed-in gateway request is private and keyed to its actor', async () => {
    const response = await get('/', asha);
    const bootstrap = bootstrapOf(await response.text());
    assert.equal(response.headers.get('cache-control'), 'private, no-store');
    assert.equal(response.headers.get('etag'), null);
    assert.match(bootstrap.actor, /^[0-9a-f]{64}$/);
    assert.equal(bootstrap.csrfCookie, '');
    assert.equal(bootstrap.preloaded.length, 4);
    assert.ok(bootstrap.preloaded.every(entry => entry.authority.includes(bootstrap.actor)));
    const forged = await get('/', {...asha, 'x-gateway-secret': 'wrong'});
    assert.equal(forged.status, 401);
  });

  test('hydration matches the server markup and switching tabs never fetches', async t => {
    const html = await (await get('/')).text();
    const {document, requests, errors, serverRoot, waitFor, press} = await hydrate(t, '/', html);
    assert.deepEqual(errors, []);
    assert.ok(serverRoot && document.querySelector('#root').firstElementChild === serverRoot,
      'hydration kept the server nodes');
    assert.deepEqual(rows(document), ['Flash attention | seq 8k | 220', 'FP8 GEMM | 4096x4096 | 410']);
    await press(tab(document, 'B200'));
    await waitFor(() => rows(document)[0]?.includes('b200'), 'the B200 rows');
    assert.equal(document.defaultView.location.search, '?gpu=B200');
    assert.deepEqual(rows(document), ['Flash attention | seq 8k b200 | 150', 'FP8 GEMM | 4096x4096 b200 | 260']);
    await press(tab(document, 'B300'));
    await waitFor(() => rows(document)[0]?.includes('b300'), 'the B300 rows');
    await press(tab(document, 'H200'));
    await waitFor(() => rows(document)[0]?.includes('seq 8k |'), 'the H200 rows again');
    assert.deepEqual(requests, [], 'every tab came from the server render');
    assert.deepEqual(errors, []);
    // An order that was not preloaded does go to the network: the counter is live.
    await press([...document.querySelectorAll('th button')].find(button => button.textContent.includes('μs')));
    await waitFor(() => rows(document)[0]?.includes('410'), 'the descending rows');
    assert.deepEqual(requests, ['GET /views/results?dir=desc&gpu=H200&limit=10&order=micros']);
  });

  test('the mismatch detector is live: tampered server markup is reported', async t => {
    const html = (await (await get('/')).text()).replace('>410<', '>411<');
    const {errors} = await hydrate(t, '/', html);
    assert.ok(errors.some(error => /hydrat/i.test(error)), `no hydration error reported: ${errors}`);
  });

  test('without preloads the browser requests exactly the targets SSR dispatched', async t => {
    const html = (await (await get('/')).text()).replace(' data-leanapp-rendered', '');
    const bare = withBootstrap(html, bootstrap => ({...bootstrap, preloaded: []}))
      .replace(/<main id="root">[\s\S]*<\/main>/, '<main id="root"></main>');
    const {document, requests, waitFor} = await hydrate(t, '/', bare);
    await waitFor(() => rows(document).length === 2 && document.querySelectorAll('section li').length === 2, 'rows');
    const native = JSON.parse(await readFile(new URL(`targets-${backend.name}.json`, out), 'utf8'));
    const dispatched = native.dispatched.map(read => `GET ${read.target}`);
    assert.deepEqual([...requests].sort(), dispatched.slice(0, 2).sort());
  });

  test('a read that depends on loaded data is preloaded by the second pass', async t => {
    const response = await get('/featured');
    const html = await response.text();
    assert.match(markupOf(html), /<p id="featured">Featured: Flash attention<\/p>/);
    const bootstrap = bootstrapOf(html);
    assert.equal(bootstrap.preloaded.length, 2);
    assert.deepEqual(bootstrap.preloaded[1].value, {tag: 'some', value: {slug: 'flash-attn', title: 'Flash attention'}});
    const {requests, errors} = await hydrate(t, '/featured', html);
    assert.deepEqual(errors, []);
    assert.deepEqual(requests, []);
  });

  test('an .ownerOnly page through the gateway: owner, another owner, anonymous', async t => {
    const owner = await get('/run/1', asha);
    const ownerHtml = await owner.text();
    assert.equal(owner.headers.get('cache-control'), 'private, no-store');
    assert.match(markupOf(ownerHtml), /<p id="run">H200 · asha&#x27;s run<\/p>|<p id="run">H200 · asha's run<\/p>/);
    assert.equal(bootstrapOf(ownerHtml).preloaded.length, 1);

    const other = await get('/run/1', bo);
    const otherHtml = await other.text();
    assert.equal(other.headers.get('cache-control'), 'private, no-store');
    assert.match(markupOf(otherHtml), /Run not found\. Saved runs are private to their owner\./);
    assert.ok(!otherHtml.includes('asha'), "another owner's page carries nothing of the run");
    assert.deepEqual(bootstrapOf(otherHtml).preloaded.map(entry => entry.value), [{tag: 'none'}]);
    const mine = await get('/run/2', bo);
    assert.match(markupOf(await mine.text()), /B300 · bo/);

    const anonymous = await get('/run/1');
    const anonymousHtml = await anonymous.text();
    assert.equal(anonymous.status, 200);
    assert.equal(anonymous.headers.get('cache-control'), 'private, no-store');
    assert.ok(!anonymousHtml.includes('asha'));
    assert.deepEqual(bootstrapOf(anonymousHtml).preloaded, []);
    assert.match(markupOf(anonymousHtml), /Loading…/);

    const hydrated = await hydrate(t, '/run/1', ownerHtml, asha);
    assert.deepEqual(hydrated.errors, []);
    assert.deepEqual(hydrated.requests, []);
    assert.equal(hydrated.document.querySelector('#run').textContent, "H200 · asha's run");
  });

  test('an anonymous .ownerOnly page asks the browser to sign in', async t => {
    const html = await (await get('/run/1')).text();
    const {document, requests, errors, waitFor} = await hydrate(t, '/run/1', html);
    await waitFor(() => document.body.textContent.includes('Sign in to see this.'), 'the sign-in notice');
    assert.deepEqual(requests, ['GET /views/run/1']);
    assert.equal(document.querySelector('[role=alert] a').getAttribute('href'), '/sign-in?next=%2Frun%2F1');
    assert.deepEqual(errors, []);
  });

  test('overlapping URL keys fail SSR collect with a diagnostic', async () => {
    const response = await get('/overlap');
    const body = await response.text();
    assert.equal(response.status, 500);
    assert.equal(response.headers.get('cache-control'), 'private, no-store');
    assert.match(body, /SSR collect failed for \/overlap: views on this page share the URL parameters order, dir, limit, cursor/);
    assert.match(body, /search/);
  });

  test('an ExternalCap command runs from the hydrated page as the gateway user', async t => {
    const html = await (await get('/simulate', asha)).text();
    const {app, document, requests, errors, waitFor, press} = await hydrate(t, '/simulate', html, asha);
    assert.deepEqual(errors, []);
    await press(document.querySelector('button'));
    await waitFor(() => document.querySelector('#saved'), 'the saved run link');
    const href = document.querySelector('#saved').getAttribute('href');
    assert.match(href, /^\/run\/\d+$/);
    await act(async () => app.navigate(href));
    await waitFor(() => document.querySelector('#run'), 'the saved run');
    assert.equal(document.querySelector('#run').textContent, 'B200 · from the browser · simulated on B200');
    assert.deepEqual(requests, ['POST /runs', `GET /views${href}`]);
    // The new run is private to asha, in SSR as over HTTP.
    assert.match(markupOf(await (await get(href, bo)).text()), /Run not found/);
    assert.match(markupOf(await (await get(href, asha)).text()), /simulated on B200/);
  });

  test('an anonymous command is refused and links to sign-in', async t => {
    const html = await (await get('/simulate')).text();
    const {document, waitFor, press} = await hydrate(t, '/simulate', html);
    await press(document.querySelector('button'));
    await waitFor(() => document.querySelector('#simulation a'), 'the sign-in link');
    assert.equal(document.querySelector('#simulation a').getAttribute('href'), '/sign-in?next=%2Fsimulate');
  });
});
