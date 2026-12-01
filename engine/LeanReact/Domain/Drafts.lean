import LeanDb.Model
import LeanReact.Forms

namespace LeanReact.Domain
open LeanDb.Model Ontology

private theorem fieldSmaller (entry : String × WireSchema) : sizeOf entry.2 < sizeOf entry := by
  rcases entry with ⟨name, schema⟩
  simp +arith

/-- References (milestone-1 structured form, or decision-15 bare integer) are bound, never edited. -/
def boundReference (version : String) : Bool := version == "entity-id/1" || version == "ref/2"

def rawSchema : WireSchema → WireSchema
  | .named _ version body => if boundReference version then .named ⟨"domain", "bound-reference"⟩ version body else rawSchema body
  | value => value

def initialRaw : WireSchema → Lean.Json
  | .named _ version body => if boundReference version then .null else initialRaw body
  | .record fields => .mkObj (fields.attach.map fun entry => (entry.val.1, initialRaw entry.val.2))
  | .variant ((tag, _) :: _) => .str tag
  | .boolean => .bool false
  | .unit => .null
  | .list _ | .array _ => .arr #[]
  | _ => .str ""

termination_by schema => sizeOf schema
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have small := List.sizeOf_lt_of_mem entry.property
      have part := fieldSmaller entry.val
      omega

/-- Exact decimal draft text is kept until the canonical codec parses it. -/
def draftWire (schema : WireSchema) (raw : Lean.Json) : Lean.Json :=
  match schema with
  | .named _ version body =>
    if boundReference version then raw
    -- A time draft is exact epoch text; it is submitted in the transition form the codec accepts.
    else if version == "rfc3339/1" then
      match raw with
      | .str value => if (JsonWire.decimalInt? value).isSome then JsonWire.tagged "int" (.str value) else raw
      | _ => raw
    else draftWire body raw
  | .integer => match raw with | .str value => JsonWire.tagged "int" (.str value) | _ => raw
  | .natural => match raw with | .str value => JsonWire.tagged "nat" (.str value) | _ => raw
  | .variant cases => match raw with
    | .str tag => match cases.find? (fun entry => entry.1 == tag) with
      | some (_, .unit) => JsonWire.tagged tag .null
      | _ => .mkObj [("tag", .str tag), ("value", .null)]
    | _ => raw
  | .record fields => match raw with
    | .obj values => .mkObj (values.toList.map fun (key, value) =>
      (key, (fields.attach.find? (fun entry => entry.val.1 == key)).map (fun entry => draftWire entry.val.2 value) |>.getD value))
    | _ => raw
  | _ => raw

termination_by sizeOf schema
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have small := List.sizeOf_lt_of_mem entry.property
      have part := fieldSmaller entry.val
      omega

def wireDraft (schema : WireSchema) (wire : Lean.Json) : Lean.Json :=
  match schema with
  | .named _ version body =>
    if boundReference version then wire
    else if version == "rfc3339/1" then
      match wire with
      | .str text => match parseRfc3339? text with | some seconds => .str (toString seconds) | none => wire
      | _ => wire
    else wireDraft body wire
  | .integer | .natural => match wire with
    -- Decision 15: a bare JSON integer; the tagged decimal form is still read.
    | .num number => if number.exponent == 0 then .str (toString number.mantissa) else wire
    | _ => (wire.getObjVal? "value").toOption.getD wire
  | .variant _ => (wire.getObjVal? "tag").toOption.getD wire
  | .record fields => match wire with
    | .obj values => .mkObj (values.toList.map fun (key, value) =>
      (key, (fields.attach.find? (fun entry => entry.val.1 == key)).map (fun entry => wireDraft entry.val.2 value) |>.getD value))
    | _ => wire
  | _ => wire

termination_by sizeOf schema
decreasing_by
  all_goals simp_wf
  all_goals first
    | omega
    | have small := List.sizeOf_lt_of_mem entry.property
      have part := fieldSmaller entry.val
      omega

def inputParser (codec : Codec I) : DraftParser Lean.Json I :=
  ⟨fun raw => codec.decode (draftWire codec.schema raw), fun value => wireDraft codec.schema (codec.encode value)⟩

/-- Total object update for controlled raw drafts; invalid nonobjects remain available to validation. -/
def updateField (raw : Lean.Json) (name : String) (value : Lean.Json) : Lean.Json :=
  match raw with
  | .obj values => .mkObj (values.toList.filter (fun entry => entry.1 != name) ++ [(name, value)])
  | _ => raw

/-- Bounds supplied by a typed screen remain wire values, and are not editable. -/
def bindFields (raw bound : Lean.Json) : Lean.Json :=
  match raw, bound with
  | .obj values, .obj bindings => .mkObj (values.toList.filter (fun entry => !bindings.contains entry.1) ++ bindings.toList)
  | _, _ => raw

/-! ## `useDraft`: a seeded, validated working copy (LR-1)

A workbench edits a local copy of a value that arrives from the server (the seed). The copy
follows the seed until the user edits it; after that, a new seed never overwrites unsaved
edits. The same `rules` function that guards the server operation runs on every render, so
the page shows the errors the server would report before anything is sent (law L2).

```
let draft ← useDraft seed RunDraft.problems "pg.draft"
codeEditor { initialValue := seed.source, onChange := some fun s => draft.modify ({ · with source := s }) }
DOM.ul {} (draft.errors.toArray.map fun e => DOM.li {} #[text (describe e)])
DOM.button { onPress := some (if draft.errors.isEmpty then run draft.value else pure ()) } #[text "Run"]
```
-/

/-- A draft as seen by one render. `value` is what the user is editing; `errors` is
`rules value`; `dirty` is `value != seed` for the seed of this render. The actions apply to
the latest queued state, so several edits in one event compose. -/
structure Draft (α ε : Type) where
  value : α
  /-- `rules value`, recomputed on every render. -/
  errors : List ε
  /-- `value != seed`. -/
  dirty : Bool
  set : α → Action Unit
  modify : (α → α) → Action Unit
  /-- Back to the current seed; the draft is clean again and follows later seeds. -/
  reset : Action Unit

/-- The stored state behind `useDraft` (internal; exposed for tests and proofs).
`anchor` is the seed the stored `value` was last reconciled with. -/
structure DraftState (α : Type) where
  anchor : α
  value : α
  deriving Repr, BEq

namespace DraftState
variable [BEq α]

/-- A fresh, clean draft of `seed`. -/
def seeded (seed : α) : DraftState α := ⟨seed, seed⟩

/-- The value shown for `seed`. A draft that still equals the seed it was reconciled with is
clean and follows a new seed; an edited draft keeps its value. -/
def resolve (state : DraftState α) (seed : α) : α :=
  if state.anchor != seed && state.value == state.anchor then seed else state.value

/-- Apply a user edit to the value shown for `seed`, recording `seed` as the new anchor. -/
def edit (state : DraftState α) (seed : α) (update : α → α) : DraftState α :=
  ⟨seed, update (state.resolve seed)⟩

/-- Reconcile the stored state with a newly rendered seed without changing what is shown.
After this, a draft that equals the new seed counts as clean against it. -/
def rebase (state : DraftState α) (seed : α) : DraftState α :=
  if state.anchor == seed then state else ⟨seed, state.resolve seed⟩

variable [LawfulBEq α]

/-- An unedited draft re-seeds: it shows whichever seed is current. -/
theorem resolve_of_clean (state : DraftState α) (seed : α) (clean : state.value = state.anchor) :
    state.resolve seed = seed := by
  unfold resolve
  by_cases same : state.anchor = seed <;> simp_all

/-- An edited draft keeps its value whatever the seed becomes. -/
theorem resolve_of_dirty (state : DraftState α) (seed : α) (edited : state.value ≠ state.anchor) :
    state.resolve seed = state.value := by
  simp [resolve, edited]

/-- Against its own anchor, a draft shows its stored value. -/
theorem resolve_anchor (state : DraftState α) : state.resolve state.anchor = state.value := by
  simp [resolve]

/-- Reconciling with the rendered seed never changes what the user sees. -/
theorem resolve_rebase (state : DraftState α) (seed : α) :
    (state.rebase seed).resolve seed = state.resolve seed := by
  unfold rebase
  split
  · rfl
  · exact resolve_anchor ⟨seed, state.resolve seed⟩

/-- An edit is applied to exactly the value the user saw. -/
theorem resolve_edit (state : DraftState α) (seed : α) (update : α → α) :
    (state.edit seed update).resolve seed = update (state.resolve seed) :=
  resolve_anchor ⟨seed, update (state.resolve seed)⟩

/-- `reset` shows the seed and is clean. -/
theorem resolve_seeded (seed : α) : (seeded seed).resolve seed = seed :=
  resolve_anchor (seeded seed)

end DraftState

/-- A local working copy of `seed`, validated by `rules` on every render.

* `errors := rules value`; `dirty := value != seed`.
* When `seed` changes and the draft is not dirty, the draft re-seeds. A dirty draft keeps the
  user's edits; `reset` returns to the current seed.
* `key` is the literal hook site label (the hook checker rejects computed labels).

The state is one `useState` slot plus one effect that reconciles the stored anchor after a
seed change commits; what a render shows never waits for that effect (`resolve_rebase`). -/
def useDraft [BEq α] (seed : α) (rules : α → List ε := fun _ => []) (key : String) :
    Hook (Draft α ε) := do
  let state ← useState (DraftState.seeded seed) key
  let stored := state.value
  let current := stored.resolve seed
  let stale := stored.anchor != seed
  useEffect #[.bool stale] (do
    if stale then state.modify (·.rebase seed)
    pure (pure ())) key
  pure {
    value := current
    errors := rules current
    dirty := current != seed
    set := fun next => state.set ⟨seed, next⟩
    modify := fun update => state.modify (·.edit seed update)
    reset := state.set (DraftState.seeded seed) }

end LeanReact.Domain
