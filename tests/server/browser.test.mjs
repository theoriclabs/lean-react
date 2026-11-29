import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import test from 'node:test';
import {JSDOM} from 'jsdom';
import {act} from 'react';

const out = new URL('../../.lake/leanreact-browser/Wave4Pages.server/', import.meta.url);
const html = await readFile(new URL('page.html', out), 'utf8');
const shellHtml = await readFile(new URL('page-shell.html', out), 'utf8');
const {mountDomainApp} = await import(new URL('test-browser.mjs', out));
const url = 'https://example.test/cards/9007199254740993';
const largeKey = '9007199254740993';
const originalLabel = '</script><img onerror="x">&\nFirst';
const tick = () => new Promise(resolve => setTimeout(resolve, 0));
const settle = () => act(async () => {
  for (let attempt = 0; attempt < 4; attempt++) await tick();
});

async function mount(t, markup = html) {
  const {window} = new JSDOM(markup, {url, pretendToBeVisual: true});
  const {document} = window;
  const previousWindow = globalThis.window;
  const previousDocument = globalThis.document;
  const previousAct = globalThis.IS_REACT_ACT_ENVIRONMENT;
  Object.assign(globalThis, {window, document, IS_REACT_ACT_ENVIRONMENT: true});
  let hidden = false;
  Object.defineProperty(document, 'hidden', {get: () => hidden});

  const connections = [], requests = [], intervals = [], retries = [];
  const addEventListener = window.addEventListener.bind(window);
  const windowListeners = [];
  window.addEventListener = (type, ...args) => {
    windowListeners.push(type);
    return addEventListener(type, ...args);
  };
  const setInterval = window.setInterval.bind(window);
  window.setInterval = (fn, delay) => {
    intervals.push(delay);
    return setInterval(fn, delay);
  };
  const setTimeout = window.setTimeout.bind(window);
  window.setTimeout = (fn, delay) => {
    if (delay >= 375) {
      retries.push(delay);
      return setTimeout(fn, 10);
    }
    return setTimeout(fn, delay);
  };

  class MockEventSource extends EventTarget {
    constructor(url) {
      super();
      this.url = new URL(url);
      this.closed = false;
      connections.push(this);
    }
    close() { this.closed = true; }
    open() { this.dispatchEvent(new Event('open')); }
    invalidate(entity, revision) {
      this.dispatchEvent(new MessageEvent('invalidate', {data: `{"entity":${JSON.stringify(entity)},"revision":${revision}}`}));
    }
  }
  window.EventSource = MockEventSource;
  const fetchImpl = async (requestURL, init) => {
    const path = new URL(requestURL, url).pathname;
    requests.push([init.method, path]);
    if (init.method === 'POST') return new Response('{"ok":null}', {status: 200});
    assert.equal(init.cache, 'no-cache');
    if (path === '/info') return new Response('{"ok":"Independent"}', {status: 200});
    assert.equal(path, `/cards/${largeKey}`);
    return new Response(`{"ok":{"key":${largeKey},"label":"refreshed"}}`, {status: 200});
  };
  const serverCard = document.querySelector('#card');
  let app;
  t.after(async () => {
    if (app) await act(() => app.close());
    window.close();
    Object.assign(globalThis, {window: previousWindow, document: previousDocument,
      IS_REACT_ACT_ENVIRONMENT: previousAct});
  });
  await act(() => {app = mountDomainApp({window, fetchImpl});});
  await settle();
  return {app, window, document, serverCard, requests, intervals, retries, windowListeners, connections,
    visibility(next) {
      hidden = next;
      document.dispatchEvent(new window.Event('visibilitychange'));
    }};
}

test('hydrates exact frame-zero preloads with no fetch or anonymous auth listeners', async t => {
  const {document, serverCard, connections, intervals, requests, windowListeners} = await mount(t);
  assert.ok(document.querySelector('#card') === serverCard, 'hydration replaced the server card node');
  assert.equal(serverCard.textContent, `${largeKey}: ${originalLabel}`);
  assert.equal(serverCard.dataset.label, originalLabel);
  assert.equal(document.querySelector('#info').textContent, 'Independent');
  assert.ok(!document.querySelector('main img'), 'preloaded text was interpreted as markup');
  assert.deepEqual(requests, []);
  assert.deepEqual(intervals, []);
  assert.ok(!windowListeners.includes('focus'));
  assert.equal(connections.length, 1);
  const stream = connections[0];
  assert.equal(stream.url.pathname, '/_lean/events');
  const [entity, independent] = stream.url.searchParams.get('entities').split(',');
  assert.match(entity, /Card$/);
  assert.match(independent, /Note$/);
  await act(async () => {stream.open(); stream.invalidate(entity, '1');});
  assert.deepEqual(requests, []);
});

test('mounts an empty HTML shell with the same immediate preload', async t => {
  const {document, serverCard, requests} = await mount(t, shellHtml);
  assert.ok(!serverCard, 'the shell unexpectedly includes server markup');
  assert.equal(document.querySelector('#card').textContent, `${largeKey}: ${originalLabel}`);
  assert.deepEqual(requests, []);
});

test('invalidates active reads, reconnects with revisions and cleans up on navigation and close', async t => {
  const {app, document, connections, requests, retries, visibility} = await mount(t);
  const [first] = connections;
  const [entity] = first.url.searchParams.get('entities').split(',');
  await act(async () => {
    first.open();
    first.invalidate('unknown', '9');
    first.invalidate(entity, '9007199254740993');
    first.invalidate(entity, '9007199254740993');
  });
  await settle();
  assert.deepEqual(requests, [['GET', `/cards/${largeKey}`]]);
  assert.equal(document.querySelector('#card').textContent, `${largeKey}: refreshed`);
  await act(async () => first.invalidate(entity, '9007199254740992'));
  assert.equal(requests.length, 1);
  visibility(true);
  assert.equal(first.closed, true);
  visibility(false);
  assert.equal(connections.length, 2);
  const second = connections.at(-1);
  await act(async () => { second.open(); second.invalidate(entity, '9007199254740994'); });
  await settle();
  assert.equal(requests.length, 2);
  second.dispatchEvent(new Event('error'));
  assert.equal(second.closed, true);
  assert.equal(retries.length, 1);
  await new Promise(resolve => setTimeout(resolve, 30));
  assert.equal(connections.length, 3);
  const third = connections.at(-1);
  await act(async () => app.navigate('/plain'));
  await settle();
  assert.equal(third.closed, true);
  await act(async () => third.invalidate(entity, '9007199254740995'));
  assert.equal(requests.length, 2);
  await act(async () => app.navigate(`/cards/${largeKey}`));
  await settle();
  assert.equal(connections.length, 4);
  const fourth = connections.at(-1);
  await act(() => app.close());
  assert.equal(fourth.closed, true);
  visibility(true);
  visibility(false);
  assert.equal(connections.length, 4);
});

test('local writes invalidate only matching loads', async t => {
  const {window, document, requests, connections} = await mount(t);
  await act(async () => document.querySelector('button').dispatchEvent(new window.MouseEvent('click', {bubbles: true})));
  await settle();
  assert.deepEqual(requests, [['POST', '/cards'], ['GET', `/cards/${largeKey}`]]);
  assert.equal(document.querySelector('#info').textContent, 'Independent');
  assert.equal(connections.length, 1);
});

test('rereads after reconnect when the feed has no revision snapshot', async t => {
  const markup = html.replace(/,"revisions":\[\[[^\]]+\](?:,\[[^\]]+\])*\]/, '');
  assert.notEqual(markup, html);
  const {connections, requests, visibility} = await mount(t, markup);
  await act(async () => connections[0].open());
  assert.deepEqual(requests, []);
  visibility(true);
  visibility(false);
  await act(async () => connections[1].open());
  await settle();
  assert.deepEqual(requests.sort(), [['GET', `/cards/${largeKey}`], ['GET', '/info']]);
});

test('keeps exact actor IDs and resets the live scope on auth changes', async t => {
  const markup = html.replace('data-leanapp-rendered', '')
    .replace('"actor":null', `"actor":${largeKey}`).replace('"csrfCookie":""', '"csrfCookie":"session-csrf"');
  const {app, document, requests, connections, intervals} = await mount(t, markup);
  assert.equal(document.querySelector('#actor').textContent, largeKey);
  assert.equal(document.querySelector('#card').textContent, `${largeKey}: refreshed`);
  assert.deepEqual(intervals, [250]);
  assert.ok(requests.some(([, path]) => path === `/cards/${largeKey}`));
  const oldStream = connections.at(-1);
  const before = requests.length;
  await act(() => {
    document.cookie = 'session-csrf=changed';
    app.checkCookie();
  });
  await settle();
  assert.equal(app.snapshot().generation, 1n);
  assert.equal(document.querySelector('#actor').textContent, 'anonymous');
  assert.equal(oldStream.closed, true);
  assert.notEqual(connections.at(-1), oldStream);
  assert.equal(requests.length, before + 2);
});
