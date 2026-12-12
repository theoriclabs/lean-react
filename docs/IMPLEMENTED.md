# LeanReact implementation and limits

[LeanReact](LEANREACT.md)

This page covers the UI libraries, compiler/runtime integrations and local Tickets fixture. Server routing, authentication and persistence live in [LeanAPI](https://github.com/theoriclabs/leanapi).

The implementation compiles real Lean declarations to JavaScript and runs them through React. The public source API uses `Component Props`, `Hook α`, and `Action α`. This document describes the current boundary.

## Composition exercised by the examples

| Change | Reused pieces | Evidence |
| --- | --- | --- |
| Switch a board to an inbox | `ListView`, `TicketList`, `Card`, the same ticket values | Browser tests |
| Replace a card footer | A `TicketSummary → Element` prop | Browser tests |
| Use editor behavior in a page and an inline panel | `useTicketEditor`, `useForm`, `editorBody` | Browser tests |
| Replace an input with a textarea while keeping the draft | `FieldBinding String`, an editor component prop | Browser tests |
| Replace local storage with a remote service | The same compiled `Workspace`, an ordinary `TicketService Action` record | Generated-component integration tests |
| Reorder stateful children | `keyedEach`, stable component definitions, scoped keys | Generated-component integration tests |
| Supply a function-bearing provider | `Context Formatter`, a nested component | Generated-component integration tests |
| Share a context across compiled libraries | One shared ESM dependency, independently compiled provider and consumer | Mounted/SSR integration and browser tests |
| Compose a collection form with nested field validation | `Editor.list`, `DraftParser.list/product`, focused fields, stateful keyed rows | Generated validation and browser tests |
| Call a foreign React component | A named intrinsic with a typed Lean reference, callback, and child element | Generated-component integration tests |
| Build a form from typed controls | `DOM.form`, `textarea`, `select`, blur validation, paste snapshots, `KeyOutcome` | Generated-component integration, reference and browser tests |
| Draw a diagram and an interactive timeline | `LeanReact.SVG`, `onPointerDown`/`Move`/`Up` with pointer capture, `onWheel` | Generated-component integration and browser tests |
| Show 100,000 rows or a wide grid | `virtualList`, `virtualGrid` (fixed sizes, overscan, keyed rows, sticky leading columns); a `foreign` canvas for a million intervals with clicks mapped back in Lean | Generated-component integration and browser tests |
| Drive an imperative JavaScript widget | `foreign`, `Handle`, `HandleResult`, a `useCell`-held handle, `registerForeign` | Generated-component integration, reference and browser tests |
| Route between screens | A `Route` type with a `RouteCodec`, `routerProvider`, `useRoute`, `Router.link` | Generated-component integration, reference and browser tests |
| Write a component as a model, messages, `update` and `view` (experimental since v0.6; see [CANONICAL_UI.md](CANONICAL_UI.md)) | `LeanReact.Program`: `Html`/`Attr` data with element combinators, `Cmd` (`perform`, `after`, `navigate`, `focus`, `store`/`load`, `random`, `now`), keyed `Sub`s (`every`, `onKey`, `source`), `Component.toElement`/`embed`, keyed children, interop with hooks; `Program.Testing` (simulate, queries, clicks, snapshots); `Component.toSys` with `invariant`/`preserves`; `Cmd.call` typed by `LeanApi.Core` endpoints | Seven axiom-audited theorems, native behavior tests, ABI round-trip and jsdom host tests |
| Pages over typed endpoints | `form`, `call`, `load`, `App` with `page path body` or `path ==> body`, actor-only endpoints and background reloads | `npm run test:domain` (jsdom) |
| [Published views](CANONICAL_UI.md#declarative-pages-over-published-views) | `useView`, `viewSection`, `viewOne`, tabs, sorting, filters and `useCommand` progress | Domain and Chromium tests |
| [Server-rendered pages](../adapters/server/README.md) | Collect-mode reads, request credentials, cache policy and hydration on SQLite and PostgreSQL | `node tests/server/check.mjs` |
| Edit a server value in a workbench and validate it live | `useDraft` (follows a clean seed, keeps edits, same `rules` as the server), `codeEditor`, `manifestEditor`, `metricStrip`, `stallBreakdownChart`, `hotspotTraceTable`, `splitPane`: the [frozen leaf-widget contract](CANONICAL_UI.md#the-frozen-leaf-widget-contract) | Proofs about the draft model; native reference-render and SSR tests; SSR hydration and re-render tests in `npm run test:domain` (jsdom) |
| Show a loaded value without a bespoke view | `render` / `renderWith`: records as `dl`, lists of records as tables, references as links, UTC times, enums as labels; per-type and per-field overrides | `npm run test:domain` (jsdom) |
| Extend a saved query | `openTickets`, `inboxTitles`, `Query.filter/map/take/cross` | Lean and generated-domain tests |
| Consume domain behavior outside React | `examples/generated/domain.mjs` | Independent Node consumer and TypeScript checks |

These changes use existing functions and values. Domain modules import neither SQLite nor React. The browser and injected services can use the same `Title.parse` and `applySave` definitions.

## Source and host boundaries

`engine/` contains the reusable Lean libraries, JavaScript runtime, and React bridge. Its default Lake build excludes examples. `LeanReact.Compiler` supplies reusable intrinsic registration and hook configuration; applications provide the JavaScript module path for their output location.

`examples/lean/Examples/Tickets/Domain.lean` contains the example's values and behavior. `Contracts.lean` defines its public codecs and operations. `Components.lean` contains its components, hooks, and local service interpreter. `Queries.lean` extends neutral query descriptions. The web entry point, independent consumer and application adapters also live under `examples/`. The `examples/lean` source root preserves `Examples.*` imports without a filesystem case collision. Generated modules and browser assets live in `examples/generated/` and `examples/dist/`.

`LeanJS` lowers Lean's pure LCNF representation to ESM. Its intrinsic registry replaces native reference implementations at named boundaries. The compiler keeps exact integers as `bigint`, ordinary constructor values as tagged records, and closures as callable JavaScript functions. Generated `.d.ts`, `.d.mts`, and manifest files describe that ABI. They do not pretend encoded Lean records are plain JavaScript objects.

`engine/adapters/leanjs-react.mjs` is the concrete value adapter. Lean component descriptors retain their render closure and name; a stable React wrapper owns each descriptor's identity. State, events, resources, and providers cross this adapter. `examples/consumer/typescript.tsx` shows how an ordinary TypeScript component wrapper uses generated Lean constructor types.

The native reference interpreter supports explicit rendering, events, and effect commits. It is useful for Lean tests and does not implement React reconciliation. The browser uses React's actual state and lifecycle.

`WorkspaceProps.serviceKey` is a mount boundary. Changing it creates an independent workspace, so pending actions from one service cannot update another service's editor or rows. Refreshes within the same service preserve drafts; incoming list values cannot replace a newer saved revision.

## Styling and the JavaScript/TypeScript ecosystem

The current styling path is ordinary CSS. The demo loads `examples/web/style.css`, which the build copies into `examples/dist/`. Lean components select classes through typed DOM props:

```lean
DOM.div { className := some "card" } #[text "A styled Lean component"]
```

Inline styles use `style : Array (StyleProp × String)`, a closed enum of React's camelCase property names mapped to a React `style` object, or the typed `inline : Inline` (`left := some (.px 12)`; lengths `.px`/`.pct`/`.rem`/`.em`/`.vh`/`.vw`/`.fr`/`.calc`, colours `.hex`/`.rgb`/tokens). `LeanReact.Style` adds styles as values: a `Style` has rules and variants (hover, focus, selected, …), elements take it in `styles`, and its class name is generated from its name and rules, so two styles cannot share a class by accident. ``LeanReact.Compiler.writeStylesheet path #[`MyApp]`` extracts one CSS file with every `Style` and `Token` under a namespace (tokens as `:root` custom properties). See `examples/lean/Examples/Styles.lean`. Plain `className` and stylesheets keep working; there is no CSS module integration or Tailwind build step.

Interop works in both directions, through explicit adapters. `examples/lean/Examples/Foreign.lean` gives a foreign React component typed props, an action callback, and an element slot; `examples/adapters/example-foreign.mjs` maps them into an ordinary React component. Imperative components use `foreign name { props, onReady, onGone }`: the host adapter registered with `registerForeign` exposes its API through `useImperativeHandle`, and Lean receives a `Handle` whose operations resolve to a typed `.unmounted` result after the component is gone. `examples/lean/Examples/Sparkline.lean` and `examples/adapters/example-sparkline.mjs` drive a canvas this way. The mounted integration suite exercises both. Conversely, `examples/consumer/typescript.tsx` wraps a generated Lean component with `asReactComponent` and checks the generated declaration types. The standalone domain module can also be imported from Node without React.

This is a manual binding foundation. Tagged Lean records, `bigint` integers, erased argument slots, action values, and callbacks need deliberate host conversion. There is no automatic TypeScript binding importer or general npm compatibility guarantee. Foreign components keep their own React hooks inside their React boundary. Wrapping a complete JavaScript component is often the smallest useful adapter.

shadcn is not installed or tested in this repository. Its normal React components are candidates for these adapters, with the Tailwind and theme setup required by its [manual installation guide](https://ui.shadcn.com/docs/installation/manual). A Button or Card wrapper is a useful first integration. Dialog, Select, and polymorphic trigger composition need explicit contracts and browser checks for controlled values, callbacks, refs, portals, focus, and child forwarding. Imperative access goes through the typed `Handle` protocol above; the Lean DOM API does not provide refs on ordinary DOM elements or an `asChild` forwarding abstraction.

## Tooling languages

LeanJS and the native server adapter are written in Lean. The browser runtime and build scripts use JavaScript and TypeScript. [The compiler harness](../tests/Run.lean) builds fixtures, checks deterministic output, compares native and generated results and runs the isolated Tickets integration. [The regular suite](../scripts/test.mjs) also runs runtime, integration, domain and TypeScript checks. [The server tests](../adapters/server/README.md#tests) run separately.

## Hooks and asynchronous work

Code generation checks exported hooks and reachable component definitions for a fixed primitive hook sequence. It follows named custom hooks with their actual arguments. Conditional child elements and callback actions remain ordinary composition. Hook branches with different sequences, dynamic site labels, and unsupported higher-order or repeated hook execution receive diagnostics. The runtime also compares committed hook traces.

Custom hooks can forward a literal site label supplied by their caller. A component must ultimately have a statically known sequence. For a stateful collection, render a keyed child component for each item. Hoist component-family specializations such as `TicketList := ListView TicketSummary` so their React type stays stable.

`useResource` uses request keys, generations, and committed dependencies to suppress obsolete results. It retains cleanup actions, aborts its host request signal when ownership ends, and keeps domain loader failures distinct from recognised transport failures (`ResourceFailure.call` with the portable `Contract.CallFailure`) and from unexpected host exceptions. An adapter must actually pass that signal to its I/O to stop work; `resourceLoader` in `engine/adapters/contract-service.mjs` does so over `createHttpClient`, and the Tickets browser adapter uses it for the list query, so unmount and rapid refreshes abort the in-flight `fetch`. `createRuntime(React, { onCallFailure })` is the global hook for reacting to a failure kind once.

`State.read` reads the latest committed React value. It does not flush queued updates. Use functional `modify` operations when updates depend on previous state. Actions are deferred and cannot execute during rendering. The browser `Action.catchError` bridge converts host exceptions to `IO.Error.userError`; typed service failures remain values in `Except`.

The local service uses `useCell`, whose `Cell.modifyGet` performs an immediate synchronous transition and returns its result. This lets two saves in one React batch observe each other's revisions. Cells do not request rendering; queries and ordinary React state drive the view. They are local capabilities, not a replacement for the native server's mutex and database transaction.

## Ontologies, forms, and queries

The neutral libraries provide typed paths, optional lenses, scoped nominal IDs, structured validation, descriptors, codecs, and typed operation interpreters. Explicit codec values allow more than one representation of a type. Exact wire integers use canonical decimal strings; optional values retain nested absence distinctions. Record codecs reject unknown fields, and independent field errors accumulate.

Forms keep raw input separate from parsed values. Field bindings support representation mapping, lens focus, optional children, and keyed collection edits. Editors and layouts are caller-supplied components/functions. Derivation and a default widget registry are not required.

The collection example exercises adding, editing, reversing, and removing rows, preserving local row state and DOM identity, and accumulating validation paths across nested fields. The compiler supports `Array.forIn'` and `Array.foldlM` through their safe Lean reference bodies, including ordinary `for` loops and `Array.find?`.

Top-level values initialize automatically before rendering. `LeanJS.Options.libraries` imports public declarations from compiled libraries using their manifests; contexts and components keep their object identity across those imports. See [collections and library linking](COMPOSABILITY.md) for the build API, runnable examples, and dependency constraints.

`Ontology.Query` is a typed description of local stages with a reference interpreter. It supports reusable filters, projections, limits, concatenation, and products. It preserves their written order. Its function fields are local executable values; this is not a serializable SQL language, and there is no SQL pushdown optimizer.

## Browser clients

The Tickets fixture generates browser wire codecs, TypeScript types and its embedded manifest with the pinned LeanAPI package’s `LeanContract.Generate`. A small adapter converts wire values into LeanJS constructors. Tests exercise typed conflicts, transport failures, cancellation and large integer round trips without a bundled server. Generated codecs check schema shape; application validation remains the backend’s responsibility.

## Current limits

- The compiler is pinned to Lean 4.36.0 and supports a documented subset. Arbitrary IO/FFI, unsafe or partial definitions, unregistered native primitives, general Float/fixed-width operations, and advanced dependent eliminations are outside that subset. `Repr`/`reprStr` are not portable (`Std.Format.pretty` is partial and reaches `String.Internal.*`); `toString` on `Nat` is.
- Recursion whose self calls are all tail calls (accumulator style, `let rec`/`where` locals, structural recursion over `List` or `Nat` that returns the recursive call) compiles to a `while (true)` loop and runs on a million elements. Other self-recursion uses the JavaScript stack and receives a compile-time info note naming the function and its call sites; `set_option leanjs.recursion.warn true` makes it a warning and `set_option leanjs.recursion.error true` an error for CI. Prefer, in order: the iterative host builtins below, an accumulator-passing form, then chunking the input. Mutual recursion and recursion under a generic monadic `bind` (including `for` loops over arrays with a generic `Monad`) are not lowered.
- Core `String.take`/`drop`/`extract` and `Substring` are byte-position (`String.Slice`) operations and are not portable. `LeanJS.Portable` supplies scalar-indexed `String.takeScalars`, `dropScalars`, `extractScalars`, `scalarLength`, `foldlScalars` and `ofScalars`; their Lean bodies are the native reference and the compiler substitutes code-point loops.
- Core `Char.isDigit`/`isAlpha`/`isUpper`/`isLower`/`isAlphanum`/`isHexDigit`/`toUpper`/`toLower`, `String.map`/`toUpper`/`toLower`, `String.splitOn` and `String.toNat?`/`toInt?`/`isNat`/`isInt` are substituted, so ordinary code using them generates without an adapter. Core `startsWith`, `endsWith`, `replace`, `trimAscii` and `lines` return or take `String.Slice`; use `LeanJS.Portable`'s `hasPrefix`, `hasSuffix`, `replaceAll`, `trimWhitespace`, `splitLines` and `splitWords`, which agree with them and return `String`s. `List.insertSorted` inserts into a sorted list; `List.mergeSort` and `List.splitBy` are portable for sorting and grouping. Number display without `Float`: `Nat.formatGrouped` (`262,144`), `Int.formatGrouped`, `Nat.formatRatio num den digits` (`12.60`, rounded half up) and `Nat.formatPercent`.

## Iterative host builtins

These names compile to JavaScript loops rather than to their Lean bodies; the exact slot layouts are in the [compiler ABI](../engine/LeanJS/ABI.md).

| Family | Host builtins | Lower through their reference bodies |
| --- | --- | --- |
| `String` | `append`, `length`, `utf8ByteSize`, `contains` (string pattern), `isEmpty`, equality/order, `toList`, `ofList`, `singleton`, `push`, `takeScalars`, `dropScalars`, `extractScalars`, `scalarLength`, `foldlScalars`, `ofScalars`, `map`, `toUpper`, `toLower`, `splitOn`, `toNat?`, `toInt?`, `isNat`, `isInt`, `hasPrefix`, `hasSuffix`, `replaceAll`, `trimWhitespace`, `splitLines`, `splitWords` | `intercalate` |
| `Char` | `toNat`, `ofNat`, equality, `<`, `≤`, `isDigit`, `isAlpha`, `isUpper`, `isLower`, `isAlphanum`, `isHexDigit`, `toUpper`, `toLower` | — |
| `List` | `length`, `attachWith`, `foldl`, `map`, `flatMap`, `append`, `filter`, `reverse`, `take`, `drop`, `splitAt`, `zip`, `zipWith`, `zipIdx`, `replicate`, `range`, `range'`, `foldr`, `getLast?`, `getLast`, `all`, `any`, `mergeSort` (with the `*TR`/auxiliary names LCNF calls) | pattern matching, `Option.getD`, other List functions (JS stack) |
| `Array` | `mk`, `range`, `ofFn`, `toList`, `size`, `push`, `pop`, `append`, `get`/`get!`/`getD`, `set`/`set!`, `foldl`, `filter`, `map`, `extract`, `zipWith`, `zip`, `foldr`, `findIdx?`, `insertIdx`, `insertIdx!`, `eraseIdx`, `eraseIdx!` | `take`, `drop`, `insertIdxIfInBounds`, `eraseIdxIfInBounds`, `forIn'`, `foldlM`, `find?`, `xs[i]?` |

The compiler suite compares the native and generated results of selected string, list and array operations on 10,000 random inputs, including strings with emoji, ZWJ sequences and astral-plane scalars, and slices 100,000-element strings and lists without stack growth.

## Rendering and routing

- `LeanReact.SVG` covers `svg` (with `viewBox`), `g`, `rect`, `line`, `path` (typed `PathCommand`s), `polyline`, `text`, `defs`, `marker` (and an `arrowhead` helper) and `title`, with integer coordinates (no `Float`) and the shared `Props`. Pointer events (`onPointerDown`/`Move`/`Up` with `capturePointer`, and `onWheel`, which stops page scrolling over the element) carry `x`/`y` relative to the target and the target's `width`/`height`; see `examples/lean/Examples/Diagram.lean` (`?example=svg`).
- The function-based DOM API is implemented, including form controls, focus/blur/input/paste/key/mouse/scroll/pointer/wheel payloads, `tabIndex`, `data-*`, common `aria*` attributes and a typed inline `style`. Use `node` for other tags and `Attribute.string`/`.bool` for extra attributes. New event types need a host binding. JSX-like `view%` syntax, automatic ontology derivation, incremental code generation, and source-level JavaScript maps are not implemented. The bundler emits ordinary JavaScript source maps.
- Native `TypeName` instances used only by context reference semantics need explicit erased intrinsic bindings. Context export ordering is automatic; contexts created inside render still need to be hoisted.
- An `App` routes its own pages and binds path parameters. Outside an `App`, use `routerProvider`, `useRoute` and `Router.link` with a `RouteCodec`. `useRouter` is deprecated. The browser uses same-origin history over `pathname + search`. The native reference uses in-memory history. Nested routing and code splitting are unsupported.
- Live data: when the server supplies an events endpoint, the browser opens one same-origin `EventSource` per mounted app (`adapters/server/browser/App.mjs`). It subscribes to the entities that the mounted `useLoad` reads depend on. An `invalidate` event re-reads the changed entities in the background while current rows stay visible (`LoadOptions.keepPreviousData`). The stream pauses while the document is hidden and reconnects with jittered exponential backoff. There is no normalized client cache, optimistic mutation framework or React Server Components integration. With `Shell.renderHtml` enabled, `LeanReactServer` renders pages natively with `LeanReact.Reference`, and the browser hydrates that markup.
- LeanJS also compiles structures with proof fields, `Count`/`Fin` subtypes, proof arguments and identity casts (`tests/compiler/ProofFields.lean`).
- The [optional server adapter](../adapters/server/README.md) collects `useView` reads through LeanAPI routes and preloads successful responses for the browser. LeanAPI supplies authentication, authorization and persistence.

The [compiler ABI](../engine/LeanJS/ABI.md), [ontology API](https://github.com/theoriclabs/leanontology/blob/main/LeanOntology/API.md), [React API](../engine/LeanReact/API.md) contain the detailed contracts and focused commands.
