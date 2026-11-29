import test from 'node:test';
import assert from 'node:assert/strict';
import {copyFile, mkdir, writeFile} from 'node:fs/promises';
import {JSDOM} from 'jsdom';
import {action} from '../../engine/runtime/actions.mjs';
import {bool, ctor, runAction, unit} from '../../engine/adapters/leanjs-react.mjs';
import {createContractInterpreter, createJsonBridge} from '../../engine/adapters/leanjs-contract.mjs';
import * as program from './generated/workbench.mjs';
import {createClient, operations} from './generated/workbench-client/operations.mjs';

const {window} = new JSDOM('<!doctype html><html><body></body></html>');
Object.assign(globalThis, {window, document: window.document, HTMLElement: window.HTMLElement, IS_REACT_ACT_ENVIRONMENT: true});
const React = await import('react');
const {createRoot} = await import('react-dom/client');

// Match the application's bundle layout and use the same foreign registry as generated Lean.
const directory = new URL('./generated/staged-browser/', import.meta.url);
await mkdir(new URL('runtime/', directory), {recursive: true});
await copyFile(new URL('../../adapters/server/browser/CodeEditor.mjs', import.meta.url), new URL('CodeEditor.mjs', directory));
const adapter = new URL('../../engine/adapters/leanjs-react.mjs', import.meta.url);
await writeFile(new URL('runtime/leanjs-react.mjs', directory), 'export * from ' + JSON.stringify(adapter.href) + ';\n');
const {registerCodeEditor} = await import(new URL('CodeEditor.mjs', directory));
registerCodeEditor();

const tick = () => new Promise(resolve => setTimeout(resolve, 0));
const settle = () => React.act(tick);
const click = async node => React.act(() => node.dispatchEvent(new window.MouseEvent('click', {bubbles: true})));
const key = (node, key, extras = {}) => {
  const event = new window.KeyboardEvent('keydown', {key, bubbles: true, cancelable: true, ...extras});
  node.dispatchEvent(event);
  return event.defaultPrevented;
};
async function mount(element) {
  const container = document.createElement('div');
  document.body.append(container);
  const root = createRoot(container);
  const rerender = value => React.act(() => root.render(value));
  await rerender(element);
  return {container, rerender, close: async () => {
    await React.act(() => root.unmount());
    container.remove();
  }};
}
function buttons(container) {
  return Object.fromEntries([...container.querySelectorAll('button')].map(node => [node.textContent, node]));
}
function bridge(client) {
  const stream = (request, onProgress) => createContractInterpreter({program, client, request, onProgress});
  return {client: request => stream(request), stream};
}
function commandView(client, invalidations, progress = true, stale = true) {
  const interpreter = bridge(client);
  const invalidate = entities => action(() => {
    invalidations.push(entities.fields[0]);
    return unit;
  });
  return program['WorkbenchCommand.mount'](interpreter.client, interpreter.stream, invalidate, bool(progress), bool(stale));
}
const status = container => container.querySelector('[role=status]').textContent;

test('command generations suppress late terminal values and progress, and abort on replacement, cancel and unmount', async () => {
  const calls = [], invalidations = [];
  const client = {
    operations,
    call(_identity, input, options) {
      // Deliberately ignores abort and can still emit a progress frame or a terminal value.
      return new Promise(resolve => calls.push({input, ...options, resolve: value => resolve({ok: true, value})}));
    },
  };
  const view = await mount(commandView(client, invalidations));
  const UI = buttons(view.container);
  await click(UI['Run A']);
  assert.equal(calls[0].input, 9007199254740993n);
  assert.equal(status(view.container), 'running - (-)');
  calls[0].onProgress(1n);
  await settle();
  assert.equal(status(view.container), 'running 1 (-)');
  await click(UI['Run B']);
  assert.equal(calls[0].signal.aborted, true);
  calls[0].onProgress(99n);
  calls[0].resolve(99n);
  calls[1].onProgress(9007199254740995n);
  await settle();
  assert.equal(status(view.container), 'running 9007199254740995 (-)');
  calls[1].resolve(9007199254740997n);
  await settle();
  assert.equal(status(view.container), 'succeeded 9007199254740997');
  assert.deepEqual(invalidations, ['Runs']);

  await click(UI['Run A']);
  assert.equal(status(view.container), 'running - (9007199254740997)');
  await click(UI.Cancel);
  assert.equal(calls[2].signal.aborted, true);
  calls[2].resolve(8n);
  await settle();
  assert.equal(status(view.container), 'succeeded 9007199254740997');
  await click(UI['Run B']);
  await click(UI.Reset);
  assert.equal(calls[3].signal.aborted, true);
  assert.equal(status(view.container), 'idle');
  calls[3].resolve(8n);
  await click(UI['Run B']);
  await view.close();
  assert.equal(calls[4].signal.aborted, true);
  calls[4].onProgress(100n);
  calls[4].resolve(100n);
  await settle();
  assert.deepEqual(invalidations, ['Runs']);
});

function sseClient() {
  const requests = [];
  const encoder = new TextEncoder();
  const client = createClient({fetch: async (_url, init) => {
    const request = {init};
    requests.push(request);
    const body = new ReadableStream({
      start(controller) {
        request.send = text => controller.enqueue(encoder.encode(text));
      },
      cancel() { request.cancelled = true; },
    });
    return new Response(body, {headers: {'content-type': 'text/event-stream'}});
  }});
  return {client, requests};
}
const progressFrame = value => 'event: progress\ndata: ' + value + '\n\n';
const resultFrame = value => 'event: result\ndata: {"status":200,"body":{"ok":' + value + '}}\n\n';

test('SSE forwards exact progress through the generated client and rejects a failed Lean validator', async () => {
  const {client, requests} = sseClient();
  const view = await mount(commandView(client, []));
  try {
    await click(buttons(view.container)['Run A']);
    assert.match(requests[0].init.headers.accept, /text\/event-stream/);
    assert.match(requests[0].init.body, /9007199254740993/);
    requests[0].send(progressFrame('9007199254740995'));
    await settle();
    assert.equal(status(view.container), 'running 9007199254740995 (-)');
    requests[0].send(progressFrame('0'));
    await settle();
    assert.equal(status(view.container), 'failed decode stage.zero (-)');
    assert.equal(requests[0].init.signal.aborted, true);
    assert.equal(requests[0].cancelled, true);
    await click(buttons(view.container)['Run B']);
    requests[1].send(progressFrame('{"bad":'));
    await settle();
    assert.equal(status(view.container), 'failed decode response.invalid_event_json (-)');
    assert.equal(requests[1].cancelled, true);
  } finally { await view.close(); }
});

test('ordinary commands use the request transport and can hide stale data during the next run', async () => {
  const requests = [];
  const client = createClient({fetch: async (_url, init) =>
    new Promise(resolve => requests.push({init, resolve}))});
  const view = await mount(commandView(client, [], false, false));
  try {
    const UI = buttons(view.container);
    await click(UI['Run B']);
    assert.equal(requests[0].init.headers.accept, undefined);
    requests[0].resolve(new Response('{"ok":9007199254740993}'));
    await settle();
    assert.equal(status(view.container), 'succeeded 9007199254740993');
    await click(UI['Run B']);
    assert.equal(status(view.container), 'running - (-)');
    requests[1].resolve(new Response('{"error":"blocked"}', {status: 422}));
    await settle();
    assert.equal(status(view.container), 'failed domain blocked (-)');
  } finally { await view.close(); }
});

test('Program Cmd.map carries progress and terminal messages in order and unmount aborts streams', async () => {
  const {client, requests} = sseClient();
  const messages = [];
  const element = () => program['WorkbenchCommand.programWithClient'](bridge(client).stream, value => action(async () => {
    await tick();
    messages.push(value);
    return unit;
  }));
  const render = () => React.createElement(React.StrictMode, null, element());
  const view = await mount(render());
  await settle();
  assert.equal(requests.length, 1);
  requests[0].send(progressFrame('1') + progressFrame('9007199254740993') + resultFrame('9007199254740995'));
  for (let i = 0; i < 10 && messages.length < 3; i++) await settle();
  assert.deepEqual(messages, ['program progress 1', 'program progress 9007199254740993', 'program succeeded 9007199254740995']);
  await view.close();
  const pending = await mount(render());
  await settle();
  await pending.close();
  assert.equal(requests[1].init.signal.aborted, true);
  assert.equal(requests[1].cancelled, true);
});

test('compiled portable JSON preserves exact integers and rejects invalid drafts before the codec', () => {
  const exact = program['LeanReact.parseJson']('{"negative":-9007199254740993,"__proto__":["x",true]}');
  assert.equal(exact.tag, 'Except.ok');
  const decoded = createJsonBridge(program).fromLean(exact.fields[0]);
  assert.equal(decoded.negative, -9007199254740993n);
  assert.deepEqual(decoded.__proto__, ['x', true]);
  assert.equal(Object.getPrototypeOf(decoded), Object.prototype);
  const parse = program['WorkbenchWidgets.parse'];
  for (const source of ['[9007199254740993,"x"]', '[900719925474099.3e1,"x"]']) {
    assert.deepEqual(parse(source), ctor('Except.ok', [ctor('Prod.mk', [9007199254740993n, 'x'])]));
  }
  for (const source of ['{"x":0,"\\u0078":1}', '[1,"x",]', '[1,"x"] true', '[1,"\\ud800"]', '[01,"x"]']) {
    assert.equal(parse(source).fields[0].fields[0].fields[0], 'json.syntax', source);
  }
  assert.equal(parse('[9007199254740992.1,"x"]').fields[0].fields[0].fields[0], 'decode.invalid_natural');
});

test('manifest validation preserves the draft, reports all paths and submits only valid values', async () => {
  const submitted = [];
  let handle;
  const view = await mount(program['WorkbenchWidgets.manifest'](value => action(() => {
    submitted.push(value.fields); return unit;
  }), value => action(() => {handle = value; return unit;})));
  const area = view.container.querySelector('textarea');
  const errors = view.container.querySelector('[aria-label="Manifest errors"]');
  const submit = async () => React.act(() => assert.equal(key(area, 'Enter', {metaKey: true}), true));
  try {
    assert.equal(area.dataset.language, 'json');
    await submit();
    await React.act(() => {
      area.value = '[-1,17]';
      area.dispatchEvent(new window.Event('input', {bubbles: true}));
      assert.equal(key(area, 'Enter', {metaKey: true}), true, 'checks the immediate draft before React commits');
    });
    assert.deepEqual(submitted, [[1n, 'initial']]);
    assert.equal(area.value, '[-1,17]');
    assert.match(errors.textContent, /\$\[0\] decode\.invalid_natural.*\$\[1\] decode\.expected_string/);
    await React.act(() => runAction(handle.fields[0].fields[1]('[9007199254740993,"fixed"]')));
    assert.equal(errors.hidden, true);
    await submit();
    assert.deepEqual(submitted, [[1n, 'initial'], [9007199254740993n, 'fixed']]);
  } finally { await view.close(); }
});

test('staged editor retains text and selection across renders, exposes line actions and retires all handle operations', async () => {
  let handle;
  const lines = [], submits = [];
  const ready = value => action(() => {handle = value; return unit;});
  const onLine = line => action(() => {lines.push(line); return unit;});
  const onSubmit = action(async () => {await tick(); submits.push(true); return unit;});
  const render = initial => program['WorkbenchWidgets.editor'](initial, ready, onLine, onSubmit);
  const view = await mount(render('one\ntwo\nthree'));
  const area = view.container.querySelector('textarea');
  const [get, set, language, annotations, reveal] = handle.fields[0].fields;
  const note = ctor('LeanReact.LineAnnotation.mk', [2n, 'Watch this line', 'warning', ctor('Option.some', [2500n])]);
  await React.act(() => {
    runAction(set('new\nsecond\nlast'));
    runAction(language('cuda'));
    runAction(annotations([note]));
    runAction(reveal(2n));
    assert.equal(key(area, 'Enter', {ctrlKey: true}), true);
  });
  await settle();
  assert.deepEqual(submits, [true]);
  await view.rerender(render('replacement prop'));
  assert.equal(view.container.querySelector('textarea'), area);
  assert.equal(area.dataset.language, 'cuda');
  assert.deepEqual([area.selectionStart, area.selectionEnd], [4, 10]);
  assert.deepEqual(runAction(get), ctor('LeanReact.HandleResult.ok', ['new\nsecond\nlast']));
  await click(area);
  await click(view.container.querySelector('button[data-line="2"]'));
  assert.deepEqual(lines, [2n, 2n]);
  assert.equal(view.container.querySelector('meter').value, 2500);
  await view.close();
  for (const work of [get, set('late'), language('late'), annotations([]), reveal(1n)]) {
    assert.equal(runAction(work).tag, 'LeanReact.HandleResult.unmounted');
  }
});

test('split pane resizes by keyboard and pointer, and the virtual trace reveals a source line', async () => {
  const submits = [];
  const view = await mount(program['WorkbenchWidgets.workbench'](action(async () => {
    await tick(); submits.push(true); return unit;
  })));
  try {
    assert.match(view.container.textContent, /Memory · 12\.05% · 1,000 cycles/);
    assert.match(view.container.textContent, /9007199254740993\.01 ns/);
    assert.equal(view.container.querySelector('rect').getAttribute('width'), '1205');
    const divider = view.container.querySelector('[role=separator]');
    await React.act(() => assert.equal(key(divider, 'ArrowRight'), true));
    assert.equal(divider.getAttribute('aria-valuenow'), '55');
    const box = divider.parentElement;
    divider.getBoundingClientRect = () => ({left: 220, top: 0, width: 12, height: 100});
    box.getBoundingClientRect = () => ({left: 0, top: 0, width: 412, height: 100});
    const pointer = (node, type, clientX) => {
      const event = new window.MouseEvent(type, {clientX, button: 0, bubbles: true});
      Object.defineProperty(event, 'pointerId', {value: 1});
      node.dispatchEvent(event);
    };
    await React.act(() => pointer(divider, 'pointerdown', 224));
    await React.act(() => pointer(divider, 'pointermove', 304));
    assert.equal(divider.getAttribute('aria-valuenow'), '75');
    await React.act(() => pointer(divider, 'pointercancel', 304));
    await React.act(() => pointer(divider, 'pointermove', 204));
    assert.equal(divider.getAttribute('aria-valuenow'), '75');
    const editor = view.container.querySelector('textarea');
    await React.act(() => assert.equal(key(editor, 'Enter', {ctrlKey: true}), true));
    await settle();
    assert.deepEqual(submits, [true]);
    const viewport = view.container.querySelector('[data-virtual="list"]');
    assert.ok(viewport.querySelectorAll('tbody tr').length < 20);
    await click([...viewport.querySelectorAll('tbody tr')].find(row => row.textContent.startsWith('pc-1add')));
    assert.deepEqual([editor.selectionStart, editor.selectionEnd], [7, 13]);
    await React.act(() => {
      viewport.scrollTop = 1400;
      viewport.dispatchEvent(new window.Event('scroll'));
    });
    assert.doesNotMatch(viewport.textContent, /pc-1add/);
    assert.match(viewport.textContent, /pc-50add/);
  } finally { await view.close(); }
});
