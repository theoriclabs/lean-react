/- A misspelled `tabs` field name fails to synthesize `EditableField` (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def benchTabs : Page := page "/" do
  let bench ← useView api.VerifiedBenchmarks
  pure (tabs bench "hardwre" #[Hardware.H200, .B200, .B300])
