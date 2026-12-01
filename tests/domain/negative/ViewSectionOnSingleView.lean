/- `viewSection` takes a paged view (`PageResult R`), never a `.byId`/`.byKey` one (`Option R`) (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def wrong (slug : String) : Page := page "/" do
  let seed ← useView (api.PlaygroundSeed slug)
  pure (viewSection "Seed" seed (controls := #[]) fun rows => text s!"{rows.size}")
