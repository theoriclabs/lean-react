# Experimental components with LeanReact.Program

For new applications, use [hooks over LeanReact.Domain](CANONICAL_UI.md). The experimental `LeanReact.Program` library lets you describe a component as a pure state machine and prove properties about its transitions and view. Import it explicitly. The standard `LeanReact.Domain` import leaves out its component, host, testing and proof modules.

## A counter

<!-- lean-check: program-counter -->
```lean
import LeanReact.Program
open LeanReact.Program

inductive Msg where
  | add (amount : Nat)
  | reset

def counter : Component Nat Nat Msg where
  init start := (start, .none)
  update _ msg n := match msg with
    | .add amount => (n + amount, .none)
    | .reset => (0, .none)
  view _ n := div [] [
    p [role "status"] [text s!"Count: {n}"],
    button [onClick (.add 1)] [text "Add one"],
    button [onClick .reset, disabled (n == 0)] [text "Reset"]]

def screen : LeanReact.Element := counter.toElement 0
```

In `Component Props Model Msg`, `init` turns props into an initial model and command. Each event supplies a message to `update`, which returns the next model and command. The host renders `view props model`. The [worked examples](../examples/lean/Examples/Program.lean) include a keyed todo list and a subscription.

## Mounting and effects

- [The host](../engine/LeanReact/Program/Host.lean) keeps the latest model in a cell so two messages in one batch see each other's updates. It mirrors that model into React state and starts queued commands in order after commit. A slow command does not block the next one.
- `Component.toElement` mounts a program inside a hook component. Supply a `propsKey` and a `propsChanged` handler to turn changes of that key into messages. `Component.embed` mounts a child program and maps its messages into optional parent messages. Give siblings stable, unique keys.
- [Commands](../engine/LeanReact/Program/Cmd.lean) include `.none`, `.batch`, `.task` and `.stream`. Use `Cmd.perform` to turn an action's result or host exception into a message. The host retires streams on unmount.
- `Sub.source key start` starts a subscription and returns its cleanup action. The host retains sources with matching keys, so include the inputs used by the decoder in the key. Removing a key stops its source. Unmounting stops all sources.
- Import [LeanReact.Domain.Program](../engine/LeanReact/Domain/Program.lean) for `Cmd.call`, `Cmd.callBound` and `Cmd.callWithProgress`. A terminal message carries `Contract.CallResult O E`, including the endpoint's declared domain errors. The [RSVP fixture](../tests/domain/negative/ProgramRsvpMissingCase.lean) checks that a missing case fails to compile.

## Tests and proofs

[Program.Testing](../engine/LeanReact/Program/Testing.lean) provides `Component.simulate`, queries, event helpers and `Html.pretty` snapshots. [Program.Props](../engine/LeanReact/Program/Props.lean) connects transitions to LeanAPI's property kernel through `Component.toSys` and `Component.invariant_of`. See [the counter and todo proofs](../examples/lean/Examples/ProgramProofs.lean) and [their axiom checks](../tests/runtime/ProgramAxioms.lean).

Run `sh tests/runtime/check-lean.sh` for the native checks and `npm test` for generated host and effect tests.

## Compiler constraints

The [compiler fixtures](../tests/compiler/Components.lean) exercise nested HTML, handler captures, message mapping and command continuations. The [recursive indexed child fixture](../tests/compiler/ComponentsEmbedRejected.lean) shows why the host hides each child's types behind a mount function. Structural traversal uses the JavaScript stack. The [generator](../tests/compiler/GenerateComponents.lean) also checks the generated codec fallback for a derived `FromJson` decoder that reaches a native extern. Run `npm run test:compiler` to repeat these checks.
