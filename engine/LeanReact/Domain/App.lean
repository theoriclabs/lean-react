import LeanReact.Domain.View
import LeanReact.Domain.Render
import LeanReact.Router
import LeanContract.Transport
import LeanApi.Core

/-! # Pages built from typed endpoints (DDD-LR-06)

```
def registerPage : Element :=
  form api.register
    (onSuccess := fun _ => navigate "/books")
    (onError := fun
      | .alreadyRegistered => fieldError "email" "This email already has an account.")

def borrowButton (book : Ref Book) : Action Unit :=
  call (api.borrow book)
    (onError := fun
      | .notFound    => notice "No such book."
      | .unavailable => notice "This book is on loan.")

def bookPage (book : Ref Book) : Element :=
  load (api.getBook book)
    (onError := fun | .notFound => DOM.p {} #[text "No such book."])
    fun page => bookView page (borrowButton book)

def loansPage : Element :=
  load api.myLoans (onError := nofun) render   -- the view derived from the output type

def app : App where
  api   := api
  pages := [ "/register" ==> registerPage, "/books/:book" ==> bookPage ]
```

Pages over published views (LR-2) are declarative: a `Hook Element` body reads views with
`useView` (`LeanReact.Domain.Declarative`), and `page path body (prefetch := …)` registers it.
`path ==> body` is sugar for `page path body`.

* `form`, `call` and `load` take a typed `Endpoint I E O` (`api.register`, or `api.borrow book`
  with its path fields given), so `onError` handles exactly `E`. It is always required; an
  endpoint whose error type is `Empty` uses `(onError := nofun)`.
* A form has one editor per body field. Path fields are given (`api.borrow book`) or bound by
  name from the page route; the actor is never an editor.
* An endpoint whose only argument is the actor (`def projects (me : SignedIn) : ReadOp E α`)
  has `Input := Unit`, a record with no fields: `load api.projects (onError := …) render` works.
* `call` is an ordinary `Action Unit` (a button's `onPress`), and `navigate` an ordinary action:
  both act on the mounted `App` (one per document, like the browser's location).
* A page's path parameters are its arguments, in path order (`"/books/:book" ==> bookPage`).
* `load` scopes its data by endpoint, given fields, signed-in actor and auth generation: a scope
  change drops the old value at once, and a late reply for an older scope never shows. A
  successful command run from the app reloads the page's data (DDD-LR-04), and the page keeps
  showing its last value (and its component state) until the new one arrives. -/

namespace LeanReact.Domain
open LeanDb.Model LeanApi.Core Ontology

/-! ## The client as a wire transport -/

/-- The JSON-level operation with a given identity: codecs are the identity on wire values. -/
private def rawOperation (kind : Contract.OperationKind) (identity : Contract.OperationId) :
    Validation (Contract.Operation kind WireValue WireValue WireValue) :=
  let raw : Codec WireValue := ⟨.named ⟨"leanreact", "Json"⟩ "raw/1" .unit, id, .ok⟩
  Contract.Operation.create kind identity raw raw raw

private def frameworkOnly : Contract.CallError ε → Contract.CallError Empty
  | .domain _ => .protocol { code := "app.domain_as_framework" }
  | .unauthenticated => .unauthenticated
  | .forbidden => .forbidden
  | .transport value => .transport value
  | .protocol value => .protocol value
  | .decode value => .decode value
  | .incompatible value => .incompatible value
  | .cancelled => .cancelled

/-- A client as a monomorphic wire transport, so it can travel in a context (an `Interpreter`
quantifies over types). Each call is re-typed at its endpoint by the endpoint's codecs. -/
def wireTransport (client : Contract.Interpreter Action) : Contract.Transport Action where
  send request := do
    match rawOperation request.kind request.operation with
    | .error errors => pure (.error (.decode errors))
    | .ok operation =>
      pure <| match ← client.call operation request.input with
        | .ok value => .ok (.success value)
        | .error (.domain value) => .ok (.domainError value)
        | .error failure => .error (frameworkOnly failure)

/-! ## The mounted app -/

/-- What event handlers (`call`, `navigate`) act on: the mounted `App`. -/
structure AppRuntime where
  shell : ShellProps
  transport : Contract.Transport Action
  /-- Show a message that is not about one form field. -/
  notify : String → Action Unit
  /-- After a successful command: reload the page's data (all loads, or scoped to entities). -/
  invalidate : Action Unit
  invalidateEntities : List String → Action Unit := fun _ => invalidate
  replace : String → Action Unit := shell.replace

initialize appRuntimeCell : IO.Ref (Option AppRuntime) ← IO.mkRef none

/-- Install (or, with `none`, remove) the mounted app. Browser: an intrinsic. -/
def installAppRuntime (runtime : Option AppRuntime) : Action Unit := ⟨appRuntimeCell.set runtime⟩

/-- The mounted app, if any. Browser: an intrinsic. -/
def currentAppRuntime : Action (Option AppRuntime) := ⟨appRuntimeCell.get⟩

/-- Entities written by a published operation's metadata (`command`-effect nodes with an entity). -/
def operationWriteEntities (metadata : FlowMetadata) : List String :=
  metadata.writeEntities

/-- Entities read (or touched) by a published operation's metadata. -/
def operationReadEntities (metadata : FlowMetadata) : List String :=
  metadata.readEntities

private def entityVersion (versions : List (String × Nat)) (entity : String) : Nat :=
  match versions.find? (·.1 == entity) with
  | some (_, v) => v
  | none => 0

private def bumpEntityVersions (versions : List (String × Nat)) (entities : List String) :
    List (String × Nat) :=
  entities.foldl (fun acc entity =>
    if acc.any (·.1 == entity) then
      acc.map fun (name, v) => if name == entity then (name, v + 1) else (name, v)
    else acc ++ [(entity, 1)]) versions

private def scopeVersions (commands : Nat) (versions : List (String × Nat)) (entities : List String) :
    String :=
  let tail := String.intercalate "," (entities.map fun e => e ++ "=" ++ toString (entityVersion versions e))
  toString commands ++ (if tail.isEmpty then "" else "|" ++ tail)

inductive NavMode where
  | replace | push

structure QueryCacheEntry where
  key : String
  authority : String
  entities : List String
  value : WireValue

private structure QueryCache where
  queries : List QueryCacheEntry := []
  commands : Nat := 0
  entityVersions : List (String × Nat) := []

/-- Which reads a page's SSR collect pass records: the reads it makes (`.current`), or also the
read of every `tabs` option, with its cursor reset (`.allTabs`). -/
inductive Prefetch where
  | current
  | allTabs
  deriving BEq, Repr

/-- A read recorded by an SSR collect pass: the published operation and its encoded input. -/
structure CollectedRead where
  operation : Contract.OperationId
  input : WireValue
  deriving BEq

/-- Where an SSR collect pass (LR-3) sends what a page would read. Set only on the server, for a
collect render whose effects are committed (`LeanReact.Domain.Collect.pass`); loads never fetch
while it is set. -/
structure CollectSink where
  /-- One read: each `useView`'s current input and, under `prefetch := .allTabs`, each tab's. -/
  read : CollectedRead → Action Unit
  /-- The URL keys a view reads and writes (its query parameters, under its `search` prefix). -/
  claim : Contract.OperationId → List String → Action Unit := fun _ _ => pure ()

/-- URL keys claimed by more than one view, in first-claim order. Two views on one page must not
share a key: give one a `search` prefix (`useView api.KernelCatalog (search := "bank")`). -/
def searchOverlaps (claims : List (List String)) : List String :=
  let all := claims.flatMap id
  (all.filter fun key => (claims.filter (·.contains key)).length > 1).eraseDups

/-- What `App` provides to its pages while rendering. -/
structure AppContext where
  shell : Option ShellProps := none
  transport : Option (Contract.Transport Action) := none
  requestTransport : Option (ResourceRequest → Contract.Transport Action) := none
  /-- The signed-in profile, part of every page scope. -/
  actor : Option String := none
  /-- `:name` parameters of the matched page route, raw. -/
  params : List (String × String) := []
  /-- Successful un-scoped commands so far; loads reload when a relevant version moves. -/
  commands : Nat := 0
  /-- Per-entity mutation counters derived from endpoint metadata. -/
  entityVersions : List (String × Nat) := []
  invalidateEntities : List String → Action Unit := fun _ => pure ()
  location : String := "/"
  updateSearch : String → Option String → NavMode → Action Unit := fun _ _ _ => pure ()
  queries : List QueryCacheEntry := []
  rememberQuery : QueryCacheEntry → Action Unit := fun _ => pure ()
  forgetQuery : String → Action Unit := fun _ => pure ()
  streamTransport : Option (ResourceRequest → (WireValue → Action Unit) → Contract.Transport Action) := none
  watchReads : List String → Action (Action Unit) := fun _ => pure (pure ())
  /-- Replace several search parameters in one history entry (`none` removes one). -/
  updateSearchAll : List (String × Option String) → NavMode → Action Unit := fun _ _ => pure ()
  /-- Claim URL keys for a mounted view; returns the release. Overlapping claims show an alert. -/
  claimSearch : List String → Action (Action Unit) := fun _ => pure (pure ())
  /-- The gateway's sign-in path (`signInLink`). -/
  signInPath : String := "/sign-in"
  /-- SSR collect mode (LR-3): set only for a server's collect pass. -/
  collect : Option CollectSink := none
  /-- The matched page's prefetch policy (`page … (prefetch := .allTabs)`). -/
  prefetch : Prefetch := .current
  deriving TypeName

def AppContext.invalidateFor (app : AppContext) (entities : List String) : Action Unit :=
  app.invalidateEntities entities

def appContext : Context AppContext := createContext "LeanReact.Domain.AppContext" {}

/-- A value's wire tag: an enum constructor's name (`H200`), a string, or a number's digits. -/
def wireTag [Wire F] (value : F) : String :=
  match (Wire.codec (α := F)).encode value with
  | .str text => text
  | .num n => if n.exponent == 0 then toString n.mantissa else ""
  | .bool flag => if flag then "true" else "false"
  | wire => match wire.getObjVal? "tag" with | .ok (.str tag) => tag | _ => ""

/-- How `useSearchParam` carries a value in the address: its LeanAPI query codec, else (a
`deriving Domain` enum) its wire tag, the same text a published view's parameter uses. -/
class SearchParam (A : Type) where
  encode : A → Option String
  decode : Option String → Except String A

instance [codec : LeanApi.Core.QueryParam A] : SearchParam A := ⟨codec.encodeQuery, codec.decodeQuery⟩

instance (priority := low) [Domain A] [Wire A] : SearchParam A where
  encode value := some (wireTag value)
  decode
    | some text => (Wire.codec (α := A)).decode (.str text) |>.mapError (·.first.code)
    | none => .error "request.missing_query_parameter"

/-- Read a typed parameter from the current page. Duplicate and invalid values use the default.
    Updating one parameter preserves the others and replaces the current history entry by default. -/
def useSearchParam [codec : SearchParam A] (key : String) (fallback : A)
    (mode : NavMode := .replace) : Hook (A × (A → Action Unit)) := do
  let app ← useContext appContext "domain.search.app"
  let values := (Query.parse (Route.split app.location).2).toList.filterMap fun (name, value) =>
    if name == key then some value else none
  let decoded := match values with
    | [] => codec.decode none
    | [value] => codec.decode (some value)
    | _ => .error "query.duplicate_parameter"
  pure (decoded.toOption.getD fallback, fun value => app.updateSearch key (codec.encode value) mode)

private def updateSearchLocation (location key : String) (value : Option String) : String :=
  let (path, search) := Route.split location
  let entries := (Query.parse search).filter (fun entry => entry.1 != key)
  let entries := match value with | some v => entries.push (key, v) | none => entries
  if entries.isEmpty then path else path ++ "?" ++ Query.encode entries

/-- Drop every listed key, then append the present ones in list order: a view's parameters keep
its endpoint's order (`?hardware=B200&order=actualNs&dir=desc`); other keys keep their place. -/
def updateSearchLocationAll (location : String) (changes : List (String × Option String)) : String :=
  let (path, search) := Route.split location
  let entries := (Query.parse search).filter (fun entry => !changes.any (·.1 == entry.1))
  let entries := changes.foldl (fun entries (key, value) =>
    match value with | some v => entries.push (key, v) | none => entries) entries
  if entries.isEmpty then path else path ++ "?" ++ Query.encode entries

def queryAuthorityKey (actor : Option String) (generation : Nat) : String :=
  wireKey (.arr #[actor.map Lean.Json.str |>.getD .null, .str (toString generation)])

private def queryScope (actor : Option String) (generation : Nat) (identity : Contract.OperationId) : String :=
  wireKeyPart (queryAuthorityKey actor generation) ++
    wireKeyPart (wireKey (.arr #[.str identity.namespaceName, .str identity.name, .str identity.version]))

/-- The cache address shared by mounted reads and server preloads. A preload uses generation
    zero and the initial (zero) command and entity versions. -/
def queryCacheKey (actor : Option String) (generation : Nat) (identity : Contract.OperationId)
    (input : WireValue) (entities : List String) (commands : Nat := 0)
    (versions : List (String × Nat) := []) : String :=
  queryScope actor generation identity ++ wireKeyPart (wireKey input) ++
    wireKeyPart (scopeVersions commands versions entities)

/-- Encode the successful result of a typed query for the initial app frame. -/
def QueryCacheEntry.preload (actor : Option String) (operation : Contract.Operation .query I O E)
    (input : I) (entities : List String) (output : O) : QueryCacheEntry :=
  ⟨queryCacheKey actor 0 operation.identity (operation.inputCodec.encode input) entities,
    queryAuthorityKey actor 0, entities, operation.outputCodec.encode output⟩

/-- Invalidate the active document's reads, ignoring work from an earlier auth generation. -/
def invalidateReadEntities (generation : Nat) (entities : List String) : Action Unit := do
  if entities.isEmpty then return
  if let some runtime ← currentAppRuntime then
    if runtime.shell.generation == generation && (← runtime.shell.currentGeneration) == generation then
      runtime.invalidateEntities entities

/-- Used outside an `App`: every call is refused as a framework failure, nothing navigates. -/
def detachedShell : Shell := {
  generation := 0
  currentGeneration := pure 0
  framework := fun _ => pure ()
  navigate := fun _ => pure ()
  refresh := pure ()
  client := ⟨fun _ _ => pure (.error (.protocol { code := "app.missing", detail := "rendered outside an App" }))⟩ }

/-- The page's shell: the app's callbacks and its client re-typed per call. -/
def AppContext.resolvedShell (app : AppContext) : Shell :=
  match app.shell, app.transport with
  | some props, some transport =>
    { toShellProps := props, client := transport.interpreter,
      requestClient := app.requestTransport.map fun factory request => (factory request).interpreter }
  | _, _ => detachedShell

/-- The JSON value of a raw route segment: references are bare integers. -/
def segmentJson (raw : String) : Lean.Json :=
  match JsonWire.decimalInt? raw with
  | some value => if toString value == raw then .num ⟨value, 0⟩ else .str raw
  | none => .str raw

/-- The endpoint's path fields: those it was given, then those bound by name from the route. -/
def endpointBindings (endpoint : Endpoint I E O) (params : List (String × String)) : Lean.Json :=
  .mkObj (endpoint.pathParams.filterMap fun name =>
    match endpoint.bound.lookup name with
    | some value => some (name, value)
    | none => (params.lookup name).map fun raw => (name, segmentJson raw))

/-- An endpoint's input from its path fields. An input with no fields (`Unit`, the input of an
endpoint whose only argument is the actor) is `()`: its codec reads `null`, not `{}`. -/
def endpointInput (codec : Codec I) (bindings : Lean.Json) : Validation I :=
  match codec.schema, bindings with
  | .unit, .obj fields => if fields.isEmpty then codec.decode .null else codec.decode bindings
  | _, _ => codec.decode bindings

/-- The path fields as scope text, e.g. `book=7` (portable; no JSON printer). -/
def bindingsText (wire : Lean.Json) : String :=
  match wire with
  | .obj fields => "&".intercalate (fields.toList.map fun (name, value) => name ++ "=" ++ pathText value)
  | _ => ""

/-- Go to `path` in the mounted app (an ordinary action, e.g. a form's `onSuccess`). -/
def navigate (path : String) : Action Unit := do
  if let some app ← currentAppRuntime then app.shell.navigate path

private def feedbackText [HasRecord I] (feedback : Feedback I) : String :=
  let fields := feedback.fields.map fun (field, message) =>
    (HasRecord.record (T := I)).fieldName field ++ ": " ++ message
  " ".intercalate (fields ++ feedback.message.toList)

/-! ## `form`, `call`, `load` -/

/-- A form over a typed endpoint: one editor per body field; path fields are given or bound
from the page route. -/
def endpointForm [HasRecord I] (endpoint : Endpoint I E O) (onSuccess : O → Action Unit)
    (onError : E → Feedback I) (label : String := "Submit") : Element :=
  let spec : FormSpec endpoint.kind I O E :=
    { operation := endpoint.operation.contract, onError, afterSuccess := onSuccess, label,
      establishesSession := endpoint.operation.metadata.establishesSession }
  let identity := endpoint.operation.contract.identity
  -- `stable:` keeps one component type per endpoint across renders (drafts survive a re-render).
  let targets := operationWriteEntities endpoint.operation.metadata
  let view : Component Unit := Component.named ("stable:LeanReact.Domain.Form/" ++ identity.namespaceName ++ "/" ++ identity.name) <|
    LeanReact.component fun _ => do
      let app ← useContext appContext "domain.form.app"
      let formShell := { app.resolvedShell with refresh := app.invalidateFor targets }
      let model ← useDomainForm spec formShell (endpointBindings endpoint app.params)
      pure (spec.render model)
  element view ()

/-- Run a typed endpoint from an event (`onPress`). Only path fields are sent, so this is for
endpoints whose other inputs are the actor. A domain error's message goes to the app's notice
region; a success runs `onSuccess`, then reloads the affected page data. A reply for an older auth
generation is ignored. -/
def endpointCall [HasRecord I] (endpoint : Endpoint I E O) (onSuccess : O → Action Unit)
    (onError : E → Feedback I) : Action Unit := do
  let some app ← currentAppRuntime | pure ()
  let contract := endpoint.operation.contract
  match endpointInput contract.inputCodec (endpointBindings endpoint []) with
  | .error errors => app.shell.framework (.decode errors)
  | .ok input =>
    let result ← app.transport.interpreter.call contract input
    if (← app.shell.currentGeneration) != app.shell.generation then return
    match result with
    | .ok output =>
      if endpoint.operation.metadata.establishesSession then app.shell.authenticationChanged
      onSuccess output
      app.invalidateEntities (operationWriteEntities endpoint.operation.metadata)
    | .error (.domain error) =>
      let feedback := onError error
      app.notify (feedbackText feedback)
      if let some path := feedback.navigation then app.shell.navigate path
    | .error failure => app.shell.framework (frameworkOnly failure)

private def reportFailure (shell : Shell) (state : ResourceState O (Contract.CallError E)) : Action Unit :=
  match state with
  | .failure _ (.loader error) => match error with
    | .domain _ => pure ()
    | other => shell.framework (frameworkOnly other)
  | .failure _ (.call failure) => shell.framework failure.toCallError
  | .failure _ (.exception message) => shell.framework (.transport ⟨"resource.exception", message⟩)
  | _ => pure ()

inductive LoadState (O E : Type) where
  | idle
  | initialLoading
  | ready (data : O) (isFetching : Bool := false)
  | failed (err : Contract.CallError E) (previous : Option O := none)

structure LoadOptions where
  keepPreviousData : Bool := true
  enabled : Bool := true

private def loadFailure : ResourceFailure (Contract.CallError E) → Contract.CallError E
  | .loader error => error
  | .call failure => failure.toCallError
  | .exception message => .transport ⟨"resource.exception", message⟩

private def loadInputWire (codec : Codec I) : Validation I → WireValue
  | .ok input => codec.encode input
  | .error _ => .null

private def previousLoadKey (scope : String) (wire : WireValue) (acrossInputs : Bool) : String :=
  if acrossInputs then scope else scope ++ wireKeyPart (wireKey wire)

private def loadEnabled (opts : LoadOptions) (input : Validation I) (kind : Contract.OperationKind) : Bool :=
  opts.enabled && input.isOk && kind == .query

private def loadCacheValue (app : AppContext) (key authority : String) (codec : Codec O) (enabled : Bool) :
    Option O :=
  if enabled then
    (app.queries.find? (fun item => item.key == key && item.authority == authority)).bind
      (fun item => (codec.decode item.value).toOption)
  else none

private def watchLoad (app : AppContext) (enabled : Bool) (reads : List String) : Action (Action Unit) :=
  if enabled && !reads.isEmpty then app.watchReads reads else pure (pure ())

private def needsFetch (enabled : Bool) (cached : Option O) : Bool :=
  enabled && cached.isNone

private def retainPrevious (opts : LoadOptions) (previousKey : String) (last : Option (String × O)) : Option O :=
  if opts.keepPreviousData then
    (last.filter (fun item => item.1 == previousKey)).map Prod.snd
  else none

private def loadPhase : ResourceState O (Contract.CallError E) → Nat × String
  | .idle => (0, "idle")
  | .loading token => (token.generation, "loading")
  | .success token _ => (token.generation, "success")
  | .failure token _ => (token.generation, "failure")

private def refreshLoad (app : AppContext) (key : String) (enabled : Bool) (cached : Option O)
    (refresh : Action Unit) : Action Unit :=
  if !enabled then pure () else if cached.isSome then app.forgetQuery key else refresh

private def loadResult (allowed isQuery : Bool) (input : Validation I) (cached previous : Option O)
    (state : ResourceState O (Contract.CallError E)) : LoadState O E :=
  if !allowed then .idle
  else if !isQuery then .failed (.protocol { code := "app.load_requires_query" }) none
  else match input, cached, state with
    | .error errors, _, _ => .failed (.decode errors) none
    | _, some value, _ | _, _, .success _ value => .ready value false
    | _, _, .failure _ failure => .failed (loadFailure failure) previous
    | _, _, _ => match previous with
      | some value => .ready value true
      | none => .initialLoading

/-- What a read failure says. `versionAhead` (`503 storage.version_ahead`) means stored data is
newer than the server's code: retrying later can succeed. -/
def loadFailureText (error : Contract.CallError E) : String :=
  match Contract.CallFailure.ofCallError? error with
  | some .versionAhead => "This data was saved by a newer version of the app. Try again in a moment."
  | some .unauthenticated => "Sign in to see this."
  | some .forbidden => "You do not have access to this."
  | some .cancelled => "Loading was cancelled."
  | _ => "Unable to load. Try again."

/-- The shared read: scoped cache, previous data and refresh. Collect mode never fetches; it
reads only what the server preloaded. -/
def Internal.useLoadChecked (endpoint : Endpoint I E O) (input : Validation I) (opts : LoadOptions)
    (acrossInputs : Bool) (notifyFramework : Bool) : Hook (LoadState O E × Action Unit) := do
  let app ← useContext appContext "domain.load.app"
  let shell := app.resolvedShell
  let contract := endpoint.operation.contract
  let identity := contract.identity
  let reads := operationReadEntities endpoint.operation.metadata
  let authority := queryAuthorityKey app.actor shell.generation
  let wire := loadInputWire contract.inputCodec input
  let scope := queryScope app.actor shell.generation identity
  let previousKey := previousLoadKey scope wire acrossInputs
  let cacheKey := queryCacheKey app.actor shell.generation identity wire reads app.commands app.entityVersions
  let key := Key.inSpace "domain-load" cacheKey
  let enabled := loadEnabled opts input endpoint.kind
  let cached := loadCacheValue app cacheKey authority contract.outputCodec enabled
  useEffect #[.bool enabled, .string authority, .string (wireKey (.arr (reads.map .str).toArray))]
    (watchLoad app enabled reads) "domain.load.watch"
  let resource ← useResource key (fun request =>
    match input with
    | .error errors => pure (.error (.decode errors))
    | .ok value => ((shell.requestClient.map (fun factory => factory request)).getD shell.client).call contract value)
    #[] (needsFetch enabled cached && app.collect.isNone) "domain.load"
  let last ← useState (none : Option (String × O)) "domain.load.last"
  let previous := retainPrevious opts previousKey last.value
  let phase := loadPhase resource.state
  useEffect #[.string key.value, .nat phase.1, .string phase.2, .bool cached.isSome] (do
    match resource.state, cached with
    | .success _ value, _ =>
      app.rememberQuery ⟨cacheKey, authority, reads, contract.outputCodec.encode value⟩
      last.set (some (previousKey, value))
    | _, some value => last.set (some (previousKey, value))
    | _, _ => if notifyFramework then reportFailure shell resource.state
    pure (pure ())) "domain.load.commit"
  let refresh := refreshLoad app cacheKey enabled cached resource.refresh
  pure (loadResult opts.enabled (endpoint.kind == .query) input cached previous resource.state, refresh)

/-- A composable read with explicit typed input. Successful results are shared within the
    mounted app at the current authority and entity revisions. -/
def useLoad (endpoint : Endpoint I E O) (input : I) (opts : LoadOptions := {}) :
    Hook (LoadState O E × Action Unit) :=
  Internal.useLoadChecked endpoint (.ok input) opts true false

/-- The derived read view with its existing route binding and loading/error presentation. -/
def endpointLoad [HasRecord I] (endpoint : Endpoint I E O) (onError : E → Element)
    (render : O → Element) : Element :=
  let contract := endpoint.operation.contract
  let identity := contract.identity
  let view : Component Unit := Component.named ("stable:LeanReact.Domain.Load/" ++ identity.namespaceName ++ "/" ++ identity.name) <|
    LeanReact.component fun _ => do
      let app ← useContext appContext "domain.load.bindings"
      let wire := endpointBindings endpoint app.params
      let input := endpointInput contract.inputCodec wire
      let (state, _) ← Internal.useLoadChecked endpoint input {} false true
      let scope := wireKeyPart (queryAuthorityKey app.actor app.resolvedShell.generation) ++ wireKey wire
      pure <| match input, state with
        | .error _, _ => DOM.p { role := some "alert" } #[LeanReact.text "Invalid address."]
        | _, .ready value _ => keyed (Key.inSpace "domain-load-view" scope) (render value)
        | _, .failed (.domain error) _ => onError error
        | _, .failed error _ => DOM.p { role := some "alert" } #[LeanReact.text (match Contract.CallFailure.ofCallError? error with
            | some .versionAhead => loadFailureText error
            | _ => "Unable to load. Try again.")]
        | _, _ => DOM.p { role := some "status", ariaLive := some "polite" } #[LeanReact.text "Loading…"]
  element view ()

/-! ## Pages and the app -/

/-- A page's path parameter, decoded from its route segment with the type's wire codec. -/
class RouteParameter (α : Type) where
  parse : String → Option α

instance [Wire α] : RouteParameter α where
  parse raw := match (Wire.codec (α := α)).decode (segmentJson raw) with
    | .ok value => some value
    | .error _ => none

/-- What a page can be: an element, a hook body (`do let v ← useView …; pure …`), or a function
of its path parameters, in path order. `build body path arguments`. -/
class PageBody (P : Type) where
  build : P → String → List String → Option Element

instance : PageBody Element where
  build page _ arguments := if arguments.isEmpty then some page else none

/-- A hook body is its own component, `page:<path>` (one React type per path, so its hook state
survives re-renders of the app). -/
instance : PageBody (Hook Element) where
  build body path arguments := if arguments.isEmpty then
      some (element (Component.named ("stable:page:" ++ path) (LeanReact.component fun (_ : Unit) => body)) ())
    else none

instance [RouteParameter α] [PageBody P] : PageBody (α → P) where
  build page path arguments := match arguments with
    | [] => none
    | raw :: rest => (RouteParameter.parse raw).bind fun value => PageBody.build (page value) path rest

/-- One page of an `App`: a path template (`/books/:book`), its SSR prefetch policy, and how to
build its element from the matched `:name` parameters. -/
structure Page where
  path : String
  prefetch : Prefetch := .current
  build : List (String × String) → Option Element

/-- The former name of `Page`. -/
abbrev PageRoute := Page

/-- `page "/kernels/:slug" body`: a page whose path parameters are `body`'s arguments, in path
order. `(prefetch := .allTabs)` makes the SSR collect pass also read every `tabs` option. -/
def page [PageBody P] (path : String) (body : P) (prefetch : Prefetch := .current) : Page :=
  { path, prefetch, build := fun params => PageBody.build body path (params.map (·.2)) }

@[deprecated page "use `page path body` (or `path ==> body`)" +typeChanged (since := "0.6.0")]
def PageRoute.of [PageBody P] (path : String) (body : P) : Page := page path body

/-- `path ==> body` is `page path body`. -/
infixr:60 " ==> " => page

/-- An application: its endpoints, its pages, and the gateway's sign-in path (`signInLink`). -/
structure App where
  api : Api
  pages : List Page
  signInPath : String := "/sign-in"

/-- `:name` segments of `template` against `path`, or `none` when they do not match. -/
def matchRoute (template path : String) : Option (List (String × String)) := do
  let expected := (Route.segments template).toList
  let actual := (Route.segments path).toList
  guard (expected.length == actual.length)
  (expected.zip actual).foldlM (fun acc (pattern, segment) =>
    match segmentParameter? pattern with
    | some name => some (acc ++ [(name, segment)])
    | none => if pattern == segment then some acc else none) []

/-- What the host supplies when mounting an `App`. -/
structure AppProps where
  shell : ShellProps
  /-- `pathname` (and optional `?search`) of the current location. -/
  location : String
  /-- The signed-in profile, if any; a change remounts the page and drops its data. -/
  actor : Option String := none
  preloaded : List QueryCacheEntry := []
  /-- Set only by a server's SSR collect pass (LR-3). -/
  collect : Option CollectSink := none

/-- Renders the first page whose path matches the location, under the app context, and a
polite status region for notices. Installs itself as the mounted app. The client is fixed
when the component is made, as for `screenComponent`. -/
def App.component (app : App) (client : Contract.Interpreter Action)
    (requestClient : Option (ResourceRequest → Contract.Interpreter Action) := none)
    (streamClient : Option (ResourceRequest → (WireValue → Action Unit) → Contract.Interpreter Action) := none) :
    Component AppProps :=
  let transport := wireTransport client
  let requestTransport : Option (ResourceRequest → Contract.Transport Action) :=
    requestClient.map fun factory (request : ResourceRequest) => wireTransport (factory request)
  let streamTransport := streamClient.map fun factory request onProgress => wireTransport (factory request onProgress)
  Component.named "LeanReact.Domain.App" <| LeanReact.component fun props => do
    let path := (Route.split props.location).1
    let authority := queryAuthorityKey props.actor props.shell.generation
    let pageKey := wireKeyPart path ++ authority
    let notice ← useState (none : Option (String × String)) "domain.app.notice"
    let cache ← useState ({ queries := props.preloaded.filter (fun entry => entry.authority == authority) } : QueryCache)
      "domain.app.queries"
    let activeReads ← useCell ([] : List String) "domain.app.reads"
    let location ← useCell props.location "domain.app.location"
    useEffect #[.string props.location] (do
      location.modifyGet (fun _ => ((), props.location))
      pure (pure ())) "domain.app.sync-location"
    useEffect #[.string authority] (do
      cache.modify fun store =>
        if store.queries.any (fun entry => entry.authority != authority) then
          { store with queries := store.queries.filter (fun entry => entry.authority == authority) }
        else store
      pure (pure ())) "domain.app.query-authority"
    let updateSearch := fun key value mode => do
      let changed ← location.modifyGet fun current =>
        let next := updateSearchLocation current key value
        (if next == current then none else some next, next)
      if let some next := changed then
        match mode with
        | .replace => props.shell.replace next
        | .push => props.shell.navigate next
    let updateSearchAll := fun changes mode => do
      let changed ← location.modifyGet fun current =>
        let next := updateSearchLocationAll current changes
        (if next == current then none else some next, next)
      if let some next := changed then
        match mode with
        | .replace => props.shell.replace next
        | .push => props.shell.navigate next
    -- Overlapping view parameters are a page bug; they are shown, never silently shared.
    let claims ← useCell ((0 : Nat), ([] : List (Nat × List String))) "domain.app.search-claims"
    let overlaps ← useState ([] : List String) "domain.app.search-overlaps"
    let claimSearch : List String → Action (Action Unit) := fun keys => do
      if keys.isEmpty then return pure ()
      let (id, all) ← claims.modifyGet fun (next, current) =>
        let current := current ++ [(next, keys)]
        ((next, current), (next + 1, current))
      overlaps.set (searchOverlaps (all.map (·.2)))
      pure (do
        let all ← claims.modifyGet fun (next, current) =>
          let current := current.filter (·.1 != id)
          (current, (next, current))
        overlaps.set (searchOverlaps (all.map (·.2))))
    let updateReads := fun change => do
      let readers ← activeReads.modifyGet fun current => let next := change current; (next, next)
      props.shell.onReadEntities readers.eraseDups
    let watchReads := fun reads => do
      updateReads (· ++ reads)
      pure (updateReads fun current => reads.foldl (fun all name => all.erase name) current)
    let forgetQuery := fun key => cache.modify fun store =>
      { store with queries := store.queries.filter (fun entry => entry.key != key) }
    let rememberQuery := fun entry => do
      if (← props.shell.currentGeneration) != props.shell.generation then return
      cache.modify fun store =>
        if scopeVersions store.commands store.entityVersions entry.entities !=
            scopeVersions cache.value.commands cache.value.entityVersions entry.entities then store
        else { store with queries := (entry :: store.queries.filter (fun old => old.key != entry.key)).take 64 }
    let invalidateEntities : List String → Action Unit := fun entities => do
      cache.modify fun store =>
        if entities.isEmpty then { store with queries := [], commands := store.commands + 1 }
        else
          { store with queries := store.queries.filter (fun entry => !entry.entities.any entities.contains),
                       entityVersions := bumpEntityVersions store.entityVersions entities }
    let invalidate := invalidateEntities []
    let shell : ShellProps := { props.shell with refresh := invalidate }
    let notify : String → Action Unit := fun text => notice.set (some (pageKey, text))
    let runtime : AppRuntime := { shell, transport, notify, invalidate, invalidateEntities }
    useEffect #[.string pageKey] (do
      installAppRuntime (some runtime)
      pure (installAppRuntime none)) "domain.app.install"
    let status := match notice.value with
      | some (key, text) => if key == pageKey then text else ""
      | none => ""
    let matched := app.pages.findSome? fun page =>
      (matchRoute page.path path).bind fun params => (page.build params).map (page.path, page.prefetch, params, ·)
    let overlapAlert := if overlaps.value.isEmpty then empty else
      DOM.p { role := some "alert" } #[LeanReact.text ("Views share URL parameters: " ++ ", ".intercalate overlaps.value)]
    pure <| match matched with
      | some (template, prefetch, params, element) =>
        fragment #[
          provide appContext { shell := some shell, transport := some transport, requestTransport, streamTransport,
                               actor := props.actor, params, commands := cache.value.commands,
                               entityVersions := cache.value.entityVersions, invalidateEntities,
                               location := props.location, updateSearch, queries := cache.value.queries,
                               rememberQuery, forgetQuery, watchReads, updateSearchAll, claimSearch,
                               signInPath := app.signInPath, collect := props.collect, prefetch }
            (keyed (Key.inSpace "domain-page" (template ++ "|" ++ pageKey)) element),
          overlapAlert,
          DOM.p { role := some "status", ariaLive := some "polite" } #[LeanReact.text status]]
      | none => DOM.p { role := some "alert" } #[LeanReact.text "Page not found."]

/-- The sign-in URL that returns to `location`: `/sign-in?next=%2Fplayground%3Fhardware%3DB200`. -/
def signInHref (signInPath location : String) : String :=
  signInPath ++ "?" ++ Query.encode #[("next", location)]

private def signInView : Component String :=
  Component.named "LeanReact.Domain.SignInLink" <| LeanReact.component fun label => do
    let app ← useContext appContext "domain.signIn.app"
    pure (DOM.a { href := signInHref app.signInPath app.location } #[LeanReact.text label])

/-- A link to the gateway's sign-in path (`App.signInPath`, `/sign-in` by default) that comes back
to the current location (`?next=`). -/
def signInLink (label : String) : Element := element signInView label

end LeanReact.Domain
