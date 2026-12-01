/- `facet` filters an optional field (`Option F`, "All" or one value); the required `hardware`
   filter is a `tabs` control, never a facet (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def benchFilters : Page := page "/" do
  let bench ← useView api.VerifiedBenchmarks
  pure (filterBar bench #[facet "hardware"])
