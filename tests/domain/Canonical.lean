import LeanReact.Domain

/-! The canonical import (golden spec §4.3): `import LeanReact.Domain` brings in hooks, the
endpoint surface and every frozen leaf widget, and never the experimental
`LeanReact.Program.{Component,Host,Testing,Props}` surface. -/

open Lean

run_meta do
  let modules := (← getEnv).header.moduleNames
  let experimental := [`LeanReact.Program.Component, `LeanReact.Program.Host, `LeanReact.Program.Testing,
    `LeanReact.Program.Props, `LeanReact.Program]
  let leaked := experimental.filter modules.contains
  unless leaked.isEmpty do
    throwError "LeanReact.Domain imports the experimental surface: {leaked}"
  for widget in [`LeanReact.Widgets, `LeanReact.Widgets.CodeEditor, `LeanReact.Widgets.ManifestEditor,
      `LeanReact.Widgets.ProfilerViz, `LeanReact.Widgets.SplitPane] do
    unless modules.contains widget do throwError "LeanReact.Domain does not re-export {widget}"

-- The canonical names resolve with only this import. Under both opens the bare `Draft` is
-- ambiguous with the internal form draft `LeanReact.Draft`, so a signature writes `Domain.Draft`.
open LeanReact LeanReact.Domain in
example : Hook (Domain.Draft String String) := useDraft "seed" (fun _ => []) "canonical.draft"
open LeanReact in
example : List String := [codeEditorForeignId]
