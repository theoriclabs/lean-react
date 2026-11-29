import LeanReact.Domain.App
import LeanReact.Domain.Command
import LeanReact.Program.Cmd

/-! # Typed server calls from declarative components (P6)

```
inductive Msg where
  | going
  | answered (result : Contract.CallResult Unit RsvpError)

def update (client : Contract.Interpreter Action) : Msg → Model → Model × Cmd Msg
  | .going, m => (m, Cmd.callBound client (api.rsvp m.party) .answered)
  | .answered (.ok ()), m => …
  | .answered (.error (.domain .notFound)), m => …
  | .answered (.error (.domain .alreadyStarted)), m => …   -- every declared error, or it fails to compile
  | .answered (.error _), m => …                            -- transport, 401, decoding
```

A call is typed by the endpoint it targets: the message receives
`Contract.CallResult O E = Except (CallError E) O`, the endpoint's declared output and its closed
domain error, so `update` must handle every failure the server declares. Transport failures,
401/403 and malformed answers are the other `CallError` constructors. The client is the same
`Contract.Interpreter Action` an `App` is mounted with (the generated client over `fetch`). -/

namespace LeanReact.Program.Cmd
open LeanApi.Core LeanReact.Domain Ontology

/-- Call `endpoint` with `input`; the typed result arrives as a message. -/
def call (client : Contract.Interpreter Action) (endpoint : Endpoint I E O) (input : I)
    (toMsg : Contract.CallResult O E → Msg) : Cmd Msg :=
  .task ((client.call endpoint.operation.contract input).map (some ∘ toMsg))

/-- Call an endpoint whose inputs are its given path fields and the actor
(`api.rsvp party`, or an actor-only endpoint); the typed result arrives as a message. A path
field that does not decode is a `.decode` failure. -/
def callBound (client : Contract.Interpreter Action) (endpoint : Endpoint I E O)
    (toMsg : Contract.CallResult O E → Msg) : Cmd Msg :=
  match endpointInput endpoint.operation.contract.inputCodec (endpointBindings endpoint []) with
  | .ok input => call client endpoint input toMsg
  | .error errors => .task (pure (some (toMsg (.error (.decode errors)))))

/-- Send typed progress messages as the request runs and one typed terminal message. The
program host owns the request lifetime and aborts it when the program unmounts. -/
def callWithProgress (stream : CommandStream) (endpoint : Endpoint I E O) (input : I)
    (progress : Codec P) (onProgress : P → Msg) (onResult : Contract.CallResult O E → Msg) :
    Cmd Msg :=
  .stream (Command.key endpoint) fun active emit => do
    let transport := stream active.request fun wire => do
      if ← active.request.cancelled then return
      match progress.decode wire with
      | .ok stage => emit (onProgress stage)
      | .error errors =>
        emit (onResult (.error (.decode errors)))
        active.cancel
    let result ← Command.callChecked endpoint input (some transport)
    pure (some (onResult result))

end LeanReact.Program.Cmd
