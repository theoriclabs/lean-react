/- `tabs bench "hardware"` resolves the options' type to `Hardware`; another enum's values fail (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def benchTabs : Page := page "/" do
  let bench ← useView api.VerifiedBenchmarks
  pure (tabs bench "hardware" #[KernelDsl.triton, .ptx, .cuda])
