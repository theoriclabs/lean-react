// Browser host of the LR-2 declarative E2E (`tests/browser/declarative.spec.mjs`). It mounts
// `Declarative.appComponent`: the golden spec's `FrontPage` and `Playground` pages plus the test
// pages, compiled by LeanJS. The generated `tsim` client talks to `server.mjs` over real `fetch`,
// including the `SimulateKernel` event stream. As `adapters/server/browser/App.mjs` does for a
// full-stack app, the document owns the location: the app's shell pushes and replaces history
// entries, and back/forward (`popstate`) re-render the app at the new address.
import React, {useSyncExternalStore} from 'react';
import {createRoot} from 'react-dom/client';
import * as program from '../../domain/generated/declarative.mjs';
import {createClient} from '../../domain/generated/tsim/operations.mjs';
import {action} from '../../../engine/runtime/actions.mjs';
import {mountElement, ctor} from '../../../engine/adapters/leanjs-react.mjs';
import {createContractInterpreter} from '../../../engine/adapters/leanjs-contract.mjs';
// The frozen `leanreact.code_editor` foreign, registered as an app bundle registers it.
import {registerCodeEditor} from '../../../adapters/server/browser/CodeEditor.mjs';

registerCodeEditor();
const unit = ctor('PUnit.unit');
const none = ctor('Option.none');
const here = () => window.location.pathname + window.location.search;

// What the shell was asked to do, in order, for the spec to read (`window.__declarative.events`).
const events = [];
const listeners = new Set();
let snapshot = Object.freeze({path: here(), failure: ''});
const update = changes => {
  snapshot = Object.freeze({...snapshot, ...changes});
  listeners.forEach(listener => listener());
};

const client = createClient({fetch: (url, init) => window.fetch(url, init)});
const interpreter = createContractInterpreter({program, client});
const requestClient = request => createContractInterpreter({program, client, request});
const streamClient = (request, onProgress) => createContractInterpreter({program, client, request, onProgress});
const component = program['Declarative.appComponent'](interpreter, requestClient, streamClient);
const shell = program['Declarative.shellProps'](0n, action(() => 0n),
  error => action(() => {
    events.push(['framework', error.tag]);
    update({failure: 'Unable to complete. Try again.'});
    return unit;
  }),
  path => action(() => {
    events.push(['push', path]);
    window.history.pushState({}, '', path);
    update({path: here(), failure: ''});
    return unit;
  }),
  action(() => {events.push(['authenticated']); return unit;}),
  path => action(() => {
    events.push(['replace', path]);
    window.history.replaceState({}, '', path);
    update({path: here()});
    return unit;
  }));

function Root() {
  const state = useSyncExternalStore(listener => {
    listeners.add(listener);
    return () => listeners.delete(listener);
  }, () => snapshot);
  return React.createElement(React.Fragment, null,
    state.failure && React.createElement('p', {role: 'alert', 'data-testid': 'shell-failure'}, state.failure),
    mountElement(component, program['Declarative.appProps'](shell, state.path, none)));
}

window.addEventListener('popstate', () => {
  events.push(['popstate', here()]);
  update({path: here(), failure: ''});
});
window.__declarative = {events};
createRoot(document.getElementById('root')).render(
  React.createElement(React.StrictMode, null, React.createElement(Root)));
