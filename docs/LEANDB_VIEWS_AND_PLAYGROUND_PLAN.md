# LeanDB Views & Playground Workbench: Implementation Plan (v0.5)

**Status:** Shipped in `v0.5.0`. This is the historical plan; file references are corrected to the shipped tree. For v0.6, the DDD v2 golden spec (LR-1 to LR-3) and [CANONICAL_UI.md](CANONICAL_UI.md) supersede it.
**Epic:** [THE-229](https://linear.app/theoric/issue/THE-229/leanreact-v05-leandb-views-viewtable-playground-workbench-and-ssr)
**Blocked By:**
- LeanDB v0.10 ([THE-228](https://linear.app/theoric/issue/THE-228/leandb-v010-portable-views-sql-projections-and-live-entity)) — `LeanDB/docs/views_and_projections_plan.md`
- LeanAPI v0.7 ([THE-231](https://linear.app/theoric/issue/THE-231/leanapi-v07-typed-query-params-view-streaming-sse-caching-and-dbapi)) — `leanapi/docs/VIEWS_AND_STREAMS_PLAN.md`
**Master Roadmap:** `docs/leandb_leanreact_views_roadmap.md` in the tsim repository
**Related:** [COMPONENTS_PLAN.md](COMPONENTS_PLAN.md), [IMPLEMENTED.md](IMPLEMENTED.md)

The goal in one sentence: **make LeanReact a zero-compromise frontend for both live LeanDB data views (tables, tabs, filters, SSR) and interactive split-pane command workbenches (TSim Playground: HW dropdown, manifest editor, kernel DSL selector, code editor, `Simulate` → virtual profiler/tracer).**

---

## 1. Current Gaps Diagnosed in `v0.4.2`

Inspecting `engine/LeanReact/`, `engine/LeanJS/`, and `adapters/server/` shows why building real LeanDB views and the TSim Playground in `LeanReact` currently requires ugly workarounds:

| Area | Exact Bottleneck in `v0.4.2` | Impact |
|---|---|---|
| **URL & Query Lifecycle** | `Domain/App.lean:375` drops `?search` (`(Route.split props.location).1`); `AppRuntime` has `navigate` (`pushState`) but no `replace` (`replaceState`); `endpointLoad` returns an `Element` instead of a hook and cannot pass non-path query input; no scoped query cache or `keepPreviousData`. | Tab/sort/filter state can't live in the URL; multiple queries force nested waterfalls; switching GPU tabs flashes `<p>Loading…</p>` every time. |
| **Table & Numeric Rendering** | `Domain/Render.lean:67` prints `"?"` for any JSON number with `exponent ≠ 0`; `LeanJS/Portable.lean` only has unsigned `Nat.formatRatio`/`Nat.formatPercent` (no signed `-4.3%`/`+1.8%`); `Render.lean:141` renders rows without React `key`s; `Render.lean:174-176` encodes & decodes every row through `Lean.Json` on every render; `Virtual.lean` and `Program/KeyedTable.lean` aren't connected to `LeanReact.Domain`. | Decimal benchmark timings display `"?"`, signed errors can't be formatted cleanly, sorting thrashes DOM nodes, and 1k+ trace rows lag. |
| **Interactive Commands & Editors** | `Domain/App.lean` (`endpointForm`) assumes submit navigates/refreshes instead of keeping an editor mounted and rendering rich structured output `O` inline; no `AbortController`, latest-run-wins guard, or SSE stage progress; no foreign `CodeEditorHandle` protocol. | Cannot cleanly build the two-pane TSim Playground (`<HW-DropDown>`, `<Input Manifest>`, `<Kernel DSL Selector>`, `<Kernel Program>`, `[ Simulate ]` → `<Virtual Profiler/Tracer result>`). |
| **SSR Bootstrap & Live Updates** | `adapters/server/LeanReactServer.lean:98-155` serves empty `<main id="root"></main>` (2-RTT data waterfall); `adapters/server/browser/App.mjs:134` polls `checkCookie` every 250ms even on `PublicPagesApp`; `LeanReactServer` only binds `app%` (not `LeanApi.DbApi` `schema%`); `docs/IMPLEMENTED.md:122` mentions `useChannel`/`useStream` but SSE invalidation isn't wired into `entityVersions`. | Slow first paint on public benchmark pages, wasted CPU/timers on anonymous pages, impossible to mount on TSim's proved `DbApi`, and stale views until manual reload. |

---

## 2. Workstreams & Tickets

```mermaid
flowchart LR
    LAPI2["THE-236<br/>LeanAPI QueryParam"] --> T239["THE-239 (LR-V1)<br/>useSearchParam, useLoad<br/>& Scoped Query Cache"]
    LDB3["THE-234<br/>LeanDB ScaledInt"] --> T240["THE-240 (LR-V2)<br/>ViewTable, Signed Format,<br/>Render Fix & Virtual/Keyed"]
    LAPI3["THE-237<br/>LeanAPI Cache + SSE"] --> T241["THE-241 (LR-V3)<br/>useCommand, CodeEditorHandle<br/>& SVG Profiler Widgets"]
    T239 --> T241
    LAPI1["THE-235<br/>LeanAPI v0.10 Bump"] --> T242["THE-242 (LR-V4)<br/>SSR Preload, DbApi Adapter<br/>& Live SSE Invalidation"]
    LAPI3 --> T242
    LAPI4["THE-238<br/>DbApi Bridge"] --> T242
    T239 --> T242
```

| Track | Linear Ticket | Summary | Blocked By |
|---|---|---|---|
| **LR-V1** | [THE-239](https://linear.app/theoric/issue/THE-239/leanreact-v05-14-url-search-params-usesearchparam-replacestate) | URL search params (`useSearchParam` + `replaceState`), composable `useLoad` hook & scoped query cache | `THE-236` |
| **LR-V2** | [THE-240](https://linear.app/theoric/issue/THE-240/leanreact-v05-24-typed-viewtable-signed-fixed-point-formatting) | Typed `ViewTable`, signed fixed-point formatting, `Render.lean` decimal fix & `VirtualList`/`KeyedTable` bridge | `THE-234` |
| **LR-V3** | [THE-241](https://linear.app/theoric/issue/THE-241/leanreact-v05-34-playground-workbench-primitives-usecommand-inline) | Playground workbench primitives — `useCommand` (inline output + abort/progress), `CodeEditorHandle` & SVG profiler viz | `THE-237`, `THE-239` |
| **LR-V4** | [THE-242](https://linear.app/theoric/issue/THE-242/leanreact-v05-44-leanreactserver-zero-waterfall-ssr-bootstrap-public) | `LeanReactServer` zero-waterfall SSR bootstrap, public caching, `DbApi` adapter & live SSE invalidation | `THE-235`, `THE-237`, `THE-238`, `THE-239` |

---

## 3. Detailed Technical Design

### LR-V1 — URL Search Params, Composable `useLoad` & Scoped Query Cache ([THE-239](https://linear.app/theoric/issue/THE-239/leanreact-v05-14-url-search-params-usesearchparam-replacestate))

#### 1. Search Params & `replaceState` (`engine/LeanReact/Domain/App.lean`, `engine/LeanReact/Router.lean`, `adapters/server/browser/App.mjs`)
- Keep the full `(pathname, search)` pair in `AppContext` (fixing `App.lean:375` which discards `.2`).
- Add `replace : String → Action Unit` to `AppRuntime` calling `history.replaceState(null, "", url)` and syncing `location` state without pushing a back-button entry.
- Provide typed `useSearchParam`:
  ```lean
  def useSearchParam [QueryParam α] (key : String) (default : α)
      (mode : NavMode := .replace) : Hook (α × (α → Action Unit))
  ```
  Switching `H200 → B200` or sorting by `Error` updates `/?hw=B200&sort=errorBps&dir=asc` cleanly, making every view state bookmarkable and reload-safe.

#### 2. Composable `useLoad` Hook (`engine/LeanReact/Domain/App.lean`)
```lean
inductive LoadState (O E : Type) where
  | initialLoading
  | ready (data : O) (isFetching : Bool := false)
  | failed (err : CallError E) (previous : Option O := none)

structure LoadOptions where
  keepPreviousData : Bool := true
  enabled          : Bool := true

def useLoad (ep : Endpoint I E O) (input : I) (opts : LoadOptions := {})
    : Hook (LoadState O E × Action Unit) -- state + manual refetch
```
- **No forced UI chrome:** callers render bespoke skeletons, inline dim overlays while `isFetching`, or empty states (`GB300 — calibration pending`). Existing `endpointLoad` stays as a thin wrapper for backward compatibility.
- **Parallel queries:** calling `useLoad epA inA` and `useLoad epB inB` in the same component fires both requests concurrently in one render pass.
- **Scoped Query Cache (`AppContext`):**
  - Cache key: `(ep.operationId, canonicalJson input, actorId, authGen, entityVersionStamp ep.readEntities)`.
  - Initialized from `#leanapp-bootstrap.preloaded` (`THE-242`) on mount.
  - Instant hit when switching back to a previously viewed tab (`H200 → B200 → H200`), with automatic eviction on `authGen` change or matching entity invalidation.

---

### LR-V2 — Typed `ViewTable`, Fixed-Point Formatting, `Render.lean` Fix & Virtual/Keyed Bridge ([THE-240](https://linear.app/theoric/issue/THE-240/leanreact-v05-24-typed-viewtable-signed-fixed-point-formatting))

#### 1. Critical Fixes (`engine/LeanReact/Domain/Render.lean`, `engine/LeanJS/Portable.lean`)
- **`Render.lean:67` decimal bug:** replace the `"?"` branch for `n.exponent ≠ 0` with exact decimal string formatting (e.g., `265 * 10^-2` → `"2.65"`, handling negative mantissas and leading zeros deterministically).
- **`Render.lean:141` missing row keys:** emit stable React `key` attributes on table rows.
- **`LeanJS/Portable.lean` signed fixed-point formatters:** add `Int.formatRatio`, `Int.formatSignedPercent`, and `ScaledInt.format` (`ScaledInt 3` → `"2.650 μs"`, `ScaledInt 2` → `"-4.3%"` / `"+1.8%"`) with zero `Float` usage, compiling cleanly under LeanJS.

#### 2. Typed Zero-JSON-Roundtrip `ViewTable` (`engine/LeanReact/Domain/ViewTable.lean`)
```lean
inductive Align where | left | right | center

structure Column (Row SortKey : Type) where
  id      : String
  header  : String
  sortKey : Option SortKey := none
  align   : Align := .left
  numeric : Bool := false -- applies tabular-nums
  cell    : Row → Element

structure ViewTableProps (Row SortKey : Type) where
  rows        : Array Row
  rowKey      : Row → String
  columns     : List (Column Row SortKey)
  sort        : Option (SortKey × OrderDir) := none
  onSort      : Option (SortKey → Action Unit) := none
  isFetching  : Bool := false
  empty       : Element
  onRowClick  : Option (Row → Action Unit) := none
  virtualize  : Option VirtualConfig := none
```
- Eliminates `renderWith`'s per-row `ToJson`/`FromJson` round-trip (`Render.lean:174-176`).
- Companion facet primitives `facetTabs` (for `H200 | B200 | B300 | GB300`) and `facetSelect` (for `<HW-DropDown>` and `<Kernel DSL Selector>`) typed directly over closed enums.
- Emits accessible `aria-sort="ascending" | "descending" | "none"` headers and stable `key={rowKey row}` rows.

#### 3. Unified `VirtualList` & `KeyedTable` Bridge (`engine/LeanReact/Virtual.lean`, `engine/LeanReact/Program/KeyedTable.lean`)
- Connect `LeanReact.Virtual.virtualList` directly into `ViewTable` when `virtualize := some cfg` (rendering 10k–100k profiler trace rows at 60fps).
- Lift `Program/KeyedTable.lean`'s proved `UniqueKeys` (`Nodup`) reconciliation + add composable `filter`, `sortBy`, and `groupBy` helpers usable from both `Element` views and `Program` (`Html Msg`) state machines.

---

### LR-V3 — Playground Workbench Primitives ([THE-241](https://linear.app/theoric/issue/THE-241/leanreact-v05-34-playground-workbench-primitives-usecommand-inline))

Directly motivated by the **TSim Playground wireframe**:
- Left pane: `<HW-DropDown>`, `<Input Manifest>`, `<Kernel DSL Selector | Triton | PTX | CUDA>`, `<Kernel Program>`, `[ Simulate ]`.
- Right pane: `<Virtual Profiler/Tracer result>`.

#### 1. Inline Command Execution Hook `useCommand` (`engine/LeanReact/Domain/Command.lean`)
```lean
inductive CommandStatus (O E P : Type) where
  | idle
  | running (stage : Option P) (previous : Option O)
  | succeeded (output : O)
  | failed (err : CallError E) (previous : Option O)

structure CommandHandle (I O E P : Type) where
  status : CommandStatus O E P
  run    : I → Action Unit
  cancel : Action Unit
  reset  : Action Unit

def useCommand (ep : CommandEndpoint I E O P) : Hook (CommandHandle I O E P)
```
- **Latest-run-wins:** monotonically increments a run generation counter and aborts any in-flight `AbortController` when a new `Simulate` starts or `cancel` is clicked.
- **SSE progress streaming:** consumes `LeanAPI v0.7` `Accept: text/event-stream` command progress frames (`THE-237`), updating `stage : Option P` live without unmounting the left-pane editors or blanking the previous profiler output.
- Works identically as `Cmd.callStream` in `LeanReact.Program` (`Html Msg`) for pure state-machine workbenches!

#### 2. Foreign `CodeEditorHandle` Protocol (`engine/LeanReact/Widgets/CodeEditor.lean`, `adapters/server/browser/CodeEditor.mjs`)
- A typed Lean foreign-component wrapper (`leanreact.code_editor`) that never lets React re-renders clobber cursor position or undo history. *As shipped, the adapter is a dependency-free `textarea`, and the plan's CodeMirror 6 grammars are not bundled. The [frozen contract](CANONICAL_UI.md#the-frozen-leaf-widget-contract) allows swapping the implementation under the same ID if props and operations keep their meaning.*
  - **Props:** `language : String`, `initialValue : String`, `readOnly : Bool := false`, `annotations : Array LineAnnotation := #[]` (compiler diagnostics + per-line stall-heat bars), `onChange : Option (String → Action Unit)`, `onLineClick : Option (Nat → Action Unit)`.
  - **Imperative ref (`CodeEditorHandle`):** `getValue`, `setValue` (when switching starter templates or loading `/playground/:run`), `setLanguage`, `setAnnotations`, `revealLine (line : Nat)` (invoked when clicking a hotspot PC in the right-pane profiler).

#### 3. Manifest Draft Editor, SplitPane & SVG Profiler Widgets
- **`ManifestEditor` (`engine/LeanReact/Widgets/ManifestEditor.lean`):** JSON/structured draft editor backed by `CodeEditorHandle` (mode `"json"`) + live client-side Lean codec validation (`Domain.decode`) showing field errors inline before `Simulate` fires.
- **`SplitPane` (`engine/LeanReact/Widgets/SplitPane.lean`):** responsive resizable two-pane workbench container with `Cmd/Ctrl+Enter` shortcut binding.
- **`SVG` & profiler views (`engine/LeanReact/SVG.lean`, `engine/LeanReact/Widgets/ProfilerViz.lean`):** verify all SVG primitives compile cleanly in `Element` views and ship `metricStrip`, the stacked `stallBreakdownChart`, and the virtualized PC/SASS `hotspotTraceTable` (`VirtualList` + `ViewTable`). *(The plan called this `TraceViewer`; no module by that name exists.)*

---

### LR-V4 — `LeanReactServer` Zero-Waterfall SSR Bootstrap, Public Caching, `DbApi` Adapter & Live SSE ([THE-242](https://linear.app/theoric/issue/THE-242/leanreact-v05-44-leanreactserver-zero-waterfall-ssr-bootstrap-public))

#### 1. Zero-Waterfall SSR Bootstrap (`adapters/server/LeanReactServer.lean`, `adapters/server/browser/App.mjs`)
- Allow every `PageRoute` to declare an optional server-side `preload` function that runs **in-process** against LeanDB during the initial HTML `GET`:
  ```lean
  preload : RouteMatch → QueryParams → DbHandle → IO (List PreloadedQuery)
  ```
- Serialize preloaded query outputs into `<script id="leanapp-bootstrap" type="application/json">{ actor, csrfCookie, preloaded }</script>`.
- On hydration, `App.component` seeds the scoped query cache (`THE-239`) from `preloaded` so `useLoad` immediately renders `.ready data` on frame 0 — **0 extra HTTP round-trips**.
- Optionally render initial static HTML into `<main id="root">...</main>` using `LeanReact.Reference` (`renderToStaticMarkup`) for instant First Contentful Paint and crawlable public benchmark tables.

#### 2. Public-View Hygiene (`adapters/server/browser/App.mjs`, `LeanReactServer.lean`)
- Guard `setInterval(checkCookie, 250)` (`App.mjs:134`): when `bootstrap.csrfCookie === ""` (e.g., `PublicPagesApp` / anonymous views), do **not** start the 250ms polling timer.
- Propagate `CachePolicy` headers (`ETag`, `Cache-Control`) from `LeanAPI v0.7` (`THE-237`) on public HTML and preloaded JSON responses.

#### 3. `LeanApi.DbApi` (`schema%`) Adapter (`adapters/server/LeanReactServer/DbApiAdapter.lean`)
- Mount `LeanReact` pages directly on top of a `LeanApi.DbApi` service via `THE-238` (`DbApi` → `LeanContract` + `PageRoute` bridge), letting TSim serve both its proved `/v2/*` JSON API and its LeanReact Benchmarks + Playground web UI from one binary and one LeanDB pool.

#### 4. Live SSE Invalidation (`adapters/server/browser/App.mjs`, `engine/LeanReact/Domain/App.lean`)
- Replace the stubbed/unimplemented `useChannel`/`useStream` note in `docs/IMPLEMENTED.md:122` with one shared `EventSource("/_lean/events?entities=...")` connection managed by `App.mjs`:
  - Subscribes to the union of `readEntities` currently mounted by active `useLoad` hooks.
  - On `event: invalidate`, calls `App.component`'s `invalidateEntities` (`entityVersions` bump), triggering background revalidation while keeping current rows visible (`keepPreviousData`).
  - Pauses on `document.hidden === true` and reconnects with jittered exponential backoff on transient network drops.

---

## 4. Verification & Release Gate (`LeanReact v0.5.0`)

Following [COMPONENTS_PLAN.md](COMPONENTS_PLAN.md), every workstream ships tests at all three layers:

1. **LeanJS Compiler & Native Tests:**
   - `LeanJS.Portable` signed fixed-point (`Int.formatSignedPercent`, `ScaledInt.format`) and `Render.lean` decimal formatting fixtures in `tests/compiler/` and `tests/runtime/`.
   - `KeyedTable` unique-key + `filter`/`sortBy` native proofs and `LeanReact.Program.Testing` simulations for `useLoad` / `useCommand` state transitions.
2. **jsdom / Browser (Playwright) Tests:**
   - URL `?search` sync with `replaceState` (no duplicate history entries) and instant cached tab switches with `keepPreviousData`.
   - `ViewTable` sorting (`aria-sort`), stable DOM keys across re-sorts, empty state rendering, and `VirtualList` scroll at 10,000 rows.
   - `useCommand` SSE progress progression, `AbortController` cancellation, and `CodeEditorHandle` language switch + `revealLine` click sync.
   - `LeanReactServer` SSR bootstrap test asserting **zero** client XHR fetches on initial load, **zero** `setInterval` cookie polls on `PublicPagesApp`, and live DOM update within 200ms of a backend LeanDB commit over `/_lean/events`.
3. **Dependency alignment:** Bump `lean-react/lakefile.toml` to `leandb v0.10.0` and `leanapi v0.7.0`.
