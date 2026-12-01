import LeanReact.Domain
import LeanReact.Compiler
import LeanReact.Reference
import LeanContract.Browser
import LeanApi.Http.DbContract

/-! # Full-stack serving: an `App`'s api and its pages

```lean
import Shop.Views          -- `def app : App where api := api; pages := [...]`
import LeanReactServer

app% shop where
  app := app
  migrations := [addShelf := Book.addField shelf (fill := .general)]

def main (args : List String) : IO UInt32 := shop.main args
```

`app% Name where app := X` serves a LeanReact `App` natively, on LeanAPI's native app:

* `X.api` is served as the HTTP routes by LeanAPI's `declareApiApp`, under the name
  `Name.api` (its schema is `Name.api.Database`). Accounts come from the domain: the one
  entity declared with `credential C.profile C.hash` next to the api; with none, the app has
  no accounts (and its operations take no actor).
* `X.pages` are served as HTML routes with optional typed preloads and a reference render.
  The browser mounts `App.component X` with the same initial cache,
  which routes every page itself. A page that shares a GET endpoint's path is negotiated by
  LeanAPI (`Accept: text/html` gets the page).
* At elaboration, `app%` writes the LeanJS module of the browser side,
  `.lake/leanreact-browser/<Name>/domain.mjs`, relative to the build workspace.
* `Name.main` runs LeanAPI's `runApp`: under `LEANAPP_EMIT_CLIENT` it writes the generated
  client and `pages.json` next to it; otherwise it gates the database and serves.

The browser bundle (`app.mjs`) is built from those files, the entry `adapters/server/browser/App.mjs`
and the LeanReact/LeanContract runtime by a Lake target in the app's own lakefile; `lake exe Name` needs that target, so it builds the bundle as a
dependency. At run time the server looks for the bundle in `LEANREACT_BROWSER_DIR`, else in
`<workspace>/.lake/leanreact-browser/<Name>` (the workspace is found from the executable's own
path, `.lake/build/bin/<exe>`), else relative to the working directory. Applications import this adapter to serve browser pages through LeanAPI. -/

namespace LeanReactServer
open Lean LeanApi LeanApi.Native LeanDb Ontology LeanReact.Domain

/-- What the browser host passes to the mounted `App` (compiled with LeanJS). Commands reload
the page's data through the `App` itself, so `refresh` is a no-op here. -/
def shellProps (generation : Nat) (currentGeneration : LeanReact.Action Nat)
    (framework : Contract.CallError Empty → LeanReact.Action Unit) (navigate : String → LeanReact.Action Unit)
    (authenticationChanged : LeanReact.Action Unit) (replace : String → LeanReact.Action Unit := navigate)
    (onReadEntities : List String → LeanReact.Action Unit := fun _ => pure ()) : ShellProps :=
  { generation, currentGeneration, framework, navigate, refresh := pure (), authenticationChanged, replace, onReadEntities }

def appProps (shell : ShellProps) (location : String) (actor : Option String)
    (preloaded : List QueryCacheEntry := []) : AppProps := { shell, location, actor, preloaded }

def queryCacheEntry (key authority : String) (entities : List String) (value : WireValue) : QueryCacheEntry :=
  ⟨key, authority, entities, value⟩

/-- The browser side of a full-stack app. -/
structure Browser where
  /-- The `domain.mjs` export mounting the app: `client → requestClient → streamClient → Component AppProps`. -/
  component : String
  /-- The bundle's directory, relative to the build workspace. -/
  directory : System.FilePath
  /-- The HTML title: the root module of the `App`'s declaration (`Shop.Views` gives `Shop`). -/
  title : String
  /-- The `App`'s page templates (`/books/:book`), served as HTML routes. -/
  pages : List String
  /-- The native view of the same app, used only when the shell opts into reference rendering. -/
  view : Option (AppProps → LeanReact.Element) := none

private def identityJson (identity : Contract.OperationId) : Lean.Json :=
  .mkObj [("namespace", .str identity.namespaceName), ("name", .str identity.name), ("version", .str identity.version)]

/-- `pages.json`, read by the browser entry: what to mount and which calls sign in. -/
def Browser.assembly (browser : Browser) (authentication : List Contract.OperationId) : Lean.Json :=
  .mkObj [
    ("app", .mkObj [("component", .str browser.component),
      ("shell", .str (``shellProps).toString), ("props", .str (``appProps).toString),
      ("cacheEntry", .str (``queryCacheEntry).toString), ("invalidate", .str (``invalidateReadEntities).toString)]),
    ("authentication", .arr (authentication.map identityJson).toArray),
    ("pages", .arr (browser.pages.map Lean.Json.str).toArray)]

/-- Where the compiled bundle is: see the module documentation. -/
def Browser.locate (browser : Browser) : IO System.FilePath := do
  if let some dir ← IO.getEnv "LEANREACT_BROWSER_DIR" then return dir
  let exe ← IO.appPath
  let workspace := exe.parent >>= (·.parent) >>= (·.parent) >>= (·.parent)
  let candidates := (workspace.map (· / browser.directory)).toList ++ [browser.directory]
  for candidate in candidates do
    if ← (candidate / "app.mjs").pathExists then return candidate
  throw (IO.userError s!"compiled browser bundle missing (looked for app.mjs in {candidates}); \
    build the app's browser target or set LEANREACT_BROWSER_DIR")

/-- Application-owned HTML shell settings. Raw CSS and head HTML are trusted, not escaped. -/
structure Shell where
  title : Option String := none
  style : Option String := none
  /-- URLs under /assets, relative to the browser bundle directory. -/
  stylesheets : List String := []
  /-- Label and path pairs; none retains the static page paths, some [] omits the nav. -/
  navigation : Option (List (String × String)) := none
  head : String := ""
  /-- Enable for views whose initial browser markup agrees with their reference render. -/
  renderHtml : Bool := false
  /-- Applied to explicitly public pages only. Account pages always use the private policy. -/
  pageCache : LeanApi.Core.CachePolicy := .privateNoStore
  assetCache : LeanApi.Core.CachePolicy := .privateNoStore

/-- The HTML shell every page shares: title, the static page paths as navigation, the
bootstrap data and the compiled browser entry. -/
def html (title : String) (navigation : List String) (bootstrap : Lean.Json) (shell : Shell := {})
    (markup : Option String := none) : Res :=
  let escape := LeanReact.Reference.escapeHtml
  let escaped := bootstrap.compress.replace "<" "\\u003c" |>.replace ">" "\\u003e" |>.replace "&" "\\u0026"
  let links := String.join ((shell.navigation.getD (navigation.map fun path => (path, path))).map
    fun (label, path) => "<a href=\"" ++ escape path ++ "\">" ++ escape label ++ "</a>")
  let nav := if shell.navigation == some [] then "" else "<nav>" ++ links ++ "</nav>"
  let stylesheets := String.join (shell.stylesheets.map fun path =>
    "<link rel=\"stylesheet\" href=\"" ++ escape path ++ "\">")
  let root := "<main id=\"root\"" ++ (if markup.isSome then " data-leanapp-rendered" else "") ++
    ">" ++ markup.getD "" ++ "</main>"
  (Res.html ("<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>" ++ escape (shell.title.getD title) ++ "</title><style>" ++ shell.style.getD "body{font:16px system-ui;max-width:42rem;margin:3rem auto;padding:1rem}label{display:block;margin:1rem 0}input,select,textarea,button{font:inherit;padding:.5rem}button{margin:.5rem}nav{display:flex;gap:1rem}[role=alert]{color:#a21}" ++ "</style>" ++ stylesheets ++ shell.head ++ "</head><body>" ++ nav ++ root ++ "<script type=\"application/json\" id=\"leanapp-bootstrap\">" ++ escaped ++ "</script><script type=\"module\" src=\"/assets/app.mjs\"></script></body></html>")).setHeader "cache-control" "private, no-store"

private def cacheResponse (policy : LeanApi.Core.CachePolicy) (req : Req) (res : Res) : Res :=
  let privateResponse := res.setHeader "cache-control" "private, no-store"
  if res.status != 200 || res.stream.isSome || (res.header? "set-cookie").isSome then privateResponse
  else match policy with
  | .privateNoStore => privateResponse
  | .publicRevalidate maxAge stale =>
    res.setHeader "cache-control" s!"public, max-age={maxAge}, stale-while-revalidate={stale}"
  | .publicETag maxAge =>
    let tag := "\"" ++ LeanCrypto.Hex.encode (LeanCrypto.sha256 res.body) ++ "\""
    let validators := req.headerAll "if-none-match"
    let notModified := validators.map (·.trimAscii.toString) == ["*"] ||
      validators.any (fun field => (parseETags field).contains tag)
    let response := if notModified then Res.empty 304 else res
    (response.setHeader "etag" tag).setHeader "cache-control" s!"public, max-age={maxAge}"

/-- The compiled bundle, as a GET route. -/
def asset (bundle : System.FilePath) (policy : LeanApi.Core.CachePolicy := .privateNoStore) : LeanApi.Native.PageRoute :=
  { path := "/assets/app.mjs", handler := fun req => do
      return cacheResponse policy req (Res.bytes (← IO.FS.readBinFile (bundle / "app.mjs")) "text/javascript; charset=utf-8") }

/-- Explicit stylesheet routes only; never expose arbitrary files outside the bundle. -/
def stylesheetAssets (bundle : System.FilePath) (shell : Shell) : List LeanApi.Native.PageRoute :=
  shell.stylesheets.map fun path =>
    { path, handler := fun req => do
        let relative := path.drop 8 |>.toString
        unless path.startsWith "/assets/" && relative.endsWith ".css" &&
            (relative.splitOn "/").all (fun part => part != ".." && part != "." && !part.isEmpty) &&
            !relative.contains '\\' do
          return cacheResponse .privateNoStore req (Res.text "not found" 404)
        return cacheResponse shell.assetCache req (Res.bytes (← IO.FS.readBinFile (bundle / relative)) "text/css; charset=utf-8") }

private def navigation (browser : Browser) : List String :=
  browser.pages.filter fun path => !path.contains ':'

/-- Page preloads see URL inputs and a resolved principal, with the pool supplied by the host. -/
structure PageRequest (Actor : Type) where
  location : String
  params : List (String × String)
  query : List (String × String)
  actor : Actor
  actorKey : Option String := none

def PageRequest.ofReq (req : Req) (actor : Actor) (actorKey : Option String := none) : PageRequest Actor :=
  ⟨req.target, req.params, req.query, actor, actorKey⟩

abbrev PagePreloads (Data : Type u) (Actor : Type) :=
  List (String × (Data → PageRequest Actor → IO (List QueryCacheEntry)))

def runPreloads {Data : Type u} (preloads : PagePreloads Data Actor) (path : String) (source : Data)
    (page : PageRequest Actor) : IO (List QueryCacheEntry) :=
  match preloads.lookup path with
  | some preload => preload source page
  | none => pure []

/-- Run a typed read and seed the same operation and input the browser will use. Failed reads
    are left for the normal client path, which owns domain and transport failure handling. -/
def preloadQuery (page : PageRequest Actor) (endpoint : LeanApi.Core.Endpoint I E O) (input : I)
    (read : IO (Except DbFault (Contract.CallResult O E))) : IO (Option QueryCacheEntry) := do
  if query : endpoint.kind = .query then
    let .ok (.ok value) ← read | return none
    return some (QueryCacheEntry.preload page.actorKey (query ▸ endpoint.operation.contract) input
      (operationReadEntities endpoint.operation.metadata) value)
  else return none

private def cacheEntryJson (entry : QueryCacheEntry) : Json :=
  .mkObj [("key", .str entry.key), ("authority", .str entry.authority), ("entities", toJson entry.entities),
    ("value", entry.value)]

private def publicEventEntities (http : HttpOptions) : List String :=
  (http.invalidations.toList.flatMap (·.publicEntities)).eraseDups

private def readRevisions (source : Option Http.RevisionSource) (entities : List String) :
    IO (Option (List (String × Nat))) := do
  if entities.isEmpty then return none
  let some source := source | return none
  try
    let some revisions ← source.read entities | return none
    if revisions.length == entities.length && entities.all (fun name => (revisions.lookup name).isSome) then
      return some revisions
    return none
  catch _ => return none

/-- After subscribing, send current public revisions through the same stream as subsequent
    commits. Sampling after subscription closes the gap between the preload and the stream. -/
def withRevisionCatchUp (http : HttpOptions) : HttpOptions :=
  { http with invalidations := http.invalidations.map fun events =>
    { events with feed.subscribe := fun req entities => do
        let live ← events.feed.subscribe req entities
        let revisions ← readRevisions http.revisions (entities.filter events.publicEntities.contains)
        let pending ← IO.mkRef (revisions.getD [])
        pure { close := live.close, recv := do
          let next ← pending.modifyGet fun
            | [] => (none, [])
            | (entity, revision) :: rest => (some ({ entity, revision } : Http.EntityRevision), rest)
          match next with
          | some event => pure (some event)
          | none => live.recv } } }

private def pageResponse (browser : Browser) (req : Req) (shell : Shell) (actor : Json)
    (actorKey : Option String) (csrfCookie : String) (http : HttpOptions)
    (preload : IO (List QueryCacheEntry)) (cachePolicy : LeanApi.Core.CachePolicy) : IO Res := do
  let eventEntities := publicEventEntities http
  let revisions ← readRevisions http.revisions eventEntities
  let preloaded := (← preload).filter (fun entry => entry.authority == queryAuthorityKey actorKey 0)
  let bootstrap := Json.mkObj ([("actor", actor), ("csrfCookie", .str csrfCookie),
    ("preloaded", .arr (preloaded.map cacheEntryJson).toArray)] ++
    (if eventEntities.isEmpty then [] else [("eventsPath", .str "/_lean/events"), ("eventsEntities", toJson eventEntities)]) ++
    (revisions.map (fun values => ("revisions", toJson values))).toList)
  let markup ← if shell.renderHtml then browser.view.mapM fun view => do
      let props := appProps (shellProps 0 (pure 0) (fun _ => pure ()) (fun _ => pure ()) (pure ()))
        req.target actorKey preloaded
      let tree ← LeanReact.Reference.render (view props)
        (some (← LeanReact.History.create req.target))
      pure (LeanReact.Reference.RenderedTree.toHtml tree.value)
    else pure none
  return cacheResponse cachePolicy req (html browser.title (navigation browser) bootstrap shell markup)

def publicPage (browser : Browser) (req : Req) (shell : Shell) (http : HttpOptions := {})
    (preload : IO (List QueryCacheEntry) := pure []) : IO Res :=
  pageResponse browser req shell .null none "" http preload shell.pageCache

def assets (bundle : System.FilePath) (shell : Shell) : List LeanApi.Native.PageRoute :=
  [asset bundle shell.assetCache] ++ stylesheetAssets bundle shell

/-- The page routes of an app with accounts: each page resolves the signed-in profile (the
same session check as the api) and hydrates it, with the CSRF cookie's name. -/
def accountPages {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile] (browser : Browser)
    (bundle : System.FilePath) (context : LeanApi.Native.Context s Profile) (shell : Shell := {})
    (preloads : PagePreloads (DbPreload s) (Option (Ontology.Ref Profile)) := []) (http : HttpOptions := {}) :
    List LeanApi.Native.PageRoute :=
  let codecs := match Contract.Http.codecs with | .ok codecs => some codecs | .error _ => none
  let failed := fun (code : String) (status : Nat) => match codecs with
    | some codecs => frameworkReply codecs (fault (Error := Empty) code status)
    | none => Res.text "internal" 500
  let page : String → Req → IO Res := fun path req => do
    let some dc := context.dc | return failed "storage.unavailable" 500
    match ← dc.read (Read.runPrepared (do context.fresh) (fun env =>
        Auth.resolve (Scope := Unit) context.cookies env req context.store.live)) with
    | .error .busy => return failed "storage.busy" 503
    | .error .stopped | .ok (.error _) => return failed "storage.unavailable" 500
    | .ok (.ok (.error fault)) => return databaseReply fault
    | .ok (.ok (.ok (.error error))) => return match codecs with
      | some codecs => frameworkReply codecs error
      | none => Res.text "internal" 500
    | .ok (.ok (.ok (.ok actor))) =>
      let actor := actor.map (·.id)
      let actorKey := actor.map (·.key)
      pageResponse browser req shell (actor.map (Wire.codec.encode) |>.getD .null) actorKey context.cookies.csrfName
        http (runPreloads preloads path dc.preload (PageRequest.ofReq req actor actorKey)) .privateNoStore
  (browser.pages.map fun path => ({ path, handler := page path } : LeanApi.Native.PageRoute)) ++ assets bundle shell

/-- The page routes of an app with no accounts. -/
def publicPages (browser : Browser) (bundle : System.FilePath) (shell : Shell := {}) (http : HttpOptions := {})
    (preload : String → PageRequest Unit → IO (List QueryCacheEntry) := fun _ _ => pure []) :
    List LeanApi.Native.PageRoute :=
  (browser.pages.map fun path =>
    { path, handler := fun req => publicPage browser req shell http (preload path (PageRequest.ofReq req ())) }) ++
    assets bundle shell

/-- The public runner exposes the backend it actually opened. Proved `Read` preloads can
    use SQLite's `DbPreload`; PostgreSQL uses a portable query interpreted on its own pool. -/
inductive PublicData (s : Type) [IsSchema s] where
  | sqlite (reader : DbPreload s)
  | postgres (pool : LeanDb.Postgres.Pool)

/-- Interpret a read-only model program on the same pool as the public API. -/
def PublicData.runQuery {s A} [IsSchema s] (data : PublicData s)
    (query : LeanDb.Model.Program (LeanDb.Native.storageResources s) .query Unit A) :
    IO (Except DbFault (Except LeanDb.Native.StorageFault A)) :=
  match data with
  | .sqlite reader => reader.run (LeanDb.Native.Program.toRead query)
  | .postgres pool => LeanDb.Postgres.runQueryOn pool query

/-- A full-stack app with accounts: LeanAPI's native app and the browser side. -/
structure AccountsApp (s Profile : Type) [IsSchema s] [LeanDb.Model.Entity Profile] : Type 1 where
  native : NativeApp s Profile
  browser : Browser
  preloads : PagePreloads (DbPreload s) (Option (Ontology.Ref Profile)) := []

/-- A full-stack app with no accounts. -/
structure PublicPagesApp (s : Type) [IsSchema s] : Type 1 where
  native : PublicApp s
  browser : Browser
  preloads : PagePreloads (PublicData s) Unit := []

/-- The emit step: the generated client (LeanAPI) and `pages.json`. -/
def emitBrowser (client : System.FilePath → IO Unit) (browser : Browser)
    (authentication : List Contract.OperationId) (out : System.FilePath) : IO Unit := do
  client out
  IO.FS.writeFile (out / "pages.json") (browser.assembly authentication).compress

def AccountsApp.withService {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (app : AccountsApp s Profile) (bundle : System.FilePath) (config : AppConfig)
    (k : Service → IO A) (shell : Shell := {}) : IO A :=
  let native := { app.native with
    http := fun context => withRevisionCatchUp (app.native.http context)
    pages := fun context => app.native.pages context ++
      accountPages app.browser bundle context shell app.preloads (app.native.http context) }
  native.withService config fun _ service => k service

def PublicPagesApp.withService {s} [IsSchema s] (app : PublicPagesApp s) (bundle : System.FilePath)
    (config : AppConfig) (k : Service → IO A) (shell : Shell := {}) : IO A := do
  let .ok codecs := Contract.Http.codecs | throw (IO.userError "contract codec assembly failed")
  let .ok publication := app.native.build codecs | throw (IO.userError "app publication assembly failed")
  let fresh := clock config.clockFile
  let serve := fun (data : PublicData s) (http : HttpOptions) (api : List Route) => do
    let pages := publicPages app.browser bundle shell http (fun path page => runPreloads app.preloads path data page)
    k (routerService (withPages api (app.native.pages ++ pages)) publication.bodyFormat codecs)
  if let some url := config.postgresUrl then
    let .ok pool ← LeanDb.Postgres.Pool.newFromUrl url | throw (IO.userError "could not open the PostgreSQL pool")
    try
      unless publication.publications.all (·.postgres.isSome) do
        throw (IO.userError "an app route has no PostgreSQL interpreter")
      match ← pool.withConn (LeanDb.Postgres.Gate.apply (LeanDb.Gate.Target.ofSchema s) app.native.migrations) with
      | .error err => throw (IO.userError err.message)
      | .ok outcome => if outcome matches .applied .. then IO.println outcome.render
      let revisions := postgresRevisions pool (← Tokens.generate)
      let servePostgres := fun (invalidations : Option Http.InvalidationEvents) => do
        let http := withRevisionCatchUp { revisions := some revisions, invalidations }
        let .ok api := publication.routesPostgres pool fresh http
          | throw (IO.userError "an app route has no PostgreSQL interpreter")
        serve (.postgres pool) http api
      if app.native.postgresPublicEntities.isEmpty then return ← servePostgres none
      let .ok feed ← pool.openInvalidationFeed | throw (IO.userError "could not open the PostgreSQL invalidation feed")
      try servePostgres (some (postgresInvalidations feed app.native.postgresPublicEntities))
      finally feed.close
    finally pool.close
  else
    let dc ← DbConns.open config.database (IsSchema.specs s) 2
    try
      let http := withRevisionCatchUp (app.native.http dc)
      serve (.sqlite dc.preload) http (publication.routes dc fresh executePrepared http)
    finally dc.close

/-- The executable: `LEANAPP_EMIT_CLIENT` emits the browser's client files; `migrate --check` /
`migrate`; otherwise the startup gate, then the api and the pages. -/
def AccountsApp.main {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (app : AccountsApp s Profile) (args : List String) (config : AppConfig := {}) (shell : Shell := {}) : IO UInt32 :=
  runApp s app.native.migrations (emitBrowser app.native.emitClient app.browser app.native.authOperations)
    (fun config => do
      let bundle ← app.browser.locate
      app.withService bundle config (fun service => LeanApi.serve service { host := config.host, port := config.port }) shell)
    args config

/-- Emit from the checked publication so the browser receives the progress codecs
    negotiated by the served routes. -/
def PublicPagesApp.emitClient {s} [IsSchema s] (app : PublicPagesApp s) (out : System.FilePath) : IO Unit := do
  let .ok codecs := Contract.Http.codecs
    | throw (IO.userError "contract codec assembly failed")
  let .ok publication := app.native.build codecs
    | throw (IO.userError "app publication assembly failed")
  let routes : List Contract.Generate.ClientRoute := publication.publications.map fun p => {
    identity := p.publicInfo.operation.identity
    method := p.route.methodName
    path := p.route.path
    params := p.route.params
    queryParams := p.route.queryParams
    body := match p.route.format with | .plain => "plain" | .envelope => "envelope" }
  let progress := publication.publications.filterMap fun p =>
    p.progressSchema.map (p.publicInfo.operation.identity, ·)
  let client := fun directory => Contract.Generate.emitClient publication.manifest codecs
    (publication.publications.map (·.errorStatus)) directory "./runtime" (routes := routes)
    (manifestOverride := some publication.manifestJson) (progressSchemas := progress)
  emitBrowser client app.browser [] out

def PublicPagesApp.main {s} [IsSchema s] (app : PublicPagesApp s) (args : List String)
    (config : AppConfig := {}) (shell : Shell := {}) : IO UInt32 :=
  runApp s app.native.migrations app.emitClient
    (fun config => do
      let bundle ← app.browser.locate
      app.withService bundle config (fun service => LeanApi.serve service { host := config.host, port := config.port }) shell)
    args config

/-! ## `app% Name where app := X` -/

open Elab Command Meta

private def generated (source : String) : CommandElabM Unit := do
  match Parser.runParserCategory (← getEnv) `command source with
  | .error error => throwError "app assembly: {error}\n{source}"
  | .ok command => elabCommand command

/-- `app% Name where app := X [migrations := […]]`: serve the LeanReact `App` `X`, its api and
its pages (see the module documentation). -/
syntax (name := fullStackApp) "app% " ident " where " &"app" ":=" ident (LeanApi.Native.appMigrations)? : command

/-- The `api` of a LeanReact `App` declared as `def app : App where api := api; pages := …`. -/
def appApi (app : Lean.Name) : CommandElabM Lean.Name := do
  let info ← getConstInfo app
  unless info.type.isConstOf ``LeanReact.Domain.App do throwError "{app} is not a LeanReact `App`"
  let some value := info.value? | throwError "{app} has no definition"
  let value := value.consumeMData
  unless value.isAppOfArity ``LeanReact.Domain.App.mk 2 do
    throwError "{app} must be a structure instance `\{ api := …, pages := … }`"
  let .const api _ := (value.getArg! 0).consumeMData
    | throwError "{app}: `api` must name a declared `def … : Api`"
  return api

/-- The domain's accounts: the one entity of `domain` with a `credential` declaration
(`C.credentialLink : CredentialLink C P`), or none. -/
def domainAccounts (domain : Lean.Name) : CommandElabM (Option Accounts) := do
  let env ← getEnv
  let entities := (LeanDb.Model.Deriving.entityDeclarations.getState env).filter (fun entry => LeanApi.Native.isDomainEntity env domain entry.name)
  let credentials := entities.filter fun entry => env.contains (entry.name ++ `credentialLink)
  match credentials.toList with
  | [] => return none
  | [entry] =>
    let type := (← getConstInfo (entry.name ++ `credentialLink)).type
    unless type.isAppOfArity ``LeanApi.Core.CredentialLink 2 do
      throwError "{entry.name}.credentialLink is not a `CredentialLink`"
    let .const profile _ := type.getArg! 1 | throwError "{entry.name}.credentialLink: expected a profile entity"
    return some { profile, credential := entry.name }
  | many => throwError "the app's domain declares more than one credential: {many.map (·.name)}"

@[command_elab fullStackApp]
def elabFullStackApp : CommandElab := fun stx => withRef stx do
  let appRef := stx[5]
  let reactApp ← resolveGlobalConstNoOverload (TSyntax.mk (ks := `ident) appRef)
  let api ← withRef appRef (appApi reactApp)
  let accounts ← withRef appRef (domainAccounts api.getPrefix)
  let appName := (← getCurrNamespace) ++ stx[1].getId
  let root := fun n : Lean.Name => "_root_." ++ n.toString
  let quote := fun (text : String) => (Lean.Json.str text).compress
  -- The api, natively (LeanAPI), as `Name.api`.
  let native := appName ++ `api
  LeanApi.Native.declareApiApp native api accounts ((stx[6].getOptional?.map (·[3].getSepArgs)).getD #[]) appRef
  -- The browser side: `App.component X`, compiled by LeanJS into the bundle's directory.
  let component := appName ++ `browserApp
  generated ("def " ++ root component ++ " (client : Contract.Interpreter LeanReact.Action) " ++
    "(requestClient : LeanReact.ResourceRequest → Contract.Interpreter LeanReact.Action) " ++
    "(streamClient : LeanReact.ResourceRequest → (Ontology.WireValue → LeanReact.Action Unit) → " ++
      "Contract.Interpreter LeanReact.Action) : " ++
    "LeanReact.Component LeanReact.Domain.AppProps := LeanReact.Domain.App.component " ++ root reactApp ++
    " client (some requestClient) (some streamClient)")
  let directory := ".lake/leanreact-browser/" ++ appName.toString
  liftCoreM do
    IO.FS.createDirAll directory
    LeanJS.writeModule (System.FilePath.mk directory / "domain.mjs")
      #[component, ``shellProps, ``appProps, ``queryCacheEntry, ``invalidateReadEntities,
        `Contract.Browser.jsonObject, `Contract.Browser.jsonEntries,
        `Contract.Browser.jsonNumber, `Contract.Browser.frameworkError, `Contract.Browser.decodeErrors]
      (LeanReact.Compiler.options "./runtime/leanjs-react.mjs")
  let env ← getEnv
  let module := match env.getModuleIdxFor? reactApp with
    | some index => env.header.moduleNames[index.toNat]!
    | none => env.mainModule
  let browser := "{ component := " ++ quote component.toString ++ ", directory := " ++ quote directory ++
    ", title := " ++ quote module.getRoot.toString ++
    ", pages := (" ++ root reactApp ++ ").pages.map (·.path), view := some (LeanReact.element " ++
    "(LeanReact.Domain.App.component " ++ root reactApp ++ " LeanReact.Domain.detachedShell.client)) }"
  let schema := root (native ++ `Database)
  match accounts with
  | some accounts =>
    generated ("def " ++ root appName ++ " : LeanReactServer.AccountsApp " ++ schema ++ " " ++
      root accounts.profile ++ " := { native := " ++ root native ++ ", browser := " ++ browser ++ " }")
  | none =>
    generated ("def " ++ root appName ++ " : LeanReactServer.PublicPagesApp " ++ schema ++
      " := { native := " ++ root native ++ ", browser := " ++ browser ++ " }")

end LeanReactServer
