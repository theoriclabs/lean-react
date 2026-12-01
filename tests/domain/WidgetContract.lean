import LeanReact
import LeanReact.Widgets
import LeanReact.Compiler

/-! The frozen leaf-widget contract (LR-1, golden spec §2.3), checked part by part:
1. props records hold no `Lean.Json`;
2. the public constructors have their frozen signatures;
3. the code editor's foreign ID and the field layout its adapter decodes are pinned;
4. every widget has a reference render: the SSR markup and native event dispatch are checked
   here, and `widgets.test.mjs` hydrates the same markup in React. -/

namespace WidgetContract
open LeanReact Lean

abbrev Manifest := Nat × String

/-! ## 1. No `Lean.Json` in public props -/

run_meta do
  let env ← getEnv
  for name in [``CodeEditorProps, ``LineAnnotation, ``ManifestEditorProps, ``ProfilerMetric, ``StallBucket,
      ``HotspotTraceRow, ``HotspotTraceProps, ``SplitPaneProps] do
    let some info := getStructureInfo? env name | throwError "{name} is not a structure"
    let ctor ← getConstInfoCtor (name ++ `mk)
    if (ctor.type.find? (·.isConstOf ``Lean.Json)).isSome then
      throwError "{name} exposes Lean.Json in its fields {info.fieldNames}"

/-! ## 2. Constructors -/

example : CodeEditorProps → (CodeEditorHandle → Action Unit) → Action Unit → Element :=
  fun props onReady onGone => codeEditor props onReady onGone
example : Element := codeEditor {}
example (ready : CodeEditorHandle → Action Unit) : Element := codeEditor {} (onReady := ready)
example (gone : Action Unit) : Element := codeEditor {} (onGone := gone)
example (submit : Action Unit) (change : String → Action Unit) : Element :=
  codeEditor { language := "ptx", initialValue := "", readOnly := false, annotations := #[],
               ariaLabel := "Source", onChange := some change, onSubmitShortcut := some submit }
example : ManifestEditorProps Manifest → Element := manifestEditor
example (change : String → Ontology.Validation Manifest → Action Unit) : Element :=
  manifestEditor { initialValue := "[]", onChange := change }
example : Array ProfilerMetric → Element := metricStrip
example : Array StallBucket → String → Element := fun buckets label => stallBreakdownChart buckets label
example : HotspotTraceProps → Element := hotspotTraceTable
example : SplitPaneProps → Element := splitPane
example (a b : Element) (submit : Action Unit) : Element :=
  splitPane { first := a, second := b, initialPercent := 49, minimumPercent := 20, maximumPercent := 80,
              onSubmitShortcut := some submit }

/-! ## 3. Foreign ID and adapter field layout -/

/-- The layout `registerCodeEditor` decodes by position (`codeEditorContract` in `CodeEditor.mjs`). -/
def frozenLayout : List (Name × List String) := [
  (``CodeEditorProps, ["language", "initialValue", "readOnly", "annotations", "onChange", "onLineClick",
    "onSubmitShortcut", "ariaLabel", "rows"]),
  (``LineAnnotation, ["line", "message", "severity", "heatBps"]),
  (``CodeEditorOps, ["getValue", "setValue", "setLanguage", "setAnnotations", "revealLine"])]

#guard codeEditorForeignId == "leanreact.code_editor"

run_meta do
  for (name, expected) in frozenLayout do
    let fields := (getStructureFields (← getEnv) name).toList.map (·.toString)
    unless fields == expected do
      throwError "{name} fields are {fields}, not the frozen {expected}. The code-editor adapter decodes them \
        by position: a breaking change registers `leanreact.code_editor@2`."

/-! ## 4. Reference renders (SSR) -/

def html (element : Element) : IO String := do
  return Reference.RenderedTree.toHtml (← Reference.render element).value

def contains (haystack needle : String) : Bool := (haystack.splitOn needle).length > 1

def expect (what : String) (haystack : String) (needles : List String) (absent : List String := []) :
    MetaM Unit := do
  for needle in needles do
    unless contains haystack needle do throwError "{what}: missing {needle} in\n{haystack}"
  for needle in absent do
    if contains haystack needle then throwError "{what}: unexpected {needle} in\n{haystack}"

/-! Samples shared with the jsdom hydration test (`GenerateWidgets.lean` writes their SSR HTML). -/

def ssrEditor : Element := codeEditor {
  language := "ptx", initialValue := "ld.global\nmul", ariaLabel := "Kernel", rows := 4
  annotations := #[{ line := 2, message := "Hot", severity := "warning", heatBps := some 12500 }] }

def ssrReadOnly : Element := codeEditor { initialValue := "\nleading newline", readOnly := true }

def ssrManifest : Element := manifestEditor (M := Manifest) { initialValue := "[-1,17]", ariaLabel := "Manifest" }

def ssrValidManifest : Element := manifestEditor (M := Manifest) { initialValue := "[1,\"x\"]" }

def ssrProfiler : Element := fragment #[
  metricStrip #[{ label := "Cycles", raw := 1234567 }, { label := "Time", raw := -2650, decimals := 3, suffix := " μs" }],
  stallBreakdownChart #[{ label := "Memory", bps := 6000, stallCycles := 1000, color := "red" },
    { label := "Sync", bps := 6000, stallCycles := 2000 }, { label := "None", bps := 0, stallCycles := 0 }],
  hotspotTraceTable { height := 120, rowHeight := 30, rows := #[
    { pc := "0x10", instruction := "ld.global", stallCycles := 9000, bps := 7500, sourceLine := some 1 },
    { pc := "0x20", instruction := "mul", stallCycles := 40, bps := 33 }] }]

def ssrEmptyTrace : Element := hotspotTraceTable { rows := #[] }

def ssrSplit : Element :=
  splitPane { first := text "Left", second := text "Right", initialPercent := 95, maximumPercent := 80 }

def ssrVertical : Element :=
  splitPane { first := text "Top", second := text "Bottom", direction := .vertical, height := some "300px" }

def samples : Array (String × Element) := #[("editor", ssrEditor), ("readOnly", ssrReadOnly),
  ("manifest", ssrManifest), ("validManifest", ssrValidManifest), ("profiler", ssrProfiler),
  ("emptyTrace", ssrEmptyTrace), ("split", ssrSplit), ("vertical", ssrVertical)]

#leanreact_check ssrEditor, ssrReadOnly, ssrManifest, ssrValidManifest, ssrProfiler, ssrEmptyTrace, ssrSplit,
  ssrVertical

run_meta do
  expect "code editor" (← html ssrEditor)
    ["<textarea aria-label=\"Kernel\" data-language=\"ptx\"", "rows=\"4\"", "spellcheck=\"false\"",
     "wrap=\"off\"", ">ld.global\nmul</textarea>", "<ul aria-label=\"Line annotations\">",
     "<button data-line=\"2\" data-severity=\"warning\" type=\"button\">Line 2: Hot",
     "<meter max=\"10000\" value=\"10000\">"] (absent := ["readonly", "hidden"])
  -- A leading newline survives the HTML parser's textarea rule; no annotations hide the list.
  expect "read-only editor" (← html ssrReadOnly)
    ["readonly=\"\"", "data-language=\"text\"", "aria-label=\"Code editor\"", ">\n\nleading newline</textarea>",
     "<ul aria-label=\"Line annotations\" hidden=\"\">"]
  expect "manifest editor" (← html ssrManifest)
    ["data-language=\"json\"", "aria-label=\"Manifest\"", ">[-1,17]</textarea>",
     "<ul aria-label=\"Manifest errors\" aria-live=\"polite\">", "<li>$[0] decode.invalid_natural",
     "<li>$[1] decode.expected_string"]
  expect "valid manifest" (← html ssrValidManifest)
    ["<ul aria-label=\"Manifest errors\" aria-live=\"polite\" hidden=\"\"></ul>"] (absent := ["<li>"])
  expect "profiler" (← html ssrProfiler)
    ["<dt>Cycles</dt>", ">1234567</dd>", ">-2.650 μs</dd>",
     -- Overfull shares (120%) scale to the 10,000-unit axis; a zero share draws no bar.
     "viewBox=\"0 0 10000 20\"", "role=\"img\" aria-label=\"Stall breakdown\"",
     "<rect fill=\"red\" x=\"0\" y=\"0\" width=\"5000\" height=\"20\"><title>Memory · 60.00%</title></rect>",
     "<rect fill=\"currentColor\" x=\"5000\" y=\"0\" width=\"5000\"", "data-virtual=\"list\"", "<li>Memory · 60.00% · 1,000 cycles</li>", "<li>None · 0.00% · 0 cycles</li>",
     "aria-label=\"Hotspot trace\"", "0x10", "ld.global", "9,000", "75.00%", "0x20", "0.33%"]
    (absent := ["<title>None"])
  expect "empty trace" (← html ssrEmptyTrace) ["No hotspots"]
  -- The initial share is clamped to the bounds.
  expect "split pane" (← html ssrSplit)
    ["display:grid;grid-template-columns:minmax(0, 80fr) 12px minmax(0, 20fr)", "role=\"separator\"",
     "aria-label=\"Resize panes\"", "tabindex=\"0\"", "cursor:col-resize", "aria-orientation=\"vertical\"",
     "aria-valuemin=\"10\"", "aria-valuemax=\"80\"", "aria-valuenow=\"80\"", ">Left</div>", ">Right</div>"]
  expect "vertical split pane" (← html ssrVertical)
    ["grid-template-rows:minmax(0, 50fr) 12px minmax(0, 50fr);height:300px", "cursor:row-resize",
     "aria-orientation=\"horizontal\""]

/-! ## Reference event dispatch -/

def textarea? (tree : RenderedTree) : Option (Array Attribute) := Reference.RenderedTree.byTag? tree "textarea"

def ctrlEnter : KeyEvent := { key := "Enter", ctrl := true }

run_meta do
  let submits ← IO.mkRef 0
  let changes ← IO.mkRef (#[] : Array String)
  let submit : Action Unit := ⟨submits.modify (· + 1)⟩
  let editor := fun (readOnly : Bool) => codeEditor {
    readOnly, onSubmitShortcut := some submit, onChange := some fun value => ⟨changes.modify (·.push value)⟩ }
  let some area := textarea? (← Reference.render (editor false)).value | throwError "no textarea"
  -- Cmd/Ctrl+Enter submits once and prevents the default; a held key, Alt, Shift or plain Enter do not submit.
  for (event, outcome, count) in [(ctrlEnter, KeyOutcome.preventDefault, 1),
      ({ key := "Enter", metaKey := true }, .preventDefault, 2),
      ({ ctrlEnter with «repeat» := true }, .preventDefault, 2),
      ({ ctrlEnter with alt := true }, .continue, 2), ({ ctrlEnter with shift := true }, .continue, 2),
      ({ key := "Enter" }, .continue, 2), ({ key := "a", ctrl := true }, .continue, 2)] do
    let result ← Reference.dispatchKeyDown area event
    unless result == outcome && (← submits.get) == count do
      throwError "editor shortcut {repr event}: {repr result}, {← submits.get} submits"
  Reference.dispatchInput area { value := "typed" }
  Reference.dispatchInput area { value := "typed" }
  Reference.dispatchInput area { value := "again" }
  unless (← changes.get) == #["typed", "again"] do throwError "onChange reports each distinct edit: {← changes.get}"
  let some locked := textarea? (← Reference.render (editor true)).value | throwError "no textarea"
  Reference.dispatchInput locked { value := "ignored" }
  unless (← changes.get).size == 2 do throwError "a read-only editor reports no edits"
  -- Without a shortcut there is no key handler.
  let some plain := textarea? (← Reference.render (codeEditor {})).value | throwError "no textarea"
  unless (← Reference.dispatchKeyDown plain ctrlEnter) == .continue do throwError "no shortcut, no prevention"

-- Manifest edits arrive typed: the raw text and its decode through the contract codec.
run_meta do
  let seen ← IO.mkRef (#[] : Array (String × Option Manifest))
  let submitted ← IO.mkRef (#[] : Array Manifest)
  let view := manifestEditor (M := Manifest) {
    initialValue := "[1,\"a\"]"
    onChange := fun source result => ⟨seen.modify (·.push (source, result.toOption))⟩
    onSubmit := some fun value => ⟨submitted.modify (·.push value)⟩ }
  let some area := textarea? (← Reference.render view).value | throwError "no textarea"
  -- The submit shortcut delivers only a decoded value, checked against the latest draft.
  let shortcut := do
    unless (← Reference.dispatchKeyDown area ctrlEnter) == .preventDefault do throwError "manifest shortcut"
  shortcut
  Reference.dispatchInput area { value := "[2,\"b\"]" }
  Reference.dispatchInput area { value := "[2," }
  shortcut
  unless (← seen.get) == #[("[2,\"b\"]", some (2, "b")), ("[2,", none)] do throwError "typed manifest changes"
  Reference.dispatchInput area { value := "[3,\"c\"]" }
  shortcut
  unless (← submitted.get) == #[(1, "a"), (3, "c")] do throwError "manifest submit: {← submitted.get}"

/-- Every table row with an activation handler, in document order. -/
partial def activatableRows : RenderedTree → Array (Array Attribute)
  | .text _ => #[]
  | .node tag attributes children =>
    let own := if tag == "tr" && attributes.any (fun | .activateRow _ => true | _ => false) then #[attributes] else #[]
    own ++ children.flatMap activatableRows
  | .fragment children => children.flatMap activatableRows
  | .keyed _ child | .child _ _ child => activatableRows child

-- A hotspot row with a source line reveals it through the handle read at activation time.
run_meta do
  let revealed ← IO.mkRef (#[] : Array Nat)
  let handle : CodeEditorHandle := {
    alive := pure true
    ops := {
      getValue := pure (.ok "")
      setValue := fun _ => pure (.ok ())
      setLanguage := fun _ => pure (.ok ())
      setAnnotations := fun _ => pure (.ok ())
      revealLine := fun line => ⟨do revealed.modify (·.push line); pure (.ok ())⟩ } }
  let current ← IO.mkRef (none : Option CodeEditorHandle)
  let table := hotspotTraceTable { editor := some ⟨current.get⟩, rows := #[
    { pc := "0x10", instruction := "ld", stallCycles := 1, bps := 1, sourceLine := some 7 },
    { pc := "0x20", instruction := "st", stallCycles := 1, bps := 1 }] }
  let rows := activatableRows (← Reference.render table).value
  let #[first, second] := rows | throwError "expected two activatable hotspot rows, found {rows.size}"
  Reference.dispatchPress first
  unless (← revealed.get).isEmpty do throwError "no editor mounted yet: nothing to reveal"
  current.set (some handle)
  Reference.dispatchPress first
  Reference.dispatchPress second
  unless (← Reference.dispatchKeyDown first { key := "Enter" }) == .preventDefault do throwError "row keyboard"
  unless (← revealed.get) == #[7, 7] do throwError "only rows with a source line reveal it: {← revealed.get}"

-- The split pane's divider answers the keyboard, and the shortcut works anywhere inside it.
run_meta do
  let submits ← IO.mkRef 0
  let tree := (← Reference.render (splitPane {
    first := text "a", second := text "b", onSubmitShortcut := some ⟨submits.modify (· + 1)⟩ })).value
  let some divider := Reference.RenderedTree.findNode? tree fun _ attributes =>
      Reference.attribute? attributes "role" == some "separator" | throwError "no separator"
  for key in ["ArrowLeft", "ArrowRight", "Home", "End"] do
    unless (← Reference.dispatchKeyDown divider { key }) == .preventDefault do throwError "divider key {key}"
  unless (← Reference.dispatchKeyDown divider { key := "ArrowUp" }) == .continue do
    throwError "a horizontal divider ignores ArrowUp"
  let some container := Reference.RenderedTree.findNode? tree fun tag attributes =>
      tag == "div" && attributes.any (fun | .keyDown _ => true | _ => false) &&
        Reference.attribute? attributes "role" != some "separator" | throwError "no shortcut container"
  unless (← Reference.dispatchKeyDown container ctrlEnter) == .preventDefault && (← submits.get) == 1 do
    throwError "split-pane submit shortcut"

end WidgetContract
