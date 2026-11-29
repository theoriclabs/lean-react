import LeanReact
import LeanReact.Widgets
import LeanReact.Compiler

namespace WorkbenchWidgets
open LeanReact Ontology

abbrev Manifest := Nat × String

def parse : String → Validation Manifest := parseManifest

#guard (parse "[9007199254740993,\"test\"]").toOption == some (9007199254740993, "test")
#guard (parse "[900719925474099.3e1,\"test\"]").toOption == some (9007199254740993, "test")
#guard (parse "[9007199254740992.1,\"test\"]").isOk == false
#guard (parseJson "{\"x\":0,\"\\u0078\":1}").isOk == false

def editor (initial : String) (onReady : CodeEditorHandle → Action Unit)
    (onLineClick : Nat → Action Unit) (onSubmit : Action Unit) : Element :=
  codeEditor {
    initialValue := initial
    language := "ptx"
    ariaLabel := "Kernel"
    onLineClick := some onLineClick
    onSubmitShortcut := some onSubmit } onReady

def manifest (submit : Manifest → Action Unit) (onReady : CodeEditorHandle → Action Unit) : Element :=
  manifestEditor { initialValue := "[1,\"initial\"]", onSubmit := some submit, onReady }

def workbench (onSubmit : Action Unit) : Element :=
  let c : Component Unit := component fun _ => do
    let handle ← useCell (none : Option CodeEditorHandle) "workbench.test.editor"
    let source := codeEditor { initialValue := "line 1\nline 2\nline 3", ariaLabel := "Source" }
      (fun ready => handle.modifyGet fun _ => ((), some ready))
    let trace := hotspotTraceTable {
      height := 100
      rows := (Array.range 200).map fun n => {
        pc := s!"pc-{n}", instruction := "add", stallCycles := n, bps := n, sourceLine := some (n + 1) }
      editor := some handle.read }
    pure <| splitPane { first := source, onSubmitShortcut := some onSubmit, second := fragment #[
      stallBreakdownChart #[⟨"Memory", 1205, 1000, "red"⟩, ⟨"Other", 2000, 200, "blue"⟩],
      metricStrip #[⟨"Time", 900719925474099301, 2, " ns"⟩], trace] }
  element c ()

#leanreact_check parse
#leanreact_check editor
#leanreact_check manifest
#leanreact_check workbench

run_meta do
  let captured ← IO.mkRef (none : Option CodeEditorHandle)
  let view ← Reference.render (editor "initial" (fun ready => ⟨captured.set (some ready)⟩)
    (fun _ => pure ()) (pure ()))
  let dispose ← view.commit
  let some handle ← captured.get | throwError "reference never produced an editor handle"
  unless (← handle.ops.getValue.runIO) == .ok "initial" do throwError "reference initial value"
  unless (← (handle.ops.setValue "edited").runIO) == .ok () do throwError "reference setValue"
  unless (← handle.ops.getValue.runIO) == .ok "edited" do throwError "reference value after setValue"
  dispose.runIO
  unless (← handle.ops.getValue.runIO) == .unmounted do throwError "retained reference handle"

end WorkbenchWidgets
