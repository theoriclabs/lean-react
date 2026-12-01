import LeanReact.Domain
import LeanApi.Native
import LeanApi.Http.DbContract

/-! # Hand-written page preloads (Internal)

**Internal: a dependency of the canonical path, not an authoring surface.** Pages of an `App`
get their data from SSR collect mode (`LeanReactServer.Collect`): a page declared with
`page path body (prefetch := …)` is rendered once to record what it reads, and the server answers
those reads through its own published routes. No page needs a table of preloads.

What remains here serves hosts that cannot run collect mode (a proved `DbPagesApp`, whose pages
read with `useLoad`) and keeps existing `preloads := [...]` tables compiling while they are
deleted: `PageRequest`, `PagePreloads`, `runPreloads`, `preloadQuery` and the backend handle
`PublicData`. A hand-written entry wins over a collected one for the same cache key. -/

namespace LeanReactServer
open Lean LeanApi LeanApi.Native LeanDb Ontology LeanReact.Domain

/-- Internal. What a hand-written preload sees: the URL inputs and the resolved principal. -/
structure PageRequest (Actor : Type) where
  location : String
  params : List (String × String)
  query : List (String × String)
  actor : Actor
  actorKey : Option String := none

def PageRequest.ofReq (req : Req) (actor : Actor) (actorKey : Option String := none) : PageRequest Actor :=
  ⟨req.target, req.params, req.query, actor, actorKey⟩

/-- Internal. Hand-written preloads per page template; superseded by SSR collect mode. -/
abbrev PagePreloads (Data : Type u) (Actor : Type) :=
  List (String × (Data → PageRequest Actor → IO (List QueryCacheEntry)))

/-- Internal. Run the hand-written preload of page template `path`, if any. -/
def runPreloads {Data : Type u} (preloads : PagePreloads Data Actor) (path : String) (source : Data)
    (page : PageRequest Actor) : IO (List QueryCacheEntry) :=
  match preloads.lookup path with
  | some preload => preload source page
  | none => pure []

/-- Internal. Run a typed read and seed the same operation and input the browser will use.
Failed reads are left for the normal client path, which owns domain and transport failure
handling. -/
def preloadQuery (page : PageRequest Actor) (endpoint : LeanApi.Core.Endpoint I E O) (input : I)
    (read : IO (Except DbFault (Contract.CallResult O E))) : IO (Option QueryCacheEntry) := do
  if query : endpoint.kind = .query then
    let .ok (.ok value) ← read | return none
    return some (QueryCacheEntry.preload page.actorKey (query ▸ endpoint.operation.contract) input
      (operationReadEntities endpoint.operation.metadata) value)
  else return none

/-- Internal. The backend a public runner opened, for hand-written preloads: proved `Read`
preloads use SQLite's `DbPreload`; PostgreSQL interprets a portable query on its own pool. -/
inductive PublicData (s : Type) [IsSchema s] where
  | sqlite (reader : DbPreload s)
  | postgres (pool : LeanDb.Postgres.Pool)

/-- Internal. Interpret a read-only model program on the same pool as the public API. -/
def PublicData.runQuery {s A} [IsSchema s] (data : PublicData s)
    (query : LeanDb.Model.Program (LeanDb.Native.storageResources s) .query Unit A) :
    IO (Except DbFault (Except LeanDb.Native.StorageFault A)) :=
  match data with
  | .sqlite reader => reader.run (LeanDb.Native.Program.toRead query)
  | .postgres pool => LeanDb.Postgres.runQueryOn pool query

end LeanReactServer
