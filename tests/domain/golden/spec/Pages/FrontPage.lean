import spec.Api
import LeanReact.Domain

namespace TSimApp.Pages
open LeanReact LeanReact.Domain LeanDb.Model TSimApp Benchmarks

private def micros : Option (ScaledInt 3) → Element
  | some ns => text (ns.raw.formatRatio 1000000 2 ++ " μs")
  | none => text "—"

private def percent : Option (ScaledInt 2) → Element
  | some pct => text (pct.format "%" (showPlus := true))
  | none => text "—"

private def benchColumns : List (Column VerifiedBenchmarks VerifiedBenchmarks.OrderField) := [
  { id := "kernel", header := "Kernel", cell := fun r =>
      DOM.a { href := s!"/playground/k/{r.slug}?hardware={wireTag r.hardware}" } #[text r.title] },
  { id := "type", header := "Type", cell := fun r => fragment #[render r.family, text s!" · {r.dtype}"] },
  { id := "actual", header := "Actual", sortKey := some .actualNs, align := .right, numeric := true,
    cell := (micros ·.actualNs) },
  { id := "simulated", header := "Simulated", sortKey := some .simulatedNs, align := .right,
    numeric := true, cell := (micros ·.simulatedNs) },
  { id := "error", header := "Error", sortKey := some .absErrorBps, align := .right, numeric := true,
    cell := (percent ·.errorPct) }]

private def bankColumns : List (Column KernelCatalog KernelCatalog.OrderField) := [
  { id := "kernel", header := "Kernel", sortKey := some .slug, cell := fun r =>
      DOM.a { href := s!"/playground/k/{r.slug}" } #[text r.title] },
  { id := "source", header := "Source", cell := fun r => fragment #[text r.upstreamRepo, render r.origin] },
  { id := "family", header := "Family", cell := fun r => fragment #[render r.family, text s!" · {r.dtype}"] }]

private def hero : Element :=
  DOM.section { className := some "hero" } #[
    DOM.h1 {} #[text "Virtual GPUs for Frontier Kernels"],
    DOM.a { href := "/playground", className := some "action-primary" } #[text "Try the simulator →"]]

/-- `/?hardware=B200&order=actualNs&dir=desc` and `?bank.family=gemm` are the views' own params. -/
def frontPage : Page := page "/" (prefetch := .allTabs) do
  let bench ← useView api.VerifiedBenchmarks
  let bank ← useView api.KernelCatalog (search := "bank")
  pure <| fragment #[hero,
    viewSection "Benchmarks" bench (controls := #[tabs bench "hardware" #[Hardware.H200, .B200, .B300]])
      fun rows => viewTable { rows, rowKey := (·.id.key), columns := benchColumns,
                              sorting := some (sortControl bench), empty := text "No verified benchmarks yet." },
    viewSection "Kernel bank" bank (controls := #[filterBar bank #[facet "family", facet "origin"]])
      fun rows => viewTable { rows, rowKey := (·.slug), columns := bankColumns,
                              sorting := some (sortControl bank), empty := text "No kernels match these filters." }]

end TSimApp.Pages
