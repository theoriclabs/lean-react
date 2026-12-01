/- SSR collect mode served by `LeanReactServer` (THE-292, LR-3).

   A declarative `App` (`page`, `useView`, `tabs` under `prefetch := .allTabs`, a `.byKey` view, a
   dependent read, an `.ownerOnly` view behind a gateway `ExternalPrincipal`, and a command that
   calls an `ExternalCap`) is served by `app% … authentication := gateway Viewer app := …` with
   no hand-written preload anywhere. Its evidence lives in a read-only `partition%`, its user runs
   in a writable one, so on PostgreSQL each is its own schema.

   `leanreact_collect_checks` has three modes, all driven by `collect.test.mjs` (`check.mjs`):

   * `emit <out>`: the generated client and `pages.json` for the browser bundle.
   * `native <out> [postgres-url]`: in-process checks: the request targets SSR reads use (the
     generated client's encoding), the collected reads of `/` (written to `targets.json` so the
     browser test can compare them with its own requests), and the overlap diagnostic.
   * `serve <out> <port> [postgres-url]`: seed the backend and serve over loopback HTTP until
     SIGTERM. -/
import LeanReactServer
import LeanApi.Runtime.TestClient

namespace CollectFixture
open LeanDb.Model LeanApi.Core

inductive Gpu where
  | H200 | B200 | B300
  deriving Domain, BEq

partition% Evidence as "lr3_evidence" (published := .readOnly)
partition% Workspace as "lr3_workspace"

namespace Evidence

structure Kernel where
  slug : String
  title : String
  featured : Bool
  deriving Entity
constraint Kernel.bySlug : unique slug
index Kernel.byFeatured : (featured, slug)

structure Measurement where
  kernel : Ref Kernel
  gpu : Gpu
  label : String
  micros : Nat
  deriving Entity
index Measurement.byGpu : (gpu, micros)

end Evidence

namespace Workspace

structure Run where
  owner : Subject
  gpu : Gpu
  note : String
  deriving Entity
index Run.byOwner : (owner, note)

end Workspace

/-- The user the gateway verified. Only the runtime builds one. -/
structure Viewer where
  private mk ::
  subject : Subject
  allowed : Bool
  deriving ExternalPrincipal

open Evidence Workspace

view% Results from Measurement where
  join := [k : Kernel on kernel]
  fields := [id, gpu, label, micros, slug := k.slug, title := k.title]
  filterBy := [gpu : Gpu]
  orderBy := [micros]
  defaultOrder := .asc .micros
  page := .cursor (defaultLimit := 10, maxLimit := 50, count := true)

view% Kernels from Kernel where
  fields := [slug, title]
  where := [featured == true]
  orderBy := [slug]
  defaultOrder := .asc .slug
  page := .cursor (defaultLimit := 10, maxLimit := 50)

view% KernelBySlug from Kernel where
  fields := [slug, title]
  page := .byKey bySlug

/-- Principal-scoped: another owner's run reads as `none`, exactly like a missing one. -/
view% SavedRun from Run where
  fields := [id, gpu, note]
  principal := owner
  page := .byId

/-- The engine `Simulate` calls, outside any transaction. -/
structure Engine

inductive Stage where
  | queued | simulating
  deriving Domain, BEq

inductive EngineFailure where
  | busy

instance : ExternalCap Engine where
  Request := Gpu
  Response := String
  Progress := Stage
  Failure := EngineFailure
  timeoutMs := 10000

inductive RunError where
  | forbidden | engineBusy | timedOut | cancelled

def Simulate (viewer : Viewer) (gpu : Gpu) (note : String) : Op RunError (Ref Run) := do
  let ⟨_⟩ ← validate (Rule.check (viewer.allowed = true) RunError.forbidden)
  let summary ← match ← External.run Engine gpu with
    | .ok summary => pure summary
    | .failed _ => throw .engineBusy
    | .timedOut => throw .timedOut
    | .cancelled => throw .cancelled
  Run.insert { owner := viewer.subject, gpu, note := note ++ " · " ++ summary }

def api : Api := [
  publish .public     "/views/results"      Results,
  publish .public     "/views/kernels"      Kernels,
  publish .public     "/views/kernel/:slug" KernelBySlug,
  publish .ownerOnly  "/views/run/:id"      SavedRun,
  post .authenticated "/runs"               Simulate (uses := [Engine])]

/-! ## Pages: no preload anywhere -/

namespace Pages
open LeanReact LeanReact.Domain

private def resultColumns : List (Column Results Results.OrderField) := [
  { id := "kernel", header := "Kernel", cell := fun r => DOM.a { href := s!"/kernel/{r.slug}" } #[text r.title] },
  { id := "shape", header := "Shape", cell := fun r => text r.label },
  { id := "micros", header := "μs", sortKey := some .micros, align := .right, numeric := true,
    cell := fun r => text (toString r.micros) }]

/-- Every GPU tab is preloaded by one server render (`.allTabs`); the bank's parameters are
prefixed so the two views claim different URL keys. -/
def frontPage : Page := page "/" (prefetch := .allTabs) do
  let results ← useView api.Results
  let bank ← useView api.Kernels (search := "bank")
  pure <| fragment #[
    viewSection "Results" results (controls := #[tabs results "gpu" #[Gpu.H200, .B200, .B300]])
      fun rows => viewTable { rows, rowKey := (·.id.key), columns := resultColumns,
                              sorting := some (sortControl results), empty := text "No results for this GPU." },
    viewSection "Kernel bank" bank (controls := #[])
      fun rows => DOM.ul {} (rows.map fun (k : Kernels) =>
        DOM.li {} #[DOM.a { href := s!"/kernel/{k.slug}" } #[text k.title]])]

/-- A read of loaded data: the first featured kernel's own row, found by the second pass. -/
def FeaturedTitle : Component String :=
  Component.named "stable:CollectFixture.FeaturedTitle" <| component fun slug => do
    let kernel ← useView (api.KernelBySlug slug)
    pure (viewOne kernel (missing := "No such kernel.") fun k =>
      DOM.p { id := some "featured" } #[text ("Featured: " ++ k.title)])

def featuredPage : Page := page "/featured" do
  let kernels ← useView api.Kernels
  pure <| viewSection "Featured" kernels (controls := #[]) fun rows => match rows[0]? with
    | some row => element FeaturedTitle row.slug
    | none => text "No featured kernels."

def kernelPage (slug : String) : Hook Element := do
  let kernel ← useView (api.KernelBySlug slug)
  pure (viewOne kernel (missing := "No such kernel.") fun k => DOM.h1 { id := some "kernel" } #[text k.title])

/-- `.ownerOnly`: the owner sees the run; anyone else sees `missing`. -/
def runPage (id : Ref Run) : Hook Element := do
  let run ← useView (api.SavedRun id)
  pure <| viewOne run (missing := "Run not found. Saved runs are private to their owner.") fun r =>
    DOM.p { id := some "run" } #[text (wireTag r.gpu ++ " · " ++ r.note)]

/-- A command through the `ExternalCap`: progress, then a link to the saved run. -/
def SimulatePanel : Component Unit :=
  Component.named "stable:CollectFixture.SimulatePanel" <| component fun _ => do
    let sim ← useCommand api.Simulate
    let status := match sim.status with
      | .idle => empty
      | .running stage _ => fragment #[text "Simulating… ", (stage.map render).getD empty]
      | .succeeded run => DOM.a { id := some "saved", href := s!"/run/{run.key}" } #[text "Saved run"]
      | .failed (.domain .forbidden) _ => text "Not allowed."
      | .failed (.domain _) _ => text "The engine could not run it."
      | .failed .unauthenticated _ => signInLink "Sign in to simulate"
      | .failed _ _ => text "Could not reach the engine."
    pure (DOM.div {} #[
      DOM.button { onPress := some (sim.run { gpu := .B200, note := "from the browser" }) } #[text "Simulate"],
      DOM.p { id := some "simulation" } #[status]])

/-- Two views of one endpoint with no `search` prefix: every parameter overlaps. -/
def overlapPage : Page := page "/overlap" do
  let first ← useView api.Kernels
  let second ← useView api.Kernels
  pure (fragment #[viewSection "First" first (body := fun rows => text s!"{rows.size}"),
    viewSection "Second" second (body := fun rows => text s!"{rows.size}")])

def app : App := {
  api
  pages := [frontPage, featuredPage, page "/kernel/:slug" kernelPage, page "/run/:id" runPage,
    page "/simulate" (element SimulatePanel ()), overlapPage] }

end Pages

/-! ## Seeds: unpublished writers, the same program on both backends -/

/-- The gateway subject of user `id`, as the runtime derives it. -/
def subjectOf (user : String) : Subject := Trusted.subject (LeanApi.Tokens.digest user)

def seedEvidence : DB Nat := do
  let .ok gemm ← Kernel.insert { slug := "gemm-fp8", title := "FP8 GEMM", featured := true } | return 0
  let .ok attention ← Kernel.insert { slug := "flash-attn", title := "Flash attention", featured := true } | return 0
  let .ok _ ← Kernel.insert { slug := "draft", title := "Draft kernel", featured := false } | return 0
  discard <| Measurement.insert { kernel := gemm, gpu := .H200, label := "4096x4096", micros := 410 }
  discard <| Measurement.insert { kernel := attention, gpu := .H200, label := "seq 8k", micros := 220 }
  discard <| Measurement.insert { kernel := gemm, gpu := .B200, label := "4096x4096 b200", micros := 260 }
  discard <| Measurement.insert { kernel := attention, gpu := .B200, label := "seq 8k b200", micros := 150 }
  discard <| Measurement.insert { kernel := gemm, gpu := .B300, label := "8192x8192 b300", micros := 990 }
  return 8

/-- Run 1 is asha's, run 2 is bo's. -/
def seedRuns : DB Nat := do
  discard <| Run.insert { owner := subjectOf "asha", gpu := .H200, note := "asha's run" }
  discard <| Run.insert { owner := subjectOf "bo", gpu := .B300, note := "bo's run" }
  return 2

derive_requirements seedEvidence, seedRuns

end CollectFixture

/-- One progress frame, then a deterministic summary. -/
instance : LeanApi.Native.ExternalImpl CollectFixture.Engine where
  run request progress := do
    discard <| progress.emit .simulating
    let gpu : CollectFixture.Gpu := request
    return .ok ("simulated on " ++ LeanReact.Domain.wireTag gpu)

/--
error: CollectFixture.Gpu is not a gateway principal; declare it with `deriving ExternalPrincipal` (a `private mk ::` structure with `subject : Subject`)
-/
#guard_msgs in
app% CollectFixture.notAPrincipal where
  authentication := gateway CollectFixture.Gpu
  app := CollectFixture.Pages.app

app% CollectFixture.server where
  authentication := gateway CollectFixture.Viewer
  app := CollectFixture.Pages.app

/-! ## An app with accounts: the session's profile in SSR, on both backends -/

namespace AccountsFixture
open LeanDb.Model LeanApi.Core

structure Person where
  name : String
  email : String
  deriving Entity

structure SignedIn where
  private mk ::
  id : Ref Person
  deriving Principal

structure Credential where
  person : Ref Person
  hash : PasswordHash
  deriving Entity

credential Credential.person Credential.hash

structure Note where
  owner : Ref Person
  text : String
  deriving Entity
index Note.byOwner : (owner, text)

/-- Principal-scoped: each profile reads only its own notes. -/
view% MyNotes from Note where
  fields := [id, text]
  principal := owner
  orderBy := [text]
  defaultOrder := .asc .text
  page := .cursor (defaultLimit := 10, maxLimit := 50)

def signUp (name : String) (email : String) (password : Password) : Op Empty Session := do
  let id ← Person.insert { name, email }
  let _ ← Credential.insert { person := id, hash := ← password.hash }
  Auth.startSession id

def addNote (me : SignedIn) (text : String) : Op Empty (Ref Note) :=
  Note.insert { owner := me.id, text }

/-- The signed-in profile's own notes, the owner bound from the session as `publish .ownerOnly`
binds it. (LeanAPI v0.8.1 publishes `.ownerOnly` views owned by a gateway `Subject`; one owned
by a `Principal`'s `Ref` does not resolve its actor yet, so this read binds it by hand.) -/
def myNotes (me : SignedIn) : ReadOp Empty (PageResult MyNotes) :=
  MyNotes.query me.id {}

def api : Api := [
  post "/sign-up" signUp,
  post "/notes" addNote,
  get "/my-notes" myNotes]

namespace Pages
open LeanReact LeanReact.Domain

def notesPage : Page := page "/notes" do
  let notes ← useView api.myNotes
  pure <| match notes.state with
    | .ready result _ => DOM.ul {} (result.rows.map fun (note : MyNotes) => DOM.li {} #[text note.text])
    | .failed error _ => failureNotice error notes.retry
    | _ => DOM.p { role := some "status" } #[text "Loading…"]

def app : App := { api, pages := [notesPage] }

end Pages
end AccountsFixture

app% AccountsFixture.server where
  app := AccountsFixture.Pages.app

namespace CollectChecks
open Lean LeanApi LeanApi.Native LeanDb LeanReactServer Ontology

abbrev Db := CollectFixture.server.api.Database

private def check (ok : Bool) (label : String) : IO Unit :=
  unless ok do throw (IO.userError s!"FAIL: {label}")

def gateway : GatewayConfig :=
  { secret := "lr3-gateway-secret", claimHeaders := [("allowed", "x-gateway-allowed")] }

/-- What the gateway forwards for a signed-in user. -/
def signedIn (user : String) : List (String × String) :=
  [("x-gateway-secret", "lr3-gateway-secret"), ("x-gateway-user", user), ("x-gateway-allowed", "true")]

def shell : Shell := { renderHtml := true, pageCache := .publicETag 60 }

def postgresConfig : PostgresConfig :=
  { tables := CollectFixture.server.api.Database.partitionSchemas, readOnly := ["lr3_evidence"],
    publicEntities := [LeanDb.Model.Invalidation.entityName CollectFixture.Evidence.Measurement] }

/-! ### Seeding -/

private def pgExpect (what : String) (result : Except LeanDb.Postgres.PgError α) : IO α :=
  match result with
  | .ok value => pure value
  | .error err => throw (IO.userError s!"{what}: {err.message}")

private def admin (url : String) (statements : List String) : IO Unit := do
  let conn ← pgExpect "admin connection" (← LeanDb.Postgres.Conn.connectUrl url)
  try for statement in statements do pgExpect statement (← conn.execUnit statement)
  finally conn.close

private def seedPostgresIn (url schema : String) (program : {Scope : Type} → LeanDb.Model.Program
    (LeanDb.Native.storageResources Db) .command Scope Nat) (expected : Nat) : IO Unit := do
  let conn ← pgExpect "seed connection" (← LeanDb.Postgres.Conn.connectUrl url)
  try
    pgExpect "seed search_path" (← conn.execUnit s!"SET search_path TO \"{schema}\"")
    match ← pgExpect "seed" (← LeanDb.Postgres.PgM.run conn (LeanDb.Postgres.runCommand (s := Db) program)) with
    | .ok seeded => unless seeded == expected do throw (IO.userError s!"seed {schema}: {seeded} rows")
    | .error _ => throw (IO.userError s!"seed {schema}: storage fault")
  finally conn.close

/-- The PostgreSQL schema that holds `table`. -/
def placement (url table : String) : IO (Option String) := do
  let conn ← pgExpect "admin connection" (← LeanDb.Postgres.Conn.connectUrl url)
  try
    let sql := "SELECT n.nspname::text FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n " ++
      s!"ON n.oid = c.relnamespace WHERE c.relname = '{table}' AND c.relkind = 'r'"
    match ← pgExpect sql (← LeanDb.Postgres.PgM.run conn (LeanDb.Postgres.queryOne? sql #[])) with
    | none => return none
    | some row => return some (← pgExpect "placement" (row.getAs (α := String) 0))
  finally conn.close

/-- Fresh partitions on PostgreSQL (each in its own schema), verified, then seeded. -/
def seedPostgres (url : String) : IO Unit := do
  admin url ["DROP SCHEMA IF EXISTS \"lr3_workspace\" CASCADE", "DROP SCHEMA IF EXISTS \"lr3_evidence\" CASCADE"]
  PostgresServer.verify Db url postgresConfig
  seedPostgresIn url "lr3_evidence" (CollectFixture.seedEvidence.withResources CollectFixture.seedEvidence.Requirements.infer) 8
  seedPostgresIn url "lr3_workspace" (CollectFixture.seedRuns.withResources CollectFixture.seedRuns.Requirements.infer) 2

/-- A fresh SQLite database, seeded. -/
def seedSqlite (path : System.FilePath) : IO Unit := do
  if ← path.pathExists then IO.FS.removeFile path
  let dc ← DbConns.open path (IsSchema.specs Db) 1
  try
    let evidence ← DbM.run dc.writer.conn (LeanDb.Native.runCommand (s := Db)
      (CollectFixture.seedEvidence.withResources CollectFixture.seedEvidence.Requirements.infer))
    let runs ← DbM.run dc.writer.conn (LeanDb.Native.runCommand (s := Db)
      (CollectFixture.seedRuns.withResources CollectFixture.seedRuns.Requirements.infer))
    unless evidence matches .ok (.ok (.ok 8)) && runs matches .ok (.ok (.ok 2)) do
      throw (IO.userError "seed SQLite")
  finally dc.close

/-- Seed the backend and run `k` with the served app. -/
def withServed (out : System.FilePath) (postgresUrl : Option String) (k : Service → IO α) : IO α := do
  let config : AppConfig ← match postgresUrl with
    | some url => do seedPostgres url; pure { postgresUrl := some url }
    | none => do
      let database := out / "collect.sqlite"
      seedSqlite database
      pure { database }
  CollectFixture.server.withService out config gateway k shell postgresConfig

/-! ### In-process checks -/

private def route (identity : String) : IO ReadRoute := do
  let some found := CollectFixture.server.browser.reads.find? (·.identity.name == identity)
    | throw (IO.userError s!"FAIL: no read route {identity}")
  pure found

/-- `ReadRoute.target` is the generated client's encoding (`Fetch.mjs`). -/
def targets : IO Unit := do
  let results ← route "Results"
  let kernel ← route "KernelBySlug"
  let run ← route "SavedRun"
  check (CollectFixture.server.browser.reads.length == 4) "four GET queries answer collect reads"
  check (results.audience == some .public && run.audience == some .ownerOnly) "audiences recorded"
  let input := Json.mkObj [("gpu", .str "B200"), ("order", .str "micros"), ("dir", .str "desc"),
    ("limit", toJson 10), ("cursor", .mkObj [("tag", .str "none")])]
  check (results.target input == some "/views/results?dir=desc&gpu=B200&limit=10&order=micros")
    s!"query fields sorted, none left out: {results.target input}"
  let paged := input.setObjVal! "cursor" (.mkObj [("tag", .str "some"), ("value", .str "v2.a/b c")])
  check (results.target paged == some "/views/results?cursor=v2.a%2Fb%20c&dir=desc&gpu=B200&limit=10&order=micros")
    s!"some is unwrapped and percent-encoded: {results.target paged}"
  check (results.target (input.setObjVal! "gpu" .null) == none) "a required parameter must be present"
  check (kernel.target (.mkObj [("slug", .str "a b/c")]) == some "/views/kernel/a%20b%2Fc")
    s!"path segments percent-encoded: {kernel.target (.mkObj [("slug", .str "a b/c")])}"
  check (kernel.target (.mkObj [("slug", .str "..")]) == none && kernel.target (.mkObj []) == none)
    "dot and missing segments refused"
  check (run.target (.mkObj [("id", toJson 9007199254740993)]) == some "/views/run/9007199254740993")
    "references are exact integers"
  IO.println "PASS: SSR read targets match the generated client's encoding"

private def html (user : Option String) : List (String × String) :=
  ("accept", "text/html") :: (user.map signedIn).getD []

/-- The collected reads of `/`, answered by the served routes: written to `targets.json` so the
browser test checks that the browser requests exactly these, with exactly these replies. -/
def collected (out : System.FilePath) (service : Service) (label : String) : IO Unit := do
  let some view := CollectFixture.server.browser.view | throw (IO.userError "FAIL: no native view")
  let dispatched ← IO.mkRef (#[] : Array Json)
  -- The served app: a JSON GET on a page's path is negotiated to the api's endpoint.
  let dispatch : Req → IO Res := fun req => do
    let reply ← service.app req
    dispatched.modify (·.push (.mkObj [("target", .str req.target), ("status", toJson reply.status)]))
    pure reply
  let page := Req.mk' .get "/" [("accept", "text/html")]
  let props := appProps (shellProps 0 (pure 0) (fun _ => pure ()) (fun _ => pure ()) (pure ())) "/" none
  match ← collectPreloads view props CollectFixture.server.browser.reads dispatch page with
  | .error keys => throw (IO.userError s!"FAIL: overlap on /: {keys}")
  | .ok found =>
    check (found.entries.length == 4 && found.reads == 4 && found.shared)
      s!"{label}: current read, two more tabs and the bank ({found.entries.length} entries, {found.reads} reads)"
    let entries := found.entries.map fun (entry : LeanReact.Domain.QueryCacheEntry) =>
      Json.mkObj [("key", .str entry.key), ("value", entry.value)]
    IO.FS.writeFile (out / s!"targets-{label}.json") (Json.mkObj [
      ("dispatched", .arr (← dispatched.get)), ("entries", .arr entries.toArray)]).compress
  match ← collectPreloads view { props with location := "/overlap" } CollectFixture.server.browser.reads
      dispatch (Req.mk' .get "/overlap" []) with
  | .error keys => check (keys == ["order", "dir", "limit", "cursor"]) s!"{label}: overlap keys {keys}"
  | .ok _ => throw (IO.userError "FAIL: overlapping views were collected")
  let overlap ← LeanApi.Test.get service "/overlap" (html none)
  check (overlap.status == 500 && overlap.body.contains "share the URL parameters order, dir, limit, cursor" &&
    overlap.body.contains "search" && overlap.header? "cache-control" == some "private, no-store")
    s!"{label}: overlap is a 500 naming the keys: {overlap.status} {overlap.body}"
  IO.println s!"PASS: {label}: collect passes over the served routes; overlaps refused with a diagnostic"

def native (out : System.FilePath) (postgresUrl : Option String) : IO Unit := do
  targets
  let label := if postgresUrl.isSome then "postgres" else "sqlite"
  withServed out postgresUrl fun service => do
    if let some url := postgresUrl then
      let tables := CollectFixture.server.api.Database.partitionSchemas
      check ((tables.map (·.2)).eraseDups == ["lr3_evidence", "lr3_workspace"]) s!"two partitions: {tables}"
      for (table, schema) in tables do
        let found ← placement url table
        check (found == some schema) s!"postgres: {table} is in schema {schema} (found {found})"
      IO.println s!"PASS: postgres: each partition in its own schema ({tables.length} tables)"
    collected out service label


/-! ### Accounts: the signed-in profile resolved on SQLite and on PostgreSQL -/

def origin := "http://127.0.0.1:8080"

/-- Cookies a reply sets, as one `Cookie` header value. -/
def cookieHeader (reply : LeanApi.Test.Reply) : String :=
  "; ".intercalate ((reply.headers.filter (·.1 == "set-cookie")).map fun (_, value) => (value.splitOn ";").headD "")

/-- Sign up in cookie mode (as a browser does) and add one note: the session cookie. -/
private def signUpWithNote (service : Service) (name : String) : IO String := do
  let body := (Json.mkObj [("name", .str name), ("email", .str s!"{name}@example.com"),
    ("password", .str "correct horse battery staple")]).compress
  let signedUp ← LeanApi.Test.request service "POST" "/sign-up" [("Origin", origin)] body
  let cookie := cookieHeader signedUp
  let some csrf := signedUp.header? "x-leanapp-auth-csrf"
    | throw (IO.userError s!"FAIL: sign-up {name}: {signedUp.status} {signedUp.body}")
  let note ← LeanApi.Test.request service "POST" "/notes" [("Cookie", cookie), ("Origin", origin),
    ("x-csrf-token", csrf)] (Json.mkObj [("text", .str s!"{name}'s note")]).compress
  check (note.status == 200) s!"add a note for {name}: {note.status} {note.body}"
  return cookie

private def bootstrap (reply : LeanApi.Test.Reply) : IO Json := do
  let marker := "<script type=\"application/json\" id=\"leanapp-bootstrap\">"
  let some rest := (reply.body.splitOn marker)[1]? | throw (IO.userError "FAIL: no bootstrap")
  IO.ofExcept (Json.parse ((rest.splitOn "</script>").headD ""))

def accounts (out : System.FilePath) (postgresUrl : Option String) : IO Unit := do
  let label := if postgresUrl.isSome then "postgres" else "sqlite"
  let config : AppConfig ← match postgresUrl with
    | some url => do admin url ["DROP SCHEMA IF EXISTS \"lr3_accounts\" CASCADE"]; pure { postgresUrl := some url }
    | none => do
      let database := out / "accounts.sqlite"
      if ← database.pathExists then IO.FS.removeFile database
      pure { database }
  AccountsFixture.server.withService out config (postgres := { schema := some "lr3_accounts" })
    (shell := { renderHtml := true, pageCache := .publicETag 60 }) fun service => do
    let ada ← signUpWithNote service "ada"
    let bo ← signUpWithNote service "bo"
    let page := fun (cookie : Option String) =>
      LeanApi.Test.get service "/notes" (("accept", "text/html") :: (cookie.map ("cookie", ·)).toList)
    let mine ← page (some ada)
    let data ← bootstrap mine
    check (mine.status == 200 && mine.body.contains "<li>ada&#x27;s note</li>" || mine.body.contains "<li>ada's note</li>")
      s!"{label}: the session's own note is rendered: {mine.status}"
    check (!mine.body.contains "bo's note" && !mine.body.contains "bo&#x27;s note") s!"{label}: never another profile's note"
    check (mine.header? "cache-control" == some "private, no-store" && (mine.header? "etag").isNone)
      s!"{label}: account pages are private"
    check ((data.getObjValD "actor") == toJson (1 : Nat) && (data.getObjValD "csrfCookie") != .str "")
      s!"{label}: the profile and the CSRF cookie name hydrate: {data.compress}"
    let preloaded := match data.getObjValD "preloaded" with | .arr entries => entries | _ => #[]
    check (preloaded.size == 1) s!"{label}: the owner's read is preloaded"
    let other ← page (some bo)
    check ((other.body.contains "<li>bo&#x27;s note</li>" || other.body.contains "<li>bo's note</li>") &&
      !other.body.contains "ada") s!"{label}: the second profile sees only its own note"
    let anonymous ← page none
    check (anonymous.status == 200 && !anonymous.body.contains "note</li>" && anonymous.body.contains "Loading…" &&
      ((← bootstrap anonymous).getObjValD "preloaded") == .arr #[] &&
      anonymous.header? "cache-control" == some "private, no-store") s!"{label}: anonymous reads nothing"
    let forged ← page (some "leanapp_session=not-a-session")
    check (forged.status == 401) s!"{label}: a dead session is refused like the api refuses it ({forged.status})"
  IO.println s!"PASS: {label}: account pages resolve the session's profile and preload its owner-only reads"

/-! ### Serving over loopback -/

def serve (out : System.FilePath) (port : UInt16) (postgresUrl : Option String) : IO Unit :=
  withServed out postgresUrl fun service => do
    IO.println s!"serving on 127.0.0.1:{port}"
    (← IO.getStdout).flush
    serveDrained service { host := "127.0.0.1", port } 2000

end CollectChecks

def main (args : List String) : IO UInt32 := do
  match args with
  | ["emit", out] =>
    CollectFixture.server.emitClient out
    return 0
  | "native" :: out :: rest =>
    CollectChecks.native out rest.head?
    CollectChecks.accounts out rest.head?
    return 0
  | "serve" :: out :: port :: rest =>
    let some port := port.toNat? | throw (IO.userError "invalid port")
    CollectChecks.serve out (UInt16.ofNat port) rest.head?
    return 0
  | _ =>
    IO.eprintln "usage: leanreact_collect_checks emit <out> | native <out> [postgres-url] | serve <out> <port> [postgres-url]"
    return 2
