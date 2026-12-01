// LR-4 (THE-293): the v0.6 declarative pages in a real browser. The golden spec's `FrontPage` and
// `Playground` (plus `/draft`, a `useDraft` test page) run as LeanJS in Chromium against
// `tests/browser/declarative/server.mjs`: real `fetch`, a real `text/event-stream` for
// `SimulateKernel`, the real History API. Build with `node scripts/build-declarative.mjs`.
import { test, expect } from '@playwright/test';

const origin = 'http://127.0.0.1:4174';
test.use({ baseURL: origin });

const control = async (path, body) => {
  const response = await fetch(`${origin}/__e2e/${path}`, body === undefined ? {} :
    { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
  expect(response.ok, `/__e2e/${path}`).toBe(true);
  return response.json();
};
const serverState = () => control('state');
const viewRequests = async name => (await serverState()).requests.filter(r => r.path === `/views/${name}`);

/** Page errors and console errors, checked empty after each test. A test that provokes a failure
reply allows Chrome's network log line for that status (`allowStatus`), and nothing else. */
let problems, allowed;
const allowStatus = status => allowed.push(`Failed to load resource: the server responded with a status of ${status} `);
test.beforeEach(async ({ page }) => {
  await control('reset', {});
  problems = [];
  allowed = [];
  page.on('pageerror', error => problems.push(`pageerror: ${error.message}`));
  page.on('console', message => {
    if (message.type() === 'error' && !allowed.some(prefix => message.text().startsWith(prefix)))
      problems.push(`console: ${message.text()}`);
  });
});
test.afterEach(async () => {
  expect(problems).toEqual([]);
  // Every read the app made had a real view output behind it.
  expect((await serverState()).missing).toEqual([]);
});

const pathOf = page => { const url = new URL(page.url()); return url.pathname + url.search; };
const historyLength = page => page.evaluate(() => window.history.length);
const lastEvent = page => page.evaluate(() => window.__declarative.events.at(-1));
const region = (page, name) => page.getByRole('region', { name, exact: true });
const firstCells = section => section.locator('tbody tr td:first-child');

test('a tab switch replaces ?hardware=… in place and resets the cursor', async ({ page }) => {
  await page.goto('/?hardware=H200&limit=2');
  const bench = region(page, 'Benchmarks');
  await expect(bench).toContainText('3 results');
  await expect(firstCells(bench)).toHaveText(['Attention C', 'RMSNorm A']);
  await expect(page.getByRole('button', { name: 'H200', exact: true })).toHaveAttribute('aria-pressed', 'true');
  const entries = await historyLength(page);

  // Next page writes the view's own cursor parameter.
  await bench.getByRole('button', { name: 'Next page' }).click();
  await expect(page).toHaveURL(/\/\?hardware=H200&limit=2&cursor=v2\./);
  await expect(firstCells(bench)).toHaveText(['GEMM B']);
  await expect(bench.getByRole('button', { name: 'First page' })).toBeVisible();

  // A tab keeps `limit`, drops the cursor, and replaces the history entry.
  await page.getByRole('button', { name: 'B200', exact: true }).click();
  await expect(page).toHaveURL(`${origin}/?hardware=B200&limit=2`);
  expect(await lastEvent(page)).toEqual(['replace', '/?hardware=B200&limit=2']);
  await expect(page.getByRole('button', { name: 'B200', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('button', { name: 'H200', exact: true })).toHaveAttribute('aria-pressed', 'false');
  await expect(firstCells(bench)).toHaveText(['RMSNorm A']);
  await expect(bench).toContainText('1 result');
  await expect(bench.getByRole('button', { name: 'First page' })).toHaveCount(0);
  const b200 = (await viewRequests('benchmarks')).filter(r => r.query.hardware === 'B200');
  expect(b200.length).toBeGreaterThan(0);
  expect(b200.every(r => !('cursor' in r.query) && r.query.limit === '2')).toBe(true);

  await page.getByRole('button', { name: 'B300', exact: true }).click();
  await expect(page).toHaveURL(`${origin}/?hardware=B300&limit=2`);
  await expect(bench).toContainText('0 results');
  // Paging and tabs never pushed: the history has exactly the entries it had on arrival.
  expect(await historyLength(page)).toBe(entries);
  expect((await page.evaluate(() => window.__declarative.events)).every(([kind]) => kind === 'replace')).toBe(true);
});

test('a sort header click toggles order/dir in the URL and re-renders the rows in that order', async ({ page }) => {
  await page.goto('/?hardware=H200');
  const bench = region(page, 'Benchmarks');
  // The view's default order (absErrorBps, ascending) stays out of the address.
  await expect(firstCells(bench)).toHaveText(['Attention C', 'RMSNorm A', 'GEMM B']);
  const entries = await historyLength(page);

  await bench.getByRole('button', { name: 'Actual', exact: true }).click();
  await expect(page).toHaveURL(`${origin}/?hardware=H200&order=actualNs`);
  await expect(firstCells(bench)).toHaveText(['RMSNorm A', 'GEMM B', 'Attention C']);
  await expect(bench.locator('th[aria-sort="ascending"]')).toHaveText('Actual');

  // The active key flips its direction.
  await bench.getByRole('button', { name: 'Actual', exact: true }).click();
  await expect(page).toHaveURL(`${origin}/?hardware=H200&order=actualNs&dir=desc`);
  await expect(firstCells(bench)).toHaveText(['Attention C', 'GEMM B', 'RMSNorm A']);
  await expect(bench.locator('th[aria-sort="descending"]')).toHaveText('Actual');

  // Another key sorts ascending again (the default direction is left out).
  await bench.getByRole('button', { name: 'Simulated', exact: true }).click();
  await expect(page).toHaveURL(`${origin}/?hardware=H200&order=simulatedNs`);
  await expect(firstCells(bench)).toHaveText(['RMSNorm A', 'GEMM B', 'Attention C']);
  await expect(bench.locator('th[aria-sort="ascending"]')).toHaveText('Simulated');

  const last = (await viewRequests('benchmarks')).at(-1);
  expect(last.query).toEqual({ hardware: 'H200', order: 'simulatedNs', dir: 'asc', limit: '40' });
  expect(await historyLength(page)).toBe(entries);
});

test('facet filters write the bank view\'s prefixed parameters (?bank.family=…)', async ({ page }) => {
  await page.goto('/?hardware=H200');
  const bank = region(page, 'Kernel bank');
  const family = bank.getByRole('combobox', { name: 'Family' });
  const origins = bank.getByRole('combobox', { name: 'Origin' });
  await expect(firstCells(bank)).toHaveText(['Attention C', 'GEMM B', 'RMSNorm A']);
  await expect(family).toHaveValue('');

  await family.selectOption('gemm');
  await expect(page).toHaveURL(`${origin}/?hardware=H200&bank.family=gemm`);
  await expect(firstCells(bank)).toHaveText(['GEMM B']);
  expect((await viewRequests('kernels')).at(-1).query).toEqual({ family: 'gemm', order: 'slug', dir: 'asc', limit: '40' });
  // The benchmarks view is untouched by the bank's filter.
  await expect(page.getByRole('button', { name: 'H200', exact: true })).toHaveAttribute('aria-pressed', 'true');

  // "All" clears the parameter; another facet writes its own.
  await family.selectOption('');
  await expect(page).toHaveURL(`${origin}/?hardware=H200`);
  await expect(firstCells(bank)).toHaveText(['Attention C', 'GEMM B', 'RMSNorm A']);
  await origins.selectOption('liger');
  await expect(page).toHaveURL(`${origin}/?hardware=H200&bank.origin=liger`);
  await expect(firstCells(bank)).toHaveText(['RMSNorm A']);

  // A deep link reads the prefixed parameter back into the control.
  await page.goto('/?bank.family=attention');
  await expect(family).toHaveValue('attention');
  await expect(firstCells(bank)).toHaveText(['Attention C']);
});

test('useDraft keeps dirty edits across seed changes and resets to the current seed', async ({ page }) => {
  await page.goto('/draft?hardware=B200');
  const draft = region(page, 'Draft');
  const hardware = draft.getByRole('combobox', { name: 'Hardware' });
  const dsl = draft.getByRole('combobox', { name: 'Kernel DSL' });
  const status = draft.getByRole('status');
  const problemsList = draft.getByRole('list', { name: 'Problems' }).getByRole('listitem');
  await expect(hardware).toHaveValue('B200');
  await expect(status).toHaveText('Matches the seed');
  const entries = await historyLength(page);

  // A clean draft follows its seed; the seed buttons push history entries.
  await page.getByRole('button', { name: 'Seed B300' }).click();
  await expect(page).toHaveURL(`${origin}/draft?hardware=B300`);
  expect(await historyLength(page)).toBe(entries + 1);
  await expect(hardware).toHaveValue('B300');
  await expect(status).toHaveText('Matches the seed');

  // An edit makes it dirty; a new seed then keeps the user's values.
  await dsl.selectOption('cuda');
  await expect(status).toHaveText('Unsaved edits');
  await page.getByRole('button', { name: 'Seed H200' }).click();
  await expect(page).toHaveURL(`${origin}/draft?hardware=H200`);
  await expect(hardware).toHaveValue('B300');
  await expect(dsl).toHaveValue('cuda');
  await expect(status).toHaveText('Unsaved edits');
  // Back (popstate) changes the seed again; the edits survive that too.
  await page.goBack();
  await expect(page).toHaveURL(`${origin}/draft?hardware=B300`);
  await expect(dsl).toHaveValue('cuda');
  await expect(status).toHaveText('Unsaved edits');

  // The rules run on every edit: GB300 is not calibrated yet.
  await expect(problemsList).toHaveCount(0);
  await hardware.selectOption('GB300');
  await expect(problemsList).toHaveText(['GB300 calibration is pending.']);

  // Reset returns to the current seed (B300 after Back), clean and valid.
  await draft.getByRole('button', { name: 'Reset' }).click();
  await expect(hardware).toHaveValue('B300');
  await expect(dsl).toHaveValue('triton');
  await expect(status).toHaveText('Matches the seed');
  await expect(problemsList).toHaveCount(0);
  // Clean again, so it follows the next seed.
  await page.getByRole('button', { name: 'Seed H200' }).click();
  await expect(hardware).toHaveValue('H200');
  await expect(status).toHaveText('Matches the seed');
});

test('useCommand streams live progress frames, cancels the request, then renders the profile', async ({ page }) => {
  await page.goto('/playground/k/rmsnorm-a?hardware=B200');
  const simulate = page.getByRole('button', { name: 'Simulate', exact: true });
  await expect(simulate).toBeVisible();
  await expect(page.getByRole('combobox', { name: 'Hardware' })).toHaveValue('B200');
  await expect(page.getByRole('textbox', { name: 'Kernel source' })).toHaveValue('// rmsnorm-a');
  await expect(page.getByRole('textbox', { name: 'Launch manifest' })).toHaveValue('{}');

  await simulate.click();
  await expect(page.getByRole('button', { name: 'Cancel' })).toBeVisible();
  await expect(page.getByText('Simulating…')).toBeVisible();
  let [run] = (await serverState()).runs;
  expect(run.input.draft).toMatchObject({ hardware: 'B200', dsl: 'triton', source: '// rmsnorm-a' });
  const request = (await serverState()).requests.find(r => r.path === '/runs');
  expect(request.accept).toContain('text/event-stream');

  // Each frame shows as it arrives, while the request is still open.
  await control('progress', { stage: 'compiling' });
  await expect(page.getByText('Simulating… Compiling')).toBeVisible();
  await control('progress', { stage: 'executing' });
  await expect(page.getByText('Simulating… Executing')).toBeVisible();

  // Cancel aborts the fetch: the server sees the stream closed before any terminal frame.
  await page.getByRole('button', { name: 'Cancel' }).click();
  await expect(page.getByText('Simulating…')).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Cancel' })).toHaveCount(0);
  await expect.poll(async () => (await serverState()).runs[0].aborted).toBe(true);
  [run] = (await serverState()).runs;
  expect(run.frames).toEqual(['compiling', 'executing']);
  await expect(simulate).toBeEnabled();

  // A second run streams to its result: the permalink and the four profiler views.
  await simulate.click();
  await expect(page.getByRole('button', { name: 'Cancel' })).toBeVisible();
  await control('progress', { stage: 'profiling' });
  await expect(page.getByText('Simulating… Profiling')).toBeVisible();
  await control('finish', { result: 'success' });
  await expect(page.getByRole('link', { name: 'Saved · permalink' })).toHaveAttribute('href', '/playground/run/7');
  await expect(page.getByText('Simulating…')).toHaveCount(0);
  const runs = (await serverState()).runs;
  expect(runs.map(r => [r.aborted, r.finished])).toEqual([[true, true], [false, true]]);

  const views = page.getByRole('group', { name: 'Profiler view' });
  await expect(views.getByRole('button', { name: 'summary' })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByText('Cycles')).toBeVisible();
  await views.getByRole('button', { name: 'stalls' }).click();
  await expect(page.getByRole('img', { name: 'Stall breakdown' })).toContainText('Memory dependency');
  await views.getByRole('button', { name: 'hotspots' }).click();
  const hotspots = page.getByRole('table', { name: 'Hotspot trace' });
  await expect(hotspots).toContainText('LDG.E.128');
  await expect(hotspots).toContainText('48,210');
  await views.getByRole('button', { name: 'resources' }).click();
  await expect(page.getByText('Registers')).toBeVisible();
  await expect(page.getByText('Occupancy')).toBeVisible();
});

test('command failures: sign-in link, terms gate, closed domain errors, and the submit shortcut', async ({ page }) => {
  await page.goto('/playground/k/rmsnorm-a?hardware=B200');
  const simulate = page.getByRole('button', { name: 'Simulate', exact: true });
  await expect(simulate).toBeVisible();

  allowStatus(401);
  allowStatus(422);
  // Signed out: the gateway's sign-in path, back to this page.
  await control('next-run', { reply: 'unauthenticated' });
  await simulate.click();
  await expect(page.getByRole('link', { name: 'Sign in to simulate' }))
    .toHaveAttribute('href', '/auth/sign-in?next=%2Fplayground%2Fk%2Frmsnorm-a%3Fhardware%3DB200');

  // Terms first: accepting posts /tos, then runs again.
  await control('next-run', { reply: 'tosRequired' });
  await simulate.click();
  const accept = page.getByRole('button', { name: 'Accept terms and run' });
  await expect(accept).toBeVisible();
  await accept.click();
  await expect(page.getByRole('button', { name: 'Cancel' })).toBeVisible();
  const posts = (await serverState()).requests.filter(r => r.method === 'POST').map(r => [r.path, r.input]);
  expect(posts.slice(-2)).toEqual([['/tos', { version: '2026-11-29' }],
    ['/runs', { draft: { hardware: 'B200', dsl: 'triton', manifest: '{}', source: '// rmsnorm-a' } }]]);
  // A closed domain error from the stream shows its own copy.
  await control('finish', { result: 'rateLimited' });
  await expect(page.getByText('TSim is busy. Try again shortly.')).toBeVisible();

  // Cmd/Ctrl+Enter in the kernel source submits the edited draft; live rules gate it.
  const source = page.getByRole('textbox', { name: 'Kernel source' });
  await source.fill('');
  await expect(page.getByText('Enter a kernel of at most 64 KiB.')).toBeVisible();
  await source.fill('// tuned kernel');
  await expect(page.getByText('Enter a kernel of at most 64 KiB.')).toHaveCount(0);
  const before = (await serverState()).runs.length;
  await source.press('ControlOrMeta+Enter');
  await expect(page.getByRole('button', { name: 'Cancel' })).toBeVisible();
  const runs = (await serverState()).runs;
  expect(runs.length).toBe(before + 1);
  expect(runs.at(-1).input.draft.source).toBe('// tuned kernel');
  await control('finish', { result: 'success' });
  await expect(page.getByRole('link', { name: 'Saved · permalink' })).toBeVisible();
});

test('the Playground lays out in a resizable SplitPane with CodeEditor panes', async ({ page }) => {
  await page.goto('/playground/k/attn-c?hardware=H200');
  const divider = page.getByRole('separator', { name: 'Resize panes' });
  await expect(divider).toHaveAttribute('aria-valuenow', '49');
  await expect(page.getByRole('textbox', { name: 'Kernel source' })).toHaveValue('// attn-c');
  await expect(page.getByText('Run a simulation to see the virtual profile.')).toBeVisible();

  // Keyboard: arrows move by 5, Home/End go to the bounds.
  await divider.focus();
  await page.keyboard.press('ArrowRight');
  await expect(divider).toHaveAttribute('aria-valuenow', '54');
  await page.keyboard.press('End');
  await expect(divider).toHaveAttribute('aria-valuenow', '90');
  await page.keyboard.press('Home');
  await expect(divider).toHaveAttribute('aria-valuenow', '10');

  // Pointer: dragging the divider to the middle of the grid resizes the panes.
  const grid = divider.locator('..');
  const box = await grid.boundingBox();
  const handle = await divider.boundingBox();
  await page.mouse.move(handle.x + handle.width / 2, handle.y + handle.height / 2);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width * 0.6, handle.y + handle.height / 2, { steps: 6 });
  await page.mouse.up();
  const percent = Number(await divider.getAttribute('aria-valuenow'));
  expect(percent).toBeGreaterThan(50);
  expect(percent).toBeLessThan(70);
  const [first, second] = await grid.evaluate(element =>
    [...element.children].filter((_, index) => index !== 1).map(child => child.getBoundingClientRect().width));
  expect(first).toBeGreaterThan(second);
});
