import LeanReact.DOM
import LeanReact.Handle
import LeanReact.Cell
import LeanReact.Program.Effects

namespace LeanReact

structure LineAnnotation where
  /-- One-based line number. -/
  line : Nat
  message : String := ""
  severity : String := "info"
  heatBps : Option Nat := none

structure CodeEditorProps where
  language : String := "text"
  /-- Mount-time text. Use the handle to replace the text of a mounted editor. -/
  initialValue : String := ""
  readOnly : Bool := false
  annotations : Array LineAnnotation := #[]
  onChange : Option (String → Action Unit) := none
  onLineClick : Option (Nat → Action Unit) := none
  onSubmitShortcut : Option (Action Unit) := none
  ariaLabel : String := "Code editor"
  rows : Nat := 12

structure CodeEditorOps where
  getValue : Action (HandleResult String)
  /-- Explicitly replace the text and report the change through the same callback as typing. -/
  setValue : String → Action (HandleResult Unit)
  setLanguage : String → Action (HandleResult Unit)
  setAnnotations : Array LineAnnotation → Action (HandleResult Unit)
  /-- Reveal a one-based line, clamped to the available lines. -/
  revealLine : Nat → Action (HandleResult Unit)

abbrev CodeEditorHandle := Handle CodeEditorOps

namespace Internal

def submitShortcut (submit : Action Unit) (event : KeyEvent) : Action KeyOutcome := do
  if !event.isSubmitShortcut then return .continue
  unless event.repeat do Program.Effects.spawn submit
  return .preventDefault

end Internal

private def annotationRow (onLineClick : Option (Nat → Action Unit)) (annotation : LineAnnotation) : Element :=
  DOM.li {} #[
    DOM.button {
      onPress := onLineClick.map (· annotation.line)
      data := #[("line", toString annotation.line), ("severity", annotation.severity)] }
      (#[text s!"Line {annotation.line}: {annotation.message}"] ++
        match annotation.heatBps with
        | none => #[]
        | some bps => #[node "meter" #[.string "max" "10000", .string "value" (toString (min bps 10000))] #[]])]

private def editorReference (props : CodeEditorProps) (change : String → Action Unit) : Element :=
  let field : DOM.Props := {
    ariaLabel := some props.ariaLabel
    data := #[("language", props.language)]
    style := #[(.fontFamily, "monospace")]
    onKeyDown := props.onSubmitShortcut.map Internal.submitShortcut }
  DOM.div {} #[
    node "textarea" (field.attributes ++ #[
      .string "rows" (toString props.rows), .string "spellCheck" "false", .string "wrap" "off",
      .bool "readOnly" props.readOnly,
      .input (fun event => unless props.readOnly do change event.value)]) #[text props.initialValue],
    DOM.ul { ariaLabel := some "Line annotations", hidden := props.annotations.isEmpty }
      (props.annotations.map (annotationRow props.onLineClick))]

private structure EditorMount where
  props : CodeEditorProps
  onReady : CodeEditorHandle → Action Unit
  onGone : Action Unit

private def mountedOp (alive : Action Bool) (op : Action (HandleResult A)) : Action (HandleResult A) := do
  if ← alive then op else pure .unmounted

private def editorComponent : Component EditorMount :=
  Component.named "stable:LeanReact.CodeEditor" <| component fun mount => do
    let props := mount.props
    let value ← useCell props.initialValue "code-editor.reference-value"
    let change := fun next => do
      let changed ← value.modifyGet fun old => (old != next, next)
      if changed then
        if let some onChange := props.onChange then onChange next
    let referenceOps : CodeEditorOps := {
      getValue := value.read.map HandleResult.ok
      setValue := fun next => (change next).map fun _ => .ok ()
      setLanguage := fun _ => pure (.ok ())
      setAnnotations := fun _ => pure (.ok ())
      revealLine := fun _ => pure (.ok ()) }
    pure <| foreign "leanreact.code_editor" {
      props
      reference := { render := fun p => editorReference p change, ops := some fun _ => referenceOps }
      onGone := mount.onGone
      onReady := fun handle =>
        mount.onReady { handle with ops := {
          getValue := mountedOp handle.alive handle.ops.getValue
          setValue := fun next => mountedOp handle.alive (handle.ops.setValue next)
          setLanguage := fun language => mountedOp handle.alive (handle.ops.setLanguage language)
          setAnnotations := fun annotations => mountedOp handle.alive (handle.ops.setAnnotations annotations)
          revealLine := fun line => mountedOp handle.alive (handle.ops.revealLine line) } } }

/-- An editor with a mount-scoped imperative handle. Native rendering uses a textarea and a
reference cell. The browser adapter owns cursor and selection state. -/
def codeEditor (props : CodeEditorProps) (onReady : CodeEditorHandle → Action Unit := fun _ => pure ())
    (onGone : Action Unit := pure ()) : Element :=
  element editorComponent ⟨props, onReady, onGone⟩

end LeanReact
