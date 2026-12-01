# The canonical UI paradigm (LeanReact v0.6)

[LeanReact](LEANREACT.md) · [Implemented scope](IMPLEMENTED.md) · [Declarative components (experimental)](COMPONENTS.md)

LeanReact has one way to write an app. Use hooks (`component fun … => do`) over `LeanReact.Domain`. This page states that rule, the `useDraft` hook for workbenches, and the frozen contract every leaf widget in `LeanReact.Widgets` follows. It implements LR-1 (THE-290) of the DDD v2 golden spec (§2.3 and §4.3, signed off 2026-11-30).

## The rule

| Concern | Canonical | Status of the alternatives |
| --- | --- | --- |
| Import | `import LeanReact.Domain`, which also brings in `LeanReact.Widgets`; on the server, `import LeanReactServer` | — |
| Components | Hooks: `Component.named "stable:…" <| component fun props => do …` | `LeanReact.Program.{Component,Host,Testing,Props}` is **experimental**. `LeanReact.Domain` does not import it (`tests/domain/Canonical.lean` checks this). It stays tested, but new features land on the hook path. |
| Workbench drafts | `useDraft` | `LeanReact.Forms.useForm` used directly is **internal** |
| Endpoint forms | `form`, `call`, `load` | — |
| Workbench widgets | `codeEditor`, `manifestEditor`, `metricStrip`, `stallBreakdownChart`, `hotspotTraceTable`, `splitPane` | Frozen contract ([below](#the-frozen-leaf-widget-contract)) |
| Lower layers | Reached through `LeanReact.Domain` | **Internal:** `Core`, `Cell`, `Style`, `DOM`, `SVG`, `Virtual`, `Handle`, `Resources`, `Forms`, and `Program/{Effects,Cmd,KeyedTable,Elements,Html,Attr}` are dependencies of the canonical path, not authoring surfaces. Components still call their functions (`DOM.div`, `text`, `useState`, `useCell`); app modules import `LeanReact.Domain`, not these modules. |
| Tooling | `LeanReact.Reference` (the SSR renderer), `LeanReact.Compiler`, `engine/LeanJS/*` | — |

Declarative pages (`page`, `useView`, `viewSection`, `tabs`, `filterBar`, `sortControl`) and the deprecations that go with them (`Router.useRouter` for app routing, `ViewTableProps.sort`/`onSort`, `useCommandWithProgress`, the SSR preload helpers) are LR-2 and LR-3. They are not part of this release step.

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

Across the three examples, 252 declarations are compiled into more than one module, which is 214.7 KB of repeated copies. In the widgets module the largest contributors are `LeanReact` (220.1 KB), the workbench itself (56.1 KB), `Init` (39.4 KB), `Std` (31.5 KB) and `LeanOntology` (22.9 KB, the manifest codec). The largest single declarations are `LeanReact.SplitPane` (20.5 KB), `DOM.StyleProp.name` (16.5 KB) and the workbench component (15.3 KB).

The hand-written glue that ships beside generated modules (source bytes / gzip -9 bytes):

| File | Source | gzip -9 |
| --- | ---: | ---: |
| `engine/adapters/leanjs-react.mjs` | 23,227 | 6,798 |
| `engine/runtime/react.mjs` | 17,918 | 5,558 |
| `engine/runtime/resources.mjs` | 7,950 | 2,668 |
| `engine/runtime/router.mjs` | 4,517 | 1,688 |
| `engine/runtime/actions.mjs` | 1,608 | 672 |
| `engine/runtime/cells.mjs` | 975 | 464 |
| `adapters/server/browser/App.mjs` | 13,213 | 4,228 |
| `adapters/server/browser/CodeEditor.mjs` | 6,156 (4,403 before LR-1) | 2,337 (minified: 3,812 / 1,859) |

The code editor adapter grew by 1,753 source bytes, for the `codeEditorContract` lists and the layout check. To reproduce:
- run `node scripts/size-report.mjs examples/generated/tickets.manifest.json examples/generated/smoke.manifest.json examples/generated/collections.manifest.json` after `npm test`;
- run `node scripts/size-report.mjs tests/domain/generated/widgets.manifest.json` after `npm run test:domain`;
- for the minified sizes, run `esbuild <module> --bundle --minify --format=esm --external:react --external:react-dom` and pipe the output through `gzip -9c | wc -c`.
