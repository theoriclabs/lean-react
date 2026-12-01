import LeanReact.Domain.Declarative
import LeanReact.Reference

/-! # SSR collect mode (native; the server side of LR-2/LR-3)

A page says what it reads by rendering it: `useView` records `(operation, input)` and, under
`page … (prefetch := .allTabs)`, `tabs` records every option's input with the cursor reset.
A server renders the page once with `AppProps.collect` set (`pass`), commits that render's
effects (loads never fetch in collect mode, so committing starts no request), runs the new reads
through the same publications, and repeats with them preloaded so reads that depend on loaded
data are found too (`preload`, at most 3 passes). The final HTML render then uses the preloaded
cache, so no page needs a hand-written preload.

Two views claiming one URL key (`searchOverlaps`) fail the pass: the same check the browser shows
as an alert. Nothing here is compiled for the browser. -/

namespace LeanReact.Domain.Collect
open LeanReact

/-- What one collect render found. -/
structure Pass where
  /-- Distinct reads, in first-recorded order. -/
  reads : Array CollectedRead
  /-- Each view's operation and the URL keys it claims. -/
  claims : Array (Contract.OperationId × List String)
  /-- Keys claimed by more than one view. -/
  overlaps : List String

/-- Render `view sink` at `location`, commit its effects so `useView`/`tabs` record what they read,
then release them. -/
def pass (view : CollectSink → Element) (location : String := "/") : IO Pass := do
  let reads ← IO.mkRef (#[] : Array CollectedRead)
  let claims ← IO.mkRef (#[] : Array (Contract.OperationId × List String))
  let sink : CollectSink := {
    read := fun read => ⟨reads.modify fun all => if all.contains read then all else all.push read⟩
    claim := fun operation keys => ⟨claims.modify (·.push (operation, keys))⟩ }
  let prepared ← Reference.render (view sink) (some (← History.create location))
  let release ← prepared.commit
  release.runIO
  let claimed ← claims.get
  pure { reads := ← reads.get, claims := claimed, overlaps := searchOverlaps (claimed.toList.map (·.2)) }

/-- Collect passes until no new read appears (at most `passes`, 3 by default). Each new read is
answered by `run` (`none` leaves it to the browser, e.g. a failed read) and preloaded into the
next pass through `view entries sink`. Returns every preloaded entry, or the overlapping keys. -/
def preload (view : List QueryCacheEntry → CollectSink → Element)
    (run : CollectedRead → IO (Option QueryCacheEntry)) (location : String := "/") (passes : Nat := 3) :
    IO (Except (List String) (List QueryCacheEntry)) := do
  let mut entries : List QueryCacheEntry := []
  let mut seen : Array CollectedRead := #[]
  for _ in [0:passes] do
    let found ← pass (view entries) location
    unless found.overlaps.isEmpty do return .error found.overlaps
    let fresh := found.reads.filter (!seen.contains ·)
    if fresh.isEmpty then break
    seen := seen ++ fresh
    for read in fresh do
      if let some entry ← run read then entries := entries ++ [entry]
  return .ok entries

end LeanReact.Domain.Collect
