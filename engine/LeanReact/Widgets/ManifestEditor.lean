import LeanReact.Widgets.CodeEditor
import LeanOntology.Codec

namespace LeanReact
open Ontology

/-- Parse the current draft, then check it with the same typed codec as the contract. -/
def parseManifest [Wire M] (source : String) : Validation M :=
  match parseJson source with
  | .ok json => Wire.codec.decode json
  | .error message => Validation.fail "json.syntax" [] [("message", message)]

structure ManifestEditorProps (M : Type) where
  initialValue : String
  ariaLabel : String := "JSON manifest"
  onChange : String → Validation M → Action Unit := fun _ _ => pure ()
  onSubmit : Option (M → Action Unit) := none
  onReady : CodeEditorHandle → Action Unit := fun _ => pure ()
  onGone : Action Unit := pure ()

private def errorPath : PathSegment → String
  | .field _ name | .key name | .variant name => "." ++ name
  | .index index => s!"[{index}]"

private def errorText (error : ValidationError) : String :=
  let details := error.params.map fun (key, value) => s!"{key} {value}"
  " ".intercalate (("$" ++ String.join (error.path.map errorPath)) :: error.code :: details)

/-- Keep the user's raw draft while reporting all codec errors. A submit shortcut only
delivers a value when the latest draft decodes successfully. -/
def ManifestEditor [Wire M] : Component (ManifestEditorProps M) :=
  Component.named "stable:LeanReact.ManifestEditor" <| component fun props => do
    let initial ← useState props.initialValue "manifest.initial"
    let edited ← useState (none : Option (Validation M)) "manifest.errors"
    let latest ← useCell (none : Option (Validation M)) "manifest.latest"
    let parsed := match edited.value with
      | some result => result
      | none => parseManifest initial.value
    let onChange := fun source => do
      let result := parseManifest source
      latest.modifyGet fun _ => ((), some result)
      edited.set (some result)
      props.onChange source result
    let submit := props.onSubmit.map fun deliver => do
      let result := (← latest.read).getD parsed
      if let .ok value := result then deliver value
    let errors := match parsed with
      | .ok _ => #[]
      | .error problems => problems.toList.toArray.map fun problem => DOM.li {} #[text (errorText problem)]
    pure <| DOM.div {} #[
      codeEditor {
        language := "json"
        initialValue := initial.value
        ariaLabel := props.ariaLabel
        onChange := some onChange
        onSubmitShortcut := submit } props.onReady props.onGone,
      DOM.ul { ariaLabel := some "Manifest errors", ariaLive := some "polite", hidden := errors.isEmpty } errors]

def manifestEditor [Wire M] (props : ManifestEditorProps M) : Element :=
  element ManifestEditor props

end LeanReact
