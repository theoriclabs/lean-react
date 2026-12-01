/- `useView` is a hook: calling it on one branch of an `if` changes the page's hook sequence
   between renders, so `#leanreact_check` (LeanJS hook placement) rejects the page body. Put the
   conditional read in a child component (LR-2).

   The check runs on the body (`Hook Element`) or a `Component`. `#leanreact_check` on the `Page`
   value, or on `App.component`, does not reach page bodies today (reported in THE-293), so a
   page's body is checked by name. -/
import spec.Api
import LeanReact.Domain
import LeanReact.Compiler
open LeanReact LeanReact.Domain TSimApp

def bankBody : Hook Element := do
  let (showBank, _) ← useSearchParam "bank" false
  if showBank then
    let bank ← useView api.KernelCatalog (search := "bank")
    pure (viewSection "Kernel bank" bank (controls := #[]) fun rows => text s!"{rows.size}")
  else pure empty

def bankPage : Page := page "/" bankBody

#leanreact_check bankBody
