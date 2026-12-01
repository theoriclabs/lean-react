/- `useCommand`'s `.failed (.domain e)` names every closed `SimError` variant. Leaving one out (here
   `engineUnavailable`) fails Lean's exhaustiveness check, just as a variant added to the spec later
   would (§3.6 `simErrorText`). Unlike `form`/`call`/`load`, `useCommand` has no syntactic
   anti-wildcard check: a `| _ =>` over `e` would compile, so a status match keeps one explicit
   branch per variant. -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def Status : Component RunDraft := component fun draft => do
  let sim ← useCommand api.SimulateKernel
  pure <| match sim.status with
    | .idle => DOM.button { onPress := some (sim.run { draft }) } #[text "Simulate"]
    | .running _ _ => DOM.button { onPress := some sim.cancel } #[text "Cancel"]
    | .succeeded _ => text "Saved"
    | .failed (.domain e) _ => text <| match e with
      | .sourceSize => "Enter a kernel of at most 64 KiB."
      | .manifestTooLarge => "The launch manifest exceeds 24 KiB."
      | .secretInInput => "Remove API keys from the manifest and source."
      | .uncalibrated hw => s!"{wireTag hw} calibration is pending."
      | .invalidManifest detail => s!"Check the launch manifest: {detail}"
      | .compileFailed detail _ => s!"Compile error: {detail}"
      | .refused code => s!"The simulator declined this kernel ({code})."
      | .forbidden => "Your account is not enabled for the Playground yet."
      | .tosRequired => "Accept the Preview Terms of Service to run simulations."
      | .rateLimited => "TSim is busy. Try again shortly."
      | .timedOut => "The simulation exceeded its time limit."
      | .cancelled => "Simulation cancelled."
    | .failed .unauthenticated _ => signInLink "Sign in to simulate"
    | .failed _ _ => text "TSim could not be reached. Try again."
