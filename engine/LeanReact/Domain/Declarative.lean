import LeanReact.Domain.App
import LeanReact.Domain.ViewTable

/-! # Declarative pages over published views (LR-2)

```
def frontPage : Page := page "/" (prefetch := .allTabs) do
  let bench ← useView api.VerifiedBenchmarks
  let bank ← useView api.KernelCatalog (search := "bank")
  pure <| fragment #[
    viewSection "Benchmarks" bench (controls := #[tabs bench "hardware" #[Hardware.H200, .B200, .B300]])
      fun rows => viewTable { rows, rowKey := (·.id.key), columns, sorting := some (sortControl bench),
        empty := text "No verified benchmarks yet." },
    viewSection "Kernel bank" bank (controls := #[filterBar bank #[facet "family", facet "origin"]])
      fun rows => viewTable { … }]
```

* `useView endpoint` reads a published view. Its input is the endpoint's own query parameters
  in the page address (`/?hardware=B200&order=actualNs&dir=desc`); `search := "bank"` prefixes
  them (`?bank.family=gemm`). Path fields come from the endpoint (`api.PlaygroundSeed slug`) or
  the page route. A parameter missing from the address takes the input's declared default (or
  its type's first value); one that does not decode is ignored.
* `setParams` replaces the history entry. Any change other than to `cursor` resets the cursor,
  so a new tab, filter or sort starts at the first page. A parameter equal to its declared
  default (`order`, `dir`, `limit`, an optional filter's `none`) is left out of the address; one
  with no default (a required filter such as `hardware`) is always written.
* Two views on one page must not share a URL key: the app shows an alert naming the keys, and an
  SSR collect pass reports them (`LeanReact.Domain.Collect`).
* `tabs view "hardware" options` and `facet "family"` name `X.Params` fields; the field's type
  comes from `EditableField` (a misspelled name fails to synthesize it).
* `viewSection` shows loading, failure (with Retry; `versionAhead` says to try again shortly),
  the total count, the rows and a pager; `viewOne` shows a `.byId`/`.byKey` view's row, or
  `missing`.
* SSR collect mode (`AppContext.collect`): `useView` records `(operation, input)`; under
  `page … (prefetch := .allTabs)`, `tabs` also records every option's input, cursor reset. -/

namespace LeanReact.Domain
open LeanDb.Model LeanApi.Core Ontology LeanReact

namespace Internal

/-- Hook primitive `expect` (intrinsic `useExpected`, arity 3): the checked value, or a failed
render naming the broken contract. Used where a hook cannot produce its value without one (a
view input that does not decode even from its declared defaults). -/
def useExpected (checked : Except String α) (site : String := "") : Hook α := ⟨fun env => do
  (Hook.mark "expect" site).runRender env
  match checked with
  | .ok value => pure value
  | .error message => throw (IO.userError message)⟩

end Internal

/-! ## URL parameters as wire values -/

/-- A view parameter's URL key: `name`, or `search.name` under a prefix. -/
def searchKey (search name : String) : String :=
  if search.isEmpty then name else search ++ "." ++ name

private theorem schemaFieldSmaller (entry : String × WireSchema) : sizeOf entry.2 < sizeOf entry := by
  rcases entry with ⟨name, schema⟩
  simp +arith

/-- The record fields of an input schema (through its `named` wrapper). -/
def recordFields? : WireSchema → Option (List (String × WireSchema))
  | .named _ _ body => recordFields? body
  | .record fields => some fields
  | _ => none

private def noneWire : WireValue := .mkObj [("tag", .str "none")]

private def natWire (n : Int) : WireValue := .num ⟨n, 0⟩

/-- A value of every schema the canonical codecs accept: the first case of a variant, `none`,
zero, the empty string, the epoch. Used for an input field with no declared default. -/
def zeroWire : WireSchema → WireValue
  | .named _ version body =>
    if version == "rfc3339/1" then .str "1970-01-01T00:00:00Z" else zeroWire body
  | .record fields => .mkObj (fields.attach.map fun entry => (entry.val.1, zeroWire entry.val.2))
  | .variant ((tag, .unit) :: _) => .str tag
  | .variant ((tag, payload) :: _) => .mkObj [("tag", .str tag), ("value", zeroWire payload)]
  | .variant [] => .null
  | .option _ => noneWire
  | .boolean => .bool false
  | .natural | .integer => natWire 0
  | .string => .str ""
  | .list _ | .array _ | .map _ _ => .arr #[]
  | .product left right => .arr #[zeroWire left, zeroWire right]
  | .unit | .ref _ => .null
termination_by schema => sizeOf schema
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have small := List.sizeOf_lt_of_mem entry.property
      have part := schemaFieldSmaller entry.val
      omega

/-- One URL parameter's text as the field's wire value; `none` when it does not parse (the
parameter is then ignored). An empty optional parameter is `none`. -/
def textWire : WireSchema → String → Option WireValue
  | .named _ version body, text =>
    if boundReference version then (JsonWire.decimalNat? text).map (natWire ·)
    else if version == "rfc3339/1" then some (.str text)
    else textWire body text
  | .variant cases, text =>
    if cases.any (fun (tag, payload) => tag == text && match payload with | .unit => true | _ => false)
    then some (.str text) else none
  | .natural, text => (JsonWire.decimalNat? text).bind fun n => if toString n == text then some (natWire n) else none
  | .integer, text => (JsonWire.decimalInt? text).bind fun n => if toString n == text then some (natWire n) else none
  | .string, text => some (.str text)
  | .boolean, "true" => some (.bool true)
  | .boolean, "false" => some (.bool false)
  | .option inner, text =>
    if text.isEmpty then some noneWire
    else (textWire inner text).map fun value => .mkObj [("tag", .str "some"), ("value", value)]
  | _, _ => none

/-- A field's wire value as URL text (`none` for `none` and for values with no text form). -/
def wireText : WireSchema → WireValue → Option String
  | .named _ version body, wire =>
    if boundReference version then
      match wire with | .num n => if n.exponent == 0 then some (toString n.mantissa) else none | _ => none
    else wireText body wire
  | .variant _, .str tag => some tag
  | .variant _, wire => match wire.getObjVal? "tag" with | .ok (.str tag) => some tag | _ => none
  | .natural, .num n | .integer, .num n => if n.exponent == 0 then some (toString n.mantissa) else none
  | .string, .str text => some text
  | .boolean, .bool value => some (if value then "true" else "false")
  | .option inner, wire => match wire.getObjVal? "tag", wire.getObjVal? "value" with
    | .ok (.str "some"), .ok value => wireText inner value
    | _, _ => none
  | _, _ => none

private def field? (wire : WireValue) (name : String) : Option WireValue := (wire.getObjVal? name).toOption

/-- Wire equality by canonical key (`Lean.Json`'s `BEq` is `partial`, so it is not portable). -/
def sameWire (a b : WireValue) : Bool := wireKey a == wireKey b

private def sameField (a b : Option WireValue) : Bool := (a.map wireKey) == (b.map wireKey)

/-- The view's input with nothing in the address: zero values, then the input's declared
defaults, then its path fields. -/
def viewBase (schema : WireSchema) (defaults : List (String × WireValue)) (bound : WireValue) : WireValue :=
  let zero := zeroWire schema
  let withDefaults := defaults.foldl (fun wire (name, value) =>
    if (field? wire name).isSome then updateField wire name value else wire) zero
  bindFields withDefaults bound

/-- The base input with the view's parameters read from the address (`search` prefix). A
parameter given more than once, that does not parse, or that the input's codec rejects (a bad
cursor token) is ignored, so the others still apply. -/
def viewWire (codec : Codec P) (base : WireValue) (search : String) (names : List String)
    (query : Array (String × String)) : WireValue :=
  let fields := (recordFields? codec.schema).getD []
  names.foldl (fun wire name =>
    let key := searchKey search name
    match fields.lookup name, (query.filter (·.1 == key)).toList with
    | some fieldSchema, [(_, text)] => match textWire fieldSchema text with
      | some value =>
        if (codec.decode (updateField base name value)).isOk then updateField wire name value else wire
      | none => wire
    | _, _ => wire) base

/-- The address changes for moving from `current` to `next`: each parameter's text, or `none`
when it equals its declared default (left out; a field with no default is always written). A
change to anything but `cursor` drops the cursor. -/
def viewSearchChanges (schema : WireSchema) (defaults : List (String × WireValue)) (search : String)
    (names : List String) (current next : WireValue) : List (String × Option String) :=
  let fields := (recordFields? schema).getD []
  let moved := names.any fun name => name != "cursor" && !sameField (field? current name) (field? next name)
  names.map fun name =>
    let key := searchKey search name
    let value := field? next name
    if (name == "cursor" && moved) || (value.isSome && sameField value (defaults.lookup name)) then (key, none)
    else (key, some (((fields.lookup name).bind fun fieldSchema => value.bind (wireText fieldSchema)).getD ""))

/-- `input` with its `cursor` reset to the base (the first page). -/
def resetCursor (base input : WireValue) : WireValue :=
  match field? input "cursor" with
  | some _ => updateField input "cursor" ((field? base "cursor").getD noneWire)
  | none => input

/-- One option per value, identified by its wire tag and labelled by `label` (the tag by default). -/
def facetOptions [Wire F] (values : Array F) (label : F → String := wireTag) : Array (FacetOption F) :=
  values.map fun value => { value, id := wireTag value, label := label value }

/-! ## `useView` -/

/-- A published view read by a page: its input (from the page address), its load state, and how
to change the input. -/
structure ViewHandle (P R E : Type) where
  params : P
  state : LoadState R E
  /-- Replaces the history entry; any change except to `cursor` resets the cursor. -/
  setParams : P → Action Unit
  retry : Action Unit
  /-- The input as sent (its wire value): `sortControl` compares orders with it. -/
  wire : P → WireValue := fun _ => .null
  /-- SSR collect mode under `prefetch := .allTabs`: records these inputs (cursor reset). -/
  prefetch : Option (Array P → Element) := none

private def prefetchView : Component (CollectSink × Array CollectedRead) :=
  Component.named "LeanReact.Domain.Prefetch" <| LeanReact.component fun (sink, reads) => do
    useEffect #[] (do
      for read in reads do sink.read read
      pure (pure ())) "domain.view.prefetch"
    pure empty

/-- Read a published view (`api.X`, or `api.X key` for `.byId`/`.byKey`) with its input in the
page address. See the module documentation. -/
def useView [HasRecord P] (endpoint : Endpoint P E R) (search : String := "") : Hook (ViewHandle P R E) := do
  let app ← useContext appContext "domain.view.app"
  let contract := endpoint.operation.contract
  let codec := contract.inputCodec
  let identity := contract.identity
  let names := endpoint.queryParams.map (·.name)
  let keys := names.map (searchKey search)
  let defaults := HasRecord.defaultValues (T := P)
  let base := viewBase codec.schema defaults (endpointBindings endpoint app.params)
  let wire := viewWire codec base search names (Query.parse (Route.split app.location).2)
  let decoded : Validation P := match codec.decode wire with
    | .ok value => .ok value
    | .error _ => codec.decode base
  let (state, retry) ← Internal.useLoadChecked endpoint decoded {} true false
  let input := (decoded.toOption.map codec.encode).getD wire
  useEffect #[.string (wireKey input), .bool app.collect.isSome] (do
    if let some sink := app.collect then
      sink.claim identity keys
      if decoded.isOk then sink.read ⟨identity, input⟩
    pure (pure ())) "domain.view.collect"
  useEffect #[.string (String.intercalate "&" keys)] (app.claimSearch keys) "domain.view.claim"
  let params ← Internal.useExpected (decoded.mapError fun errors =>
    s!"useView {identity.namespaceName}.{identity.name}: its input does not decode from its defaults ({errors.first.code})")
    "domain.view.params"
  let prefetch : Option (Array P → Element) := match app.collect with
    | some sink => if app.prefetch == .allTabs then
        some fun options => element prefetchView (sink, options.map fun option =>
          ({ operation := identity, input := resetCursor base (codec.encode option) } : CollectedRead))
      else none
    | none => none
  pure {
    params, state, retry, prefetch, wire := codec.encode
    setParams := fun next => app.updateSearchAll
      (viewSearchChanges codec.schema defaults search names (codec.encode params) (codec.encode next)) .replace }

/-! ## Sections, tabs, sorting and filters -/

private def loadingNotice : Element :=
  DOM.p { role := some "status", ariaLive := some "polite" } #[text "Loading…"]

/-- A failed read: what happened, a sign-in link when it needs one, and Retry. -/
def failureNotice (error : Contract.CallError E) (retry : Action Unit) : Element :=
  let signIn := match Contract.CallFailure.ofCallError? error with
    | some .unauthenticated => #[signInLink "Sign in"]
    | _ => #[]
  DOM.div { role := some "alert" } (#[DOM.p {} #[text (loadFailureText error)]] ++ signIn ++
    #[DOM.button { onPress := some retry } #[text "Retry"]])

private def countText (count : Nat) : String :=
  if count == 1 then "1 result" else count.formatGrouped ++ " results"

/-- A titled section over a paged view: its controls, the total count (when the view counts),
the rows (`body`), and a pager. Loading and failures (with Retry) are shown in place; rows
already shown stay while new ones load. `controls` comes before `body`, so a section without
controls names one of them: `viewSection "Runs" runs (controls := #[]) fun rows => …`. -/
def viewSection [PagedParams P O] (title : String) (view : ViewHandle P (PageResult R) Empty)
    (controls : Array Element := #[]) (body : Array R → Element) : Element :=
  let cursor := PagedParams.cursor view.params
  let page := fun (result : PageResult R) (fetching : Bool) =>
    let count := match result.totalCount with
      | some total => DOM.p { className := some "view-count" } #[text (countText total)]
      | none => empty
    let first := if cursor.isSome then
        #[DOM.button { onPress := some (view.setParams (PagedParams.setCursor view.params none)) } #[text "First page"]]
      else #[]
    let next := match result.nextCursor with
      | some token => #[DOM.button { onPress := some (view.setParams (PagedParams.setCursor view.params (some token))) }
          #[text "Next page"]]
      | none => #[]
    let pager := if first.isEmpty && next.isEmpty then empty
      else DOM.nav { ariaLabel := some (title ++ " pages") } (first ++ next)
    fragment #[count, node "div" #[.bool "aria-busy" fetching] #[body result.rows], pager]
  let content := match view.state with
    | .idle | .initialLoading => loadingNotice
    | .ready result fetching => page result fetching
    | .failed error previous => fragment #[failureNotice error view.retry,
        (previous.map (page · false)).getD empty]
  DOM.«section» { ariaLabel := some title } #[DOM.header {} (#[DOM.h2 {} #[text title]] ++ controls), content]

/-- A `.byId`/`.byKey` view's row shown by `body`, or `missing` when there is none (a hidden or
another owner's row reads as none). Hooks inside `body` belong in a child component. -/
def viewOne (view : ViewHandle K (Option R) Empty) (missing : String) (body : R → Element) : Element :=
  match view.state with
  | .idle | .initialLoading => loadingNotice
  | .ready (some value) _ => body value
  | .ready none _ => DOM.p { role := some "status" } #[text missing]
  | .failed error (some (some value)) => fragment #[failureNotice error view.retry, body value]
  | .failed error _ => failureNotice error view.retry

/-- One toggle per option for the view's field `name` (`tabs bench "hardware" #[Hardware.H200, .B200]`).
Choosing one resets the cursor. -/
def tabs (view : ViewHandle P R E) (name : String) [field : EditableField P name F] [BEq F] [Wire F]
    (options : Array F) : Element :=
  let lens := field.lens
  let control := facetTabs {
    label := humanize name, options := facetOptions options, selected := lens.get view.params
    onChange := fun value => view.setParams (lens.set view.params value) }
  match view.prefetch with
  | some record => fragment #[control, record (options.map (lens.set view.params ·))]
  | none => control

private def flip : OrderDir → OrderDir
  | .asc => .desc
  | .desc => .asc

/-- The view's order as a table's `sorting`: choosing the active key flips the direction, another
key sorts ascending; either resets the cursor. -/
def sortControl [PagedParams P O] (view : ViewHandle P R E) : SortControl O :=
  let dir := PagedParams.dir view.params
  -- `O` has no `BEq`: a key is active when choosing it leaves the input (first page) unchanged.
  let firstPage := fun (params : P) => view.wire (PagedParams.setCursor params none)
  { current := (PagedParams.order view.params, dir)
    onSort := fun key =>
      let active := sameWire (firstPage (PagedParams.setOrder view.params key dir)) (firstPage view.params)
      view.setParams (PagedParams.setOrder view.params key (if active then flip dir else .asc)) }

/-- A filter over one optional field of a view's input (`facet "family"`): "All" or one value. -/
structure Facet (P : Type) where
  name : String
  render : P → (P → Action Unit) → Element

/-- A select over the field `name : Option F`, offering every value of `F`. -/
def facet (name : String) [field : EditableField P name (Option F)] [BEq F] [Domain F] [Wire F] : Facet P :=
  { name, render := fun params setParams =>
      let lens := field.lens
      let values : Array F := ((Domain.cases (T := F)).filterMap fun tag =>
        (Wire.codec.decode (.str tag)).toOption).toArray
      let options := (facetOptions values).map fun option =>
        ({ value := some option.value, id := option.id, label := option.label } : FacetOption (Option F))
      facetSelect {
        label := humanize name, options := #[{ value := none, id := "", label := "All" }] ++ options
        selected := lens.get params, onChange := fun value => setParams (lens.set params value) } }

/-- The view's filters, one control per facet. Changing one resets the cursor. -/
def filterBar (view : ViewHandle P R E) (facets : Array (Facet P)) : Element :=
  DOM.div { role := some "group", ariaLabel := some "Filters" } (facets.map fun item =>
    keyed (Key.string item.name) (item.render view.params view.setParams))

end LeanReact.Domain
