/- LR-2: writes what `declarative.test.mjs` mounts and serves:
   - `generated/declarative.mjs`: LeanJS for `Declarative.appComponent` (the golden spec pages);
   - `generated/tsim/`: the generated client for the spec's `api` (query parameters, the
     `SimulateKernel` progress schema);
   - `generated/declarative.json`: real in-memory view outputs and codec bytes. -/
import tests.domain.Declarative
import LeanContract.Browser
import LeanContract.Generate
open LeanDb.Model LeanApi.Core Ontology TSimApp TSimApp.Benchmarks TSimApp.AppData

run_meta do
  IO.FS.createDirAll "tests/domain/generated"
  LeanJS.writeModule "tests/domain/generated/declarative.mjs"
    #[`Declarative.appComponent, `Declarative.appProps, `Declarative.shellProps,
      `Contract.Browser.jsonObject, `Contract.Browser.jsonEntries, `Contract.Browser.jsonNumber,
      `Contract.Browser.frameworkError, `Contract.Browser.decodeErrors]
    (LeanReact.Compiler.options "../../../engine/adapters/leanjs-react.mjs")

private def output (operation : Operation .query Actor I O Empty) (actor : Actor OpScope) (input : I)
    (data : LeanApi.Memory.Store) : IO O := do
  match LeanApi.Memory.read (operation.body actor input) data with
  | .ok (.ok output, _) => pure output
  | _ => throw (IO.userError "fixture read failed")

private def read (operation : Operation .query Actor I O Empty) (actor : Actor OpScope) (input : I)
    (data : LeanApi.Memory.Store) : IO Lean.Json := do
  pure (operation.contract.outputCodec.encode (← output operation actor input data))

private def parsed (value : Validation A) : IO A :=
  match value with | .ok value => pure value | .error _ => throw (IO.userError "fixture value rejected")

def main : IO Unit := do
  let codecs ← match Contract.Http.codecs with
    | .ok codecs => pure codecs
    | .error _ => throw (IO.userError "HTTP codec fixture")
  let routes : List Contract.Generate.ClientRoute := api.map fun endpoint =>
    { identity := endpoint.identity, method := endpoint.method.name, path := endpoint.path,
      params := endpoint.endpoint.pathParams, queryParams := endpoint.endpoint.queryParams }
  let operations := api.map fun endpoint =>
    (({ operation := endpoint.describe, http := { path := endpoint.path }, metadata := {} } : LeanApi.Publication.PublicOperation),
      Contract.Http.ErrorStatus.ofOperation endpoint.endpoint.operation.contract (fun _ => 422))
  let progress := api.filterMap fun endpoint =>
    endpoint.endpoint.progressCodec.map fun codec => (endpoint.identity, codec.schema)
  Contract.Generate.emitClient (operations.map Prod.fst) codecs (operations.map Prod.snd) "tests/domain/generated/tsim"
    "#leancontract" (routes := routes) (progressSchemas := progress)
  -- Real outputs of the published views over the seeded evidence.
  let data ← Declarative.store
  let bench := fun (input : VerifiedBenchmarks.Params) => read api.VerifiedBenchmarks.operation () input data
  let first ← output api.VerifiedBenchmarks.operation () { hardware := .H200, limit := 2 } data
  let some cursor := first.nextCursor | throw (IO.userError "no second page")
  let catalog := fun (input : KernelCatalog.Params) => read api.KernelCatalog.operation () input data
  let run ← parsed (Ref.parse "7")
  let receipt : SimReceipt :=
    { run, output := { status := .verified, simulatorSha := "abc123", profiles := [] } }
  IO.FS.writeFile "tests/domain/generated/declarative.json" (Lean.Json.mkObj [
    ("benchmarks", .mkObj [
      ("H200", ← bench { hardware := .H200 }), ("B200", ← bench { hardware := .B200 }),
      ("B300", ← bench { hardware := .B300 }),
      ("H200.limit2", ← bench { hardware := .H200, limit := 2 }),
      ("H200.limit2.next", ← bench { hardware := .H200, limit := 2, cursor := some cursor })]),
    ("cursor", .str cursor.toToken),
    ("catalog", .mkObj [("all", ← catalog {}), ("gemm", ← catalog { family := some .gemm })]),
    ("seed", ← read (api.PlaygroundSeed "").operation () { slug := "rmsnorm-a" } data),
    ("stage", Wire.codec.encode SimStage.compiling),
    ("receipt", Wire.codec.encode receipt),
    ("tosRequired", api.SimulateKernel.operation.contract.errorCodec.encode .tosRequired)]).compress
