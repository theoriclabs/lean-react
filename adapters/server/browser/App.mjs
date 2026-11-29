// The browser entry of a full-stack app (`app% Name where app := X`, `LeanReactServer`):
// mounts the compiled `App.component X` over the generated route client. Staged next to
// `domain.mjs` (LeanJS), `operations.mjs` and `pages.json` (the app's emit step) and the
// runtime, then bundled into `app.mjs`.
import React, {useSyncExternalStore} from 'react';
import {createRoot, hydrateRoot} from 'react-dom/client';
import * as program from './domain.mjs';
import {createClient} from './operations.mjs';
import assembly from './pages.json' with {type: 'json'};
import {action, runAction} from './runtime/actions.mjs';
import {mountElement, ctor} from './runtime/leanjs-react.mjs';
import {createContractInterpreter, createJsonBridge} from './runtime/leanjs-contract.mjs';
import {parseJson} from './runtime/Fetch.mjs';
import {registerCodeEditor} from './CodeEditor.mjs';

registerCodeEditor();

const unit = ctor('PUnit.unit');
const none = ctor('Option.none');
const identityKey = value => JSON.stringify([value.namespace, value.name, value.version]);
const leanList = values => values.reduceRight((tail, head) => ctor('List.cons', [head, tail]), ctor('List.nil'));
function fromList(value) {
  const result = [];
  for (let tail = value; tail.tag === 'List.cons'; tail = tail.fields[1]) result.push(tail.fields[0]);
  return result;
}

export function readCookie(name, document = globalThis.document) {
  const entries = document.cookie.split(';').map(value => value.trim().split('='));
  const matching = entries.filter(parts => parts[0] === name);
  return matching.length === 1 && matching[0].length === 2 ? matching[0][1] : '';
}

/** The route-client transport: every request but a GET carries the CSRF header, read from
its cookie at send time. */
export function routeFetch(fetchImpl, csrfName, document = globalThis.document) {
  return (url, init = {}) => {
    const headers = new Headers(init.headers);
    if ((init.method ?? 'GET').toUpperCase() === 'GET') {
      // A read triggered by an invalidation must revalidate even a fresh public cache entry.
      return fetchImpl(url, {...init, headers, cache: init.cache ?? 'no-cache'});
    }
    if (csrfName) {
      const csrf = readCookie(csrfName, document);
      if (csrf) headers.set('x-csrf-token', csrf);
    }
    return fetchImpl(url, {...init, headers});
  };
}

/** Manage one stream across the mounted app's enabled loads. */
function liveReads(window, bootstrap, invalidate) {
  const document = window.document;
  if (!bootstrap.eventsPath || !window.EventSource)
    return {watch() {}, reset() {}, close() {}};
  const url = new URL(bootstrap.eventsPath, window.location.href);
  if (url.origin !== window.location.origin)
    throw new TypeError('LeanReact invalidations require a same-origin events path');
  const allowed = new Set(bootstrap.eventsEntities);
  const known = new Map(bootstrap.revisions ?? []);
  let generation = 0n, wanted = '', source, timer, failures = 0;
  let attempted = false, closed = false, scheduled = false;
  const queued = new Set();

  function stop() {
    if (timer !== undefined) window.clearTimeout(timer);
    timer = undefined;
    const current = source;
    source = undefined;
    current?.close();
  }

  function refresh(entities) {
    if (!queued.size) {
      const scope = generation;
      window.queueMicrotask(() => {
        if (closed || scope !== generation) return;
        const changed = [...queued];
        queued.clear();
        if (changed.length) invalidate(scope, changed);
      });
    }
    for (const entity of entities) queued.add(entity);
  }

  function connect() {
    if (closed || document.hidden || !wanted || source || timer !== undefined) return;
    url.searchParams.set('entities', wanted);
    const entities = new Set(wanted.split(','));
    const catchUp = attempted;
    attempted = true;
    const current = new window.EventSource(url.href);
    source = current;
    current.addEventListener('open', () => {
      if (source !== current) return;
      failures = 0;
      // Hosts without revision snapshots conservatively reread on reconnect.
      if (catchUp && !bootstrap.revisions) refresh(entities);
    });
    current.addEventListener('invalidate', event => {
      if (source !== current) return;
      let value;
      try { value = parseJson(event.data); } catch { return; }
      if (!value || !entities.has(value.entity) ||
          !(typeof value.revision === 'bigint' || Number.isSafeInteger(value.revision)) ||
          value.revision < 0) return;
      const revision = BigInt(value.revision);
      if (known.has(value.entity) && BigInt(known.get(value.entity)) >= revision) return;
      known.set(value.entity, revision);
      refresh([value.entity]);
    });
    current.addEventListener('error', () => {
      if (source !== current) return;
      stop();
      const delay = Math.min(30_000, 500 * 2 ** Math.min(failures++, 6));
      timer = window.setTimeout(() => { timer = undefined; connect(); }, delay * (0.75 + Math.random() * 0.5));
    });
  }

  let desired = '';
  function watch(scope, entities) {
    if (closed || scope !== generation) return;
    desired = [...new Set(entities.filter(entity => allowed.has(entity) && !entity.includes(',')))].sort().join(',');
    if (scheduled) return;
    scheduled = true;
    window.queueMicrotask(() => {
      scheduled = false;
      if (closed || desired === wanted) return;
      stop();
      failures = 0;
      wanted = desired;
      connect();
    });
  }
  function visibility() {
    if (document.hidden) stop(); else connect();
  }
  document.addEventListener('visibilitychange', visibility);
  return {
    watch,
    reset(scope) {
      stop();
      generation = scope;
      desired = wanted = '';
      failures = 0;
      attempted = false;
      known.clear();
      queued.clear();
    },
    close() {
      closed = true;
      stop();
      queued.clear();
      document.removeEventListener('visibilitychange', visibility);
    },
  };
}

/** A LeanReact `App` (pages.json `app`): its compiled `App.component` routes every page from
the location. The host owns what a document owns: the location, the auth generation, the
signed-in actor (the profile reference as text) and the shared failure channel. */
export function mountDomainApp({window = globalThis.window, root = window.document.getElementById('root'),
    bootstrap = parseJson(window.document.getElementById('leanapp-bootstrap').textContent),
    fetchImpl = globalThis.fetch, baseURL = ''} = {}) {
  const document = window.document;
  const listeners = new Set();
  const refKey = wire => (typeof wire === 'object' && wire !== null && 'key' in wire) ? String(wire.key) : String(wire);
  const actorOf = wire => (wire === null || wire === undefined) ? none : ctor('Option.some', [refKey(wire)]);
  const cookieName = bootstrap.csrfCookie ?? '';
  const json = createJsonBridge(program);
  const preloaded = leanList((bootstrap.preloaded ?? []).map(entry =>
    program[assembly.app.cacheEntry](entry.key, entry.authority, leanList(entry.entities), json.toLean(entry.value))));
  const here = () => window.location.pathname + window.location.search;
  const initialSnapshot = Object.freeze({generation: 0n, actor: actorOf(bootstrap.actor), path: here(), failure: ''});
  let snapshot = initialSnapshot;
  const live = liveReads(window, bootstrap, (generation, entities) =>
    runAction(program[assembly.app.invalidate](generation, leanList(entities))));
  let csrf = cookieName ? readCookie(cookieName, document) : '', pending = null, pendingTimer, closed = false;
  const update = changes => {
    if (changes.generation !== undefined && changes.generation !== snapshot.generation) live.reset(changes.generation);
    snapshot = Object.freeze({...snapshot, ...changes});
    listeners.forEach(listener => listener());
  };
  // A changed or cleared CSRF cookie (sign-out, another tab) is a new auth generation.
  const checkCookie = () => {
    if (!cookieName || closed) return snapshot.generation;
    const next = readCookie(cookieName, document);
    if (next !== csrf && next !== pending?.csrf) {
      csrf = next;
      pending = null;
      update({generation: snapshot.generation + 1n, actor: none});
    }
    return snapshot.generation;
  };
  const generated = createClient({baseURL, fetch: routeFetch(fetchImpl, cookieName, document)});
  const authentication = new Set(assembly.authentication.map(identityKey));
  const client = {...generated, async call(identity, input, options) {
    if (!cookieName || !authentication.has(identityKey(identity))) return generated.call(identity, input, options);
    const generation = snapshot.generation;
    let responseCSRF = '';
    // Per call: the session this response committed, tied to its own typed result.
    const authClient = createClient({baseURL, fetch: routeFetch(async (url, init) => {
      const response = await fetchImpl(url, init);
      responseCSRF = response.headers.get('x-leanapp-auth-csrf') ?? '';
      return response;
    }, cookieName, document)});
    const result = await authClient.call(identity, input, options);
    if (closed) return result;
    if (result.ok && responseCSRF && responseCSRF === readCookie(cookieName, document)) {
      const change = {actor: actorOf(result.value), csrf: responseCSRF};
      if (generation !== snapshot.generation) {
        csrf = responseCSRF; pending = null;
        update({actor: change.actor, generation: snapshot.generation + 1n});
      } else {
        // Applied by the app's authenticationChanged, after the form's own success.
        pending = change;
        window.clearTimeout(pendingTimer);
        pendingTimer = window.setTimeout(() => {
          pendingTimer = undefined;
          if (pending === change) {
            pending = null;
            if (readCookie(cookieName, document) === change.csrf) {
              csrf = change.csrf;
              update({actor: change.actor, generation: snapshot.generation + 1n});
            } else checkCookie();
          }
        }, 0);
      }
    } else if (result.ok) {
      checkCookie();
    }
    return result;
  }};
  const interpreter = createContractInterpreter({program, client});
  const requestClient = request => createContractInterpreter({program, client, request});
  const streamClient = program.__leanjs_fn(2, (request, onProgress) =>
    createContractInterpreter({program, client, request, onProgress}));
  const component = program[assembly.app.component](interpreter, requestClient, streamClient);
  const navigate = path => {
    window.history.pushState({}, '', path);
    update({path: here(), failure: ''});
  };
  const replace = path => {
    window.history.replaceState({}, '', path);
    update({path: here(), failure: ''});
  };
  const authChanged = () => {
    if (!pending) { checkCookie(); return; }
    csrf = pending.csrf;
    update({actor: pending.actor, generation: snapshot.generation + 1n, failure: ''});
    pending = null;
  };
  const framework = error => {
    if (error.tag === 'Contract.CallError.unauthenticated') {
      const hadAuthority = snapshot.actor.tag === 'Option.some' || pending !== null;
      pending = null;
      update({generation: snapshot.generation + (hadAuthority ? 1n : 0n), actor: none, failure: 'Please sign in.'});
    } else update({failure: 'Unable to complete. Try again.'});
  };
  function Root() {
    const state = useSyncExternalStore(listener => {listeners.add(listener); return () => listeners.delete(listener);},
      () => snapshot, () => initialSnapshot);
    const shell = program[assembly.app.shell](state.generation, action(checkCookie),
      error => action(() => {framework(error); return unit;}),
      path => action(() => {navigate(path); return unit;}),
      action(() => {authChanged(); return unit;}),
      path => action(() => {replace(path); return unit;}),
      entities => action(() => {live.watch(state.generation, fromList(entities)); return unit;}));
    return React.createElement(React.Fragment, null,
      state.failure && React.createElement('p', {role: 'alert'}, state.failure),
      mountElement(component, program[assembly.app.props](shell, state.path, state.actor, preloaded)));
  }
  const popstate = () => update({path: here(), failure: ''});
  window.addEventListener('popstate', popstate);
  let poll;
  if (cookieName) {
    window.addEventListener('focus', checkCookie);
    poll = window.setInterval(checkCookie, 250);
  }
  const element = React.createElement(Root);
  const rendered = root.hasAttribute('data-leanapp-rendered');
  const reactRoot = rendered ? hydrateRoot(root, element) : createRoot(root);
  if (!rendered) reactRoot.render(element);
  return {client, navigate, replace, snapshot: () => snapshot, checkCookie,
    close() {
      if (closed) return;
      closed = true;
      live.close();
      if (cookieName) {
        window.clearInterval(poll);
        window.clearTimeout(pendingTimer);
        window.removeEventListener('focus', checkCookie);
      }
      window.removeEventListener('popstate', popstate);
      reactRoot.unmount();
    }};
}

if (globalThis.document?.getElementById('leanapp-bootstrap')) mountDomainApp();
