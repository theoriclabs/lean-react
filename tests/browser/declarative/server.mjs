// The backend of the LR-2 declarative E2E (`tests/browser/declarative.spec.mjs`), started by
// `playwright.config.mjs`. It serves the bundle `scripts/build-declarative.mjs` wrote (every page
// path gets the HTML shell). The spec's published views are answered from the real in-memory
// outputs `tests/domain/GenerateDeclarative.lean` wrote: one per hardware × order × direction, so a
// sort really reorders rows. A request with no fixture is answered 500 and logged under `missing`.
// `SimulateKernel` is a held `text/event-stream` reply the spec drives frame by frame:
//   POST /__e2e/reset                   forget requests and scripted replies, end open streams
//   POST /__e2e/next-run {reply}        script the next SimulateKernel reply: hold (default),
//                                       unauthenticated, tosRequired
//   POST /__e2e/progress {stage}        send a progress frame (a `SimStage` Lean encoded) on the open stream
//   POST /__e2e/finish {result}         end the open stream: success (a profiled receipt), rateLimited
//   GET  /__e2e/state                   requests, runs (input, aborted, finished), missing fixtures
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';

const port = Number(process.env.PORT ?? 4174);
const root = new URL('../../../', import.meta.url);
const bundle = new URL('tests/browser/generated/declarative/', root);
const fixtureFile = new URL('tests/domain/generated/declarative.json', root);

let data;
try { data = JSON.parse(await readFile(fixtureFile, 'utf8')); }
catch (error) { throw new Error(`${fileURLToPath(fixtureFile)}: ${error.message}. Run node scripts/build-declarative.mjs first.`); }
if (!data.e2e) throw new Error('declarative.json has no e2e fixtures. Run node scripts/build-declarative.mjs.');
const fixtures = { ...data.e2e, tosRequired: data.tosRequired };
for (const file of ['app.js', 'app.js.map']) {
  try { await readFile(new URL(file, bundle)); }
  catch { throw new Error(`Missing ${fileURLToPath(new URL(file, bundle))}. Run node scripts/build-declarative.mjs first.`); }
}

const html = `<!doctype html>
<html lang="en">
  <head><meta charset="utf-8"><title>LeanReact declarative pages (E2E)</title></head>
  <body><div id="root"></div><script type="module" src="/__e2e/app.js"></script></body>
</html>
`;

let state;
function reset() {
  for (const run of state?.runs ?? []) if (!run.finished) run.response.end();
  state = { requests: [], runs: [], replies: [], missing: [] };
}
reset();

const send = (response, status, body, headers = {}) => {
  response.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store', ...headers });
  response.end(JSON.stringify(body));
};
const missing = (response, what) => {
  state.missing.push(what);
  send(response, 500, { error: 'internal' });
};
async function body(request) {
  let text = '';
  for await (const chunk of request) text += chunk;
  return text ? JSON.parse(text) : null;
}
const frame = (event, data) => `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
const openRun = () => state.runs.findLast(run => !run.finished);

/** Each view's answer, keyed by its query parameters as the generated client sends them. */
function view(pathname, query) {
  const has = name => query.has(name);
  if (pathname === '/views/benchmarks') {
    const [hardware, order, dir, limit] = ['hardware', 'order', 'dir', 'limit'].map(name => query.get(name));
    if (limit === '2' && order === 'absErrorBps' && dir === 'asc') {
      if (!has('cursor')) return fixtures.limit2[hardware];
      return hardware === 'H200' && query.get('cursor') === fixtures.limit2.H200.nextCursor.value ? fixtures.limit2['H200.next'] : undefined;
    }
    return limit === '40' && !has('cursor') ? fixtures.benchmarks[`${hardware}.${order}.${dir}`] : undefined;
  }
  if (pathname === '/views/kernels') {
    if (query.get('order') !== 'slug' || query.get('dir') !== 'asc' || query.get('limit') !== '40' || has('cursor')) return undefined;
    return fixtures.catalog[`${query.get('family') ?? ''}|${query.get('origin') ?? ''}`];
  }
  const seed = /^\/views\/seed\/([^/]+)$/.exec(pathname);
  if (seed) return fixtures.seeds[decodeURIComponent(seed[1])] ?? { tag: 'none' };
  return undefined;
}

async function simulate(request, response, input) {
  const reply = state.replies.shift() ?? 'hold';
  const run = { id: state.runs.length + 1, input, reply, stream: false, aborted: false, finished: false, frames: [], response };
  state.runs.push(run);
  if (reply === 'unauthenticated') { run.finished = true; return send(response, 401, { error: 'unauthorized' }); }
  if (reply === 'tosRequired') { run.finished = true; return send(response, 422, { error: fixtures.tosRequired }); }
  if (!(request.headers.accept ?? '').includes('text/event-stream')) {
    run.finished = true;
    return send(response, 406, { error: 'badRequest' });
  }
  run.stream = true;
  response.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-store', connection: 'keep-alive' });
  response.write(': held until /__e2e/progress or /__e2e/finish\n\n');
  // The browser aborting the fetch (Cancel) closes the connection before a terminal frame.
  response.on('close', () => {
    if (!run.finished) { run.aborted = true; run.finished = true; }
  });
}

async function control(pathname, request, response) {
  if (pathname === '/__e2e/state') {
    return send(response, 200, { requests: state.requests, missing: state.missing,
      runs: state.runs.map(({ response: _, ...run }) => run) });
  }
  const input = await body(request);
  if (pathname === '/__e2e/reset') { reset(); return send(response, 200, { ok: true }); }
  if (pathname === '/__e2e/next-run') { state.replies.push(input.reply); return send(response, 200, { ok: true }); }
  const run = openRun();
  if (!run?.stream) return send(response, 409, { error: 'no open SimulateKernel stream' });
  if (pathname === '/__e2e/progress') {
    // Only a `SimStage` as Lean's codec encodes it (`e2e.stages`) goes on the wire.
    const stage = fixtures.stages.find(encoded => JSON.stringify(encoded) === JSON.stringify(input.stage));
    if (stage === undefined) return send(response, 400, { error: `not an encoded SimStage: ${JSON.stringify(input.stage)}` });
    run.frames.push(stage);
    run.response.write(frame('progress', stage));
    return send(response, 200, { ok: true, run: run.id });
  }
  if (pathname === '/__e2e/finish') {
    if (input.result !== 'success' && fixtures[input.result] === undefined)
      return send(response, 400, { error: `no encoded SimError ${input.result}` });
    const terminal = input.result === 'success'
      ? frame('result', { status: 200, body: { ok: fixtures.receipt } })
      : frame('error', { status: 422, body: { error: fixtures[input.result] } });
    run.finished = true;
    run.response.end(terminal);
    return send(response, 200, { ok: true, run: run.id });
  }
  return send(response, 404, { error: 'notFound' });
}

const server = createServer(async (request, response) => {
  try {
    const url = new URL(request.url, `http://127.0.0.1:${port}`);
    const { pathname } = url;
    if (pathname.startsWith('/__e2e/') && !pathname.startsWith('/__e2e/app.js')) return await control(pathname, request, response);
    if (pathname === '/__e2e/app.js' || pathname === '/__e2e/app.js.map') {
      const file = await readFile(new URL(pathname.slice('/__e2e/'.length), bundle));
      response.writeHead(200, { 'content-type': pathname.endsWith('.js') ? 'text/javascript; charset=utf-8' : 'application/json',
        'cache-control': 'no-store' });
      return response.end(file);
    }
    if (pathname.startsWith('/views/') || pathname === '/runs' || pathname === '/tos') {
      const input = request.method === 'POST' ? await body(request) : null;
      state.requests.push({ method: request.method, path: pathname, query: Object.fromEntries(url.searchParams),
        accept: request.headers.accept ?? '', input });
      if (pathname === '/runs' && request.method === 'POST') return await simulate(request, response, input);
      if (pathname === '/tos' && request.method === 'POST') return send(response, 200, { ok: null });
      if (request.method !== 'GET') return send(response, 404, { error: 'notFound' });
      const answer = view(pathname, url.searchParams);
      return answer === undefined ? missing(response, `${pathname}${url.search}`) : send(response, 200, { ok: answer });
    }
    if (pathname === '/favicon.ico') { response.writeHead(204); return response.end(); }
    if (request.method !== 'GET') return send(response, 404, { error: 'notFound' });
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    response.end(html);
  } catch (error) {
    console.error(error);
    if (!response.headersSent) send(response, 500, { error: 'internal' });
    else response.end();
  }
});
server.listen(port, '127.0.0.1', () => console.log(`LeanReact declarative E2E: http://127.0.0.1:${port}`));
