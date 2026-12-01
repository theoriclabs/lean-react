import LeanReact
import LeanReact.Domain
import LeanReact.Compiler

/-! `useDraft` (LR-1): the pure state model, the native hook, a probe component the jsdom
tests drive through re-renders, and a Playground-shaped workbench. The workbench mirrors
`tsim-app/spec/Pages/Playground.lean` (golden spec §3.6) so the frozen signatures it relies on
are checked here. -/

namespace DraftTests
open LeanReact LeanReact.Domain

/-! ## The pure model -/

abbrev S := DraftState String

#guard (DraftState.seeded "a").resolve "a" == "a"
-- A clean draft follows a new seed.
#guard (DraftState.seeded "a").resolve "b" == "b"
-- An edited draft keeps its value when the seed changes.
#guard ((DraftState.seeded "a").edit "a" (· ++ "!")).resolve "b" == "a!"
-- Editing back to the seed makes the draft clean again, so it follows the next seed.
#guard ((DraftState.seeded "a").edit "a" (fun _ => "a")).resolve "b" == "b"
-- An edit applies to the value the user saw, even before the anchor was reconciled.
#guard ((DraftState.seeded "a").edit "b" (· ++ "!")).resolve "b" == "b!"
#guard ((DraftState.seeded "a").edit "b" (· ++ "!")).anchor == "b"
-- `rebase` records the rendered seed without changing what is shown.
#guard (DraftState.seeded "a").rebase "a" == DraftState.seeded "a"
#guard (DraftState.seeded "a").rebase "b" == ⟨"b", "b"⟩
#guard (⟨"a", "x"⟩ : S).rebase "b" == ⟨"b", "x"⟩
/- Why `useDraft` reconciles after a seed change commits: an edit `"x"` that happens to equal
the new seed is clean against it, so the next seed must replace it. Without the rebase the
stored anchor is still `"a"`, and the draft would keep `"x"`. -/
#guard (⟨"a", "x"⟩ : S).resolve "y" == "x"
#guard ((⟨"a", "x"⟩ : S).rebase "x").resolve "y" == "y"

-- The proofs that back these cases, over every type with lawful equality.
example (s : DraftState Nat) (seed : Nat) (h : s.value = s.anchor) : s.resolve seed = seed :=
  DraftState.resolve_of_clean s seed h
example (s : DraftState Nat) (seed : Nat) (h : s.value ≠ s.anchor) : s.resolve seed = s.value :=
  DraftState.resolve_of_dirty s seed h
example (s : DraftState Nat) (seed : Nat) : (s.rebase seed).resolve seed = s.resolve seed :=
  DraftState.resolve_rebase s seed

-- `resolve_rebase` and friends use only the standard axioms.
run_meta do
  for name in [``DraftState.resolve_of_clean, ``DraftState.resolve_of_dirty, ``DraftState.resolve_anchor,
      ``DraftState.resolve_rebase, ``DraftState.resolve_edit, ``DraftState.resolve_seeded] do
    let axioms ← Lean.collectAxioms name
    unless axioms.all ([``propext, ``Classical.choice, ``Quot.sound].contains ·) do
      throwError "{name} depends on {axioms}"

/-! ## The native hook -/

/-- Rules return every failure, like `RunDraft.problems`. -/
def rules (value : String) : List String :=
  (if value.isEmpty then ["empty"] else []) ++ (if value.length > 8 then ["long"] else [])

run_meta do
  let prepared ← Reference.runHook (useDraft "seed" rules "draft.test")
  let draft := prepared.value
  unless draft.value == "seed" && !draft.dirty && draft.errors.isEmpty do
    throwError "a fresh draft is the clean seed"
  unless prepared.trace == #[⟨"state", "draft.test"⟩, ⟨"effect", "draft.test"⟩] do
    throwError "useDraft hook sites: {repr prepared.trace}"
  -- Every failure of an invalid seed shows at once.
  let invalid ← Reference.runHook (useDraft "" rules "draft.empty")
  unless invalid.value.errors == ["empty"] && !invalid.value.dirty do throwError "errors of the seed"
  let both ← Reference.runHook (useDraft "much too long" rules "draft.long")
  unless both.value.errors == ["long"] do throwError "long seed errors"
  -- Without rules there are no errors.
  let plain ← Reference.runHook (useDraft (ε := String) (7 : Nat) (key := "draft.nat"))
  unless plain.value.errors.isEmpty && plain.value.value == 7 do throwError "default rules"
  -- The reconcile effect and every action run natively.
  let dispose ← prepared.commit
  draft.set "typed" |>.runIO
  draft.modify (· ++ "!") |>.runIO
  draft.reset.runIO
  dispose.runIO

/-! ## A probe for the jsdom tests -/

def DraftProbe : Component String :=
  Component.named "stable:DraftTests.DraftProbe" <| component fun seed => do
    let draft ← useDraft seed rules "probe.draft"
    pure <| DOM.div {} #[
      DOM.input {
        ariaLabel := some "Draft", value := some draft.value
        onInput := some fun event => draft.set event.value },
      DOM.p { data := #[("testid", "value")] } #[text draft.value],
      DOM.p { data := #[("testid", "dirty")] } #[text (if draft.dirty then "dirty" else "clean")],
      DOM.p { data := #[("testid", "errors")] } #[text (", ".intercalate draft.errors)],
      DOM.button { onPress := some (draft.set "typed") } #[text "Type"],
      -- Two updates in one event compose over the latest queued state.
      DOM.button { onPress := some (do draft.modify (· ++ "!"); draft.modify (· ++ "?")) } #[text "Shout"],
      DOM.button { onPress := some (draft.set "") } #[text "Clear"],
      DOM.button { onPress := some draft.reset } #[text "Reset"]]

def probe (seed : String) : Element := element DraftProbe seed

#leanreact_check probe

/-! ## The Playground shape (golden spec §3.6)

Local stand-ins for the `tsim-app` domain types. Everything else (`useDraft`, `codeEditor`,
`metricStrip`, `stallBreakdownChart`, `hotspotTraceTable`, `splitPane`) is the real API, used
the way the spec page uses it.

One layout difference: in Lean 4.36, once a structure instance has fields on its `{` line, a
field on a later line must start at or right of the first field's column. The spec page's
`codeEditor { language := …,⏎ onChange := … }` breaks that rule and does not parse, so the
editor calls below start their fields on a new line. -/

namespace Playground

inductive Hardware where
  | H200 | B200 | B300
  deriving BEq, Repr
inductive KernelDsl where
  | cuda | triton | ptx | cute
  deriving BEq, Repr

def Hardware.tag : Hardware → String
  | .H200 => "H200" | .B200 => "B200" | .B300 => "B300"
def KernelDsl.tag : KernelDsl → String
  | .cuda => "cuda" | .triton => "triton" | .ptx => "ptx" | .cute => "cute"

structure Stall where
  cause : String
  bps : Nat
structure Hotspot where
  pc : String
  opcode : String
  stallCycles : Nat
structure ResourceUse where
  registersPerThread : Nat
  occupancyBps : Nat
structure Profile where
  caseId : String
  cycles : Option Nat
  predictedPs : Option Nat
  resources : Option ResourceUse
  stalls : List Stall
  hotspots : List Hotspot
structure ProfilerOutput where
  profiles : List Profile

inductive SimError where
  | sourceSize | manifestTooLarge
  | uncalibrated (hardware : Hardware)

structure RunDraft where
  hardware : Hardware
  dsl : KernelDsl
  manifest : String
  source : String
  deriving BEq

/-- The same rules would run on the server (`validate`); here they are plain checks. -/
def RunDraft.problems (d : RunDraft) : List SimError :=
  [if d.source.isEmpty || d.source.length > 64 then some .sourceSize else none,
   if d.manifest.length > 24 then some .manifestTooLarge else none,
   if d.hardware == .B300 then some (.uncalibrated d.hardware) else none].filterMap id

def simErrorText : SimError → String
  | .sourceSize => "Enter a kernel of at most 64 bytes."
  | .manifestTooLarge => "The launch manifest exceeds 24 bytes."
  | .uncalibrated hw => s!"{hw.tag} calibration is pending."

inductive ProfilerTab where
  | summary | stalls | hotspots | resources
  deriving BEq

/-- Verbatim from the spec page, apart from the name. -/
def profilerView (editor : Action (Option CodeEditorHandle)) (tab : ProfilerTab) (p : Profile) :
    Element := match tab with
  | .summary => metricStrip #[{ label := "Cycles", raw := p.cycles.getD 0 },
      { label := "Predicted", raw := p.predictedPs.getD 0, decimals := 6, suffix := " μs" }]
  | .stalls => stallBreakdownChart (p.stalls.toArray.map fun s => { label := s.cause, bps := s.bps, stallCycles := 0 })
  | .hotspots => hotspotTraceTable { editor := some editor, rows := p.hotspots.toArray.map fun h =>
      { pc := h.pc, instruction := h.opcode, stallCycles := h.stallCycles, bps := 0 } }
  | .resources => metricStrip <| (p.resources.map fun r => #[{ label := "Registers", raw := r.registersPerThread },
      { label := "Occupancy", raw := r.occupancyBps, decimals := 2, suffix := "%" }]).getD #[]

structure WorkbenchProps where
  seed : RunDraft
  saved : Option ProfilerOutput
  /-- Stands in for `sim.run`; the spec page gets it from `useCommand api.SimulateKernel`. -/
  simulate : RunDraft → Action Unit

def Workbench : Component WorkbenchProps :=
  Component.named "stable:DraftTests.Playground.Workbench" <| component fun props => do
    let seed := props.seed
    let draft ← useDraft seed RunDraft.problems "pg.draft"
    let tab ← useState ProfilerTab.summary "pg.tab"
    let editor ← useCell (none : Option CodeEditorHandle) "pg.editor"
    let run := if draft.errors.isEmpty then props.simulate draft.value else pure ()
    let hardware := fun (h : Hardware) =>
      DOM.button { onPress := some (draft.modify ({ · with hardware := h })) } #[text s!"Use {h.tag}"]
    let inputs := DOM.div { className := some "pg-inputs" } #[
      hardware .H200, hardware .B300,
      codeEditor {
        language := "json", initialValue := seed.manifest, ariaLabel := "Launch manifest"
        onChange := some fun m => draft.modify ({ · with manifest := m }) },
      codeEditor {
        language := draft.value.dsl.tag, initialValue := seed.source, ariaLabel := "Kernel source"
        onChange := some fun s => draft.modify ({ · with source := s }), onSubmitShortcut := some run }
        (onReady := fun h => editor.modifyGet fun _ => ((), some h)),
      DOM.ul { ariaLabel := some "Problems" } (draft.errors.toArray.map fun e => DOM.li {} #[text (simErrorText e)]),
      DOM.p { data := #[("testid", "draft")] } #[text s!"{draft.value.hardware.tag} {draft.value.source.length} {if draft.dirty then "dirty" else "clean"}"],
      DOM.button { onPress := some draft.reset } #[text "Discard edits"],
      DOM.button { onPress := some run } #[text "Simulate"]]
    let tabButton := fun (t : ProfilerTab) (label : String) =>
      DOM.button { onPress := some (tab.set t), ariaPressed := some (tab.value == t) } #[text label]
    let results := match props.saved with
      | none => text "Run a simulation to see the virtual profile."
      | some out => fragment <| #[tabButton .summary "Summary", tabButton .stalls "Stalls",
          tabButton .hotspots "Hotspots", tabButton .resources "Resources"] ++
          out.profiles.toArray.map (profilerView editor.read tab.value)
    pure (splitPane { first := inputs, second := results, initialPercent := 49, onSubmitShortcut := some run })

def starter : RunDraft :=
  { hardware := .H200, dsl := .ptx, manifest := "{\"grid\":[1]}", source := "ld.global\nmul\nst.global" }

/-- Another seed, as when the page moves to a different kernel or saved run. -/
def alternate : RunDraft := { starter with hardware := .B200, source := "ld.shared" }

def sample : ProfilerOutput := { profiles := [{
  caseId := "case-1", cycles := some 1234567, predictedPs := some 4200000, resources := some ⟨96, 5000⟩,
  stalls := [⟨"memory", 6000⟩, ⟨"sync", 1500⟩],
  hotspots := [⟨"0x10", "ld.global", 900⟩, ⟨"0x20", "mul", 40⟩] }] }

def mount (simulate : RunDraft → Action Unit) (seed : RunDraft) (saved : Option ProfilerOutput) : Element :=
  element Workbench { seed, saved, simulate }

#leanreact_check mount

run_meta do
  let html := Reference.RenderedTree.toHtml (← Reference.render (mount (fun _ => pure ()) starter (some sample))).value
  for needle in ["aria-label=\"Kernel source\"", "data-language=\"ptx\"", "aria-valuenow=\"49\"",
      "<dt>Cycles</dt>", "1234567", "4.200000 μs", "H200 23 clean"] do
    unless (html.splitOn needle).length > 1 do throwError "Playground SSR lacks {needle}:\n{html}"
  let invalid := (← Reference.render (mount (fun _ => pure ()) { starter with hardware := .B300 } none)).value
  unless ((Reference.RenderedTree.toHtml invalid).splitOn "B300 calibration is pending.").length > 1 do
    throwError "seed problems are shown on the first render"

end Playground
end DraftTests
