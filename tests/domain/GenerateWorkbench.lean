import tests.domain.Command
import tests.domain.Widgets
import LeanContract.Browser
import LeanContract.Generate

open LeanApi.Core

run_meta do
  IO.FS.createDirAll "tests/domain/generated"
  LeanJS.writeModule "tests/domain/generated/workbench.mjs"
    #[`WorkbenchCommand.mount, `WorkbenchCommand.programWithClient, `LeanReact.parseJson, `WorkbenchWidgets.parse,
      `WorkbenchWidgets.editor, `WorkbenchWidgets.manifest, `WorkbenchWidgets.workbench,
      `Contract.Browser.jsonObject, `Contract.Browser.jsonEntries, `Contract.Browser.jsonNumber,
      `Contract.Browser.frameworkError, `Contract.Browser.decodeErrors]
    (LeanReact.Compiler.options "../../../engine/adapters/leanjs-react.mjs")

def main : IO Unit := do
  let codecs ← match Contract.Http.codecs with
    | .ok codecs => pure codecs
    | .error _ => throw (IO.userError "HTTP codec fixture")
  let endpoint := WorkbenchCommand.endpoint
  Contract.Generate.emitClient
    [{ operation := endpoint.operation.contract.describe, http := { path := endpoint.path }, metadata := {} }]
    codecs [Contract.Http.ErrorStatus.ofOperation endpoint.operation.contract (fun _ => 422)]
    "tests/domain/generated/workbench-client" "#leancontract"
    (progressSchemas := [(endpoint.operation.contract.identity, .natural)])
