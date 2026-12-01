// LR-1 in React: `useDraft` across re-renders, a Playground-shaped workbench, hydration of each
// widget's native SSR markup, and the code-editor adapter's frozen field layout.
import test from 'node:test';
import assert from 'node:assert/strict';
import {copyFile, mkdir, readFile, writeFile} from 'node:fs/promises';
import {JSDOM} from 'jsdom';
import {action} from '../../engine/runtime/actions.mjs';
import {ctor, runAction, unit} from '../../engine/adapters/leanjs-react.mjs';
import * as program from './generated/widgets.mjs';

const {window} = new JSDOM('<!doctype html><html><body></body></html>');
Object.assign(globalThis, {window, document: window.document, HTMLElement: window.HTMLElement, IS_REACT_ACT_ENVIRONMENT: true});
const React = await import('react');
const {createRoot, hydrateRoot} = await import('react-dom/client');

// Match the application's bundle layout so the adapter and generated Lean share one foreign registry.
const directory = new URL('./generated/staged-widgets/', import.meta.url);
await mkdir(new URL('runtime/', directory), {recursive: true});
await copyFile(new URL('../../adapters/server/browser/CodeEditor.mjs', import.meta.url), new URL('CodeEditor.mjs', directory));
const adapter = new URL('../../engine/adapters/leanjs-react.mjs', import.meta.url);
await writeFile(new URL('runtime/leanjs-react.mjs', directory), 'export * from ' + JSON.stringify(adapter.href) + ';\n');
const {codeEditorContract, registerCodeEditor} = await import(new URL('CodeEditor.mjs', directory));
registerCodeEditor();

const fixture = async name => JSON.parse(await readFile(new URL(`./generated/${name}`, import.meta.url), 'utf8'));
const ssr = await fixture('widgets-ssr.json');
const layout = await fixture('widgets-abi.json');

const tick = () => new Promise(resolve => setTimeout(resolve, 0));
const settle = () => React.act(tick);
const click = node => React.act(() => node.dispatchEvent(new window.MouseEvent('click', {bubbles: true})));
const key = (node, key, extras = {}) => {
  const event = new window.KeyboardEvent('keydown', {key, bubbles: true, cancelable: true, ...extras});
  node.dispatchEvent(event);
  return event.defaultPrevented;
};
const setValue = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
const type = (node, value) => React.act(() => {
  if (node instanceof window.HTMLInputElement) setValue.call(node, value); else node.value = value;
  node.dispatchEvent(new window.Event('input', {bubbles: true}));
});
function captureErrors() {
  const errors = [];
  const original = console.error;
  console.error = (...args) => errors.push(args.map(String).join(' '));
  return {errors, restore: () => { console.error = original; }};
}
async function mount(element, {strict = false} = {}) {
  const container = document.createElement('div');
  document.body.append(container);
  const root = createRoot(container);
  const wrap = value => strict ? React.createElement(React.StrictMode, null, value) : value;
  const rerender = value => React.act(() => root.render(wrap(value)));
  await rerender(element);
  return {container, rerender, close: async () => {
    await React.act(() => root.unmount());
    container.remove();
  }};
}
const button = (container, text) => [...container.querySelectorAll('button')].find(node => node.textContent === text);

test('the code-editor adapter decodes exactly the frozen Lean field layout', () => {
  assert.equal(codeEditorContract.id, 'leanreact.code_editor');
  assert.equal(layout.foreignId, codeEditorContract.id);
  assert.equal(program['LeanReact.codeEditorForeignId'], codeEditorContract.id);
  assert.deepEqual(layout['LeanReact.CodeEditorProps'], codeEditorContract.props);
  assert.deepEqual(layout['LeanReact.LineAnnotation'], codeEditorContract.annotation);
  assert.deepEqual(layout['LeanReact.CodeEditorOps'], codeEditorContract.ops);
  assert.ok(Object.isFrozen(codeEditorContract) && Object.isFrozen(codeEditorContract.props));
});

const sampleExport = name => program[`WidgetContract.ssr${name[0].toUpperCase()}${name.slice(1)}`];
for (const [name, markup] of Object.entries(ssr)) {
  test(`${name}: the reference SSR markup hydrates in place with no mismatch`, async () => {
    const container = document.createElement('div');
    container.innerHTML = markup;
    document.body.append(container);
    const serverNodes = [...container.querySelectorAll('*')];
    const recoverable = [];
    const {errors, restore} = captureErrors();
    let root;
    try {
      await React.act(() => {
        root = hydrateRoot(container, sampleExport(name), {onRecoverableError: error => recoverable.push(String(error))});
      });
      await settle();
    } finally { restore(); }
    try {
      assert.deepEqual(recoverable, []);
      assert.deepEqual(errors, []);
      const clientNodes = [...container.querySelectorAll('*')];
      assert.equal(clientNodes.length, serverNodes.length, 'hydration changed the element count');
      assert.ok(clientNodes.every((node, index) => node === serverNodes[index]), 'hydration replaced a server node');
    } finally {
      await React.act(() => root.unmount());
      container.remove();
    }
  });
}

test('hydrated widgets stay live: manifest validation and the pane keyboard', async () => {
  const container = document.createElement('div');
  container.innerHTML = ssr.manifest + ssr.split;
  document.body.append(container);
  let root;
  await React.act(() => {
    root = hydrateRoot(container, React.createElement(React.Fragment, null,
      program['WidgetContract.ssrManifest'], program['WidgetContract.ssrSplit']));
  });
  try {
    const area = container.querySelector('textarea');
    const errors = container.querySelector('[aria-label="Manifest errors"]');
    assert.match(errors.textContent, /\$\[0\] decode\.invalid_natural.*\$\[1\] decode\.expected_string/);
    await type(area, '[1,"ok"]');
    assert.equal(errors.hidden, true);
    const divider = container.querySelector('[role=separator]');
    assert.equal(divider.getAttribute('aria-valuenow'), '80');
    await React.act(() => assert.equal(key(divider, 'Home'), true));
    assert.equal(divider.getAttribute('aria-valuenow'), '10');
    await React.act(() => assert.equal(key(divider, 'End'), true));
    assert.equal(divider.getAttribute('aria-valuenow'), '80', 'End stops at the maximum');
  } finally {
    await React.act(() => root.unmount());
    container.remove();
  }
});

function probe(seed, options) {
  return mount(program['DraftTests.probe'](seed), options).then(view => {
    const read = id => view.container.querySelector(`[data-testid="${id}"]`).textContent;
    return {...view,
      state: () => [read('value'), read('dirty'), read('errors')],
      input: () => view.container.querySelector('input[aria-label="Draft"]'),
      press: text => click(button(view.container, text)),
      seed: next => view.rerender(program['DraftTests.probe'](next))};
  });
}

for (const strict of [false, true]) {
  test(`useDraft${strict ? ' (StrictMode)' : ''}: follows a clean seed, keeps edits, validates live, resets to the latest seed`, async () => {
    const draft = await probe('alpha', {strict});
    try {
      assert.deepEqual(draft.state(), ['alpha', 'clean', '']);
      assert.equal(draft.input().value, 'alpha');
      await draft.seed('beta');
      assert.deepEqual(draft.state(), ['beta', 'clean', ''], 'a clean draft re-seeds');
      await type(draft.input(), 'beta2');
      assert.deepEqual(draft.state(), ['beta2', 'dirty', '']);
      await type(draft.input(), '');
      assert.deepEqual(draft.state(), ['', 'dirty', 'empty'], 'errors are recomputed on every edit');
      await type(draft.input(), 'much too long');
      assert.deepEqual(draft.state(), ['much too long', 'dirty', 'long']);
      await draft.seed('gamma');
      assert.deepEqual(draft.state(), ['much too long', 'dirty', 'long'], 'a new seed never clobbers unsaved edits');
      await draft.press('Reset');
      assert.deepEqual(draft.state(), ['gamma', 'clean', ''], 'reset restores the current seed');
      await draft.seed('delta');
      assert.deepEqual(draft.state(), ['delta', 'clean', ''], 'after reset the draft follows the seed again');
      await draft.press('Shout');
      assert.deepEqual(draft.state(), ['delta!?', 'dirty', ''], 'two modifies in one event compose');
      await draft.press('Clear');
      assert.deepEqual(draft.state(), ['', 'dirty', 'empty']);
      await draft.seed('');
      assert.deepEqual(draft.state(), ['', 'clean', 'empty'], 'an invalid seed is clean and reports its errors');
    } finally { await draft.close(); }
  });
}

test('useDraft: an edit that equals the new seed is clean, so the next seed replaces it', async () => {
  const draft = await probe('a');
  try {
    await draft.press('Type');
    assert.deepEqual(draft.state(), ['typed', 'dirty', '']);
    await draft.seed('typed');
    assert.deepEqual(draft.state(), ['typed', 'clean', '']);
    await draft.seed('next');
    assert.deepEqual(draft.state(), ['next', 'clean', '']);
  } finally { await draft.close(); }
});

test('useDraft: editing back to the seed makes the draft clean again', async () => {
  const draft = await probe('a');
  try {
    await type(draft.input(), 'ab');
    assert.deepEqual(draft.state(), ['ab', 'dirty', '']);
    await type(draft.input(), 'a');
    assert.deepEqual(draft.state(), ['a', 'clean', '']);
    await draft.seed('b');
    assert.deepEqual(draft.state(), ['b', 'clean', '']);
    // Re-rendering with an unchanged seed keeps an edit.
    await type(draft.input(), 'bc');
    await draft.seed('b');
    assert.deepEqual(draft.state(), ['bc', 'dirty', '']);
  } finally { await draft.close(); }
});

test('Playground workbench: useDraft drives validation, the shortcuts run only valid drafts, profiler tabs render', async () => {
  const runs = [];
  const simulate = draft => action(() => { runs.push(draft.fields); return unit; });
  const some = value => ctor('Option.some', [value]);
  const element = (seed, saved = some(program['DraftTests.Playground.sample'])) =>
    program['DraftTests.Playground.mount'](simulate, seed, saved);
  const view = await mount(element(program['DraftTests.Playground.starter']));
  const {container} = view;
  const draftText = () => container.querySelector('[data-testid="draft"]').textContent;
  const problems = () => [...container.querySelectorAll('[aria-label="Problems"] li')].map(node => node.textContent);
  const source = container.querySelector('textarea[aria-label="Kernel source"]');
  const divider = container.querySelector('[role=separator]');
  const shortcut = async node => { await React.act(() => assert.equal(key(node, 'Enter', {ctrlKey: true}), true)); await settle(); };
  try {
    assert.equal(draftText(), 'H200 23 clean');
    assert.equal(divider.getAttribute('aria-valuenow'), '49');
    assert.equal(source.dataset.language, 'ptx');
    await shortcut(source);
    assert.equal(runs.length, 1, 'Cmd/Ctrl+Enter in the source editor runs a valid draft');
    assert.equal(runs[0][3], 'ld.global\nmul\nst.global');

    await type(source, '');
    assert.equal(draftText(), 'H200 0 dirty');
    assert.deepEqual(problems(), ['Enter a kernel of at most 64 bytes.']);
    await shortcut(source);
    await shortcut(divider);
    await click(button(container, 'Simulate'));
    assert.equal(runs.length, 1, 'an invalid draft never runs');

    await type(source, 'ld.global');
    await click(button(container, 'Use B300'));
    assert.deepEqual(problems(), ['B300 calibration is pending.']);
    await type(container.querySelector('textarea[aria-label="Launch manifest"]'), '{"grid":[1],"block":[128,1,1]}');
    assert.deepEqual(problems(), ['The launch manifest exceeds 24 bytes.', 'B300 calibration is pending.'],
      'every rule reports, in rule order');
    await type(container.querySelector('textarea[aria-label="Launch manifest"]'), '{}');
    await click(button(container, 'Use H200'));
    assert.deepEqual(problems(), []);
    await shortcut(divider);
    assert.equal(runs.length, 2, 'the split-pane shortcut runs from anywhere in the workbench');
    assert.deepEqual([runs[1][0].tag, runs[1][2], runs[1][3]], ['DraftTests.Playground.Hardware.H200', '{}', 'ld.global']);

    // A new seed does not clobber the edits; discarding them shows the current seed.
    await view.rerender(element(program['DraftTests.Playground.alternate']));
    assert.equal(draftText(), 'H200 9 dirty');
    await click(button(container, 'Discard edits'));
    assert.equal(draftText(), 'B200 9 clean');
    await view.rerender(element(program['DraftTests.Playground.starter']));
    assert.equal(draftText(), 'H200 23 clean', 'a clean draft follows the next seed');

    assert.match(container.textContent, /Cycles1234567/);
    assert.match(container.textContent, /Predicted4\.200000 μs/);
    await click(button(container, 'Stalls'));
    assert.equal(container.querySelectorAll('svg rect').length, 2);
    assert.match(container.textContent, /memory · 60\.00% · 0 cycles/);
    await click(button(container, 'Hotspots'));
    const rows = [...container.querySelectorAll('[aria-label="Hotspot trace"] tbody tr')].map(row => row.textContent);
    assert.deepEqual(rows, ['0x10ld.global9000.00%', '0x20mul400.00%']);
    await click(button(container, 'Resources'));
    assert.match(container.textContent, /Registers96/);
    assert.match(container.textContent, /Occupancy50\.00%/);
  } finally { await view.close(); }

  const empty = await mount(element(program['DraftTests.Playground.starter'], ctor('Option.none')));
  try {
    assert.match(empty.container.textContent, /Run a simulation to see the virtual profile\./);
  } finally { await empty.close(); }
});

test('the registered adapter rejects a Lean record whose layout differs from the frozen contract', async () => {
  const {foreign} = await import(adapter.href);
  const editorProps = (fields, annotations = []) => ctor('LeanReact.ForeignProps.mk', [
    ctor('LeanReact.CodeEditorProps.mk', ['text', '', false, annotations, ...fields]), () => unit, unit, null]);
  const none = ctor('Option.none');
  const rest = [none, none, none, 'Code editor', 12n];
  assert.ok(foreign(null, null, codeEditorContract.id, editorProps(rest)), 'the frozen layout decodes');
  assert.throws(() => foreign(null, null, codeEditorContract.id, editorProps(rest.slice(1))),
    /leanreact\.code_editor: CodeEditorProps has 8 fields, the adapter expects 9; .*leanreact\.code_editor@2/);
  const shortNote = ctor('LeanReact.LineAnnotation.mk', [1n, 'message', 'info']);
  assert.throws(() => foreign(null, null, codeEditorContract.id, editorProps(rest, [shortNote])),
    /LineAnnotation has 3 fields, the adapter expects 4/);
});
