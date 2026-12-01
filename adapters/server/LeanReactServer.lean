import LeanReact.Domain
import LeanReact.Compiler
import LeanReact.Reference
import LeanContract.Browser
import LeanApi.Native
import LeanApi.Http.DbContract
import LeanReactServer.Collect
import LeanReactServer.Preloads

/-! # Full-stack serving: an `App`'s api and its pages

```lean
import Shop.Views          -- `def app : App where api := api; pages := [...]`
import LeanReactServer

app% shop where
  app := app
  migrations := [addShelf := Book.addField shelf (fill := .general)]

def main (args : List String) : IO UInt32 := shop.main args

-- Users signed in at a gateway (an identity provider at the edge): no password table.
app% site where
  authentication := gateway Viewer
  app := app

def main (args : List String) : IO UInt32 := site.main args (gateway := { claimHeaders := … })
```

`app% Name where app := X` serves a LeanReact `App` natively, on LeanAPI's native app:

* `X.api` is served as the HTTP routes by LeanAPI's `declareApiApp`, under the name
  `Name.api` (its schema is `Name.api.Database`). Accounts come from the domain: the one
  entity declared with `credential C.profile C.hash` next to the api; with none, the app has
  no accounts (and its operations take no actor). `authentication := gateway A` serves an api
  whose actor is the `ExternalPrincipal` `A` instead (`GatewayPagesApp`).
* `X.pages` are served as HTML routes. Their data comes from **SSR collect mode**
  (`LeanReactServer.Collect`): the page is rendered to record what it reads (`useView`, and every
  `tabs` option under `page … (prefetch := .allTabs)`), each read is answered by the api's own
  published route in process, as the request's actor, and the final reference render and the
  browser's hydration start from those cache entries. No page needs a table of preloads.
* The browser mounts `App.component X` with the same initial cache, which routes every page
  itself. A page that shares a GET endpoint's path is negotiated by LeanAPI
  (`Accept: text/html` gets the page).
* At elaboration, `app%` writes the LeanJS module of the browser side,
  `.lake/leanreact-browser/<Name>/domain.mjs`, relative to the build workspace.
* `Name.main` runs LeanAPI's `runApp`: under `LEANAPP_EMIT_CLIENT` it writes the generated
  client and `pages.json` next to it; otherwise it gates the database and serves, on SQLite,
  or on PostgreSQL when `LEANAPP_POSTGRES_URL` is set (`PostgresConfig` maps `partition%`
  namespaces to PostgreSQL schemas).

The browser bundle (`app.mjs`) is built from those files, the entry `adapters/server/browser/App.mjs`
and the LeanReact/LeanContract runtime by a Lake target in the app's own lakefile; `lake exe Name` needs that target, so it builds the bundle as a
dependency. At run time the server looks for the bundle in `LEANREACT_BROWSER_DIR`, else in
`<workspace>/.lake/leanreact-browser/<Name>` (the workspace is found from the executable's own
path, `.lake/build/bin/<exe>`), else relative to the working directory. Applications import this adapter to serve browser pages through LeanAPI. -/

namespace LeanReactServer
open Lean LeanApi LeanApi.Native LeanDb Ontology LeanReact.Domain
open LeanApi.Core (ExternalPrincipal)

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
  /-- The native view of the same app: SSR collect mode renders it to find a page's reads, and
  the shell's reference rendering (`Shell.renderHtml`) renders it with them. -/
  view : Option (AppProps → LeanReact.Element) := none
  /-- The api's GET queries (`readRoutes`), which answer SSR collect reads. Empty: no collect. -/
  reads : List ReadRoute := []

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
  /-- Applied only to a page every caller may share: a request with no actor (no account
  session, no gateway identity) whose reads were all answered `public`. Account pages, signed-in
  gateway requests and pages that embed an `.ownerOnly`/`.authenticated` read are always
  `private, no-store`. -/
  pageCache : LeanApi.Core.CachePolicy := .privateNoStore
  assetCache : LeanApi.Core.CachePolicy := .privateNoStore
  /-- SSR collect mode for pages of an `App` (`LeanReactServer.Collect`). -/
  collect : Bool := true
  /-- At most this many collect renders per request (each finds reads that depend on the last). -/
  collectPasses : Nat := 3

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

/-- A page whose views claim one URL key is refused, naming the keys (and logged), rather than
served with either view's reads dropped. -/
def overlapReply (req : Req) (keys : List String) : IO Res := do
  let path := (LeanReact.Route.split req.target).1
  IO.eprintln (Json.mkObj [("event", .str "leanreact.ssr.collect_overlap"), ("path", .str path),
    ("keys", toJson keys)]).compress
  return (Res.text (overlapDiagnostic path keys) 500).setHeader "cache-control" "private, no-store"

/-- One page response. `preload` gives any hand-written entries; with the app's native view and
the api's routes (`dispatch`), SSR collect mode adds every read the page makes. The cache policy
is `cachePolicy` only when every collected read was one all callers share. -/
private def pageResponse (browser : Browser) (req : Req) (shell : Shell) (actor : Json)
    (actorKey : Option String) (csrfCookie : String) (http : HttpOptions)
    (preload : IO (List QueryCacheEntry)) (cachePolicy : LeanApi.Core.CachePolicy)
    (dispatch : Option (Req → IO Res) := none) : IO Res := do
  let eventEntities := publicEventEntities http
  -- Sampled before the reads, so the stream's catch-up covers any commit after them.
  let revisions ← readRevisions http.revisions eventEntities
  let given := (← preload).filter (fun entry => entry.authority == queryAuthorityKey actorKey 0)
  let props := appProps (shellProps 0 (pure 0) (fun _ => pure ()) (fun _ => pure ()) (pure ()))
    req.target actorKey given
  let (preloaded, shared) ← match browser.view, dispatch with
    | some view, some dispatch =>
      if shell.collect && !browser.reads.isEmpty then
        match ← collectPreloads view props browser.reads dispatch req shell.collectPasses with
        | .error keys => return (← overlapReply req keys)
        | .ok collected => pure (collected.entries, collected.shared)
      else pure (given, true)
    | _, _ => pure (given, true)
  let bootstrap := Json.mkObj ([("actor", actor), ("csrfCookie", .str csrfCookie),
    ("preloaded", .arr (preloaded.map cacheEntryJson).toArray)] ++
    (if eventEntities.isEmpty then [] else [("eventsPath", .str "/_lean/events"), ("eventsEntities", toJson eventEntities)]) ++
    (revisions.map (fun values => ("revisions", toJson values))).toList)
  let markup ← if shell.renderHtml then browser.view.mapM fun view => do
      let tree ← LeanReact.Reference.render (view { props with preloaded })
        (some (← LeanReact.History.create req.target))
      pure (LeanReact.Reference.RenderedTree.toHtml tree.value)
    else pure none
  let policy := if shared then cachePolicy else .privateNoStore
  return cacheResponse policy req (html browser.title (navigation browser) bootstrap shell markup)

def publicPage (browser : Browser) (req : Req) (shell : Shell) (http : HttpOptions := {})
    (preload : IO (List QueryCacheEntry) := pure []) (dispatch : Option (Req → IO Res) := none) : IO Res :=
  pageResponse browser req shell .null none "" http preload shell.pageCache dispatch

def assets (bundle : System.FilePath) (shell : Shell) : List LeanApi.Native.PageRoute :=
  [asset bundle shell.assetCache] ++ stylesheetAssets bundle shell

private def contractCodecs? : Option Contract.Http.Codecs :=
  match Contract.Http.codecs with | .ok codecs => some codecs | .error _ => none

/-- A framework failure answered the way the api answers it. -/
private def failedWith (error : Contract.CallError Empty) : Res :=
  match contractCodecs? with
  | some codecs => frameworkReply codecs error
  | none => Res.text "internal" 500

/-! ## Accounts: the signed-in profile on either backend -/

/-- How a page request's signed-in profile is found on the backend the app is served on (the
same session check as the api): `none` when anonymous; a reply when the request must be refused
(an expired or revoked session, an unavailable store). -/
abbrev SessionLookup (Profile : Type) := Req → IO (Except Res (Option (Ontology.Ref Profile)))

/-- On SQLite, in one read snapshot of `Context.dc`. -/
def sqliteSession {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (context : LeanApi.Native.Context s Profile) : SessionLookup Profile := fun req => do
  let failed := fun (code : String) (status : Nat) => failedWith (fault (Error := Empty) code status)
  let some dc := context.dc | return .error (failed "storage.unavailable" 500)
  match ← dc.read (Read.runPrepared (do context.fresh) (fun env =>
      Auth.resolve (Scope := Unit) context.cookies env req context.store.live)) with
  | .error .busy => return .error (failed "storage.busy" 503)
  | .error .stopped | .ok (.error _) => return .error (failed "storage.unavailable" 500)
  | .ok (.ok (.error fault)) => return .error (databaseReply fault)
  | .ok (.ok (.ok (.error error))) => return .error (failedWith error)
  | .ok (.ok (.ok (.ok actor))) => return .ok (actor.map (·.id))

/-- On PostgreSQL, in one read-only snapshot of the serving pool: no SQLite handle is needed. -/
def postgresSession {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (context : LeanApi.Native.Context s Profile) (pool : LeanDb.Postgres.Pool) : SessionLookup Profile :=
  fun req => do
    let env ← context.fresh
    match ← LeanDb.Postgres.runQueryOn (s := s) pool
        (Auth.resolveIn (Scope := Unit) context.cookies env req context.store.liveProgram) with
    | .error fault => return .error (databaseReply fault)
    | .ok (.error fault) => return .error (failedWith (storageFault fault))
    | .ok (.ok (.error error)) => return .error (failedWith error)
    | .ok (.ok (.ok actor)) => return .ok (actor.map (·.id))

/-- The page routes of an app with accounts: each page resolves the signed-in profile (the
same session check as the api, through `session`) and hydrates it, with the CSRF cookie's name.
With the api's routes (`dispatch`), SSR collect mode preloads every read as that profile.
Account pages are always private. Hand-written `preloads` (internal) run on SQLite only. -/
def accountPages {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile] (browser : Browser)
    (bundle : System.FilePath) (context : LeanApi.Native.Context s Profile) (shell : Shell := {})
    (preloads : PagePreloads (DbPreload s) (Option (Ontology.Ref Profile)) := []) (http : HttpOptions := {})
    (session : SessionLookup Profile := sqliteSession context) (dispatch : Option (Req → IO Res) := none) :
    List LeanApi.Native.PageRoute :=
  let page : String → Req → IO Res := fun path req => do
    match ← session req with
    | .error reply => return reply
    | .ok actor =>
      let actorKey := actor.map (·.key)
      let preload := match context.dc with
        | some dc => runPreloads preloads path dc.preload (PageRequest.ofReq req actor actorKey)
        | none => pure []
      pageResponse browser req shell (actor.map (Wire.codec.encode) |>.getD .null) actorKey
        context.cookies.csrfName http preload .privateNoStore dispatch
  (browser.pages.map fun path => ({ path, handler := page path } : LeanApi.Native.PageRoute)) ++ assets bundle shell

/-- The page routes of an app with no accounts. -/
def publicPages (browser : Browser) (bundle : System.FilePath) (shell : Shell := {}) (http : HttpOptions := {})
    (preload : String → PageRequest Unit → IO (List QueryCacheEntry) := fun _ _ => pure [])
    (dispatch : Option (Req → IO Res) := none) : List LeanApi.Native.PageRoute :=
  (browser.pages.map fun path =>
    { path, handler := fun req => publicPage browser req shell http (preload path (PageRequest.ofReq req ())) dispatch }) ++
    assets bundle shell

/-! ## Gateway: the `ExternalPrincipal` of each request -/

/-- A gateway actor's key in the page (its cache authority and `AppProps.actor`): a digest of its
`Subject`, so the page never carries the stored owner value itself. -/
def gatewayActorKey [ExternalPrincipal A] (actor : A) : String :=
  Tokens.digest ("leanreact.gateway-actor:" ++ (ExternalPrincipal.subject actor).digest)

/-- The page routes of an app whose users sign in at a gateway: each page builds the request's
`ExternalPrincipal` exactly as the api does (`gatewayOptionalActor`: anonymous with no gateway
headers, `401` for an identity that does not verify). With the api's routes (`dispatch`), SSR
collect mode preloads every read as that actor, so an `.ownerOnly` view shows its owner's row and
reads as `none` for anyone else, as over HTTP. A signed-in request is always private; an
anonymous one may use `Shell.pageCache` when every read was public (the reply varies on the
gateway's user header, so a cache that sees it keys on it). -/
def gatewayPages (A : Type) [ExternalPrincipal A] (browser : Browser) (bundle : System.FilePath)
    (gateway : GatewayConfig) (shell : Shell := {}) (http : HttpOptions := {})
    (dispatch : Option (Req → IO Res) := none) : List LeanApi.Native.PageRoute :=
  let page : Req → IO Res := fun req => do
    match gatewayOptionalActor (E := Empty) A gateway req with
    | .error error => return failedWith error
    | .ok actor =>
      let actorKey := actor.map gatewayActorKey
      let policy := if actor.isSome then .privateNoStore else shell.pageCache
      let reply ← pageResponse browser req shell (actorKey.map Json.str |>.getD .null) actorKey "" http (pure [])
        policy dispatch
      -- The page depends on who the gateway says is signed in: a cache must key on it.
      return reply.addHeader "vary" gateway.subjectHeader
  (browser.pages.map fun path => ({ path, handler := page } : LeanApi.Native.PageRoute)) ++ assets bundle shell

/-! ## Full-stack apps -/

/-- A full-stack app with accounts: LeanAPI's native app and the browser side. -/
structure AccountsApp (s Profile : Type) [IsSchema s] [LeanDb.Model.Entity Profile] : Type 1 where
  native : NativeApp s Profile
  browser : Browser
  /-- Internal: hand-written preloads (SQLite only), superseded by SSR collect mode. -/
  preloads : PagePreloads (DbPreload s) (Option (Ontology.Ref Profile)) := []

/-- A full-stack app with no accounts. -/
structure PublicPagesApp (s : Type) [IsSchema s] : Type 1 where
  native : PublicApp s
  browser : Browser
  /-- Internal: hand-written preloads, superseded by SSR collect mode. -/
  preloads : PagePreloads (PublicData s) Unit := []

/-- A full-stack app whose users sign in at a gateway (`authentication := gateway A`): LeanAPI's
gateway app over the `ExternalPrincipal` `Actor`, and the browser side. -/
structure GatewayPagesApp (s : Type) [IsSchema s] (Actor : Type) : Type 1 where
  native : GatewayApp s Actor
  browser : Browser

/-- The emit step: the generated client (LeanAPI) and `pages.json`. -/
def emitBrowser (client : System.FilePath → IO Unit) (browser : Browser)
    (authentication : List Contract.OperationId) (out : System.FilePath) : IO Unit := do
  client out
  IO.FS.writeFile (out / "pages.json") (browser.assembly authentication).compress

/-! ## Hosts: the api and its pages on SQLite or PostgreSQL

Each host opens one backend, builds the api's routes over it, and gives the pages the same
routes (`dispatch`, for SSR collect reads), the same HTTP options (entity revisions and the
invalidation feed, for the bootstrap) and, with accounts, the same session store. With
`config.postgresUrl` (`LEANAPP_POSTGRES_URL`) the backend is PostgreSQL: every schema is
verified first, each `partition%` in its own PostgreSQL schema (`PostgresConfig.tables`,
`App.Database.partitionSchemas`), and the pool drains on shutdown. -/

private def codecsOrThrow : IO Contract.Http.Codecs :=
  match Contract.Http.codecs with
  | .ok codecs => pure codecs
  | .error _ => throw (IO.userError "contract codec assembly failed")

private def withPublication {s} [IsSchema s] (publication : Ontology.Validation (Application s))
    (k : Application s → IO α) : IO α :=
  match publication with
  | .ok publication => k publication
  | .error errors => throw (IO.userError
      s!"app publication assembly failed: {errors.toList.map fun error => (error.code, error.params)}")

private def postgresRoutesOrThrow {s} [IsSchema s] (publication : Application s) (pool : LeanDb.Postgres.Pool)
    (fresh : IO Env) (http : HttpOptions) : IO (List Route) := do
  unless publication.publications.all (·.postgres.isSome) do
    throw (IO.userError "an app route has no PostgreSQL interpreter")
  match publication.routesPostgres pool fresh http with
  | .ok routes => pure routes
  | .error errors => throw (IO.userError
      s!"an app route has no PostgreSQL interpreter: {errors.toList.map fun error => (error.code, error.params)}")

/-- Entity revisions of a SQLite database (LeanDB bumps one on every committed write), for ETag
validators and the bootstrap's catch-up, as `postgresRevisions` gives PostgreSQL. -/
def sqliteRevisions (s : Type) [IsSchema s] (dc : DbConns) (cacheNamespace : String) : Http.RevisionSource where
  cacheNamespace
  read entities := do
    let result ← (dc.preload (s := s)).run <| entities.mapM fun name => (name, ·) <$> Read.entityRevision name
    return result.toOption

/-- The app's HTTP options on SQLite, with `sqliteRevisions` when it supplies no revision source:
a `.public` view then answers with the same validators on SQLite as on PostgreSQL. -/
private def sqliteHttp (s : Type) [IsSchema s] (dc : DbConns) (http : HttpOptions) : IO HttpOptions := do
  if http.revisions.isSome then return withRevisionCatchUp http
  return withRevisionCatchUp { http with revisions := some (sqliteRevisions s dc (← Tokens.generate)) }

/-- The api's routes answered in process: what SSR collect reads go through. -/
def dispatcher (api : List Route) (format : BodyFormat) (codecs : Contract.Http.Codecs) : Req → IO Res :=
  (routerService api format codecs).app

/-- Verify schema `s` on PostgreSQL, open the serving pool (and its invalidation feed when any
entity is observable) and run `k` with it and the HTTP options its routes and pages share; then
close gracefully. -/
private def withPostgresBackend (s : Type) [IsSchema s] (url : String) (postgres : PostgresConfig)
    (migrations : List LeanDb.SchemaMigration)
    (invalidations : PostgresServer → LeanDb.Model.InvalidationFeed → Http.InvalidationEvents)
    (k : PostgresServer → HttpOptions → IO α) : IO α := do
  PostgresServer.verify s url postgres migrations
  let observe := !(postgres.publicEntities.isEmpty && postgres.authenticatedEntities.isEmpty)
  let server ← PostgresServer.open url postgres observe
  try
    k server (withRevisionCatchUp
      { revisions := some server.revisions, invalidations := server.feed.map (invalidations server) })
  finally
    unless (← server.close) do
      IO.eprintln (Json.mkObj [("event", .str "leanapi.postgres.drained"), ("complete", .bool false)]).compress

/-- The session context of an app with accounts (cookies, the dummy hash, the KDF gate), as
LeanAPI's hosts build it; `dc` only on SQLite. -/
private def withAccountsContext {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (app : NativeApp s Profile) (config : AppConfig) (dc : Option DbConns)
    (k : Context s Profile → IO α) : IO α := do
  let cookies ← match Auth.CookieConfig.create
      (config.origin.getD s!"http://127.0.0.1:{config.port.toNat}") config.development with
    | .ok cookies => pure cookies
    | .error _ => throw (IO.userError "invalid app cookie origin")
  let dummyHash ← hashPassword (← Tokens.generate)
  let kdf : KDFGate := { active := ← Std.Mutex.new 0, runs := some (← Std.Mutex.new 0) }
  k { profile := app.profile, store := app.store, dc, cookies, fresh := clock config.clockFile, dummyHash, kdf }

/-- Serve an app with accounts and its pages on SQLite, or on PostgreSQL with `config.postgresUrl`
(`postgres` maps its partitions), and run `k` with the service. The pages resolve the signed-in
profile on the same backend as the api. -/
def AccountsApp.withService {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (app : AccountsApp s Profile) (bundle : System.FilePath) (config : AppConfig)
    (k : Service → IO A) (shell : Shell := {}) (postgres : PostgresConfig := {}) : IO A := do
  let codecs ← codecsOrThrow
  let serve := fun (context : Context s Profile) (publication : Application s) (http : HttpOptions)
      (api : List Route) (session : SessionLookup Profile) =>
    let pages := accountPages app.browser bundle context shell app.preloads http session
      (some (dispatcher api publication.bodyFormat codecs))
    k (routerService (withPages api (app.native.pages context ++ pages)) publication.bodyFormat codecs)
  if let some url := config.postgresUrl then
    withAccountsContext app.native config none fun context =>
    withPublication (app.native.build context codecs) fun publication =>
    withPostgresBackend s url postgres app.native.migrations
      (fun server feed => postgresInvalidations feed postgres.publicEntities
        (postgresSessionEntities context server.pool context.fresh postgres.authenticatedEntities))
      fun server http => do
      let api ← postgresRoutesOrThrow publication server.pool context.fresh http
      serve context publication http api (postgresSession context server.pool)
  else
    let dc ← DbConns.open config.database (IsSchema.specs s) 2
    try
      withAccountsContext app.native config (some dc) fun context =>
      withPublication (app.native.build context codecs) fun publication => do
      let http ← sqliteHttp s dc (app.native.http context)
      serve context publication http (publication.routes dc context.fresh executePrepared http)
        (sqliteSession context)
    finally dc.close

/-- Serve an app with no accounts and its pages on SQLite, or on PostgreSQL with
`config.postgresUrl` (`postgres` maps its partitions; the app's `postgresPublicEntities` join
`postgres.publicEntities`), and run `k` with the service. -/
def PublicPagesApp.withService {s} [IsSchema s] (app : PublicPagesApp s) (bundle : System.FilePath)
    (config : AppConfig) (k : Service → IO A) (shell : Shell := {}) (postgres : PostgresConfig := {}) : IO A := do
  let codecs ← codecsOrThrow
  withPublication (app.native.build codecs) fun publication => do
  let fresh := clock config.clockFile
  let serve := fun (data : PublicData s) (http : HttpOptions) (api : List Route) =>
    let pages := publicPages app.browser bundle shell http (fun path page => runPreloads app.preloads path data page)
      (some (dispatcher api publication.bodyFormat codecs))
    k (routerService (withPages api (app.native.pages ++ pages)) publication.bodyFormat codecs)
  if let some url := config.postgresUrl then
    let postgres := { postgres with
      publicEntities := (postgres.publicEntities ++ app.native.postgresPublicEntities).eraseDups }
    withPostgresBackend s url postgres app.native.migrations
      (fun _ feed => postgresInvalidations feed postgres.publicEntities) fun server http => do
        serve (.postgres server.pool) http (← postgresRoutesOrThrow publication server.pool fresh http)
  else
    let dc ← DbConns.open config.database (IsSchema.specs s) 2
    try
      let http ← sqliteHttp s dc (app.native.http dc)
      serve (.sqlite dc.preload) http (publication.routes dc fresh executePrepared http)
    finally dc.close

/-- Serve a gateway app and its pages on SQLite, or on PostgreSQL with `config.postgresUrl`
(`postgres` maps its partitions; signed-in clients observe `postgres.authenticatedEntities`), and
run `k` with the service. The pages build each request's actor as the api does. -/
def GatewayPagesApp.withService {s A} [IsSchema s] [ExternalPrincipal A] (app : GatewayPagesApp s A)
    (bundle : System.FilePath) (config : AppConfig) (gateway : GatewayConfig) (k : Service → IO α)
    (shell : Shell := {}) (postgres : PostgresConfig := {}) : IO α := do
  let codecs ← codecsOrThrow
  withPublication (app.native.build gateway codecs) fun publication => do
  let fresh := clock config.clockFile
  let serve := fun (http : HttpOptions) (api : List Route) =>
    let pages := gatewayPages A app.browser bundle gateway shell http
      (some (dispatcher api publication.bodyFormat codecs))
    k (routerService (withPages api (app.native.pages ++ pages)) publication.bodyFormat codecs)
  if let some url := config.postgresUrl then
    withPostgresBackend s url postgres app.native.migrations
      (fun _ feed => postgresInvalidations feed postgres.publicEntities
        (gatewayEntities gateway postgres.authenticatedEntities)) fun server http => do
      serve http (← postgresRoutesOrThrow publication server.pool fresh http)
  else
    let dc ← DbConns.open config.database (IsSchema.specs s) 2
    try
      let http ← sqliteHttp s dc (app.native.http dc)
      serve http (publication.routes dc fresh executePrepared http)
    finally dc.close

/-! ## Executables -/

/-- Listen until SIGTERM/SIGINT, then drain: the transport, the request pool, then the SSE
producers (as LeanAPI's own hosts do). -/
def serveDrained (service : Service) (config : AppConfig) (drainTimeoutMs : Nat := 10000) : IO Unit := do
  LeanApi.serve service { host := config.host, port := config.port, drainTimeoutMs }
  let complete ← LeanApi.Http.sseStreams.drain drainTimeoutMs (stopAdmitting := false)
  IO.eprintln (Json.mkObj [("event", .str "leanapi.sse.drained"), ("complete", .bool complete)]).compress

/-- The executable: `LEANAPP_EMIT_CLIENT` emits the browser's client files; `migrate --check` /
`migrate`; otherwise the startup gate, then the api and the pages, on SQLite or (with
`LEANAPP_POSTGRES_URL`) PostgreSQL. -/
def AccountsApp.main {s Profile} [IsSchema s] [LeanDb.Model.Entity Profile]
    (app : AccountsApp s Profile) (args : List String) (config : AppConfig := {}) (shell : Shell := {})
    (postgres : PostgresConfig := {}) : IO UInt32 := do
  if let some code ← partitionedMigrate? s config postgres app.native.migrations args then return code
  runApp s app.native.migrations (emitBrowser app.native.emitClient app.browser app.native.authOperations)
    (fun config => do
      let bundle ← app.browser.locate
      app.withService bundle config (serveDrained · config postgres.drainTimeoutMs) shell postgres)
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
    (config : AppConfig := {}) (shell : Shell := {}) (postgres : PostgresConfig := {}) : IO UInt32 := do
  if let some code ← partitionedMigrate? s config postgres app.native.migrations args then return code
  runApp s app.native.migrations app.emitClient
    (fun config => do
      let bundle ← app.browser.locate
      app.withService bundle config (serveDrained · config postgres.drainTimeoutMs) shell postgres)
    args config

def GatewayPagesApp.emitClient {s A} [IsSchema s] (app : GatewayPagesApp s A) (out : System.FilePath) : IO Unit :=
  emitBrowser app.native.emitClient app.browser [] out

/-- A gateway app's executable on either backend. The gateway's secret may come from
`LEANAPP_GATEWAY_SECRET` (`GatewayConfig.configure`). -/
def GatewayPagesApp.main {s A} [IsSchema s] [ExternalPrincipal A] (app : GatewayPagesApp s A)
    (args : List String) (config : AppConfig := {}) (gateway : GatewayConfig := {}) (shell : Shell := {})
    (postgres : PostgresConfig := {}) : IO UInt32 := do
  let gateway ← gateway.configure
  if let some code ← partitionedMigrate? s config postgres app.native.migrations args then return code
  runApp s app.native.migrations app.emitClient
    (fun config => do
      let bundle ← app.browser.locate
      app.withService bundle config gateway (serveDrained · config postgres.drainTimeoutMs) shell postgres)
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

/-- `app% Name where authentication := gateway A app := X [migrations := […]]`: serve the
LeanReact `App` `X` to users who sign in at a gateway; `A` is the app's `ExternalPrincipal`. -/
syntax (name := fullStackGatewayApp) "app% " ident " where " &"authentication" ":=" &"gateway" ident
  &"app" ":=" ident (LeanApi.Native.appMigrations)? : command

/-- The `api` of a LeanReact `App` declared as `def app : App where api := api; pages := …`. -/
def appApi (app : Lean.Name) : CommandElabM Lean.Name := do
  let info ← getConstInfo app
  unless info.type.isConstOf ``LeanReact.Domain.App do throwError "{app} is not a LeanReact `App`"
  let some value := info.value? | throwError "{app} has no definition"
  let value := value.consumeMData
  -- `App.mk api pages signInPath`: the api is the first field, whatever else the app sets.
  unless value.isAppOf ``LeanReact.Domain.App.mk && value.getAppNumArgs ≥ 1 do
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

private def rootName (n : Lean.Name) : String := "_root_." ++ n.toString

/-- The browser side of the full-stack app `appName` over the LeanReact `App` `reactApp`: declares
`appName.browserApp` (`App.component X`), writes its LeanJS module into the bundle's directory,
and returns the `Browser` term naming it. -/
private def declareBrowser (appName reactApp : Lean.Name) : CommandElabM String := do
  let quote := fun (text : String) => (Lean.Json.str text).compress
  let component := appName ++ `browserApp
  generated ("def " ++ rootName component ++ " (client : Contract.Interpreter LeanReact.Action) " ++
    "(requestClient : LeanReact.ResourceRequest → Contract.Interpreter LeanReact.Action) " ++
    "(streamClient : LeanReact.ResourceRequest → (Ontology.WireValue → LeanReact.Action Unit) → " ++
      "Contract.Interpreter LeanReact.Action) : " ++
    "LeanReact.Component LeanReact.Domain.AppProps := LeanReact.Domain.App.component " ++ rootName reactApp ++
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
  return "{ component := " ++ quote component.toString ++ ", directory := " ++ quote directory ++
    ", title := " ++ quote module.getRoot.toString ++
    ", pages := (" ++ rootName reactApp ++ ").pages.map (·.path), view := some (LeanReact.element " ++
    "(LeanReact.Domain.App.component " ++ rootName reactApp ++ " LeanReact.Domain.detachedShell.client))" ++
    ", reads := LeanReactServer.readRoutes " ++ rootName reactApp ++ " }"

@[command_elab fullStackApp]
def elabFullStackApp : CommandElab := fun stx => withRef stx do
  let appRef := stx[5]
  let reactApp ← resolveGlobalConstNoOverload (TSyntax.mk (ks := `ident) appRef)
  let api ← withRef appRef (appApi reactApp)
  let accounts ← withRef appRef (domainAccounts api.getPrefix)
  let appName := (← getCurrNamespace) ++ stx[1].getId
  -- The api, natively (LeanAPI), as `Name.api`.
  let native := appName ++ `api
  LeanApi.Native.declareApiApp native api accounts ((stx[6].getOptional?.map (·[3].getSepArgs)).getD #[]) appRef
  let browser ← declareBrowser appName reactApp
  let schema := rootName (native ++ `Database)
  match accounts with
  | some accounts =>
    generated ("def " ++ rootName appName ++ " : LeanReactServer.AccountsApp " ++ schema ++ " " ++
      rootName accounts.profile ++ " := { native := " ++ rootName native ++ ", browser := " ++ browser ++ " }")
  | none =>
    generated ("def " ++ rootName appName ++ " : LeanReactServer.PublicPagesApp " ++ schema ++
      " := { native := " ++ rootName native ++ ", browser := " ++ browser ++ " }")

@[command_elab fullStackGatewayApp]
def elabFullStackGatewayApp : CommandElab := fun stx => withRef stx do
  let principal ← resolveGlobalConstNoOverload (TSyntax.mk (ks := `ident) stx[6])
  let isPrincipal ← liftTermElabM do
    return (← synthInstance? (mkApp (mkConst ``LeanApi.Core.ExternalPrincipal) (mkConst principal))).isSome
  unless isPrincipal do
    throwErrorAt stx[6] "{principal} is not a gateway principal; declare it with `deriving ExternalPrincipal` \
      (a `private mk ::` structure with `subject : Subject`)"
  let appRef := stx[9]
  let reactApp ← resolveGlobalConstNoOverload (TSyntax.mk (ks := `ident) appRef)
  let api ← withRef appRef (appApi reactApp)
  let appName := (← getCurrNamespace) ++ stx[1].getId
  let native := appName ++ `api
  LeanApi.Native.declareApiApp native api none ((stx[10].getOptional?.map (·[3].getSepArgs)).getD #[]) appRef
    (gateway := some principal)
  let browser ← declareBrowser appName reactApp
  generated ("def " ++ rootName appName ++ " : LeanReactServer.GatewayPagesApp " ++ rootName (native ++ `Database) ++
    " " ++ rootName principal ++ " := { native := " ++ rootName native ++ ", browser := " ++ browser ++ " }")

end LeanReactServer
