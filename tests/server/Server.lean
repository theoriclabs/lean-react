import LeanReactServer.DbApiAdapter
import LeanApi.Runtime.TestClient

namespace Wave4Pages
open LeanReact LeanReact.Domain LeanApi.Core LeanDb.Model Ontology

structure Card where
  label : String
  deriving Entity

structure Note where
  label : String
  deriving Entity

structure CardView where
  key : Nat
  label : String
  deriving Domain

private def firstCard : Option (Ref Card) := (Ref.parse "1").toOption

def readCard (key : Nat) : ReadOp Empty CardView := do
  let card ← match firstCard with
    | some ref => Card.find ref
    | none => pure none
  return ⟨key, (card.map (·.label)).getD "No card"⟩

def appendCard : Op Empty Unit := do
  discard <| Card.insert { label := "Added" }

def info : ReadOp Empty String := do
  let note ← match (Ref.parse (T := Note) "1").toOption with
    | some ref => Note.find ref
    | none => pure none
  return (note.map (·.label)).getD "Independent"

def api : Api := [get "/cards/:key" readCard, post "/cards" appendCard, get "/info" info]

def cardEndpoint := get "/cards/:key" readCard
def infoEndpoint := get "/info" info
def appendEndpoint := post "/cards" appendCard

def pageBody : Component Nat := Component.named "CardPage" <| component fun key => do
  let ctx ← useContext appContext "fixture.actor"
  let (card, _) ← useLoad cardEndpoint { key }
  let (info, _) ← useLoad infoEndpoint ()
  let cardView := match card with
    | .ready value _ => DOM.p {
        id := some "card"
        className := some "card"
        style := #[(.backgroundColor, "rgb(1, 2, 3)")]
        data := #[("label", value.label)] }
        #[text (toString value.key), text ": ", text value.label]
    | _ => DOM.p { id := some "card" } #[text "Loading card"]
  pure <| DOM.div {} #[
    DOM.p { id := some "actor" } #[text (ctx.actor.getD "anonymous")],
    cardView,
    DOM.p { id := some "info" } #[text (match info with | .ready value _ => value | _ => "Loading info")],
    DOM.button { onPress := some (endpointCall appendEndpoint (fun _ => pure ()) nofun) } #[text "Add"]]

def page (key : Nat) := element pageBody key

def app : App where
  api := api
  pages := ["/cards/:key" ==> page, "/plain" ==> DOM.p {} #[text "Plain"]]
end Wave4Pages

app% Wave4Pages.server where app := Wave4Pages.app

namespace ServerChecks
open Lean LeanApi LeanApi.Native LeanDb LeanReactServer Ontology

structure StoredCard where
  label : String
  deriving LeanDb.Entity

schema% Database := StoredCard

private def entity := LeanDb.Model.Invalidation.entityName Wave4Pages.Card
private def independentEntity := LeanDb.Model.Invalidation.entityName Wave4Pages.Note
private def target := "/cards/9007199254740993"
private def initialLabel := "</script><img onerror=\"x\">&\nFirst"
private def htmlAccept := [("accept", "text/html")]

private def check (ok : Bool) (label : String) : IO Unit :=
  unless ok do throw (IO.userError label)

private def must (result : Except E A) : IO A :=
  IO.ofExcept (result.mapError fun _ => IO.userError "fixture operation failed")

private def proofRead (input : Wave4Pages.readCard.Input) :
    Read Database (Contract.CallResult Wave4Pages.CardView Empty) := do
  let row ← .get StoredCard ⟨1⟩
  return .ok ⟨input.key, (row.map (·.val.label)).getD "No card"⟩

private def preload (db : DbPreload Database) (page : PageRequest Unit) :
    IO (List LeanReact.Domain.QueryCacheEntry) := do
  -- The page uses the same typed input and read as its proved JSON route.
  let some key := (page.params.lookup "key").bind String.toNat? | return []
  let input : Wave4Pages.readCard.Input := { key }
  let card ← preloadQuery page Wave4Pages.cardEndpoint input (db.run (proofRead input))
  let info ← preloadQuery page Wave4Pages.infoEndpoint () (db.run (pure (.ok "Independent")))
  let differentAuthority ← preloadQuery { page with actorKey := some "42" } Wave4Pages.infoEndpoint ()
    (db.run (pure (.ok "another actor's data")))
  return card.toList ++ info.toList ++ differentAuthority.toList

private def revisions (db : DbPreload Database) : Http.RevisionSource where
  cacheNamespace := "wave4-fixture"
  read entities := do
    let result ← db.run <| entities.mapM fun name => (name, ·) <$> Read.entityRevision name
    return result.toOption

open Std Std.Http Std.Http.Internal Std.Async in
private def observe (service : Service) (commit : IO Unit)
    (released : Option (Std.CloseableChannel Unit) := none) : IO Unit := do
  let (client, server) ← Mock.new
  let handler := Std.Http.Server.Handler.ofFn fun request => do
    let req ← match decodeHead request.line none with
      | .ok req => pure req
      | .error _ => throw (IO.userError "invalid fixture request")
    let reply ← service.app req
    reply.toStd (some (← ContextAsync.getContext)) (heartbeatMs := 25)
  Async.block <| ContextAsync.run do
    let waitFor := fun (marker : String) (initial : String) => do
      let mut received := initial
      while (received.splitOn marker).length == 1 do
        let timer ← Selector.sleep 2000
        let bytes ← Selectable.one #[
          .case client.getRecvChan.recvSelector pure,
          .case timer (fun _ => throw (IO.userError s!"timed out waiting for {marker}: {received}"))]
        let some bytes := bytes | throw (IO.userError "invalidation stream ended early")
        received := received ++ (String.fromUTF8? bytes).getD ""
      pure received
    let connection ← ContextAsync.async <| Std.Http.Server.serveConnection server handler
      { lingeringTimeout := 1000, generateDate := false }
    try
      client.send s!"GET /_lean/events?entities={Url.percentEncode entity} HTTP/1.1\r\nHost: test\r\nAccept: text/event-stream\r\n\r\n".toUTF8
      let initial ← waitFor s!"\"entity\":\"{entity}\",\"revision\":1" ""
      commit
      discard <| waitFor s!"\"entity\":\"{entity}\",\"revision\":2" initial
      client.close
      if let some released := released then
        let timer ← Selector.sleep 2000
        Selectable.one #[
          .case released.recvSelector fun value => check value.isSome "subscription cleanup missing",
          .case timer (fun _ => throw (IO.userError "disconnected subscription was not released"))]
      await connection
    finally
      client.close
      ContextAsync.cancel .cancel

def sqlite (out : System.FilePath) : IO Unit := do
  let codecs ← must Contract.Http.codecs
  let binding := route_binding% get "/cards/:key" Wave4Pages.readCard.operation
  let .ok entry := DbContractEntry.publicQuery (s := Database) codecs binding
    Wave4Pages.readCard.operation.contract nofun proofRead [entity]
    | throw (IO.userError "proved query publication failed")
  let unchanged := DbEndpoint.get (s := Database) "/unchanged"
    (pure (⟨"original route"⟩ : LeanApi.Text) : Read Database LeanApi.Text)
  let .ok contract := DbContractApp.create [entry] [unchanged]
    | throw (IO.userError "proved app publication failed")
  let _ := entry.endpoint.prog_denote
  let _ := contract.toDbApi.toApi.step_safe
  let token ← Tokens.generate
  let dc ← DbConns.open (out / s!"proof-{token}.sqlite") (IsSchema.specs Database) 1
  try
    let first ← must (← must (← dc.writer.run <| LeanDb.withTransaction do
      let row ← LeanDb.insert StoredCard ⟨initialLabel⟩
      discard <| LeanDb.RevisionStore.bump entity
      pure row))
    let notifications ← Std.CloseableChannel.new (α := Http.EntityRevision) none
    let released ← Std.CloseableChannel.new (α := Unit) (some 1)
    let invalidations : Http.InvalidationEvents := {
      publicEntities := [entity, independentEntity]
      feed.subscribe := fun _ names => do
        check (names == [entity]) "SSE accepted an unexpected entity"
        return {
          recv := notifications.sync.recv
          close := do
            notifications.close
            discard <| released.trySend () } }
    let wrapped : DbPagesApp Database := {
      native := contract
      browser := Wave4Pages.server.browser
      preloads := [("/cards/:key", preload)]
      http := fun dc => { revisions := some (revisions dc.preload), invalidations := some invalidations } }
    let service := wrapped.service dc out (shell := { renderHtml := true })
    let html ← Test.get service target htmlAccept
    let wire ← Test.get service target [("accept", "application/json")]
    let original ← Test.get (contract.service dc) target
    let ranked ← Test.get service target [("accept", "text/html;q=0.2, application/json;q=0.9")]
    let manifest ← Test.get service "/api/manifest"
    check (html.status == 200 && html.header? "vary" == some "Accept" &&
      html.header? "cache-control" == some "private, no-store" && (html.header? "etag").isNone)
      "private negotiated HTML is missing"
    check (wire.status == 200 && wire.body == original.body && ranked.body == original.body &&
      wire.header? "vary" == some "Accept") "proved GET response or negotiation changed"
    check ((← Test.get service "/unchanged").body == "original route") "the unannotated proved route changed"
    check (manifest.json? == some contract.manifest) "the mounted manifest changed"
    check (html.body.contains "data-leanapp-rendered" && html.body.contains "9007199254740993" &&
      html.body.contains "background-color:rgb(1, 2, 3)" && html.body.contains "&lt;/script&gt;" &&
      html.body.contains "\\u003c/script\\u003e" && !html.body.contains "<img onerror=" &&
      !html.body.contains "another actor's data")
      "escaped reference markup or exact preload is missing"
    IO.FS.writeFile (out / "page.html") html.body
    wrapped.emitClient (out / "proved")
    check ((← IO.FS.readFile (out / "proved" / "manifest.json")) == contract.manifest.compress)
      "the emitted proved manifest changed"
    emitBrowser Wave4Pages.server.native.emitClient Wave4Pages.server.browser [] out
    let publicShell : Shell := { pageCache := .publicETag 60, assetCache := .publicETag 120 }
    let cacheable := wrapped.service dc out (shell := publicShell)
    let page ← Test.get cacheable target htmlAccept
    IO.FS.writeFile (out / "page-shell.html") page.body
    let some tag := page.header? "etag" | throw (IO.userError "missing page ETag")
    let conditional ← Test.get cacheable target (("if-none-match", s!"\"unrelated\", W/{tag}") :: htmlAccept)
    check (page.header? "cache-control" == some "public, max-age=60" && conditional.status == 304 &&
      conditional.header? "vary" == some "Accept" && conditional.header? "etag" == some tag &&
      conditional.body.isEmpty) "HTML validators did not preserve negotiation"
    check ((← Test.get cacheable target [("if-none-match", tag)]).status == 200)
      "HTML ETag was reused for JSON"
    IO.FS.writeFile (out / "app.mjs") "export const fixture = 1"
    let privateAsset ← Test.get service "/assets/app.mjs"
    let asset ← Test.get cacheable "/assets/app.mjs"
    let some assetTag := asset.header? "etag" | throw (IO.userError "missing asset ETag")
    check (privateAsset.header? "cache-control" == some "private, no-store" &&
      (privateAsset.header? "etag").isNone && asset.header? "cache-control" == some "public, max-age=120" &&
      (← Test.get cacheable "/assets/app.mjs" [("if-none-match", assetTag)]).status == 304)
      "asset caching is not opt-in or misses its validator"
    check ((← Test.get service "/_lean/events?entities=private").status == 401) "events exposed an unlisted entity"
    observe service (do
      let revision ← must (← must (← dc.writer.run <| LeanDb.withTransaction do
        discard <| LeanDb.update first (StoredCard.mk "Second")
        LeanDb.RevisionStore.bump entity))
      discard <| notifications.trySend { entity, revision }) (some released)
    let changed ← Test.get cacheable target (("if-none-match", tag) :: htmlAccept)
    let updated ← Test.get service target
    check (changed.status == 200 && changed.header? "etag" != some tag && changed.body.contains "Second" &&
      updated.body.contains "Second")
      "new revision did not change the page representation"
  finally dc.close
  IO.println "PASS: proved SQLite routes, same-pool preload, reference HTML, conditional GET, SSE and cleanup"

private def publicPreload (data : PublicData Wave4Pages.server.api.Database)
    (page : PageRequest Unit) : IO (List LeanReact.Domain.QueryCacheEntry) := do
  let some key := (page.params.lookup "key").bind String.toNat? | return []
  let ref ← must (Ontology.Ref.parse (T := Wave4Pages.Card) "1")
  let storage : LeanDb.Native.EntityStorage Wave4Pages.server.api.Database Wave4Pages.Card :=
    LeanDb.Native.HasEntityStorage.storage
  let card ← preloadQuery page Wave4Pages.cardEndpoint { key } do
    let result ← data.runQuery <| LeanDb.Model.Program.request (.find storage ref)
    pure <| result.map fun found => found.mapError storageFault |>.map fun row =>
      ⟨key, (row.map (·.value.label)).getD "No card"⟩
  return card.toList

def publicRunner (out : System.FilePath) (postgresUrl : Option String) : IO Unit := do
  let token ← Tokens.generate
  let native := { (Wave4Pages.server).native with postgresPublicEntities := [entity] }
  let app := { Wave4Pages.server with native, preloads := [("/cards/:key", publicPreload)] }
  let config : AppConfig := { database := out / s!"public-{token}.sqlite", postgresUrl }
  app.withService out config (fun service => do
    check ((← Test.postJson service "/cards" .null).status == 200) "public runner could not commit a model row"
    let json ← Test.get service target
    let html ← Test.get service target htmlAccept
    check (json.status == 200 && json.body.contains "Added" && html.status == 200 &&
      html.body.contains "9007199254740993<!-- -->" && html.body.contains "Added")
      "public runner's API and preload did not share a backend"
    if postgresUrl.isSome then
      check (html.body.contains "\"eventsPath\":\"/_lean/events\"" &&
        (← Test.get service "/_lean/events?entities=private").status == 401)
        "public PostgreSQL listener advertised the wrong scope"
      observe service do
        check ((← Test.postJson service "/cards" .null).status == 200)
          "public PostgreSQL runner failed to commit while subscribed") { renderHtml := true }
  IO.println s!"PASS: public {if postgresUrl.isSome then "PostgreSQL" else "SQLite"} runner and same-pool preload"

def progressClient (out : System.FilePath) : IO Unit := do
  let native := { Wave4Pages.server.native with build := fun codecs => do
    let normal ← Wave4Pages.server.native.build codecs
    let command := Wave4Pages.appendCard.operation.contract
    let binding := route_binding% post "/cards" Wave4Pages.appendCard.operation
    let streamed := TrustedAdapter.commandWithProgressAt codecs command Nat
      (fun _ _ reporter => do
        if ← reporter.emit 7 then return .ok ()
        return .error .cancelled)
      (fun _ _ _ _ => pure ()) nofun binding
    Application.create (normal.publications.map fun p =>
      if p.publicInfo.operation.identity == command.identity then streamed else p) }
  let app := { Wave4Pages.server with native }
  let client := out / "progress"
  app.emitClient client
  let generated ← IO.FS.readFile (client / "operations.mjs")
  let manifest ← IO.FS.readFile (client / "manifest.json")
  check (generated.contains "decodeProgress:" && manifest.contains "\"progress\":")
    "the public server's generated client lost the published progress schema"
  IO.println "PASS: public server client emits its advertised progress codec"

end ServerChecks

def main (args : List String) : IO Unit := do
  let out : System.FilePath := args.headD ".lake/leanreact-browser/Wave4Pages.server"
  IO.FS.createDirAll out
  ServerChecks.sqlite out
  ServerChecks.publicRunner out none
  ServerChecks.progressClient out
  let postgresUrl ← IO.getEnv "LEANREACT_TEST_PG_URL"
  if let some url := postgresUrl.or args[1]? then ServerChecks.publicRunner out (some url)
