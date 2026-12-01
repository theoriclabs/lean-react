/- A misspelled `facet` name fails to synthesize `EditableField` (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def bankFilters : Page := page "/" do
  let bank ← useView api.KernelCatalog (search := "bank")
  pure (filterBar bank #[facet "family", facet "orign"])
