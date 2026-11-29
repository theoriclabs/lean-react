import LeanReact.Domain.App

namespace LeanReact.Domain
open LeanApi.Core Ontology

inductive CommandStatus (O E P : Type) where
  | idle
  | running (stage : Option P) (previous : Option O)
  | succeeded (output : O)
  | failed (err : Contract.CallError E) (previous : Option O)

structure CommandOptions where
  staleWhileRunning : Bool := true
  /-- Invalidate the endpoint's declared write entities on a successful run. -/
  invalidateWrites : Bool := false

structure CommandHandle (I O E P : Type) where
  status : CommandStatus O E P
  run : I → Action Unit
  /-- Abort the active run and restore the last successful output, if any. -/
  cancel : Action Unit
  /-- Abort the active run and discard its previous output. -/
  reset : Action Unit

/-- A stream uses the normal contract transport for input and terminal messages, plus a wire
callback for progress. LeanAPI v0.7 publishes the progress schema separately from `Endpoint`. -/
abbrev CommandStream :=
  ResourceRequest → (WireValue → Action Unit) → Contract.Transport Action

def Command.key (endpoint : Endpoint I E O) : Key :=
  let id := endpoint.operation.contract.identity
  Key.inSpace id.namespaceName (Key.inSpace id.name id.version).value

def Command.callChecked (endpoint : Endpoint I E O) (input : I)
    (transport : Option (Contract.Transport Action)) : Action (Contract.CallResult O E) :=
  if endpoint.kind != .command then
    pure (.error (.protocol ⟨"app.command_requires_command", none, ""⟩))
  else match transport with
    | none => pure (.error (.protocol ⟨"app.command_transport_unavailable", none, ""⟩))
    | some transport => Action.catchError (transport.interpreter.call endpoint.operation.contract input) fun error =>
      let message := match error with | .userError message => message | _ => ""
      pure (.error (.transport ⟨"command.exception", message⟩))

private def useInlineCommand (endpoint : Endpoint I E O) (progress : Option (Codec P))
    (opts : CommandOptions) : Hook (CommandHandle I O E P) := do
  let app ← useContext appContext "domain.command.app"
  let scope ← Internal.useRequestScope
  let status ← useState (.idle : CommandStatus O E P) "domain.command.status"
  let latest ← useCell (none : Option O) "domain.command.latest"
  let run : I → Action Unit := fun input => do
    let some active ← scope.start (Command.key endpoint) true | return
    if ← active.request.cancelled then return
    let previous ← if opts.staleWhileRunning then latest.read else pure none
    status.set (.running none previous)
    let transport := match progress with
      | none => (app.requestTransport.map (· active.request)).orElse (fun _ => app.transport)
      | some codec => app.streamTransport.map fun stream =>
        stream active.request fun wire => do
          if ← active.request.cancelled then return
          match codec.decode wire with
          | .ok stage => status.set (.running (some stage) previous)
          | .error errors =>
            status.set (.failed (.decode errors) previous)
            active.cancel
    let result ← Command.callChecked endpoint input transport
    unless ← active.finish do return
    match result with
    | .ok output =>
      latest.modifyGet fun _ => ((), some output)
      status.set (.succeeded output)
      let writes := operationWriteEntities endpoint.operation.metadata
      if opts.invalidateWrites && !writes.isEmpty then
        app.invalidateFor writes
    | .error err => status.set (.failed err previous)
  let cancel : Action Unit := do
    if ← scope.isMounted then
      status.set ((← latest.read).elim .idle CommandStatus.succeeded)
      scope.cancelAll
  let reset : Action Unit := do
    if ← scope.isMounted then
      latest.modifyGet fun _ => ((), none)
      status.set .idle
      scope.cancelAll
  pure ⟨status.value, run, cancel, reset⟩

/-- Run a typed command in place, retaining the component and its draft across requests. -/
def useCommand (endpoint : Endpoint I E O) (opts : CommandOptions := {}) :
    Hook (CommandHandle I O E Unit) :=
  useInlineCommand endpoint none opts

/-- The progress codec checks each progress frame before it can update the command status. -/
def useCommandWithProgress (endpoint : Endpoint I E O) (progress : Codec P)
    (opts : CommandOptions := {}) : Hook (CommandHandle I O E P) :=
  useInlineCommand endpoint (some progress) opts

end LeanReact.Domain
