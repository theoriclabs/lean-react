# The canonical UI paradigm (LeanReact v0.6)

[LeanReact](LEANREACT.md) · [Implemented scope](IMPLEMENTED.md) · [Declarative components (experimental)](COMPONENTS.md)

LeanReact has one way to write an app. Use hooks (`component fun … => do`) over `LeanReact.Domain`. This page states that rule, the `useDraft` hook for workbenches, the frozen contract every leaf widget in `LeanReact.Widgets` follows, and declarative pages over published views. It implements LR-1 (THE-290) and LR-2 (THE-291) of the DDD v2 golden spec (§2.3 and §4.3, signed off 2026-11-30).

## The rule

| Concern | Canonical | Status of the alternatives |
| --- | --- | --- |
| Import | `import LeanReact.Domain`, which also brings in `LeanReact.Widgets`; on the server, `import LeanReactServer` | — |
| Components | Hooks: `Component.named "stable:…" <| component fun props => do …` | `LeanReact.Program.{Component,Host,Testing,Props}` is **experimental**. `LeanReact.Domain` does not import it (`tests/domain/Canonical.lean` checks this). It stays tested, but new features land on the hook path. |
| Workbench drafts | `useDraft` | `LeanReact.Forms.useForm` used directly is **internal** |
| Endpoint forms | `form`, `call`, `load` | — |
| Pages, routing | `page path body` (or `path ==> body`) in an `App` | `Router.useRouter` is `@[deprecated]`; `routerProvider`/`useRoute` stay for screens outside an `App`, not for app routing. `PageRoute`/`PageRoute.of` are the former names of `Page`/`page`. |
| View reads | `useView` with `viewSection` / `viewOne` | `useLoad` stays for queries that are not views |
| Sorting | `sortControl view` in `ViewTableProps.sorting` | `ViewTableProps.sort`/`onSort` are `@[deprecated]` |
| Filters | `tabs`, `filterBar` with `facet` | `facetTabs`/`facetSelect` stay as primitives |
| Commands | `useCommand endpoint`: the progress type and codec are the endpoint's | `useCommandWithProgress` is `@[deprecated]` |
| SSR data | Collect mode (`AppProps.collect`, `LeanReact.Domain.Collect`) | Hand-written preloads (`PagePreloads`, `preloadQuery`, `runPreloads`) move to collect mode in LR-3 |
| Workbench widgets | `codeEditor`, `manifestEditor`, `metricStrip`, `stallBreakdownChart`, `hotspotTraceTable`, `splitPane` | Frozen contract ([below](#the-frozen-leaf-widget-contract)) |
| Lower layers | Reached through `LeanReact.Domain` | **Internal:** `Core`, `Cell`, `Style`, `DOM`, `SVG`, `Virtual`, `Handle`, `Resources`, `Forms`, and `Program/{Effects,Cmd,KeyedTable,Elements,Html,Attr}` are dependencies of the canonical path, not authoring surfaces. Components still call their functions (`DOM.div`, `text`, `useState`, `useCell`); app modules import `LeanReact.Domain`, not these modules. |
| Tooling | `LeanReact.Reference` (the SSR renderer), `LeanReact.Compiler`, `engine/LeanJS/*` | — |

[Declarative pages](#declarative-pages-over-published-views) are LR-2. Serving them with collect-mode SSR on PostgreSQL and the gateway is LR-3.

### Why hooks

The hook path is the one that `LeanReact.Domain` is built on, that SSR renders and hydrates, and that the endpoint surface (`form`, `call`, `load`, `useLoad`, `useCommand`) plugs into. [COMPONENTS.md](COMPONENTS.md) records the `Program` design (one model, named messages, `update`, `view`) and what it can prove. That design stays available as an experiment. It does not get a second set of pages, loads, widgets or SSR integration.

## `useDraft`

```lean
structure Draft (α ε : Type) where
  value : α
  errors : List ε        -- `rules value`, recomputed on every render
  dirty : Bool           -- `value != seed`
  set : α → Action Unit
  modify : (α → α) → Action Unit
  reset : Action Unit    -- back to the current seed
def useDraft [BEq α] (seed : α) (rules : α → List ε := fun _ => []) (key : String) : Hook (Draft α ε)
```

A workbench edits a local copy of a value that came from the server: a kernel and its launch manifest, or a saved run.

| Situation | What the draft does |
| --- | --- |
| First render | `value = seed`, `dirty = false`, `errors = rules seed` |
| `set v`, `modify f` | Edits the value. Several edits in one event compose over the latest queued state. |
| Any render | `errors = rules value` and `dirty = value != seed`, both against the seed of that render |
| `seed` changes, draft not dirty | The draft re-seeds and shows the new seed in that same render |
| `seed` changes, draft dirty | The user's edits stay |
| An edit that equals the new seed | The draft is clean, so the next seed replaces it |
| `reset` | Back to the current seed. The draft is clean and follows later seeds again. |

The same `rules` function runs in the browser and on the server (law L2). In the golden spec, `RunDraft.problems` lists every failing `Rule`. `useDraft` shows those errors live, and `SimulateKernel` enforces the same rules with `validate`.

Notes:
- `key` is the hook site label. The hook checker rejects computed labels, so pass a string literal.
- The state is one `useState` slot holding `DraftState` (the value plus the seed it was last reconciled with) and one effect that records a new seed after it commits. What a render shows never waits for that effect. `DraftState.resolve_rebase` proves that reconciling does not change the shown value. `resolve_of_clean`, `resolve_of_dirty` and `resolve_edit` state the rest of the table above.
- `Draft` in `LeanReact.Domain` shares its short name with the internal form draft `LeanReact.Draft`. Under `open LeanReact LeanReact.Domain`, a type signature that names it writes `Domain.Draft`. Field access (`draft.value`) needs no qualification.
- `codeEditor` is uncontrolled: `initialValue` is read when the editor mounts. When a clean draft re-seeds, remount the editor (`keyed (Key.string id) (codeEditor …)`) or push the text through its handle with `setValue`, so the editor shows what the draft holds.

<!-- lean-check: canonical-workbench -->
```lean
import LeanReact.Domain
import LeanReact.Compiler  -- `#leanreact_check`: the LeanJS portability and hook-order check
open LeanReact LeanReact.Domain

structure Kernel where
  name : String
  source : String
  deriving BEq

def Kernel.problems (k : Kernel) : List String :=
  (if k.source.isEmpty then ["Enter a kernel."] else []) ++
  (if k.source.length > 4096 then ["The kernel is longer than 4 KiB."] else [])

def Workbench : Component (Kernel × (Kernel → Action Unit)) :=
  Component.named "stable:Docs.Workbench" <| component fun (seed, simulate) => do
    let draft ← useDraft seed Kernel.problems "docs.draft"
    let run := if draft.errors.isEmpty then simulate draft.value else pure ()
    let editor := codeEditor {
      language := "ptx", initialValue := seed.source, ariaLabel := "Kernel source"
      onChange := some fun s => draft.modify ({ · with source := s }), onSubmitShortcut := some run }
    pure <| splitPane {
      first := DOM.div {} #[editor,
        DOM.ul {} (draft.errors.toArray.map fun e => DOM.li {} #[text e]),
        DOM.button { onPress := some run, disabled := !draft.errors.isEmpty } #[text "Simulate"],
        DOM.button { onPress := some draft.reset, disabled := !draft.dirty } #[text "Discard edits"]]
      second := metricStrip #[{ label := "Source length", raw := draft.value.source.length }]
      initialPercent := 49, onSubmitShortcut := some run }

#leanreact_check Workbench
```

Layout note for Lean 4.36: once a structure instance has fields on its `{` line, a field on a later line must start at or right of the first field's column. Otherwise the parse fails with `expected '}'`. Start long instances on a new line, as above.

## Declarative pages over published views

```lean
inductive Prefetch where | current | allTabs
structure Page where
  path : String
  prefetch : Prefetch := .current
  build : List (String × String) → Option Element
def page [PageBody P] (path : String) (body : P) (prefetch : Prefetch := .current) : Page

structure ViewHandle (P R E : Type) where
  params : P
  state : LoadState R E
  setParams : P → Action Unit      -- replaceState; any change except to cursor resets cursor
  retry : Action Unit
def useView [HasRecord P] (endpoint : Endpoint P E R) (search : String := "") : Hook (ViewHandle P R E)

def viewSection [PagedParams P O] (title : String) (view : ViewHandle P (PageResult R) Empty)
    (controls : Array Element := #[]) (body : Array R → Element) : Element
def viewOne (view : ViewHandle K (Option R) Empty) (missing : String) (body : R → Element) : Element
def tabs (view : ViewHandle P R E) (name : String) [EditableField P name F] [BEq F] [Wire F]
    (options : Array F) : Element
def sortControl [PagedParams P O] (view : ViewHandle P R E) : SortControl O
def facet (name : String) [EditableField P name (Option F)] [BEq F] [Domain F] [Wire F] : Facet P
def filterBar (view : ViewHandle P R E) (facets : Array (Facet P)) : Element
def facetOptions [Wire F] (values : Array F) (label : F → String := wireTag) : Array (FacetOption F)
def wireTag [Wire F] (value : F) : String
def signInLink (label : String) : Element
def useCommand (endpoint : Endpoint I E O) (opts : CommandOptions := {}) :
    Hook (CommandHandle I O E endpoint.Progress)
```

A page body is a hook (`do let v ← useView …; pure …`). `page` wraps it as the component `page:<path>`, so its hook state survives re-renders of the app. A function body takes the page's path parameters in path order, as with `==>`.

<!-- lean-check: canonical-declarative-pages -->
```lean
import LeanReact.Domain
open LeanDb.Model LeanApi.Core LeanReact LeanReact.Domain

namespace DocsShops

inductive Tier where
  | free | pro | team
  deriving Domain, BEq

inductive Region where
  | eu | us
  deriving Domain, BEq

structure Shop where
  slug : String
  title : String
  tier : Tier
  region : Region
  deriving Entity
index Shop.byTier : (tier, slug)
index Shop.byTierTitle : (tier, title)
index Shop.bySlug : slug
index Shop.byRegion : (region, slug)

view% ShopList from Shop where
  fields := [slug, title, tier, region]
  filterBy := [tier : Tier]
  orderBy := [slug, title]
  defaultOrder := .asc .slug
  page := .cursor (defaultLimit := 20, maxLimit := 100, count := true)

view% RegionShops from Shop where
  fields := [slug, title]
  filterBy := [region : Option Region]
  orderBy := [slug]
  defaultOrder := .asc .slug
  page := .cursor (defaultLimit := 20, maxLimit := 100)

def api : Api := [
  publish .public "/views/shops" ShopList,
  publish .public "/views/regions" RegionShops]

def columns : List (Column ShopList ShopList.OrderField) := [
  { id := "slug", header := "Shop", sortKey := some .slug, cell := (text ·.slug) },
  { id := "title", header := "Title", sortKey := some .title, cell := (text ·.title) }]

/-- `/?tier=pro&order=title&dir=desc` and `?near.region=eu` are the views' own parameters. -/
def shops : Page := page "/" (prefetch := .allTabs) do
  let list ← useView api.ShopList
  let near ← useView api.RegionShops (search := "near")
  pure <| fragment #[
    viewSection "Shops" list (controls := #[tabs list "tier" #[Tier.free, .pro, .team]]) fun rows =>
      viewTable { rows, rowKey := (·.slug), columns, sorting := some (sortControl list),
                  empty := text "No shops." },
    viewSection "Nearby" near (controls := #[filterBar near #[facet "region"]]) fun rows =>
      DOM.ul {} (rows.map fun (r : RegionShops) => DOM.li {} #[text r.title])]

def app : App := { api, pages := [shops] }

end DocsShops
```

**URL binding.**
- `useView` reads and writes the endpoint's own query parameters, the `X.Params` field names: `?tier=pro&order=title`. `search := "near"` prefixes them: `?near.region=eu`. Path fields come from the endpoint (`api.PlaygroundSeed slug`) or the page route.
- A parameter missing from the address takes the field's declared default (`order`, `dir`, `limit`, an optional filter's `none`); a required filter with no default (`tier`) takes its type's first value. A parameter that does not parse, appears twice, or that the input's codec rejects (a bad cursor token) is ignored; the others still apply.
- `setParams` replaces the history entry. Any change other than to `cursor` resets the cursor, so a new tab, filter or sort starts at the first page. A parameter equal to its declared default is left out of the address; a required filter is always written.
- Two views on one page must not share a URL key. The app shows an alert naming the keys, and an SSR collect pass fails with them. Give one view a `search` prefix.
- `tabs list "tier" …` and `facet "region"` name `X.Params` fields. `EditableField` gives the field's type, so a misspelled name fails to synthesize the instance (`tests/domain/negative/TabsFieldTypo.lean`, `FacetFieldTypo.lean`).
- `viewSection` takes `controls` before `body`. A section with no controls names one of them: `viewSection "Runs" runs (controls := #[]) fun rows => …`.

**Sections and failures.** `viewSection` shows loading, then the total count (when the view declares `count := true`), the rows and a pager (`First page`, `Next page`). Rows already shown stay, `aria-busy`, while the next ones load. A failure shows its message and Retry; `versionAhead` (`503 storage.version_ahead`) says to try again shortly, and `unauthenticated` adds a `signInLink`. `viewOne` shows a `.byId`/`.byKey` view's row, or `missing` when there is none (another owner's row reads as none). Hooks may not run conditionally, so a body with its own state is a child component (`element Workbench …`).

**Sign-in.** `signInLink label` links to `App.signInPath` (`/sign-in` by default) with `?next=` the current location.

**Commands.** `useCommand api.F` has the progress type `api.F.Progress`: the `ExternalCap`'s `Progress`, or `Unit`. When the endpoint has a progress codec, a run streams its frames into `.running (some stage) previous`; `cancel` aborts the request. `render stage` shows a stage through the endpoint's own codec, so `(stage.map render).getD empty` needs no instance for the capability's type.

**SSR collect mode.** A server renders the page once with `AppProps.collect` set and commits that render's effects (`LeanReact.Domain.Collect.pass`). `useView` records `(operation, input)`; under `prefetch := .allTabs`, `tabs` also records every option's input with the cursor reset. Loads never fetch in collect mode. `Collect.preload` repeats the pass with the new reads preloaded, at most 3 times, so reads that depend on loaded data are found too.

**Where it is pinned.** `tests/domain/golden/spec/` holds the golden spec's `spec/` modules; `Pages/FrontPage.lean` and `Pages/Playground.lean` compile as written (with `import LeanReact.Domain` added and their record continuations re-indented for Lean 4.36). `tests/domain/Declarative.lean` mounts them over seeded in-memory evidence and checks URL binding, cursor reset, collect mode, sections, failures, sign-in and drafts on the reference renderer. `tests/domain/declarative.test.mjs` runs the LeanJS build of the same app in jsdom over the generated client. `tests/browser/declarative.spec.mjs` runs it in Chromium against a server that answers with real view outputs and streams `SimulateKernel`: tabs, sorting, facets, paging, `useDraft`, progress and cancel, the sign-in and terms gates, and the Playground's widgets (`npm run test:browser`).

**What fails to compile.** Each fixture in `tests/domain/negative/` must fail with the message pinned in `expected.json` (`npm run test:domain`):

| Fixture | The mistake |
| --- | --- |
| `ViewSectionOnSingleView.lean` | A `.byId`/`.byKey` view (`Option R`) passed to `viewSection` |
| `ViewOneOnPagedView.lean` | A paged view passed to `viewOne` |
| `SortControlOnSingleView.lean` | `sortControl` on a view with no `PagedParams` |
| `TabsFieldTypo.lean`, `FacetFieldTypo.lean` | A misspelled `X.Params` field name |
| `TabsWrongOptionType.lean` | `tabs` options of another enum than the field's |
| `FacetNonOptionalField.lean` | `facet` on a required field; a required filter is a `tabs` control |
| `CommandWildcardError.lean` | A `useCommand` status match that leaves out a closed `SimError` variant |
| `ConditionalUseView.lean` | `useView` on one branch of an `if`, rejected by `#leanreact_check` |

Two limits of these checks:
- A `useCommand` status match is ordinary Lean. A missing variant fails exhaustiveness, but `| _ =>` over the domain error compiles; unlike `form`/`call`/`load`, there is no syntactic anti-wildcard check. Write one branch per variant, as the golden spec's `simErrorText` does.
- `#leanreact_check` finds a conditional hook in a page body when it checks the body itself (a `Hook Element`) or a `Component`. Checking the `Page` value or `App.component` does not reach page bodies, so name a page's body and check that.

**Portability notes.** Browser builds of published views reach three LeanDB/core functions that work on UTF-8 bytes. LeanJS substitutes core `String.utf8ByteSize` and `String.contains` with a `String` pattern, and the adapter implements LeanDB's `SqlParam.validationError` and its legacy `v1.` cursor text decoder (`engine/runtime/INTRINSICS.md`).

## The frozen leaf-widget contract

Every widget in `LeanReact.Widgets` has four parts:

1. **Props:** a Lean record with `Action` callbacks and no `Lean.Json`.
2. **Constructor:** a public function that returns an `Element`.
3. **Foreign ID:** a versioned name, used only when the widget is a JavaScript component. A breaking change appends `@2`. The host adapter registers the ID with `registerForeign`.
4. **Reference render:** a native DOM render for SSR and tests. The browser hydrates that markup.

| Widget | Constructor | Foreign ID | Handle |
| --- | --- | --- | --- |
| CodeEditor | `codeEditor (props : CodeEditorProps) (onReady := …) (onGone := …)` | `leanreact.code_editor` (`codeEditorForeignId`) | `CodeEditorHandle := Handle CodeEditorOps` |
| ManifestEditor | `manifestEditor [Wire M] (props : ManifestEditorProps M)` | none: composes `leanreact.code_editor` in `json` mode | the editor's, through `onReady` |
| ProfilerViz | `metricStrip`, `stallBreakdownChart`, `hotspotTraceTable` | none: DOM and SVG | reads a `CodeEditorHandle` to reveal a hotspot's line |
| SplitPane | `splitPane (props : SplitPaneProps)` | none: a hook component | — |

The props each widget takes:
- `CodeEditorProps`: `language`, `initialValue`, `readOnly`, `annotations`, `onChange`, `onLineClick`, `onSubmitShortcut` (Cmd/Ctrl+Enter), `ariaLabel` and `rows`. `onReady` and `onGone` default to doing nothing.
- `ManifestEditorProps M`: `onChange : String → Validation M → Action Unit` reports the raw text and its decode through `M`'s `Wire` codec, the same codec the server uses. `onSubmit` receives only a decoded value.
- Profiler records: `ProfilerMetric { label, raw, decimals, suffix }`, `StallBucket { label, bps, stallCycles, color }` and `HotspotTraceProps { rows, editor, height, rowHeight }`, with rows `{ pc, instruction, stallCycles, bps, sourceLine }`. All are exact integers; `bps` is basis points.
- `SplitPaneProps`: `first`, `second`, `direction`, `initialPercent`, `minimumPercent`, `maximumPercent`, `height`, `ariaLabel` and `onSubmitShortcut`.

**What counts as breaking.** The code-editor adapter (`adapters/server/browser/CodeEditor.mjs`) decodes `CodeEditorProps`, `LineAnnotation` and `CodeEditorOps` by field position, following the lists in its exported `codeEditorContract`. These changes are breaking:
- removing, reordering or retyping a field of those records;
- changing what a field or an operation means.

A breaking change ships as a new adapter registered as `leanreact.code_editor@2`. The bare `@1` ID keeps working until it is removed in a later minor release. Swapping the editor's implementation (for example, CodeMirror instead of a `textarea`) under the same props and operations is not breaking. Changes made only in Lean, such as a new widget built from existing ones, are not breaking either.

**Where it is pinned.**
- `tests/domain/WidgetContract.lean` checks four things: no `Lean.Json` in any props record, the constructor signatures, the field layout against the frozen lists, and each widget's SSR markup and native event handling.
- `tests/domain/widgets.test.mjs` checks that the adapter's `codeEditorContract` equals the compiled Lean layout, and that a record with another layout is rejected with a message naming `@2`. It also hydrates every widget's native SSR markup in React and requires no mismatch and no replaced server node.
- `tests/domain/Drafts.lean` and `widgets.test.mjs` check `useDraft` and a workbench shaped like the golden spec's Playground page.
- Run them all with `npm run test:domain`, or `node tests/domain/check.mjs --workbench` for only the widget and workbench checks.

## Bundle-size baseline

`npm run size` (`node scripts/size-report.mjs` over the three example manifests) reports what each generated LeanJS module carries. The numbers below were measured on 2026-11-30 at the LR-1 change (Lean 4.36.0, esbuild 0.28.2, React external). Later changes compare against them. "JS glue" is what size-report counts outside the compiled declarations: the LeanJS runtime, imports and exports. KB is 1,024 bytes.

| Generated module | ESM | Declarations | JS glue | Minified | Minified, gzip -9 |
| --- | ---: | ---: | ---: | ---: | ---: |
| `examples/generated/tickets.mjs` | 219.2 KB | 312 (197.2 KB) | 22.0 KB | 112,288 B | 28,156 B |
| `examples/generated/smoke.mjs` | 521.3 KB | 610 (488.4 KB) | 32.8 KB | 239,760 B | 59,924 B |
| `examples/generated/collections.mjs` | 170.1 KB | 265 (151.9 KB) | 18.1 KB | 87,870 B | 23,278 B |
| `tests/domain/generated/widgets.mjs`: every LR-1 widget, `useDraft` and the Playground-shaped workbench | 403.3 KB | 520 (377.0 KB) | 26.4 KB | 197,741 B (with the editor adapter) | 49,326 B |
| `tests/domain/generated/declarative.mjs` (LR-2, 2026-12-01): the golden spec's FrontPage and Playground, their `api`, and two test pages | 1,348.0 KB | 1,415 (1,297.8 KB) | 50.1 KB | 605,984 B | 137,993 B |

Across the three examples, 252 declarations are compiled into more than one module, which is 214.7 KB of repeated copies. In the widgets module the largest contributors are `LeanReact` (220.1 KB), the workbench itself (56.1 KB), `Init` (39.4 KB), `Std` (31.5 KB) and `LeanOntology` (22.9 KB, the manifest codec). The largest single declarations are `LeanReact.SplitPane` (20.5 KB), `DOM.StyleProp.name` (16.5 KB) and the workbench component (15.3 KB). In the LR-2 module, `LeanReact` is 501.6 KB, the spec's `api` 142.6 KB (its published operations and codecs) and `LeanOntology` 126.6 KB; the largest declarations are `renderWire` (51.3 KB), `App.component` (30.0 KB) and `parseRfc3339?` (27.6 KB). The adapter grew by 1,698 source bytes for `useExpected` and the two LeanDB bridges.

The hand-written glue that ships beside generated modules (source bytes / gzip -9 bytes):

| File | Source | gzip -9 |
| --- | ---: | ---: |
| `engine/adapters/leanjs-react.mjs` | 25,006 (23,308 at v0.5.1) | 7,441 (6,795 at v0.5.1) |
| `engine/runtime/react.mjs` | 17,918 | 5,558 |
| `engine/runtime/resources.mjs` | 7,950 | 2,668 |
| `engine/runtime/router.mjs` | 4,517 | 1,688 |
| `engine/runtime/actions.mjs` | 1,608 | 672 |
| `engine/runtime/cells.mjs` | 975 | 464 |
| `adapters/server/browser/App.mjs` | 13,213 | 4,228 |
| `adapters/server/browser/CodeEditor.mjs` | 6,156 (4,403 before LR-1) | 2,337 (minified: 3,812 / 1,859) |

The code editor adapter grew by 1,753 source bytes, for the `codeEditorContract` lists and the layout check. To reproduce:
- run `node scripts/size-report.mjs examples/generated/tickets.manifest.json examples/generated/smoke.manifest.json examples/generated/collections.manifest.json` after `npm test`;
- run `node scripts/size-report.mjs tests/domain/generated/widgets.manifest.json` (or `declarative.manifest.json`) after `npm run test:domain`;
- for the minified sizes, run `esbuild <module> --bundle --minify --format=esm --external:react --external:react-dom` and pipe the output through `gzip -9c | wc -c`.
