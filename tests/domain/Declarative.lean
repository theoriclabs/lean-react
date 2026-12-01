/- LR-2 (THE-291): declarative pages over the golden spec. `golden/spec/` holds `tsim-app/spec/`
   (§3.1–3.6 of the DDD v2 golden spec): `Domain`, `Schema`, `Views` and `Api` on LeanDB v0.11
   (`view%` v2, `partition%`, `index`, `Versioned`) and LeanAPI v0.8 (`publish`, `.ownerOnly`,
   `ExternalCap`), and the two pages `Pages/FrontPage.lean` and `Pages/Playground.lean`, which
   compile against `LeanReact.Domain` as written (only their record continuations are re-indented
   for Lean 4.36, and `import LeanReact.Domain` is added).

   Here the app mounts those pages over seeded in-memory evidence and checks, on the native
   reference renderer: URL binding (the views' own parameter names, `bank.` prefixes, defaults
   left out), cursor reset on tab/filter/sort changes, overlapping-parameter detection, SSR
   collect mode (with `prefetch := .allTabs` and dependent reads), `viewSection`/`viewOne`,
   `tabs`, `sortControl`, `filterBar`/`facet`, `signInLink`, the unified `useCommand`,
   `versionAhead` and `useDraft` (the `/draft` test page). `GenerateDeclarative.lean` compiles the
   same app for `declarative.test.mjs` and the Chromium E2E (`tests/browser/declarative.spec.mjs`). -/
import spec.Pages.FrontPage
import spec.Pages.Playground
import LeanReact.Domain
import LeanReact.Compiler
import LeanApi.Core.Memory
open LeanDb.Model LeanApi.Core Ontology LeanReact LeanReact.Domain TSimApp TSimApp.Benchmarks TSimApp.AppData

namespace Declarative

/-! ## Test pages beside the golden ones -/

/-- Two views of one endpoint with no `search` prefix: every parameter overlaps. -/
def overlapPage : Page := page "/overlap" do
  let first ← useView api.KernelCatalog
  let second ← useView api.KernelCatalog
  pure (fragment #[viewSection "First" first (body := fun rows => text s!"{rows.size}"),
    viewSection "Second" second (body := fun rows => text s!"{rows.size}")])

/-- A read that depends on loaded data: the first benchmark's playground seed. -/
def SeedTitle : Component String :=
  Component.named "stable:Declarative.SeedTitle" <| component fun slug => do
    let seed ← useView (api.PlaygroundSeed slug)
    pure (viewOne seed (missing := "No seed.") fun s => DOM.p { data := #[("testid", "seed-title")] } #[text s.title])

def firstSeedPage : Page := page "/first-seed" do
  let bench ← useView api.VerifiedBenchmarks
  pure <| viewSection "Benchmarks" bench (controls := #[]) fun rows => match rows[0]? with
    | some row => element SeedTitle row.slug
    | none => text "No rows."

/-- The Playground's `RunDraft` under `useDraft`, with what the Workbench does not show: whether
the draft is dirty, and Reset. `GB300` is offered so a live rule error (uncalibrated) appears. -/
def DraftPanel : Component RunDraft :=
  Component.named "stable:Declarative.DraftPanel" <| component fun seed => do
    let draft ← useDraft seed RunDraft.problems "e2e.draft"
    pure <| DOM.section { ariaLabel := some "Draft" } #[
      facetSelect { label := "Hardware", selected := draft.value.hardware,
                    options := facetOptions #[Hardware.H200, .B200, .B300, .GB300],
                    onChange := fun h => draft.modify ({ · with hardware := h }) },
      facetSelect { label := "Kernel DSL", selected := draft.value.dsl,
                    options := facetOptions #[KernelDsl.triton, .ptx, .cuda],
                    onChange := fun d => draft.modify ({ · with dsl := d }) },
      DOM.p { role := some "status" } #[text (if draft.dirty then "Unsaved edits" else "Matches the seed")],
      DOM.ul { ariaLabel := some "Problems" } (draft.errors.toArray.map fun e => DOM.li {} #[text (Pages.simErrorText e)]),
      DOM.button { onPress := some draft.reset } #[text "Reset"]]

/-- A seed from the address (`?hardware=`), changed by pushing history entries. -/
def draftPage : Page := page "/draft" do
  let (hardware, setHardware) ← useSearchParam "hardware" Hardware.H200 (mode := .push)
  pure <| fragment #[
    DOM.nav { ariaLabel := some "Seed" } (#[Hardware.H200, .B200, .B300].map fun h =>
      DOM.button { onPress := some (setHardware h) } #[text s!"Seed {wireTag h}"]),
    element DraftPanel { hardware, dsl := .triton, manifest := "{}", source := "// kernel" }]

def app : App :=
  { api, pages := [Pages.frontPage] ++ Pages.playgroundPages ++ [overlapPage, firstSeedPage, draftPage],
    signInPath := "/auth/sign-in" }

/-! ## Host-side constructors for the compiled tests -/

def appComponent (client : Contract.Interpreter Action)
    (requestClient : ResourceRequest → Contract.Interpreter Action)
    (streamClient : ResourceRequest → (WireValue → Action Unit) → Contract.Interpreter Action) :
    Component AppProps :=
  app.component client (some requestClient) (some streamClient)

def appProps (shell : ShellProps) (location : String) (actor : Option String) : AppProps :=
  { shell, location, actor }

def shellProps (generation : Nat) (currentGeneration : Action Nat)
    (framework : Contract.CallError Empty → Action Unit) (navigate : String → Action Unit)
    (authenticationChanged : Action Unit) (replace : String → Action Unit) : ShellProps :=
  { generation, currentGeneration, framework, navigate, replace, refresh := pure (), authenticationChanged }

#leanreact_check appComponent

/-! ## Typed signatures (§2.3) -/

example : Hook (ViewHandle VerifiedBenchmarks.Params (PageResult VerifiedBenchmarks) Empty) :=
  useView api.VerifiedBenchmarks
example (slug : String) : Hook (ViewHandle PlaygroundSeed.Key (Option PlaygroundSeed) Empty) :=
  useView (api.PlaygroundSeed slug)
-- `useCommand`'s progress is the endpoint's: `SimEngine`'s `SimStage`, streamed with its codec.
example : Hook (CommandHandle SimulateKernel.Input SimReceipt SimError api.SimulateKernel.Progress) :=
  useCommand api.SimulateKernel
example : api.SimulateKernel.Progress = SimStage := rfl
example : api.AcceptTos.Progress = Unit := rfl
#guard api.SimulateKernel.progressCodec.isSome && api.AcceptTos.progressCodec.isNone
-- `tabs`/`facet` field names resolve their types through `EditableField`.
example (view : ViewHandle VerifiedBenchmarks.Params R E) : Element := tabs view "hardware" #[Hardware.H200, .B200]
example : Facet KernelCatalog.Params := facet "origin"
example (view : ViewHandle KernelCatalog.Params R E) : SortControl KernelCatalog.OrderField := sortControl view
-- `path ==> body` is `page path body`; a `Hook Element` body is a page too.
example : ("/x" ==> (pure empty : Hook Element)).path = "/x" := rfl
#guard Pages.frontPage.prefetch == .allTabs && Pages.frontPage.path == "/"
#guard Pages.playgroundPages.map (·.path) == ["/playground", "/playground/k/:slug", "/playground/run/:id"]
#guard Pages.playgroundPages.all (·.prefetch == .current)
#guard wireTag Hardware.B200 == "B200" && wireTag KernelFamily.gemm == "gemm"
#guard (facetOptions #[Hardware.H200, .B300]).map (fun o => (o.id, o.label)) == #[("H200", "H200"), ("B300", "B300")]
#guard (facetOptions #[Hardware.H200] (label := fun h => s!"{wireTag h} GPU")).map (·.label) == #["H200 GPU"]
#guard signInHref "/auth/sign-in" "/playground/k/a?hardware=B200" == "/auth/sign-in?next=%2Fplayground%2Fk%2Fa%3Fhardware%3DB200"
#guard searchOverlaps [["hardware", "order"], ["bank.family", "bank.order"]] == []
#guard searchOverlaps [["family", "order"], ["family", "order"], ["x"]] == ["family", "order"]
-- `versionAhead` (`503 storage.version_ahead`) reads as a retry-later failure.
#guard loadFailureText (Contract.CallFailure.versionAhead.toCallError (ε := Empty)) ==
  "This data was saved by a newer version of the app. Try again in a moment."
#guard loadFailureText (.transport { code := "network" } : Contract.CallError Empty) == "Unable to load. Try again."

/-! ## Seeded evidence, read in memory through the endpoints' own operations -/

inductive SeedError where
  | duplicate

def ns (raw : Int) : Option (ScaledInt 3) := (ScaledInt.ofRaw raw).toOption
def bps (raw : Int) : Option (ScaledInt 2) := (ScaledInt.ofRaw raw).toOption

/-- Three published kernels (two playground-enabled), one unpublished; verified H200 and B200
runs, plus runs `where` hides. -/
def seedEvidence : Op SeedError Unit := do
  let kernel := fun (slug title : String) (family : KernelFamily) (origin : KernelOrigin) (published playground : Bool) =>
    ({ slug, title, dsl := .triton, family, origin, dtype := "bf16", upstreamRepo := "tsim/kernels",
       sourceUrl := s!"https://example.org/{slug}", sourceCode := s!"// {slug}", defaultManifest := .store "{}",
       publishOnWeb := published, playgroundEnabled := playground } : Kernel)
  let .ok rmsnorm ← Kernel.insert (kernel "rmsnorm-a" "RMSNorm A" .rmsnorm .liger true true) | throw .duplicate
  let .ok gemm ← Kernel.insert (kernel "gemm-b" "GEMM B" .gemm .cutlass true false) | throw .duplicate
  let .ok attention ← Kernel.insert (kernel "attn-c" "Attention C" .attention .flashinfer true true) | throw .duplicate
  let .ok hidden ← Kernel.insert (kernel "hidden-d" "Hidden D" .gemm .community false true) | throw .duplicate
  let .ok campaign ← BenchmarkCampaign.insert
      { campaignKey := "2026-11", hardware := .H200, simulatorSha := "abc123", sourceSha256 := "f00d",
        reproCommand := none } | throw .duplicate
  let run := fun (runKey : String) (kernel : Ref Kernel) (hardware : Hardware) (actual simulated absError : Int)
      (status : RunStatus) (published latest : Bool) =>
    ({ runKey, kernel, campaign, hardware, shapeLabel := "4096", actualNs := ns actual, simulatedNs := ns simulated,
       absErrorBps := bps absError, evidence := some .exactBytes, status, profile := none,
       publishOnWeb := published, isLatest := latest } : KernelRun)
  let runs := [
    run "r1" rmsnorm .H200 10000 9570 430 .verified true true,
    run "r2" gemm .H200 20000 21000 500 .verified true true,
    run "r3" attention .H200 30000 30300 100 .verified true true,
    run "r4" rmsnorm .B200 12000 12120 100 .verified true true,
    run "r5" gemm .H200 20000 26000 3000 .simOnly true true,
    run "r6" hidden .H200 10000 10100 100 .verified false true]
  for row in runs do
    let .ok _ ← KernelRun.insert row | throw .duplicate

private def check (label : String) (condition : Bool) : IO Unit :=
  unless condition do throw (IO.userError ("FAIL: " ++ label))

private def parsed (value : Validation A) : IO A :=
  match value with | .ok value => pure value | .error _ => throw (IO.userError "fixture value rejected")

def store : IO LeanApi.Memory.Store := do
  let initial : LeanApi.Memory.Store := { now := ← parsed (Instant.ofEpochSeconds 1000) }
  match LeanApi.Memory.command (seedEvidence : Flow .command OpScope _ _) initial with
  | .ok (.ok (), seeded) => pure seeded
  | _ => throw (IO.userError "FAIL: seeding")

/-- The cache entry a server would preload for `read`, answered by a published view's operation. -/
def answer (operation : Operation .query Actor I O Empty) (actor : Actor OpScope) (data : LeanApi.Memory.Store)
    (read : CollectedRead) : IO (Option QueryCacheEntry) := do
  let contract := operation.contract
  if read.operation != contract.identity then return none
  let .ok input := contract.inputCodec.decode read.input | return none
  match LeanApi.Memory.read (operation.body actor input) data with
  | .ok (.ok output, _) =>
    let entities := operationReadEntities operation.metadata
    return some ⟨queryCacheKey none 0 contract.identity read.input entities, queryAuthorityKey none 0, entities,
      contract.outputCodec.encode output⟩
  | _ => return none

/-- Every public view of the spec's api, answered in memory. -/
def runRead (data : LeanApi.Memory.Store) (read : CollectedRead) : IO (Option QueryCacheEntry) := do
  for attempt in [answer api.VerifiedBenchmarks.operation () data read, answer api.KernelCatalog.operation () data read,
      answer (api.PlaygroundSeed "").operation () data read] do
    if let some entry ← attempt then return some entry
  return none

/-! ## Rendering the app natively -/

/-- History replacements and pushes the app asked for. -/
structure Host where
  replaced : IO.Ref (Array String)
  framework : IO.Ref (Array String)

def Host.create : IO Host := do pure ⟨← IO.mkRef #[], ← IO.mkRef #[]⟩

def Host.shell (host : Host) : ShellProps :=
  { generation := 0, currentGeneration := pure 0
    framework := fun _ => ⟨host.framework.modify (·.push "framework")⟩
    navigate := fun path => ⟨host.replaced.modify (·.push ("push " ++ path))⟩
    replace := fun path => ⟨host.replaced.modify (·.push path)⟩
    refresh := pure () }

def view (host : Host) (location : String) (preloaded : List QueryCacheEntry := [])
    (collect : Option CollectSink := none) : Element :=
  element (app.component detachedShell.client) { shell := host.shell, location, preloaded, collect }

def render (host : Host) (location : String) (preloaded : List QueryCacheEntry := []) : IO RenderedTree := do
  pure (← Reference.render (view host location preloaded) (some (← History.create location))).value

partial def textOf : RenderedTree → String := Reference.RenderedTree.textContent

/-- The first node `accept`ed, depth first. -/
partial def findTree (tree : RenderedTree) (accept : RenderedTree → Bool) : Option RenderedTree :=
  if accept tree then some tree else match tree with
    | .node _ _ children | .fragment children => children.findSome? (findTree · accept)
    | .keyed _ child | .child _ _ child => findTree child accept
    | .text _ => none

partial def allTrees (tree : RenderedTree) (accept : RenderedTree → Bool) : Array RenderedTree :=
  (if accept tree then #[tree] else #[]) ++ match tree with
    | .node _ _ children | .fragment children => children.flatMap (allTrees · accept)
    | .keyed _ child | .child _ _ child => allTrees child accept
    | .text _ => #[]

def attrs : RenderedTree → Array Attribute
  | .node _ attributes _ => attributes
  | _ => #[]

def isNode (tag : String) : RenderedTree → Bool
  | .node t _ _ => t == tag
  | _ => false

def button (tree : RenderedTree) (label : String) : IO (Array Attribute) := do
  let some found := findTree tree fun t => isNode "button" t && textOf t == label
    | throw (IO.userError s!"FAIL: no button {label}")
  pure (attrs found)

def labelled (tree : RenderedTree) (tag label : String) : IO (Array Attribute) := do
  let some found := findTree tree fun t => isNode tag t && Reference.attribute? (attrs t) "aria-label" == some label
    | throw (IO.userError s!"FAIL: no {tag} labelled {label}")
  pure (attrs found)

def sectionOf (tree : RenderedTree) (title : String) : IO RenderedTree := do
  let some found := findTree tree fun t => isNode "section" t && Reference.attribute? (attrs t) "aria-label" == some title
    | throw (IO.userError s!"FAIL: no section {title}")
  pure found

def boolAttr (attributes : Array Attribute) (name : String) : Option Bool :=
  attributes.findSome? fun | .bool n value => if n == name then some value else none | _ => none

/-- Press `label` at `location`; the location the app replaced it with. -/
def pressAt (data : LeanApi.Memory.Store) (location label : String) : IO String := do
  let host ← Host.create
  let preloaded ← preloadFor data location
  Reference.dispatchPress (← button (← render host location preloaded) label)
  pure ((← host.replaced.get).back?.getD "")
where
  preloadFor (data : LeanApi.Memory.Store) (location : String) : IO (List QueryCacheEntry) := do
    let host ← Host.create
    match ← Collect.preload (fun entries sink => view host location entries (some sink)) (runRead data) location with
    | .ok entries => pure entries
    | .error overlaps => throw (IO.userError s!"FAIL: overlaps {overlaps}")

def changeAt (data : LeanApi.Memory.Store) (location tag label value : String) : IO String := do
  let host ← Host.create
  let preloaded ← pressAt.preloadFor data location
  Reference.dispatchChange (← labelled (← render host location preloaded) tag label) { value }
  pure ((← host.replaced.get).back?.getD "")

def inputOf (read : CollectedRead) (field : String) : Lean.Json :=
  (read.input.getObjVal? field).toOption.getD .null

/-! ## The checks -/

def urlBinding (data : LeanApi.Memory.Store) : IO Unit := do
  -- The views' own parameter names: `hardware`, `order`; the catalog under `bank.`.
  let host ← Host.create
  let location := "/?hardware=B200&order=actualNs&bank.family=gemm"
  let preloaded ← pressAt.preloadFor data location
  let tree ← render host location preloaded
  let page := textOf tree
  let bench := textOf (← sectionOf tree "Benchmarks")
  let bank := textOf (← sectionOf tree "Kernel bank")
  check "B200 rows only" (bench.contains "RMSNorm A" && !bench.contains "GEMM B")
  check "bank filtered to gemm" (bank.contains "GEMM B" && !bank.contains "Attention C")
  check "the hardware tab is pressed" (boolAttr (← button tree "B200") "aria-pressed" == some true)
  check "other tabs are not" (boolAttr (← button tree "H200") "aria-pressed" == some false)
  check "the count from count := true" (page.contains "1 result")
  -- A tab change keeps the order and drops nothing else; defaults stay out of the address.
  check "tab B300" ((← pressAt data location "B300") == "/?bank.family=gemm&hardware=B300&order=actualNs")
  check "a required filter is always written" ((← pressAt data "/?hardware=B200" "H200") == "/?hardware=H200")
  -- Sorting: the active key flips its direction, another key sorts ascending.
  check "sort the active key: desc" ((← pressAt data "/?hardware=B200&order=actualNs" "Actual") ==
    "/?hardware=B200&order=actualNs&dir=desc")
  check "sort another key: asc" ((← pressAt data "/?hardware=B200&order=actualNs&dir=desc" "Simulated") ==
    "/?hardware=B200&order=simulatedNs")
  -- The prefixed filter bar.
  check "facet: family" ((← changeAt data "/?hardware=B200" "select" "Family" "attention") ==
    "/?hardware=B200&bank.family=attention")
  check "facet: All clears it" ((← changeAt data "/?bank.family=gemm" "select" "Family" "") == "/")
  -- Invalid and duplicate parameters are ignored; the input keeps its default.
  let fallback ← render host "/?hardware=XYZ&bank.family=gemm&bank.family=rmsnorm" (← pressAt.preloadFor data "/")
  check "an invalid enum value reads as the default tab" (boolAttr (← button fallback "H200") "aria-pressed" == some true)

def cursorReset (data : LeanApi.Memory.Store) : IO Unit := do
  -- Two rows per page: a cursor appears, and Next page writes it.
  let next ← pressAt data "/?hardware=H200&limit=2" "Next page"
  check "next page writes the cursor" (next.startsWith "/?hardware=H200&limit=2&cursor=v2.")
  let host ← Host.create
  let preloaded ← pressAt.preloadFor data next
  let paged ← render host next preloaded
  check "the second page has the third row" (textOf paged |>.contains "RMSNorm A")
  check "the second page can go back to the first" ((← pressAt data next "First page") == "/?hardware=H200&limit=2")
  check "the cursor survives a render" (boolAttr (← button paged "H200") "aria-pressed" == some true)
  -- Any change but the cursor resets it: tab, sort and filter.
  check "tab resets the cursor" ((← pressAt data next "B200") == "/?hardware=B200&limit=2")
  let sorted ← pressAt data next "Error"
  let sortedFirst ← pressAt data "/?hardware=H200&limit=2" "Error"
  check "sort resets the cursor" (sorted == "/?hardware=H200&dir=desc&limit=2" && sortedFirst == "/?hardware=H200&dir=desc&limit=2")
  let bankNext ← pressAt data "/?bank.limit=1" "Next page"
  check "the prefixed cursor" (bankNext.startsWith "/?bank.limit=1&bank.cursor=v2.")
  check "filter resets the prefixed cursor" ((← changeAt data bankNext "select" "Origin" "liger") ==
    "/?bank.origin=liger&bank.limit=1")
  -- A bad cursor token is ignored; the other parameters still apply.
  let host ← Host.create
  let bad ← render host "/?hardware=B200&cursor=nonsense" (← pressAt.preloadFor data "/?hardware=B200")
  check "a bad cursor is ignored" (boolAttr (← button bad "B200") "aria-pressed" == some true &&
    (textOf (← sectionOf bad "Benchmarks")).contains "RMSNorm A")

def collectMode (data : LeanApi.Memory.Store) : IO Unit := do
  let host ← Host.create
  -- `prefetch := .allTabs`: the current read, the catalog, and every tab with its cursor reset.
  let paged ← pressAt data "/?hardware=H200&limit=2" "Next page"
  let location := paged.replace "hardware=H200" "hardware=B200"
  let found ← Collect.pass (fun sink => view host location [] (some sink)) location
  let bench := found.reads.filter (·.operation.name == "VerifiedBenchmarks")
  let none' : Lean.Json := .mkObj [("tag", .str "none")]
  check "collect: one read per tab plus the current page" (bench.size == 4)
  check "collect: the current read keeps its cursor" (bench.any fun r =>
    inputOf r "hardware" == .str "B200" && inputOf r "cursor" != none')
  check "collect: every tab, cursor reset, limit kept" ((["H200", "B200", "B300"].all fun hw =>
    bench.any fun r => inputOf r "hardware" == .str hw && inputOf r "cursor" == none' && inputOf r "limit" == (2 : Nat)))
  check "collect: the bank view" (found.reads.any (·.operation.name == "KernelCatalog"))
  check "collect: claims" (found.claims.map (·.2) == #[["hardware", "order", "dir", "limit", "cursor"],
    ["bank.family", "bank.origin", "bank.order", "bank.dir", "bank.limit", "bank.cursor"]])
  check "collect: no overlap" found.overlaps.isEmpty
  -- A `.current` page records only what it reads.
  let seed ← Collect.pass (fun sink => view host "/playground/k/rmsnorm-a" [] (some sink)) "/playground/k/rmsnorm-a"
  check "collect: the seed read, bound from the path" (seed.reads.map (inputOf · "slug") == #[.str "rmsnorm-a"])
  -- Dependent reads: the second pass finds the seed of the first benchmark row.
  match ← Collect.preload (fun entries sink => view host "/first-seed" entries (some sink)) (runRead data) "/first-seed" with
  | .ok entries =>
    check "collect: two passes, two reads" (entries.length == 2)
    let tree ← render host "/first-seed" entries
    check "collect: the dependent read is preloaded" (textOf tree |>.contains "Attention C")
  | .error _ => throw (IO.userError "FAIL: dependent collect")
  -- Overlapping parameter names are a collect-pass error.
  let overlap ← Collect.pass (fun sink => view host "/overlap" [] (some sink)) "/overlap"
  check "collect: overlap detected" (overlap.overlaps == ["family", "origin", "order", "dir", "limit", "cursor"])
  match ← Collect.preload (fun entries sink => view host "/overlap" entries (some sink)) (runRead data) "/overlap" with
  | .error keys => check "collect: preload refuses overlaps" (keys.contains "family")
  | .ok _ => throw (IO.userError "FAIL: overlap preloaded")
  -- Collect mode never fetches: a page with nothing preloaded is still loading.
  let tree ← render host "/" []
  check "no preload: loading" (textOf tree |>.contains "Loading…")

def sections (data : LeanApi.Memory.Store) : IO Unit := do
  let host ← Host.create
  let preloaded ← pressAt.preloadFor data "/"
  let tree ← render host "/" preloaded
  let page := textOf tree
  check "hero" (page.contains "Virtual GPUs for Frontier Kernels")
  let bench := textOf (← sectionOf tree "Benchmarks")
  let posOf := fun (needle : String) => ((bench.splitOn needle)[0]!).length
  check "rows in the default order (absErrorBps asc)" (posOf "Attention C" < posOf "RMSNorm A" && posOf "RMSNorm A" < posOf "GEMM B")
  check "derived errorPct" (page.contains "-4.30%" && page.contains "+5.00%")
  check "micros" (page.contains "0.01 μs")
  check "3 results" (page.contains "3 results")
  check "sortable headers announce the order" ((allTrees tree fun t => isNode "th" t &&
    Reference.attribute? (attrs t) "aria-sort" == some "ascending").size == 2)
  check "tabs group" ((← labelled tree "div" "Hardware").size > 0)
  check "filters group" ((← labelled tree "div" "Filters").size > 0)
  let family ← labelled tree "select" "Family"
  check "family select: All selected" (Reference.attribute? family "value" == some "")
  let bank := textOf (← sectionOf tree "Kernel bank")
  check "bank: published kernels only, by slug" (bank.contains "Attention C" && !bank.contains "Hidden D")
  -- `viewOne`: a row, a hidden or missing row, and the Playground's workbench.
  let seed ← pressAt.preloadFor data "/playground/k/rmsnorm-a"
  let playground ← render host "/playground/k/rmsnorm-a" seed
  check "viewOne renders the workbench" (textOf playground |>.contains "Simulate")
  check "the manifest editor is seeded" ((findTree playground fun t =>
    Reference.attribute? (attrs t) "aria-label" == some "Launch manifest").isSome)
  let hiddenSeed ← pressAt.preloadFor data "/playground/k/gemm-b"
  check "viewOne: missing" (textOf (← render host "/playground/k/gemm-b" hiddenSeed) |>.contains
    "This kernel is not available in the Playground.")
  check "viewOne: the starter slug" (textOf (← render host "/playground" []) |>.contains "Loading…")

/-- A handle in a given state, for the failure paths. -/
def failedHandle (error : Contract.CallError Empty) : ViewHandle KernelCatalog.Params (PageResult KernelCatalog) Empty :=
  { params := {}, state := .failed error none, setParams := fun _ => pure (), retry := pure () }

def failures : IO Unit := do
  let versionAhead := Contract.CallFailure.versionAhead.toCallError (ε := Empty)
  let tree ← render' (viewSection "Kernels" (failedHandle versionAhead) (body := fun _ => empty))
  check "versionAhead: retry later" (textOf tree |>.contains "newer version of the app")
  check "versionAhead: a Retry button" (findTree tree fun t => isNode "button" t && textOf t == "Retry").isSome
  let signedOut ← render' (viewSection "Runs" (failedHandle .unauthenticated) (body := fun _ => empty))
  let some link := findTree signedOut (isNode "a") | throw (IO.userError "FAIL: no sign-in link")
  check "unauthenticated: a sign-in link back here" (Reference.attribute? (attrs link) "href" == some "/sign-in?next=%2F")
  let one : ViewHandle SavedUserRun.Key (Option SavedUserRun) Empty :=
    { params := ⟨← parsed (Ref.parse "7")⟩, state := .ready none, setParams := fun _ => pure (), retry := pure () }
  check "viewOne: none is missing" (textOf (← render' (viewOne one "Run not found." fun _ => empty)) == "Run not found.")
where
  render' (element : Element) : IO RenderedTree := do pure (← Reference.render element).value

def signIn : IO Unit := do
  let host ← Host.create
  let tree ← render host "/playground/run/7" []
  check "owner-only run page renders (loading in collect-less SSR)" (textOf tree |>.contains "Loading…")
  -- `signInLink` reads the app's sign-in path and the current location.
  let linkApp : App := { api, pages := ["/needs-auth" ==> signInLink "Sign in to simulate"], signInPath := "/auth/sign-in" }
  let tree ← pure (← Reference.render (element (linkApp.component detachedShell.client)
    { shell := host.shell, location := "/needs-auth?x=1" })).value
  let some link := findTree tree (isNode "a") | throw (IO.userError "FAIL: no link")
  check "signInLink href" (Reference.attribute? (attrs link) "href" == some "/auth/sign-in?next=%2Fneeds-auth%3Fx%3D1")
  check "signInLink label" (textOf link == "Sign in to simulate")

def drafts : IO Unit := do
  let host ← Host.create
  let tree ← render host "/draft?hardware=B200" []
  check "draft: seeded from the address" (Reference.attribute? (← labelled tree "select" "Hardware") "value" == some "B200")
  check "draft: clean" (textOf tree |>.contains "Matches the seed")
  -- A seed button pushes a history entry; it never replaces one.
  Reference.dispatchPress (← button tree "Seed B300")
  check "draft: seed pushes" ((← host.replaced.get).back? == some "push /draft?hardware=B300")

def main : IO Unit := do
  let data ← store
  urlBinding data
  cursorReset data
  collectMode data
  sections data
  failures
  signIn
  drafts
  IO.println "PASS declarative pages: URL binding, cursor reset, collect mode, sections, failures, sign-in, drafts"

#eval main

end Declarative
