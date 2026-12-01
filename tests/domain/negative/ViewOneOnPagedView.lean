/- `viewOne` takes a `.byId`/`.byKey` view (`Option R`), never a paged one (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def wrong : Page := page "/" do
  let bench ← useView api.VerifiedBenchmarks
  pure (viewOne bench "missing" fun _ => empty)
