// LR-2 (THE-291): the golden spec's pages (`spec/Pages/FrontPage.lean`, `spec/Pages/Playground.lean`),
// compiled with LeanJS and mounted as one `App` over the generated client for the spec's `api`.
// Views read and write their own query parameters; tabs, sorting, filters and paging reset the
// cursor; `useCommand` streams `SimulateKernel`'s progress and cancels; `versionAhead` says retry.
import test from 'node:test';
import assert from 'node:assert/strict';
import {copyFile, mkdir, readFile, writeFile} from 'node:fs/promises';
import {JSDOM} from 'jsdom';
import {action} from '../../engine/runtime/actions.mjs';
import {createContractInterpreter} from '../../engine/adapters/leanjs-contract.mjs';
import {CallFailure} from '#leancontract/Fetch.mjs';
const {window} = new JSDOM('<!doctype html><html><body></body></html>');
Object.assign(globalThis, {window, document: window.document, HTMLElement: window.HTMLElement, IS_REACT_ACT_ENVIRONMENT: true});
const React = await import('react');
const {createRoot} = await import('react-dom/client');
const {mountElement, ctor} = await import('../../engine/adapters/leanjs-react.mjs');
const program = await import('./generated/declarative.mjs');
// The Playground's editors are the frozen `leanreact.code_editor` foreign, registered as an app bundle does.
const staged = new URL('./generated/staged-declarative/', import.meta.url);
await mkdir(new URL('runtime/', staged), {recursive: true});
await copyFile(new URL('../../adapters/server/browser/CodeEditor.mjs', import.meta.url), new URL('CodeEditor.mjs', staged));
await writeFile(new URL('runtime/leanjs-react.mjs', staged),
  'export * from ' + JSON.stringify(new URL('../../engine/adapters/leanjs-react.mjs', import.meta.url).href) + ';\n');
(await import(new URL('CodeEditor.mjs', staged))).registerCodeEditor();
const generated = await import('./generated/tsim/operations.mjs');
const fixtures = JSON.parse(await readFile(new URL('./generated/declarative.json', import.meta.url), 'utf8'));
const unit = ctor('PUnit.unit');
const none = ctor('Option.none');
const settle = () => React.act(async () => {for (let i = 0; i < 8; i++) await new Promise(r => setTimeout(r, 0));});
const deferred = () => {let resolve; const promise = new Promise(done => {resolve = done;}); return {promise, resolve};};

const ok = value => ({body: {ok: value}});
const simulate = generated.operations.SimulateKernel;
// Each view answers from the real in-memory outputs `GenerateDeclarative.lean` wrote.
function views(url) {
  const {pathname, searchParams: q} = new URL(url, 'http://app.test');
  if (pathname === '/views/benchmarks') {
    const key = q.get('limit') === '2' ? (q.get('cursor') ? 'H200.limit2.next' : 'H200.limit2') : q.get('hardware');
    return ok(fixtures.benchmarks[key] ?? fixtures.benchmarks.B300);
  }
  if (pathname === '/views/kernels') return ok(q.get('family') === 'gemm' ? fixtures.catalog.gemm : fixtures.catalog.all);
  if (pathname.startsWith('/views/seed/')) return ok(pathname.endsWith('/rmsnorm-a') ? fixtures.seed : {tag: 'none'});
  return {status: 404, body: {tag: 'protocol', code: 'route.not_found'}};
}

// The generated client over a fake `fetch`; commands go to `onCommand` (progress and abort).
function server({read = views, onCommand} = {}) {
  const requests = [], commands = [];
  const http = generated.createClient({fetch: async (url, init) => {
    requests.push({url, method: init.method});
    const {status = 200, body} = await read(url);
    return {status, text: async () => JSON.stringify(body)};
  }});
  const client = {operations: http.operations ?? generated.operations,
    call(identity, input, options = {}) {
      if (identity.name === 'SimulateKernel' || identity.name === 'AcceptTos') {
        const command = {identity, input, ...options, settle: deferred()};
        commands.push(command);
        return onCommand ? onCommand(command) : command.settle.promise;
      }
      return http.call(identity, input, options);
    }};
  const interpreter = createContractInterpreter({program, client});
  const requestClient = request => createContractInterpreter({program, client, request});
  const streamClient = (request, onProgress) => createContractInterpreter({program, client, request, onProgress});
  return {requests, commands, interpreter, requestClient, streamClient};
}

function shell(events) {
  return program['Declarative.shellProps'](0n, action(() => 0n),
    error => action(() => {events.push(['framework', error.tag]); return unit;}),
    path => action(() => {events.push(['navigate', path]); return unit;}),
    action(() => {events.push(['authenticated']); return unit;}),
    path => action(() => {events.push(['replace', path]); return unit;}));
}
async function mountApp(srv, location) {
  const events = [];
  const descriptor = program['Declarative.appComponent'](srv.interpreter, srv.requestClient, srv.streamClient);
  const element = at => mountElement(descriptor, program['Declarative.appProps'](shell(events), at, none));
  const container = document.createElement('div'); document.body.append(container);
  const root = createRoot(container);
  await React.act(() => root.render(element(location)));
  await settle();
  return {container, events,
    // Follow the app's own history replacement, as the browser host does.
    follow: async () => {await React.act(() => root.render(element(events.at(-1)[1]))); await settle();},
    render: async at => {await React.act(() => root.render(element(at))); await settle();},
    close: async () => {await React.act(() => root.unmount()); container.remove();}};
}
const buttonNamed = (container, label) => [...container.querySelectorAll('button')].find(b => b.textContent === label);
const press = async (container, label) => {
  const button = buttonNamed(container, label); assert.ok(button, `button ${label}`);
  await React.act(() => button.dispatchEvent(new window.MouseEvent('click', {bubbles: true}))); await settle();
};
const choose = async (container, label, value) => {
  const select = container.querySelector(`select[aria-label="${label}"]`); assert.ok(select, `select ${label}`);
  await React.act(() => {
    Object.getOwnPropertyDescriptor(window.HTMLSelectElement.prototype, 'value').set.call(select, value);
    select.dispatchEvent(new window.Event('change', {bubbles: true}));
  });
  await settle();
};
const section = (container, title) => container.querySelector(`section[aria-label="${title}"]`);
const query = url => Object.fromEntries(new URL(url, 'http://app.test').searchParams);

test('the front page reads its views from their own query parameters, bank under bank.', async () => {
  const srv = server();
  const app = await mountApp(srv, '/?hardware=B200&order=actualNs&bank.family=gemm');
  try {
    const bench = srv.requests.find(r => r.url.startsWith('/views/benchmarks'));
    assert.deepEqual(query(bench.url), {hardware: 'B200', order: 'actualNs', dir: 'asc', limit: '40'});
    const bank = srv.requests.find(r => r.url.startsWith('/views/kernels'));
    assert.deepEqual(query(bank.url), {family: 'gemm', order: 'slug', dir: 'asc', limit: '40'});
    assert.match(section(app.container, 'Benchmarks').textContent, /RMSNorm A/);
    assert.match(section(app.container, 'Benchmarks').textContent, /1 result/);
    assert.match(section(app.container, 'Kernel bank').textContent, /GEMM B/);
    assert.doesNotMatch(section(app.container, 'Kernel bank').textContent, /Attention C/);
    assert.equal(buttonNamed(app.container, 'B200').getAttribute('aria-pressed'), 'true');
    assert.equal(app.container.querySelector('select[aria-label="Family"]').value, 'gemm');
    // A tab replaces the history entry; the bank's parameters keep their place.
    await press(app.container, 'B300');
    assert.deepEqual(app.events.at(-1), ['replace', '/?bank.family=gemm&hardware=B300&order=actualNs']);
    await app.follow();
    assert.equal(query(srv.requests.at(-1).url).hardware, 'B300');
    assert.match(section(app.container, 'Benchmarks').textContent, /0 results/);
    // Sorting: the active key flips, another key sorts ascending.
    await press(app.container, 'Actual');
    assert.deepEqual(app.events.at(-1), ['replace', '/?bank.family=gemm&hardware=B300&order=actualNs&dir=desc']);
    await app.follow();
    assert.equal(app.container.querySelector('th[aria-sort="descending"]').textContent, 'Actual');
    await press(app.container, 'Simulated');
    assert.deepEqual(app.events.at(-1), ['replace', '/?bank.family=gemm&hardware=B300&order=simulatedNs']);
    // The filter bar: All clears the prefixed parameter (from the app's latest location).
    await choose(app.container, 'Family', '');
    assert.deepEqual(app.events.at(-1), ['replace', '/?hardware=B300&order=simulatedNs']);
    assert.ok(!app.events.some(([kind]) => kind === 'navigate'), 'views never push history');
  } finally {await app.close();}
});

test('paging writes the cursor; a tab, sort or filter change resets it', async () => {
  const srv = server();
  const app = await mountApp(srv, '/?hardware=H200&limit=2');
  try {
    assert.match(section(app.container, 'Benchmarks').textContent, /3 results/);
    await press(app.container, 'Next page');
    const next = `/?hardware=H200&limit=2&cursor=${fixtures.cursor}`;
    assert.deepEqual(app.events.at(-1), ['replace', next]);
    await app.follow();
    assert.equal(query(srv.requests.at(-1).url).cursor, fixtures.cursor);
    assert.match(section(app.container, 'Benchmarks').textContent, /GEMM B/);
    assert.ok(buttonNamed(app.container, 'First page'));
    await press(app.container, 'B200');
    assert.deepEqual(app.events.at(-1), ['replace', '/?hardware=B200&limit=2']);
    await app.render(next);
    await press(app.container, 'Error');
    assert.deepEqual(app.events.at(-1), ['replace', '/?hardware=H200&dir=desc&limit=2']);
    await app.render(`/?bank.limit=1&bank.cursor=${fixtures.cursor}`);
    await choose(app.container, 'Origin', 'liger');
    assert.deepEqual(app.events.at(-1), ['replace', '/?bank.origin=liger&bank.limit=1']);
  } finally {await app.close();}
});

test('a version-ahead read says to retry shortly, and Retry reads again', async () => {
  let ahead = true;
  const srv = server({read: url => url.startsWith('/views/benchmarks') && ahead
    ? {status: 503, body: {tag: 'protocol', code: 'storage.version_ahead'}} : views(url)});
  const app = await mountApp(srv, '/');
  try {
    const alert = section(app.container, 'Benchmarks').querySelector('[role=alert]');
    assert.match(alert.textContent, /newer version of the app/);
    ahead = false;
    await press(section(app.container, 'Benchmarks'), 'Retry');
    assert.match(section(app.container, 'Benchmarks').textContent, /Attention C/);
    assert.equal(srv.requests.filter(r => r.url.startsWith('/views/benchmarks')).length, 2);
  } finally {await app.close();}
});

test('useCommand streams SimulateKernel progress, cancels, and gates on sign-in and terms', async () => {
  const srv = server();
  const app = await mountApp(srv, '/playground/k/rmsnorm-a?hardware=B200');
  try {
    assert.match(srv.requests[0].url, /^\/views\/seed\/rmsnorm-a$/);
    assert.ok(buttonNamed(app.container, 'Simulate'), 'the workbench renders once the seed is ready');
    assert.equal(app.container.querySelector('select[aria-label="Hardware"]').value, 'B200');
    await press(app.container, 'Simulate');
    const [run] = srv.commands;
    assert.equal(run.identity.name, 'SimulateKernel');
    assert.equal(run.input.draft.hardware.tag, 'B200', 'the draft seeded from ?hardware=B200');
    assert.equal(typeof run.onProgress, 'function', 'the endpoint progress codec streams frames');
    // Frames are drained through a promise chain: let it run inside act.
    await React.act(async () => {run.onProgress(fixtures.stage); await new Promise(r => setTimeout(r, 0));});
    await settle();
    assert.match(app.container.textContent, /Simulating… Compiling/);
    await press(app.container, 'Cancel');
    assert.equal(run.signal.aborted, true);
    assert.doesNotMatch(app.container.textContent, /Simulating/);
    // Signed out: the gateway's sign-in path, back to this page.
    await press(app.container, 'Simulate');
    await React.act(async () => srv.commands.at(-1).settle.resolve(Promise.reject(new CallFailure('unauthenticated', 'auth.required'))));
    await settle();
    const link = [...app.container.querySelectorAll('a')].find(a => a.textContent === 'Sign in to simulate');
    assert.equal(link?.getAttribute('href'), '/auth/sign-in?next=%2Fplayground%2Fk%2Frmsnorm-a%3Fhardware%3DB200');
    // Terms first: the domain error offers to accept and run.
    await press(app.container, 'Simulate');
    await React.act(async () => srv.commands.at(-1).settle.resolve({ok: false, error: simulate.error.decode(fixtures.tosRequired, [])}));
    await settle();
    assert.ok(buttonNamed(app.container, 'Accept terms and run'));
    await press(app.container, 'Simulate');
    await React.act(async () => srv.commands.at(-1).settle.resolve({ok: true, value: simulate.output.decode(fixtures.receipt, [])}));
    await settle();
    assert.equal([...app.container.querySelectorAll('a')].find(a => a.textContent === 'Saved · permalink')?.getAttribute('href'),
      '/playground/run/7');
  } finally {await app.close();}
});

test('two views sharing URL parameters are shown as an error', async () => {
  const srv = server();
  const app = await mountApp(srv, '/overlap');
  try {
    const alert = [...app.container.querySelectorAll('[role=alert]')].find(node => /share URL parameters/.test(node.textContent));
    assert.ok(alert, 'overlap alert');
    assert.match(alert.textContent, /family, origin, order, dir, limit, cursor/);
  } finally {await app.close();}
});
