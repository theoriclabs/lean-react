# LeanReact

[Overview](../README.md) · [How-to guide](HOW_TO.md) · [Application pages](CANONICAL_UI.md) · [API reference](../engine/LeanReact/API.md)

LeanReact compiles Lean components to JavaScript and renders them with React. Frontend and backend code can share types and validation rules. The optional [server adapter](../adapters/server/README.md) serves pages alongside LeanAPI routes.

![LeanReact playground with a live counter beside its Lean source](images/showcase.png)

## Run locally

You’ll need Git, Node 22.13 or newer, and [elan, the Lean version manager](https://github.com/leanprover/elan#installation). Think of elan like nvm: it installs the Lean version selected by this project. Follow its installation instructions for your OS, then open a new terminal.

```sh
git clone https://github.com/theoriclabs/lean-react.git
cd lean-react
npm ci
npm run dev
```

Open **http://localhost:4173**. The first build may download the Lean compiler. The examples run in browser memory, so you can try them immediately.

Start by editing the [counter component](../examples/lean/Examples/Showcase.lean). The dev server rebuilds when you save; refresh the browser to see the change.

The [counter walkthrough](../README.md#a-counter-in-lean) introduces props, hooks and event handlers. The [first-form tutorial](HOW_TO.md#build-your-first-form) covers compilation and mounting.

## Build by composing

Pass an editor into a form. Pass a row component into a list. Share a custom hook between two layouts. These are ordinary values and functions, so you can change one piece without rewriting the whole screen.

The playground includes:

- A ticket workspace with interchangeable layouts and field editors.
- Collection forms that keep each row’s state when you reorder them and preserve invalid input while you edit.
- A context provider and consumer built in separate libraries that share live updates.
- A feedback form built from typed `form`, `textarea` and `select` helpers: blur validation, paste handling, Enter-to-submit without a reload, and a key handler that decides whether the browser default runs.
- A canvas widget driven through a typed imperative handle, and a two-screen routed example under `/router/` with deep links, back/forward, and in-place link clicks.

![Ticket workspace with a saved edit and replaceable layouts and editors](images/workspace.png)

![Collection form with keyed rows, validation errors, and the Lean source that composes the editor](images/collections.png)

Shared domain definitions, called *ontologies* in this project, describe application data and its rules. For example, the same title validator can run in your form and on a Lean backend. Start with a type and a parsing function; add richer descriptions when your application needs them.

## DOM, forms and accessibility

`DOM.*` helpers cover the ordinary HTML surface with typed props: headings through `h6`, landmarks (`nav header footer main aside`), text (`strong em code pre kbd`), tables, `img`, `dialog`, `details`/`summary`, and the controls `input`, `textarea`, `select`/`«option»`, `button` and `form`. Shared props include `tabIndex`, `hidden`, `data` (rendered as `data-*`), the common `aria*` attributes and an inline `style` array keyed by a closed `StyleProp` enum, so a misspelled CSS property is a compile error. Event payloads use immutable Lean records such as `ChangeEvent`, `KeyEvent` and `PointerEvent`. `DOM.form` prevents the browser's default navigation before running `onSubmit`. `onKeyDown` returns a `KeyOutcome` (`.continue` or `.preventDefault`); handlers returning `Action Unit` still compile and mean `.continue`. See the [API reference](../engine/LeanReact/API.md#dom-helpers-and-events) for the full table and accessibility notes.

## CSS and existing React libraries

Use regular CSS files and `className` props. JavaScript and TypeScript can consume the generated components too.

Existing React libraries need an explicit binding between their props and Lean. There’s a working foreign-component example in the [interop guide](HOW_TO.md#existing-react-components-including-shadcn). shadcn and Tailwind aren’t configured out of the box.

## What to expect

LeanReact is pre-1.0, and APIs can change between minor releases. Apps have one canonical shape: hook components over `LeanReact.Domain`, with typed endpoint pages, loads and commands, view tables, `useDraft`, and the frozen workbench widgets. See [the canonical UI paradigm](CANONICAL_UI.md). Set `Shell.renderHtml` to `true` for server-rendered pages whose browser markup matches the native render. Only a subset of Lean compiles to JavaScript, and nested routing, React Server Components and automatic JS/TS bindings are still ahead. See [current support and limits](IMPLEMENTED.md).

To build your own screen, follow the [how-to guide](HOW_TO.md). If you’re using a coding agent, ask it to read [SKILL.md](../SKILL.md) first.

Application code lives in [examples/](../examples/README.md); reusable framework code lives in [engine/](../engine/README.md). Contributor checks are in the [development guide](HOW_TO.md#check-and-debug-your-work).
