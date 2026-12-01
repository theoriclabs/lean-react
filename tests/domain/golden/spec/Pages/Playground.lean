import spec.Api
import LeanReact.Domain

namespace TSimApp.Pages
open LeanReact LeanReact.Domain LeanDb.Model TSimApp AppData

/-- Exhaustive: a new `SimError` variant fails to compile here until it has copy. -/
def simErrorText : SimError → String
  | .sourceSize => "Enter a kernel of at most 64 KiB."
  | .manifestTooLarge => "The launch manifest exceeds 24 KiB."
  | .secretInInput => "Remove API keys from the manifest and source."
  | .uncalibrated hw => s!"{wireTag hw} calibration is pending."
  | .invalidManifest detail => s!"Check the launch manifest: {detail}"
  | .compileFailed detail line => s!"Compile error (line {line.getD 0}): {detail}"
  | .refused code => s!"The simulator declined this kernel ({code})."
  | .forbidden => "Your account is not enabled for the Playground yet."
  | .tosRequired => "Accept the Preview Terms of Service to run simulations."
  | .rateLimited => "TSim is busy. Try again shortly."
  | .timedOut => "The simulation exceeded its time limit."
  | .cancelled => "Simulation cancelled."
  | .engineUnavailable => "TSim could not complete the request."

inductive ProfilerTab where
  | summary | stalls | hotspots | resources
  deriving Domain, BEq
private def profilerView (editor : Action (Option CodeEditorHandle)) (tab : ProfilerTab) (p : Profile) :
    Element := match tab with
  | .summary => metricStrip #[{ label := "Cycles", raw := p.cycles.getD 0 },
      { label := "Predicted", raw := p.predictedPs.getD 0, decimals := 6, suffix := " μs" }]
  | .stalls => stallBreakdownChart (p.stalls.toArray.map fun s => { label := s.cause, bps := s.bps, stallCycles := 0 })
  | .hotspots => hotspotTraceTable { editor := some editor, rows := p.hotspots.toArray.map fun h =>
      { pc := h.pc, instruction := h.opcode, stallCycles := h.stallCycles, bps := 0 } }
  | .resources => metricStrip <| (p.resources.map fun r => #[{ label := "Registers", raw := r.registersPerThread },
      { label := "Occupancy", raw := r.occupancyBps, decimals := 2, suffix := "%" }]).getD #[]

private def Workbench : Component (RunDraft × Option ProfilerOutput) :=
  Component.named "stable:TSimApp.Workbench" <| component fun (seed, saved) => do
    let draft ← useDraft seed RunDraft.problems "pg.draft"
    let sim ← useCommand api.SimulateKernel
    let tos ← useCommand api.AcceptTos
    let tab ← useState ProfilerTab.summary "pg.tab"
    let editor ← useCell (none : Option CodeEditorHandle) "pg.editor"
    let run := if draft.errors.isEmpty then sim.run { draft := draft.value } else pure ()
    let status := match sim.status with
      | .idle => empty
      | .running stage _ => fragment #[text "Simulating… ", (stage.map render).getD empty,
          DOM.button { onPress := some sim.cancel } #[text "Cancel"]]
      | .succeeded r => DOM.a { href := s!"/playground/run/{r.run.key}" } #[text "Saved · permalink"]
      | .failed (.domain .tosRequired) _ =>
        DOM.button { onPress := some (do tos.run { version := currentTos }; run) } #[text "Accept terms and run"]
      | .failed (.domain e) _ => text (simErrorText e)
      | .failed .unauthenticated _ => signInLink "Sign in to simulate"
      | .failed _ _ => text "TSim could not be reached. Try again."
    let inputs := DOM.div { className := some "pg-inputs" } #[
      facetSelect { label := "Hardware", selected := draft.value.hardware, options := facetOptions
                      #[Hardware.H200, .B200, .B300], onChange := fun h => draft.modify ({ · with hardware := h }) },
      facetSelect { label := "Kernel DSL", selected := draft.value.dsl, options := facetOptions
                      #[KernelDsl.triton, .ptx, .cuda], onChange := fun d => draft.modify ({ · with dsl := d }) },
      codeEditor { language := "json", initialValue := seed.manifest, ariaLabel := "Launch manifest",
                   onChange := some fun m => draft.modify ({ · with manifest := m }) },
      codeEditor { language := wireTag draft.value.dsl, initialValue := seed.source, ariaLabel := "Kernel source",
                   onChange := some fun s => draft.modify ({ · with source := s }), onSubmitShortcut := some run }
        (onReady := fun h => editor.modifyGet fun _ => ((), some h)),
      DOM.ul {} (draft.errors.toArray.map fun e => DOM.li {} #[text (simErrorText e)]),
      DOM.button { onPress := some run } #[text "Simulate"], status]
    let results := match (match sim.status with | .succeeded r => some r.output | _ => saved) with
      | none => text "Run a simulation to see the virtual profile."
      | some out => fragment <| #[facetTabs { label := "Profiler view", selected := tab.value, onChange := tab.set,
                                              options := facetOptions #[ProfilerTab.summary, .stalls, .hotspots, .resources] }] ++
          out.profiles.toArray.map (profilerView editor.read tab.value)
    pure (splitPane { first := inputs, second := results, initialPercent := 49, onSubmitShortcut := some run })

private def seeded (slug : String) : Hook Element := do
  let seed ← useView (api.PlaygroundSeed slug)
  let (hardware, _) ← useSearchParam "hardware" Hardware.H200
  pure <| viewOne seed (missing := "This kernel is not available in the Playground.") fun s =>
    element Workbench ({ hardware, dsl := s.dsl, manifest := s.defaultManifest.latest, source := s.sourceCode }, none)
private def saved (id : Ref UserRun) : Hook Element := do
  let run ← useView (api.SavedUserRun id)  -- `.ownerOnly`: another owner's run is `none`
  pure <| viewOne run (missing := "Run not found. Saved runs are private to their owner.") fun r =>
    element Workbench ({ hardware := r.hardware, dsl := r.dsl, manifest := r.manifest.latest,
                         source := r.source }, some r.output.latest)

def playgroundPages : List Page :=
  [page "/playground" (seeded "starter"), page "/playground/k/:slug" seeded, page "/playground/run/:id" saved]
end TSimApp.Pages
