import tests.domain.Drafts
import tests.domain.WidgetContract

/-! Compile the `useDraft` probe, the Playground-shaped workbench and the widget samples, and
write two fixtures for `widgets.test.mjs`: the native SSR markup of each sample (to hydrate)
and the code-editor field layout (to compare with the adapter's `codeEditorContract`). -/

open Lean

run_meta do
  IO.FS.createDirAll "tests/domain/generated"
  LeanJS.writeModule "tests/domain/generated/widgets.mjs"
    (#[`DraftTests.probe, `DraftTests.Playground.mount, `DraftTests.Playground.starter, `DraftTests.Playground.alternate,
      `DraftTests.Playground.sample, `LeanReact.codeEditorForeignId] ++
      WidgetContract.samples.map fun (name, _) => `WidgetContract ++ Name.mkSimple ("ssr" ++ name.capitalize))
    (LeanReact.Compiler.options "../../../engine/adapters/leanjs-react.mjs")
  let mut markup := #[]
  for (name, element) in WidgetContract.samples do
    markup := markup.push (name, toJson (← WidgetContract.html element))
  IO.FS.writeFile "tests/domain/generated/widgets-ssr.json" (Json.mkObj markup.toList).pretty
  let env ← getEnv
  let layout := WidgetContract.frozenLayout.map fun (record, _) =>
    (record.toString, toJson ((getStructureFields env record).toList.map (·.toString)))
  IO.FS.writeFile "tests/domain/generated/widgets-abi.json"
    (Json.mkObj (("foreignId", toJson LeanReact.codeEditorForeignId) :: layout)).pretty
