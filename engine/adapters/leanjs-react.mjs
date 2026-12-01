// Explicit adapter between LeanJS ABI v0 and the host-only React runtime.
import * as React from 'react';
import { createRuntime, pureHook, pureAction, bindAction, mapAction, catchAction, runAction, isCallFailure } from '../runtime/react.mjs';
import { action } from '../runtime/actions.mjs';
import { createResourceHooks } from '../runtime/resources.mjs';
import { createCellHooks } from '../runtime/cells.mjs';
import { createRouterHooks, splitLocation, segments, parseQuery, encodeQuery, parseNat } from '../runtime/router.mjs';

export const runtime = createRuntime(React);
const resources = createResourceHooks(React, runtime);
const cells = createCellHooks(React, runtime);
const ctor = (tag, fields = []) => ({ tag, fields });
// `Unit.unit` is a definition; the constructor Lean matches on is `PUnit.unit`.
const unit = ctor('PUnit.unit');
export const erased = null;
const bool = value => ctor(value ? 'Bool.true' : 'Bool.false');
const fromBool = value => value?.tag === 'Bool.true';

// Tokenize before converting numbers or building objects. JSON.parse alone rounds numbers
// and discards duplicate keys, whereas Lean's parser rejects duplicate keys.
export function parseJson(object, number, source) {
  const token = /[ \t\r\n]*("(?:[^"\\\u0000-\u001f]|\\["\\/bfnrt]|\\u[0-9a-fA-F]{4})*"|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null|[{}[\],:])/y;
  const whitespace = /[ \t\r\n]*/y;
  let offset = 0;
  const read = () => {
    token.lastIndex = offset;
    const match = token.exec(source);
    if (!match) throw new SyntaxError('Expected a JSON token');
    offset = token.lastIndex;
    return match[1];
  };
  const string = literal => {
    const value = JSON.parse(literal);
    if (!value.isWellFormed()) throw new SyntaxError('Invalid Unicode string');
    return value;
  };
  const expect = (actual, expected) => {
    if (actual !== expected) throw new SyntaxError('Expected ' + expected);
  };
  function value(literal) {
    switch (literal) {
      case 'null': return ctor('Lean.Json.null');
      case 'true': return ctor('Lean.Json.bool', [bool(true)]);
      case 'false': return ctor('Lean.Json.bool', [bool(false)]);
      case '[': {
        const items = [];
        let next = read();
        if (next !== ']') {
          do {
            items.push(value(next));
            next = read();
            if (next === ']') break;
            expect(next, ',');
            next = read();
          } while (true);
        }
        return ctor('Lean.Json.arr', [items]);
      }
      case '{': {
        const fields = new Map();
        let next = read();
        if (next !== '}') {
          do {
            if (!next.startsWith('"')) throw new SyntaxError('Expected an object key');
            const key = string(next);
            if (fields.has(key)) throw new SyntaxError('Duplicate object key ' + JSON.stringify(key));
            expect(read(), ':');
            fields.set(key, value(read()));
            next = read();
            if (next === '}') break;
            expect(next, ',');
            next = read();
          } while (true);
        }
        return object(Array.from(fields, ([key, item]) => ctor('Prod.mk', [key, item])));
      }
      case '}': case ']': case ':': case ',':
        throw new SyntaxError('Expected a JSON value');
      default: {
        if (literal.startsWith('"')) return ctor('Lean.Json.str', [string(literal)]);
        const [coefficient, power = '0'] = literal.toLowerCase().split('e');
        const [whole, fraction = ''] = coefficient.split('.');
        const shift = BigInt(power);
        if (shift > 100000n) throw new SyntaxError('Exponent too large');
        const mantissa = BigInt(whole + fraction);
        const exponent = BigInt(fraction.length) - shift;
        return exponent < 0n ? number(mantissa * 10n ** -exponent, 0n) : number(mantissa, exponent);
      }
    }
  }
  try {
    const result = value(read());
    whitespace.lastIndex = offset;
    whitespace.exec(source);
    if (whitespace.lastIndex !== source.length) throw new SyntaxError('Unexpected trailing input');
    return ctor('Except.ok', [result]);
  } catch (error) {
    if (!(error instanceof SyntaxError || error instanceof RangeError)) throw error;
    return ctor('Except.error', ['JSON at offset ' + offset + ': ' + error.message]);
  }
}
const keyText = value => value.fields[0];
const descriptorComponents = new WeakMap();
// A component named `stable:…` keeps one React type per name, so re-creating it during a
// parent's render (an endpoint form or load inside a page) keeps its state.
const stableComponents = new Map();
const ComponentHost = runtime.component(({ descriptor, props }) => descriptor.fields[0](props), { name: 'LeanComponent' });
function hostComponent(descriptor) {
  const name = descriptor.fields[1];
  const stable = typeof name === 'string' && name.startsWith('stable:');
  const cache = stable ? stableComponents : descriptorComponents;
  const cacheKey = stable ? name : descriptor;
  if (!cache.has(cacheKey)) {
    function CompiledComponent({ leanProps, leanDescriptor }) {
      return runtime.element(ComponentHost, { descriptor: leanDescriptor, props: leanProps });
    }
    CompiledComponent.displayName = name;
    cache.set(cacheKey, CompiledComponent);
  }
  return cache.get(cacheKey);
}

export const actionPure = (_type, value) => pureAction(value);
export const actionBind = (_a, _b, first, next) => bindAction(first, next);
export const actionMap = (_a, _b, transform, value) => mapAction(transform, value);
export const actionCatch = (_type, value, recover) => catchAction(value,
  error => recover(ctor('IO.Error.userError', [error instanceof Error ? error.message : String(error)])));
export const hookPure = (_type, value) => pureHook(value);
export const hookBind = (_a, _b, first, next) => runtime.bindHook(first, next);
export const hookMap = (_a, _b, transform, value) => runtime.mapHook(transform, value);
// `LeanDb.Model.SqlParam.validationError`, as its Lean body: a signed 64-bit integer, or text with no NUL.
const INT64_MIN = -(2n ** 63n), INT64_MAX = 2n ** 63n - 1n;
export const sqlParamValidationError = param => {
  if (param.tag === 'LeanDb.Model.SqlParam.integer') {
    const value = param.fields[0];
    return value >= INT64_MIN && value <= INT64_MAX ? ctor('Option.none') : ctor('Option.some', ['query integer is outside signed 64-bit range']);
  }
  return String(param.fields[0]).includes('\u0000') ? ctor('Option.some', ['query text contains NUL']) : ctor('Option.none');
};
// LeanDB's private `decodeCursorTextV1`, as its Lean body: lowercase hex pairs of UTF-8 bytes.
export const decodeCursorTextV1 = raw => {
  const text = String(raw);
  if (!/^[0-9a-f]*$/.test(text)) return ctor('Except.error', ['invalid query cursor text']);
  if (text.length % 2 !== 0) return ctor('Except.error', ['invalid query cursor text length']);
  const bytes = new Uint8Array(text.length / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(text.slice(2 * i, 2 * i + 2), 16);
  try { return ctor('Except.ok', [new TextDecoder('utf-8', { fatal: true }).decode(bytes)]); }
  catch { return ctor('Except.error', ['invalid UTF-8 in query cursor']); }
};
// LR-2: `LeanReact.Domain.Internal.useExpected` — the `Except.ok` value, or a render error naming the
// broken contract (a view input that does not decode even from its declared defaults).
export const useExpected = (_type, checked, _site) => runtime.mapHook(() => {
  if (checked?.tag === 'Except.ok') return checked.fields[0];
  throw new Error(String(checked?.fields?.[0] ?? 'LeanReact: unexpected value'));
}, pureHook(unit));
export const useCell = (_type, initial, site) => cells.useCell(initial, site);
export const cellRead = (_type, cell) => cell.read;
export const cellModifyGet = (_a, _b, cell, transition) => cell.modifyGet(previous => {
  const pair = transition(previous);
  if (pair?.tag !== 'Prod.mk' || pair.fields.length !== 2) throw new TypeError('Cell transition must return a Lean pair');
  return { result: pair.fields[0], nextValue: pair.fields[1] };
});
export const useState = (_type, initial, site) => runtime.mapHook(state => ctor('LeanReact.State.mk', [
  state.value,
  value => mapAction(() => unit, state.set(value)),
  update => mapAction(() => unit, state.modify(update)),
  state.read,
]), runtime.useState(initial, site));
export const useEffect = (dependencies, setup, site) => runtime.mapHook(() => unit,
  runtime.useEffect(dependencies.map(dependency => {
    const value = dependency.fields[0];
    return dependency.tag === 'LeanReact.Dependency.bool' ? fromBool(value) : value;
  }), setup, site));

const requestSignals = new WeakMap();
const tokenValue = token => ctor('LeanReact.ResourceToken.mk', [ctor('LeanReact.Key.mk', [token.key]), token.generation]);
function resourceState(value) {
  const tag = `LeanReact.ResourceState.${value.status}`;
  if (value.status === 'idle') return ctor(tag);
  const token = tokenValue(value.token);
  if (value.status === 'loading') return ctor(tag, [token]);
  if (value.status === 'success') return ctor(tag, [token, value.value]);
  const failure = value.error.kind === 'loader'
    ? ctor('LeanReact.ResourceFailure.loader', [value.error.error])
    : callFailure(value.error.error) ?? ctor('LeanReact.ResourceFailure.exception', [value.error.message]);
  return ctor(tag, [token, failure]);
}
// LR-07: the host `CallFailure` class (Fetch.mjs) as the portable `Contract.CallFailure`, wrapped in
// `ResourceFailure.call`. Returns null for anything that is not a recognised CallFailure.
const operationId = value => ctor('Contract.OperationId.mk', [String(value?.namespace ?? ''), String(value?.name ?? ''), String(value?.version ?? '')]);
export function callFailure(error) {
  if (!isCallFailure(error)) return null;
  const wrap = failure => ctor('LeanReact.ResourceFailure.call', [failure]);
  switch (error.kind) {
    case 'unauthenticated': return wrap(ctor('Contract.CallFailure.unauthenticated'));
    case 'forbidden': return wrap(ctor('Contract.CallFailure.forbidden'));
    case 'cancelled': return wrap(ctor('Contract.CallFailure.cancelled'));
    case 'versionAhead': return wrap(ctor('Contract.CallFailure.versionAhead'));
    case 'incompatible': return wrap(ctor('Contract.CallFailure.incompatible', [operationId(error.detail?.expected), operationId(error.detail?.received)]));
    case 'decode': return wrap(ctor('Contract.CallFailure.decode', [String(error.code)]));
    case 'protocol': return wrap(ctor('Contract.CallFailure.protocol', [String(error.code)]));
    case 'transport': return wrap(ctor('Contract.CallFailure.transport', [String(error.code)]));
    default: return null;
  }
}
/** Replace the adapter runtime's `onActionError` / `onCallFailure` handlers (see `createRuntime`). */
export const configureRuntime = options => runtime.configure(options);
export const resourceSignal = request => requestSignals.get(request);
export function useResource(_valueType, _errorType, key, loader, dependencies, enabled, site) {
  const load = request => {
    const descriptor = ctor('LeanReact.ResourceRequest.mk', [
      tokenValue(request.token), mapAction(bool, request.cancelled),
      cleanup => mapAction(() => unit, request.onCleanup(cleanup)),
    ]);
    requestSignals.set(descriptor, request.signal);
    return mapAction(result => {
      if (result.tag === 'Except.ok') return { ok: true, value: result.fields[0] };
      if (result.tag === 'Except.error') return { ok: false, error: result.fields[0] };
      throw new TypeError('Compiled resource loader did not return Except');
    }, loader(descriptor));
  };
  const deps = dependencies.map(item => item.tag === 'LeanReact.Dependency.bool' ? fromBool(item.fields[0]) : item.fields[0]);
  return runtime.mapHook(value => ctor('LeanReact.Resource.mk', [
    resourceState(value.state), mapAction(() => unit, value.refresh), mapAction(resourceState, value.read),
  ]), resources.useResource(keyText(key), load, deps, fromBool(enabled), site));
}
export const component = (_propsType, render) => ctor('LeanReact.Component.mk', [render, 'Anonymous']);
export const componentNamed = (_propsType, name, value) => ctor('LeanReact.Component.mk', [value.fields[0], name]);
export const element = (_propsType, descriptor, props) => runtime.foreignElement(hostComponent(descriptor), { leanProps: props, leanDescriptor: descriptor });
export const text = value => runtime.text(value);
export const fragment = children => runtime.fragment(children);
export const empty = null;
export const keyed = (key, child) => runtime.keyed(keyText(key), child);
export const keyedEach = (_type, items, key, row) => runtime.keyedEach(items, item => keyText(key(item)), row);

function eventPayload(tag, value) {
  if (tag === 'LeanReact.ChangeEvent.mk') return ctor(tag, [value.value, bool(value.checked)]);
  const flags = [bool(value.alt), bool(value.ctrl), bool(value.metaKey), bool(value.shift)];
  return ctor(tag, tag === 'LeanReact.KeyEvent.mk' ? [value.key, ...flags, bool(value.repeat)] : flags);
}
// LR-02 DOM surface: payload codecs for the added event records (field order follows Core.lean).
const focusPayload = value => ctor('LeanReact.FocusEvent.mk', [value.value]);
const inputPayload = value => ctor('LeanReact.InputEvent.mk', [value.value, bool(value.isComposing)]);
const pastePayload = value => ctor('LeanReact.PasteEvent.mk', [value.text,
  value.html == null ? ctor('Option.none') : ctor('Option.some', [value.html])]);
const scrollPayload = value => ctor('LeanReact.ScrollEvent.mk', [BigInt(value.scrollTop), BigInt(value.scrollLeft)]);
const modifierFields = value => [bool(value.alt), bool(value.ctrl), bool(value.metaKey), bool(value.shift)];
const pointerPayload = value => ctor('LeanReact.PointerEvent.mk', [BigInt(value.x), BigInt(value.y), BigInt(value.width),
  BigInt(value.height), BigInt(value.button), BigInt(value.pointerId), ...modifierFields(value)]);
const wheelPayload = value => ctor('LeanReact.WheelEvent.mk', [BigInt(value.x), BigInt(value.y), BigInt(value.width),
  BigInt(value.height), BigInt(value.deltaX), BigInt(value.deltaY), ...modifierFields(value)]);
const keyOutcome = value => value?.tag === 'LeanReact.KeyOutcome.preventDefault' ? 'preventDefault' : 'continue';
export function node(tag, attributes, children) {
  const props = {};
  for (const attribute of attributes) {
    const [name, value] = attribute.fields;
    switch (attribute.tag) {
      case 'LeanReact.Attribute.string': props[name] = value; break;
      case 'LeanReact.Attribute.bool': props[name] = fromBool(value); break;
      case 'LeanReact.Attribute.press': props.onClick = runtime.onClick(payload => name(eventPayload('LeanReact.PressEvent.mk', payload))); break;
      case 'LeanReact.Attribute.change': props.onChange = runtime.onChange(payload => name(eventPayload('LeanReact.ChangeEvent.mk', payload))); break;
      case 'LeanReact.Attribute.keyDown': props.onKeyDown = runtime.onKeyDown(payload => mapAction(keyOutcome, name(eventPayload('LeanReact.KeyEvent.mk', payload)))); break;
      // LR-02 DOM surface: added attribute constructors. `name` holds the handler (or style entries) slot.
      case 'LeanReact.Attribute.keyUp': props.onKeyUp = runtime.onKeyUp(payload => name(eventPayload('LeanReact.KeyEvent.mk', payload))); break;
      case 'LeanReact.Attribute.focus': props.onFocus = runtime.onFocus(payload => name(focusPayload(payload))); break;
      case 'LeanReact.Attribute.blur': props.onBlur = runtime.onBlur(payload => name(focusPayload(payload))); break;
      case 'LeanReact.Attribute.input': props.onInput = runtime.onInput(payload => name(inputPayload(payload))); break;
      case 'LeanReact.Attribute.paste': props.onPaste = runtime.onPaste(payload => name(pastePayload(payload))); break;
      case 'LeanReact.Attribute.mouseEnter': props.onMouseEnter = runtime.onMouseEnter(payload => name(eventPayload('LeanReact.PressEvent.mk', payload))); break;
      case 'LeanReact.Attribute.mouseLeave': props.onMouseLeave = runtime.onMouseLeave(payload => name(eventPayload('LeanReact.PressEvent.mk', payload))); break;
      case 'LeanReact.Attribute.scroll': props.onScroll = runtime.onScroll(payload => name(scrollPayload(payload))); break;
      case 'LeanReact.Attribute.pointerDown': props.onPointerDown = runtime.onPointerDown(payload => name(pointerPayload(payload)), fromBool(value)); break;
      case 'LeanReact.Attribute.pointerMove': props.onPointerMove = runtime.onPointerMove(payload => name(pointerPayload(payload))); break;
      case 'LeanReact.Attribute.pointerUp': props.onPointerUp = runtime.onPointerUp(payload => name(pointerPayload(payload))); break;
      case 'LeanReact.Attribute.pointerCancel': props.onPointerCancel = runtime.onPointerUp(payload => name(pointerPayload(payload))); break;
      case 'LeanReact.Attribute.wheel': props.onWheel = runtime.onWheel(payload => name(wheelPayload(payload))); props.ref = runtime.wheelRef; break;
      case 'LeanReact.Attribute.submit': props.onSubmit = runtime.onSubmit(name); break;
      case 'LeanReact.Attribute.style': props.style = Object.fromEntries(name.map(entry => [entry.fields[0], entry.fields[1]])); break;
      // LR-06 router link clicks.
      case 'LeanReact.Attribute.navigate': props.onClick = runtime.onNavigate(name); break;
      case 'LeanReact.Attribute.activateRow': {
        const activate = runtime.onPress(name);
        props.tabIndex = 0;
        props.onClick = event => {
          const control = event.target.closest?.('a[href], button, input, select, textarea, summary, [contenteditable], [role="button"], [role="link"], [tabindex]');
          if (!event.defaultPrevented && (!control || control === event.currentTarget)) activate(event);
        };
        props.onKeyDown = event => {
          if (event.defaultPrevented || event.target !== event.currentTarget ||
              (event.key !== 'Enter' && event.key !== ' ')) return;
          event.preventDefault();
          if (!event.repeat) activate(event);
        };
        break;
      }
      default: throw new TypeError(`Unknown LeanReact attribute: ${attribute.tag}`);
    }
  }
  return runtime.dom(tag, props, children);
}

const contexts = new WeakMap();
export function createContext(_type, _typeName, name, defaultValue) {
  const descriptor = ctor('LeanReact.Context.mk', [name, defaultValue, null, null]);
  contexts.set(descriptor, runtime.createContext(name, defaultValue));
  return descriptor;
}
function hostContext(descriptor) {
  const context = contexts.get(descriptor);
  if (!context) throw new TypeError('Context was not created through the LeanReact compiler adapter');
  return context;
}
export const useContext = (_type, descriptor, site) => runtime.useContext(hostContext(descriptor), site);
export const provide = (_type, descriptor, value, child) => runtime.provide(hostContext(descriptor), value, child);

// LR-03 imperative handles: `LeanReact.foreign {P H} name props` resolves `name` in this registry.
const foreignAdapters = new Map();
const handleResult = result => result.ok ? ctor('LeanReact.HandleResult.ok', [result.value]) : ctor('LeanReact.HandleResult.unmounted');
/** Register the host side of `LeanReact.foreign name`. `component` is an ordinary React component that
 * exposes its API through `React.useImperativeHandle(ref, ...)`; `props(leanProps)` decodes the Lean props
 * record into React props; `ops(invoke)` builds the Lean ops record, where `invoke(method, args, encode)` is an
 * Action resolving to `HandleResult` with `encode(result)` as the `.ok` payload (default: Lean Unit).
 * Registration must happen before the first render that reaches the element; re-registering replaces. */
export function registerForeign(name, { component, props: decodeProps = value => value, ops: buildOps, children = () => [] }) {
  if (typeof name !== 'string' || !name) throw new TypeError('registerForeign requires a stable non-empty name');
  if (typeof component !== 'function' || typeof buildOps !== 'function') throw new TypeError(`registerForeign("${name}") requires component and ops`);
  foreignAdapters.set(name, { component, decodeProps, buildOps, children });
}
export function foreign(_propsType, _opsType, name, foreignProps) {
  const adapter = foreignAdapters.get(name);
  if (!adapter) throw new TypeError(`No host adapter registered for LeanReact.foreign "${name}"; call registerForeign before rendering`);
  const [props, onReady, onGone] = foreignProps.fields;
  return runtime.handleElement(adapter.component, adapter.decodeProps(props), {
    onReady, onGone,
    adapt: (invoke, alive) => ctor('LeanReact.Handle.mk', [adapter.buildOps((method, args = [], encode = () => unit) =>
      mapAction(result => handleResult(result.ok ? { ok: true, value: encode(result.value) } : result), invoke(method, args))), mapAction(bool, alive)]),
  }, adapter.children(props));
}

// LR-06 router: `LeanReact.useLocation site` (hook primitive `router`, arity 1) plus URL helper intrinsics.
// `router.setHistory(createMemoryHistory(path))` before mounting swaps the browser history for tests/SSR.
export const router = createRouterHooks(React, runtime);
export const useLocation = site => runtime.mapHook(state => ctor('LeanReact.RouteState.mk', [
  state.location,
  path => mapAction(() => unit, state.navigate(path)),
  path => mapAction(() => unit, state.replace(path)),
  mapAction(() => unit, state.back),
]), router.useLocation(site));
const pair = ([left, right]) => ctor('Prod.mk', [left, right]);
export const routeSplit = location => pair(splitLocation(location));
export const routeSegments = path => segments(path);
export const routeNat = segment => { const value = parseNat(segment); return value == null ? ctor('Option.none') : ctor('Option.some', [value]); };
export const queryParse = search => parseQuery(search).map(pair);
export const queryEncode = pairs => encodeQuery(pairs.map(entry => entry.fields));

// The mounted app that compiled `call`/`navigate` act on (LR-06; one per document).
let mountedApp = null;
export const appInstall = installed => action(() => {
  mountedApp = installed.tag === 'Option.some' ? installed.fields[0] : null;
  return unit;
});
export const appCurrent = action(() => mountedApp ? ctor('Option.some', [mountedApp]) : ctor('Option.none'));

// Declarative components (LeanReact.Program.Effects): host capabilities behind `Cmd` and `Sub`.
const reportSpawned = error => console.error(error);
export const programSleep = ms => action(() => new Promise(resolve => setTimeout(() => resolve(unit), Number(ms))));
export const programNow = action(() => BigInt(Date.now()));
export const programRandom = bound => action(() => {
  if (bound <= 0n) return 0n;
  const words = new Uint32Array(2);
  globalThis.crypto.getRandomValues(words);
  return ((BigInt(words[0]) << 32n) | BigInt(words[1])) % bound;
});
export const programStorageGet = key => action(() => {
  const value = globalThis.localStorage?.getItem(key);
  return value == null ? ctor('Option.none') : ctor('Option.some', [value]);
});
export const programStorageSet = (key, value) => action(() => { globalThis.localStorage?.setItem(key, value); return unit; });
export const programFocus = id => action(() => { globalThis.document?.getElementById(id)?.focus(); return unit; });
export const programNavigate = (path, replace) => action(() => {
  const history = router.history();
  if (fromBool(replace)) history.replace(path); else if (path !== history.current()) history.push(path);
  return unit;
});
export const programEvery = (ms, tick) => action(() => {
  const timer = setInterval(() => { try { runAction(tick); } catch (error) { reportSpawned(error); } }, Number(ms));
  return action(() => { clearInterval(timer); return unit; });
});
export const programKeys = handler => action(() => {
  const listener = event => { try { runAction(handler(eventPayload('LeanReact.KeyEvent.mk', {
    key: String(event.key), alt: event.altKey, ctrl: event.ctrlKey, metaKey: event.metaKey, shift: event.shiftKey, repeat: event.repeat }))); }
    catch (error) { reportSpawned(error); } };
  globalThis.document.addEventListener('keydown', listener);
  return action(() => { globalThis.document.removeEventListener('keydown', listener); return unit; });
});
export const programSpawn = work => action(() => {
  try {
    const result = runAction(work);
    if (result != null && typeof result.then === 'function') Promise.resolve(result).catch(reportSpawned);
  } catch (error) { reportSpawned(error); }
  return unit;
});

export function mountElement(descriptor, props = unit) { return element(null, descriptor, props); }
export function asReactComponent(descriptor, decodeProps = value => value) {
  function ExportedLeanComponent(props) { return mountElement(descriptor, decodeProps(props)); }
  ExportedLeanComponent.displayName = descriptor.fields[1];
  return ExportedLeanComponent;
}
export { ctor, unit, bool, fromBool, runAction };
