import spec.Views

/-! Commands and the published surface. Every route, audience and capability is listed here. -/
namespace TSimApp
open LeanDb.Model LeanApi.Core Benchmarks AppData

/-- The only door to TSim's compile/evaluate service. `impl/Engine.lean` supplies `ExternalImpl`. -/
structure SimEngine

instance : ExternalCap SimEngine where
  Request := RunDraft
  Response := ProfilerOutput
  Progress := SimStage
  Failure := EngineFailure
  timeoutMs := 120000

def currentTos : String := "2026-11-29"

structure SimReceipt where
  run : Ref UserRun
  output : ProfilerOutput
  deriving Domain

def AcceptTos (viewer : Viewer) (version : String) : Op SimError Unit := do
  let ⟨_⟩ ← validate viewer.mayRun
  let ⟨_⟩ ← validate (Rule.check (version = currentTos) .tosRequired)
  let now ← Clock.now
  match ← TosAcceptance.insert { owner := viewer.subject, version, acceptedAt := now } with
  | .ok _ | .error .byOwnerVersion => pure ()

/-- Reads, then one external call outside writer admission, then the only write. -/
def SimulateKernel (viewer : Viewer) (draft : RunDraft) : Op SimError SimReceipt := do
  let ⟨_⟩ ← validate viewer.mayRun
  let ⟨_⟩ ← validate draft.sourceFits
  let ⟨_⟩ ← validate draft.manifestFits
  let ⟨_⟩ ← validate draft.calibrated
  let ⟨_⟩ ← validate draft.noSecrets
  let some _ ← TosAcceptance.byOwnerVersion.find viewer.subject currentTos | throw .tosRequired
  let output ← match ← External.run SimEngine draft with
    | .ok output => pure output
    | .failed failure => throw (SimError.ofEngine failure)
    | .timedOut => throw .timedOut
    | .cancelled => throw .cancelled
  let now ← Clock.now
  let run ← UserRun.insert
    { owner := viewer.subject, hardware := draft.hardware, dsl := draft.dsl,
      manifest := .store draft.manifest, source := draft.source, output := .store output, createdAt := now }
  pure { run, output }

def api : Api := [
  publish .public        "/views/benchmarks"     VerifiedBenchmarks,
  publish .public        "/views/kernels"        KernelCatalog,
  publish .public        "/views/kernel/:kernel" KernelDetail (cache := .publicRevalidate 300),
  publish .public        "/views/seed/:slug"     PlaygroundSeed,
  publish .ownerOnly     "/views/run/:id"        SavedUserRun,
  post    .authenticated "/runs"                 SimulateKernel (uses := [SimEngine]),
  post    .authenticated "/tos"                  AcceptTos]

end TSimApp
