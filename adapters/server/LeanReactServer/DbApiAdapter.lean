import LeanReactServer

/-! # Pages beside a proved `DbContractApp` (Internal)

**Internal: a dependency of the canonical path, not an authoring surface.** New apps declare
`app% Name where app := X` (`LeanReactServer`), whose pages get their data from SSR collect
mode. `DbPagesApp` keeps a proved SQLite `DbContractApp` (LeanAPI's `DbApi` bridge) serving
browser pages; its pages read with hand-written `preloads` (`LeanReactServer.Preloads`). -/

namespace LeanReactServer
open LeanApi LeanApi.Native LeanDb

/-- Internal. Mount browser pages beside a checked SQLite `DbContractApp`. LeanAPI owns the
    existing proved routes, negotiation, revision policy, and invalidation authorization. -/
structure DbPagesApp (s : Type) [IsSchema s] where
  native : DbContractApp s
  browser : Browser
  /-- Internal: hand-written preloads (this host has no SSR collect mode). -/
  preloads : PagePreloads (DbPreload s) Unit := []
  http : DbConns → HttpOptions := fun _ => {}
  migrations : List SchemaMigration := []

def DbPagesApp.emitClient {s} [IsSchema s] (app : DbPagesApp s) (out : System.FilePath) : IO Unit :=
  emitBrowser app.native.emitClient app.browser [] out

def DbPagesApp.service {s} [IsSchema s] (app : DbPagesApp s) (dc : DbConns) (bundle : System.FilePath)
    (fresh : IO Env := Env.fresh) (shell : Shell := {}) : Service :=
  let http := withRevisionCatchUp (app.http dc)
  let pages : List (DbPageRoute s) := app.browser.pages.map fun path =>
    { path, handler := fun reader req =>
        publicPage app.browser req shell http (runPreloads app.preloads path reader (PageRequest.ofReq req ())) }
  let assetRoutes : List (DbPageRoute s) := (assets bundle shell).map fun asset =>
    { path := asset.path, handler := fun _ => asset.handler }
  app.native.service dc (pages ++ assetRoutes) fresh http

def DbPagesApp.main {s} [IsSchema s] (app : DbPagesApp s) (args : List String)
    (config : AppConfig := {}) (shell : Shell := {}) : IO UInt32 :=
  runApp s app.migrations app.emitClient (fun config => do
    let bundle ← app.browser.locate
    let dc ← DbConns.open config.database (IsSchema.specs s) 2
    try
      LeanApi.serve (app.service dc bundle (clock config.clockFile) shell)
        { host := config.host, port := config.port }
    finally dc.close) args config

end LeanReactServer
