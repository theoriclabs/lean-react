import LeanReact.Domain
import LeanReact.Compiler
import LeanReact.Reference

namespace WorkbenchCommand
open LeanReact LeanReact.Domain LeanApi.Core Ontology

def identity : Contract.OperationId := ⟨"workbench.test", "simulate", "1"⟩

inductive RunError where
  | blocked

instance : Wire RunError where
  codec := {
    schema := .variant [("blocked", .unit)]
    encode := fun _ => .str "blocked"
    decode := fun
      | .str "blocked" => .ok .blocked
      | wire => do
        JsonWire.object ["tag", "value"] wire
        JsonWire.checkTag "blocked" wire
        Codec.field "value" Codec.unit wire
        pure .blocked }

def endpoint : Endpoint Nat RunError Nat :=
  { kind := .command
    Actor := fun _ => Unit
    operation := {
      contract := Contract.Operation.ofValidated .command identity (by decide)
      Requirements := fun _ => PUnit
      portable := ⟨⟩
      bodyWithResources := fun {_} _ {_} _ value => pure value
      metadata := {
        identity, kind := .command, failures := [], source := "WorkbenchCommand"
        nodes := [{ kind := "write", effect := .command, detail := "Runs" }] }
    }
    method := .post
    path := "/simulate"
    pathParams := [] }

private def progress : Codec Nat :=
  Codec.validated Codec.nat (Validator.check "stage.zero" (· > 0))

private def resultText : Contract.CallError RunError → String
  | .domain .blocked => "domain blocked"
  | .decode errors => "decode " ++ errors.first.code
  | .transport error => "transport " ++ error.code
  | .protocol error => "protocol " ++ error.code
  | .unauthenticated => "unauthenticated"
  | .forbidden => "forbidden"
  | .incompatible _ => "incompatible"
  | .cancelled => "cancelled"

private def controls (handle : CommandHandle Nat Nat RunError P) (showStage : P → String) : Element :=
  let previous := fun (value : Option Nat) => value.elim "-" toString
  let status := match handle.status with
    | .idle => "idle"
    | .running stage old => s!"running {stage.elim "-" showStage} ({previous old})"
    | .succeeded output => s!"succeeded {output}"
    | .failed error old => s!"failed {resultText error} ({previous old})"
  let button := fun label work => DOM.button { onPress := some work } #[text label]
  DOM.div {} #[
    DOM.p { role := some "status" } #[text status],
    button "Run A" (handle.run 9007199254740993),
    button "Run B" (handle.run 2),
    button "Cancel" handle.cancel,
    button "Reset" handle.reset]

private def plain : Component Bool := component fun stale => do
  let handle ← useCommand endpoint { staleWhileRunning := stale, invalidateWrites := true }
  pure (controls handle (fun _ => "-"))

private def streaming : Component Bool := component fun stale => do
  let handle ← useCommandWithProgress endpoint progress { staleWhileRunning := stale, invalidateWrites := true }
  pure (controls handle toString)

def mount (client : ResourceRequest → Contract.Interpreter Action)
    (stream : ResourceRequest → (WireValue → Action Unit) → Contract.Interpreter Action)
    (invalidate : List String → Action Unit) (withProgress stale : Bool) : Element :=
  provide appContext {
    requestTransport := some (fun request => wireTransport (client request))
    streamTransport := some (fun request onProgress => wireTransport (stream request onProgress))
    invalidateEntities := invalidate }
    (if withProgress then element streaming stale else element plain stale)

def programView (stream : CommandStream) (observe : String → Action Unit) : Element :=
  let run := Program.Cmd.callWithProgress stream endpoint 5 progress
    (fun stage => s!"progress {stage}") fun
      | .ok output => s!"succeeded {output}"
      | .error error => resultText error
  let c : Program.Component Unit String String := {
    init := fun _ => ("waiting", run.map ("program " ++ ·))
    update := fun _ message _ => (message, .none)
    view := fun _ message => Program.Html.text message }
  c.toElement () observe

def programWithClient (stream : ResourceRequest → (WireValue → Action Unit) → Contract.Interpreter Action)
    (observe : String → Action Unit) : Element :=
  programView (fun request progress => wireTransport (stream request progress)) observe

#leanreact_check mount
#leanreact_check programWithClient

run_meta do
  let prepared ← Reference.runHook Internal.useRequestScope
  let start := prepared.value.start (.string "simulate") true
  unless (← start.runIO).isNone do throwError "request started before commit"
  let close ← prepared.commit
  let cleanups ← IO.mkRef (0 : Nat)
  let cleanup : Action Unit := ⟨cleanups.modify (· + 1)⟩
  let some first ← start.runIO | throwError "first request did not start"
  (first.request.onCleanup cleanup).runIO
  let some second ← start.runIO | throwError "second request did not start"
  unless (← first.request.cancelled.runIO) && !(← first.finish.runIO) do
    throwError "superseded request can still settle"
  unless second.request.token.generation > first.request.token.generation do
    throwError "request generation did not advance"
  unless (← cleanups.get) == 1 do throwError "replacement failed to release cleanup"
  (first.request.onCleanup cleanup).runIO
  (second.request.onCleanup cleanup).runIO
  close.runIO
  unless (← second.request.cancelled.runIO) && (← cleanups.get) == 3 do
    throwError "late and unmount cleanup must each run once"

end WorkbenchCommand
