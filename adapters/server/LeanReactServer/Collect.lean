import LeanReact.Domain
import LeanApi.Native

/-! # SSR collect mode on the server (LR-3)

A page of an `App` says what it reads by rendering it (`LeanReact.Domain.Collect`): `useView`
records each `(operation, input)`, and under `page … (prefetch := .allTabs)` `tabs` records every
option's input too, with the cursor reset. `collectPreloads` answers each recorded read through
the api's own published route, in process:

* it builds the GET request the generated browser client sends for that input
  (`ReadRoute.target`: the same path segments and query parameters as `LeanContract/Fetch.mjs`);
* the request carries the page request's own credentials (`readRequest`: its session cookie,
  bearer token or gateway headers), so the read runs as the same actor;
* a `{"ok": v}` reply becomes the browser cache entry for exactly that input
  (`queryCacheKey`), which the final render and the browser's hydration both read.

So a read during SSR is the read over HTTP: the same actor, audience, owner isolation, backend
(SQLite or PostgreSQL), cache policy and `503 storage.version_ahead`. A read that fails is left
to the browser, which shows the failure (for example "Sign in to see this.").

Reads that depend on loaded data are found by the next pass (at most `passes`, 3 by default).
Two views claiming one URL key fail the page with the keys: the server never drops either
view's reads silently. -/

namespace LeanReactServer
open Lean LeanApi LeanApi.Core LeanReact.Domain

/-- A published GET query of an `App`'s api, as the server answers it in process. -/
structure ReadRoute where
  identity : Contract.OperationId
  /-- The route template (`/views/run/:id`). -/
  path : String
  /-- Its `:name` input fields, in path order. -/
  params : List String
  queryParams : List Contract.Http.QueryParameter := []
  /-- The entities it reads (`FlowMetadata`): the cache entry's invalidation scope, exactly as
  the browser's `useView`/`useLoad` computes it. -/
  entities : List String := []
  /-- Its declared audience (`publish .public …`), if any. -/
  audience : Option Audience := none

/-- The GET queries of an app's api: what SSR collect mode can answer. -/
def readRoutes (app : LeanReact.Domain.App) : List ReadRoute :=
  app.api.filterMap fun entry =>
    let endpoint := entry.endpoint
    if endpoint.kind == .query && endpoint.method == .get then
      some { identity := entry.identity, path := endpoint.path, params := endpoint.pathParams,
             queryParams := endpoint.queryParams,
             entities := operationReadEntities endpoint.operation.metadata,
             audience := endpoint.audience }
    else none

/-! ## The request the browser would send -/

/-- A path segment's or query parameter's text, as `Fetch.mjs`'s `scalarText`: strings,
booleans and integers only. -/
private def scalarText : Json → Option String
  | .str text => some text
  | .bool value => some (if value then "true" else "false")
  | .num n => if n.exponent == 0 then some (toString n.mantissa) else none
  | _ => none

/-- An optional query parameter's value: `some v` is `v`; `none` (and `null`) leave it out. -/
private def presentOptional (value : Json) : Option Json :=
  match value with
  | .null => none
  | _ => match value.getObjVal? "tag", value.getObjVal? "value" with
    | .ok (.str "some"), .ok inner => some inner
    | .ok (.str "none"), _ => none
    | _, _ => some value

/-- The request target the generated client sends for `input` (`createHttpClient` in
`LeanContract/Fetch.mjs`): each `:name` segment is that field's text, percent-encoded; each
query parameter is its field's text (an optional one unwrapped from `some`, and left out when it
is `none`), sorted by name. `none` when the input does not fit the route, as the browser's call
would fail to encode. -/
def ReadRoute.target (route : ReadRoute) (input : Json) : Option String := do
  let field := fun (name : String) => (input.getObjVal? name).toOption
  let segments ← (pathSegments route.path).mapM fun segment =>
    match segmentParameter? segment with
    | none => some segment
    | some name => do
      let text ← (field name).bind scalarText
      guard (text != "" && text != "." && text != "..")
      pure (Contract.Http.percentEncode text)
  let query ← route.queryParams.foldlM (init := ([] : List (String × String))) fun query param => do
    let value := if param.optional then (field param.name).bind presentOptional else field param.name
    match value with
    | none | some .null => if param.optional then pure query else none
    | some value =>
      let text ← scalarText value
      if let some allowed := param.enumValues? then guard (allowed.contains text)
      pure (query ++ [(param.name, text)])
  let sorted := query.mergeSort fun a b => compare a.1 b.1 != .gt
  let search := "&".intercalate (sorted.map fun (name, text) =>
    Contract.Http.percentEncode name ++ "=" ++ Contract.Http.percentEncode text)
  pure ("/".intercalate segments ++ (if search.isEmpty then "" else "?" ++ search))

/-- Headers a read must not inherit from its page: the page's media preference, validators and
body framing. Everything else (cookies, `authorization`, gateway identity headers, forwarding
headers) is kept, so the read runs as the page's actor. -/
private def pageOnlyHeaders : List String :=
  ["accept", "if-none-match", "if-modified-since", "if-match", "if-unmodified-since", "if-range",
   "range", "content-type", "content-length", "transfer-encoding", "expect"]

/-- The in-process GET for `target`, made on behalf of `page`'s caller. -/
def readRequest (page : Req) (target : String) : Req :=
  let headers := (page.headers.filter fun (name, _) => !pageOnlyHeaders.contains name) ++
    [("accept", "application/json")]
  { Req.mk' .get target headers with remoteAddr := page.remoteAddr, locals := page.locals }

/-- The output wire value of a successful reply: the `{"ok": v}` envelope of a plain route, or a
Contract `success` reply. Anything else (a failure, a stream) is `none`. -/
def replyValue? (reply : Res) : Option Json := do
  guard (reply.status == 200 && reply.stream.isNone)
  let json ← (String.fromUTF8? reply.body).bind fun text => (Json.parse text).toOption
  match json.getObjVal? "ok" with
  | .ok value => pure value
  | .error _ => match json.getObjVal? "tag", json.getObjVal? "value" with
    | .ok (.str "success"), .ok value => pure value
    | _, _ => none

/-- A reply every caller may share: its `Cache-Control` says `public`. -/
def sharedReply (reply : Res) : Bool :=
  match reply.header? "cache-control" with
  | some value =>
    let directives := (value.splitOn ",").map (·.trimAscii.toString.toLower)
    directives.contains "public" && !directives.contains "private" && !directives.contains "no-store"
  | none => false

/-! ## Collect passes -/

/-- What SSR collect mode preloaded for one page request. -/
structure Collected where
  /-- Every cache entry, the page's given ones first. -/
  entries : List QueryCacheEntry := []
  /-- Every read the page made is one every caller may share (a `.public` route whose reply
  says `public`). A page is never more cacheable than the reads it embeds: an `.ownerOnly` or
  `.authenticated` read, a private reply, or a failed read makes it private. -/
  shared : Bool := true
  /-- How many distinct reads the passes recorded. -/
  reads : Nat := 0

/-- SSR collect mode for one page request (see the module documentation). `view` is the app's
native view; `props` its props for this request (location, actor, any preloads already given);
`dispatch` answers the api's routes in process. The error is the URL keys two views claim. -/
def collectPreloads (view : AppProps → LeanReact.Element) (props : AppProps) (routes : List ReadRoute)
    (dispatch : Req → IO Res) (page : Req) (passes : Nat := 3) :
    IO (Except (List String) Collected) := do
  let actor := props.actor
  let shared ← IO.mkRef true
  let count ← IO.mkRef 0
  let run : CollectedRead → IO (Option QueryCacheEntry) := fun read => do
    count.modify (· + 1)
    let some route := routes.find? (·.identity == read.operation)
      | shared.set false; return none
    let key := queryCacheKey actor 0 read.operation read.input route.entities
    if props.preloaded.any (·.key == key) then return none
    let some target := route.target read.input
      | shared.set false; return none
    let reply ← try dispatch (readRequest page target) catch _ => pure (Res.text "read failed" 500)
    unless route.audience.all (· == .public) && sharedReply reply do shared.set false
    let some value := replyValue? reply | return none
    return some ⟨key, queryAuthorityKey actor 0, route.entities, value⟩
  let render := fun (entries : List QueryCacheEntry) (sink : CollectSink) =>
    view { props with preloaded := props.preloaded ++ entries, collect := some sink }
  match ← Collect.preload render run props.location passes with
  | .error keys => return .error keys
  | .ok entries =>
    return .ok { entries := props.preloaded ++ entries, shared := ← shared.get, reads := ← count.get }

/-- The diagnostic for a page whose views claim one URL key: what is wrong and how to fix it. -/
def overlapDiagnostic (path : String) (keys : List String) : String :=
  s!"LeanReact SSR collect failed for {path}: views on this page share the URL parameters " ++
  s!"{", ".intercalate keys}. Give one view a `search` prefix, e.g. `useView api.X (search := \"x\")`."

end LeanReactServer
