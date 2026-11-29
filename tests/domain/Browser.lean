/- Compiled browser fixtures (LeanJS) for `browser.test.mjs`: the post's forms and pages over
   LeanAPI's `TestsCore.PostPart1` domain, plus the shared scalar parsers and date editor. -/
import tests.domain.PostViews
import LeanReact.Compiler
import LeanContract.Browser
namespace DomainBrowser
open LeanDb.Model LeanApi.Core Ontology LeanReact.Domain

/-! ## Checked scalars, parsed the same way natively and in the browser -/

def inputs : List (String × String) := [
  ("name", ""), ("name", "  東京😀  "), ("name", String.ofList (List.replicate 120 '😀')),
  ("name", String.ofList (List.replicate 121 '😀')), ("email", " \tALICE@Example.COM\n"),
  ("email", "a@@b"), ("email", "é@a"), ("email", "a b@c"),
  ("password", "  A password 😀  "), ("password", "short"),
  ("instant", "9007199254740993"), ("instant", "9223372036854775807"),
  ("instant", "-9223372036854775808"), ("instant", "9223372036854775808"),
  ("instant", "2026-09-29T12:00"), ("instant", "01")]
private def outcome (parse : Validation String) : String :=
  match parse with | .ok value => "ok:" ++ value | .error errors => "error:" ++ errors.first.code

def parseCase (kind raw : String) : String :=
  match kind with
  | "name" => outcome ((Name.parse raw).map Name.value)
  | "email" => outcome ((Email.parse raw).map Email.value)
  | "password" => outcome ((Password.parse raw).map Password.value)
  | "instant" => outcome ((Instant.parse raw).map (toString ∘ Instant.value))
  | _ => "invalid case"
def results : List String := inputs.map (fun (kind, raw) => parseCase kind raw)

def dateDraft := DateInput.epochDraft
def dateDisplay := DateInput.formatEpoch

/-! ## The post's forms, as form models over typed contracts -/

def guestView := PostViews.guestsView

/-- The host form: `hostParty`'s contract, its one domain error bound to the `date` field. -/
def hostSpec : FormSpec .command hostParty.Input (Ref Party) HostError :=
  { operation := hostParty.operation.contract
    onError := fun | .dateInPast => fieldErrorNamed "date" "Pick a time in the future."
    onSuccess := fun party => go s!"/parties/{party}"
    label := "Host" }

def hostForm (shell : Shell) : LeanReact.Hook (DomainForm hostParty.Input) := useDomainForm hostSpec shell
def hostFormView (shell : Shell) : LeanReact.Hook LeanReact.Element := do
  pure (hostSpec.render (← useDomainForm hostSpec shell))
def hostParser := inputParser hostParty.operation.contract.inputCodec
def hostRaw (title description date guestList : String) : Lean.Json :=
  .mkObj [("title", .str title), ("description", .str description), ("date", .str date), ("guestList", .str guestList)]
def parseHost (title description date guestList : String) : String :=
  outcome ((hostParser.parse (hostRaw title description date guestList)).map fun input =>
    input.title.value ++ ":" ++ toString input.date.value)

def signUpSpec : FormSpec .command signUp.Input Session SignUpError :=
  { operation := signUp.operation.contract
    onError := fun | .emailTaken => fieldErrorNamed "email" "This email already has an account."
    onSuccess := fun _ => go "/parties/new"
    establishesSession := signUp.operation.metadata.establishesSession
    label := "Sign up" }
def signUpView (shell : Shell) : LeanReact.Hook LeanReact.Element := do
  pure (signUpSpec.render (← useDomainForm signUpSpec shell))

def signInSpec : FormSpec .command signIn.Input Session SignInError :=
  { operation := signIn.operation.contract
    onError := fun | .wrongEmailOrPassword => notice "Wrong email or password."
    onSuccess := fun _ => go "/parties/new"
    establishesSession := signIn.operation.metadata.establishesSession
    label := "Sign in" }
def signInView (shell : Shell) : LeanReact.Hook LeanReact.Element := do
  pure (signInSpec.render (← useDomainForm signInSpec shell))

def scalarEditors : List FieldMetadata := HasRecord.fieldMetadata (T := signUp.Input)

/-! ## Typed editors for every scalar kind (a settings form, no domain beyond its input) -/

inductive Audience where
  | everyone
  | members
  | staff
  | hostsOnly

/-- Settings for a mailing: a secret, a mailbox, optional notes and an audience. -/
def configure (secret : Password) (mailbox : Email) (notes : Text) (audience : Audience) : Op Empty Unit :=
  pure ()

derive_operation configure

def settingsSpec : FormSpec .command configure.Input Unit Empty :=
  { operation := configure.operation.contract, onError := nofun, label := "Save" }
def settingsFormView (shell : Shell) : LeanReact.Hook LeanReact.Element := do
  pure (settingsSpec.render (← useDomainForm settingsSpec shell))

/-! ## References -/

def partyRef (key : String) : Validation (Ref Party) := Ref.parse key
def personRef (key : String) : Validation (Ref Person) := Ref.parse key

/-! ## Derived views (`render`, `renderWith`) -/

/-- A row type with a reference, a time, a flag, an enum and a text. -/
structure Listing where
  party : Ref Party
  host : Ref Person
  startsAt : Time
  published : Bool
  visibility : GuestListVisibility
  note : Text
  deriving Domain

private def listingJson (party host : Nat) (startsAt : String) (published : Bool) (visibility : String)
    (note : String) : Lean.Json :=
  .mkObj [("party", .num party), ("host", .num host), ("startsAt", .str startsAt), ("published", .bool published),
    ("visibility", .str visibility), ("note", .str note)]

def listings : List Listing :=
  match (Wire.codec (α := List Listing)).decode (.arr #[
      listingJson 7 1 "2026-10-17T19:00:00Z" true "everyone" "Bring snacks",
      listingJson 8 2 "2026-12-31T23:30:05Z" false "hostOnly" ""]) with
  | .ok rows => rows
  | .error _ => []

/-- The derived table of listings. -/
def listingsView : LeanReact.Element := render listings

/-- The same rows with a reference path, a field override and a type override. -/
def listingsCustomView : LeanReact.Element :=
  renderWith {
    refPath := fun type id => if type.name == "Party" then some ("/parties/" ++ id) else none
    fields := [RenderConfig.field "note" fun (note : Text) => LeanReact.DOM.em {} #[LeanReact.text note.value]]
    types := [RenderConfig.type fun (v : GuestListVisibility) =>
      LeanReact.DOM.strong {} #[LeanReact.text (match v with | .everyone => "Public" | .attendees => "Guests" | .hostOnly => "Private")]] }
    listings

/-- One record as a description list, then an absent and a present optional value. -/
def listingView : LeanReact.Element :=
  LeanReact.fragment #[match listings with | row :: _ => render row | [] => LeanReact.empty,
    render (none : Option Nat), render (some (12 : Int))]

/-! ## Typed tables, facets and exact wire decimals -/

section ViewTables
open LeanReact

private def timingJson (id : String) (mantissa : Int) (exponent : Nat) : Lean.Json :=
  .mkObj [("id", .str id), ("time", .num ⟨mantissa, exponent⟩)]

def timingsWire (updated : Bool) : Element :=
  let duplicate := timingJson "c" 265 2
  let rows := if updated then #[timingJson "b" 0 2, duplicate, timingJson "a" (-3) 4, duplicate]
    else #[timingJson "a" 265 2, timingJson "b" (-4) 3, duplicate, duplicate]
  renderWire {} false (.list (.record [("id", .string), ("time", .integer)])) (.arr rows)

inductive TimingSort where
  | name | time
  deriving BEq

inductive Hardware where
  | h200 | b200
  deriving BEq

private def timingRows : Program.KeyedTable Nat Int :=
  Program.KeyedTable.reconcile [(2, 2650), (1, 3700), (3, 2650)] [(1, 4300)]

#guard ((timingRows.filter (· < 3000)).sortBy (· ≤ ·)).keys == [2, 3]
#guard (timingRows.groupBy (· / 1000)).map (fun (group, rows) => (group, rows.keys)) == [(2, [2, 3]), (4, [1])]

private def timingColumns : List (Column (Nat × Int) TimingSort) := [
  {
    id := "name"
    header := "Kernel"
    sortKey := some .name
    cell := fun (id, _) => DOM.button {} #[text ("Kernel " ++ toString id)] },
  {
    id := "time"
    header := "Time"
    sortKey := some .time
    align := .right
    numeric := true
    cell := fun (_, raw) => text (raw.formatFixed 3 " μs") }]

def timingsTable : Component Unit := component fun _ => do
  let sort ← useState (TimingSort.time, OrderDir.asc) "timing.sort"
  let hardware ← useState Hardware.h200 "timing.hardware"
  let activated ← useState "" "timing.activated"
  let ordered := match sort.value with
    | (.time, .asc) => timingRows.sortBy (· ≤ ·)
    | (.time, .desc) => timingRows.sortBy (· ≥ ·)
    | (.name, _) => timingRows
  let rows := if hardware.value == .h200 then ordered.entries.toArray else #[]
  let facet : FacetProps Hardware := {
    label := "Hardware"
    selected := hardware.value
    options := #[
      ⟨.h200, "h200", "H200"⟩, ⟨.b200, "b200", "B200"⟩]
    onChange := hardware.set }
  pure <| fragment #[
    facetTabs facet,
    facetSelect { facet with label := "Choose hardware" },
    viewTable {
      rows
      rowKey := fun row => toString row.1
      columns := timingColumns
      sort := some sort.value
      onSort := some fun key =>
        sort.set (key, if key == sort.value.1 && sort.value.2 == .asc then .desc else .asc)
      onRowClick := some fun row => activated.set ("Picked kernel " ++ toString row.1)
      isFetching := sort.value.2 == .desc
      ariaLabel := some "Timings"
      empty := text "No timings" },
    DOM.p {} #[text activated.value]]

def traceTable (count : Nat) : Element :=
  viewTable {
    rows := Array.range count
    rowKey := toString
    columns := ([{ id := "pc", header := "PC", cell := fun pc => text (toString pc) }] : List (Column Nat TimingSort))
    virtualize := some { height := 100, rowHeight := 20, overscan := 2 }
    ariaLabel := some "Trace"
    empty := text "No trace" }

def groupedTable : Element :=
  match timingRows.groupBy (· / 1000) with
  | [] => empty
  | (_, table) :: _ =>
    viewTable (ViewTableProps.ofKeyedTable table toString
      [{
         id := "raw"
         header := "Time"
         sortKey := some TimingSort.time
         cell := fun raw => text (Int.formatFixed raw 3 " μs") }] (text "No timings"))

end ViewTables

/-! ## The mounted app with request-scoped transports -/

def appWithRequests (client : Contract.Interpreter LeanReact.Action)
    (requestClient : LeanReact.ResourceRequest → Contract.Interpreter LeanReact.Action) :
    LeanReact.Component AppProps :=
  PostViews.app.component client (some requestClient)

end DomainBrowser
