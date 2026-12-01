/- `sortControl` needs a paged view's `PagedParams`; a `.byId`/`.byKey` view has no order to sort by (LR-2). -/
import spec.Api
import LeanReact.Domain
open LeanReact LeanReact.Domain TSimApp

def seedSorting (seed : ViewHandle PlaygroundSeed.Key (Option PlaygroundSeed) Empty) := sortControl seed
