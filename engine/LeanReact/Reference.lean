import LeanReact.Core

namespace LeanReact.Reference

/-- A prepared native render. Effects stay queued until `commit`. No DOM or reconciliation. -/
structure Prepared (α : Type) where
  value : α
  trace : Array HookSite
  effects : Array (Action (Action Unit))

private def environment (history : Option History) : IO RenderEnv := do
  pure { trace := ← IO.mkRef #[], effects := ← IO.mkRef #[], history := ← match history with
    | some history => pure history
    | none => History.create }

/-- Pass a `History` to share in-memory navigation across renders; otherwise each render starts at `/`. -/
def runHook (work : Hook α) (history : Option History := none) : IO (Prepared α) := do
  let env ← environment history
  let value ← work.runRender env
  pure ⟨value, ← env.trace.get, ← env.effects.get⟩

def render (value : Element) (history : Option History := none) : IO (Prepared RenderedTree) := do
  let env ← environment history
  let tree ← value.renderTree env
  pure ⟨tree, ← env.trace.get, ← env.effects.get⟩

def runAction (work : Action α) : IO α := work.runIO

/-- Setup runs in order. Unmount cleanup is idempotent and runs in reverse order.
If a setup fails, already acquired resources are cleaned up before propagating the error. -/
def Prepared.commit (prepared : Prepared α) : IO (Action Unit) := do
  let cleanups ← IO.mkRef (#[] : Array (Action Unit))
  let dispose : Action Unit := ⟨do
    let pending ← cleanups.get
    cleanups.set #[]
    let mut firstError : Option IO.Error := none
    for cleanup in pending.reverse do
      try cleanup.runIO catch error =>
        if firstError.isNone then firstError := some error
    if let some error := firstError then throw error⟩
  try
    for setup in prepared.effects do
      let cleanup ← setup.runIO
      cleanups.modify (·.push cleanup)
    pure dispose
  catch error =>
    try dispose.runIO catch _ => pure ()
    throw error

partial def RenderedTree.textContent : LeanReact.RenderedTree → String
  | .text value => value
  | .node _ _ children | .fragment children => String.join (children.toList.map textContent)
  | .keyed _ child | .child _ _ child => textContent child

def escapeHtml (value : String) : String :=
  value.replace "&" "&amp;" |>.replace "<" "&lt;" |>.replace ">" "&gt;" |>.replace "\"" "&quot;" |>.replace "'" "&#x27;"

private def htmlName (name : String) : Bool :=
  !name.isEmpty && name.toList.all (fun c => c.isAlphanum || c == '-' || c == '_' || c == ':')

private def kebabCase (name : String) : String :=
  String.join (name.toList.map fun c =>
    if c.isUpper then "-" ++ String.singleton c.toLower else String.singleton c)

private def cssName (name : String) : String :=
  if name.startsWith "--" then name
  else (if name.startsWith "ms" then "-" else "") ++ kebabCase name

private def htmlAttrName (name : String) : String :=
  match name with
  | "className" => "class"
  | "htmlFor" => "for"
  | "strokeWidth" | "strokeLinecap" | "strokeLinejoin" | "strokeDasharray" | "strokeOpacity"
  | "fillOpacity" | "fillRule" | "markerStart" | "markerMid" | "markerEnd" | "textAnchor"
  | "dominantBaseline" => kebabCase name
  | "xlinkHref" => "xlink:href"
  | "viewBox" | "preserveAspectRatio" | "markerWidth" | "markerHeight" | "markerUnits"
  | "refX" | "refY" | "gradientUnits" | "gradientTransform" => name
  | _ => name.toLower

private def htmlAttrs (attributes : Array Attribute) : List (String × Option String) :=
  attributes.toList.foldl (fun attrs attr =>
    let put := fun name value => attrs.filter (·.1 != name) ++ [(name, value)]
    match attr with
    | .string name value =>
      let name := htmlAttrName name
      if !htmlName name || name.startsWith "on" ||
          ["dangerouslysetinnerhtml", "srcdoc", "key", "ref", "suppresshydrationwarning"].contains name then attrs
      else
        let uri := String.ofList (value.toList.filter (fun c => c != '\t' && c != '\n' && c != '\r'))
        let unsafeUrl := ["href", "src", "action", "formaction", "xlink:href"].contains name &&
          (uri.trimAscii.toString.toLower.startsWith "javascript:")
        put name (if unsafeUrl then none else some value)
    | .bool name value =>
      let name := htmlAttrName name
      if name.startsWith "aria-" || name.startsWith "data-" ||
          ["contenteditable", "draggable", "spellcheck", "focusable"].contains name then
        if htmlName name then put name (some (toString value)) else attrs
      else if ["allowfullscreen", "autofocus", "autoplay", "checked", "controls", "default", "defer",
          "disabled", "download", "hidden", "loop", "multiple", "muted", "nomodule", "open",
          "playsinline", "readonly", "required", "reversed", "selected"].contains name then
        put name (if value then some "" else none)
      else attrs
    | .style entries =>
      let style := ";".intercalate (entries.toList.filterMap fun (name, value) =>
        let name := cssName name
        if value.isEmpty || !htmlName name then none else some (name ++ ":" ++ value.trimAscii.toString))
      put "style" (if style.isEmpty then none else some style)
    | .activateRow _ => put "tabindex" (some "0")
    | _ => attrs) []

private def serializeAttrs (attrs : List (String × Option String)) : String :=
  String.join (attrs.filterMap fun (name, value) =>
    value.map (fun value => " " ++ name ++ "=\"" ++ escapeHtml value ++ "\""))

private partial def htmlTree (tree : LeanReact.RenderedTree) (previousText : Bool)
    (selection : Option String) : String × Bool :=
  match tree with
  | .text value =>
    if value.isEmpty then ("", previousText)
    else ((if previousText then "<!-- -->" else "") ++ escapeHtml value, true)
  | .keyed _ child | .child _ _ child => htmlTree child previousText selection
  | .fragment children => renderChildren children previousText selection
  | .node tag attributes children =>
    let lower := tag.toLower
    if !htmlName tag || ["script", "style", "iframe", "plaintext", "xmp", "noscript"].contains lower then
      ("", previousText)
    else
      let attrs := htmlAttrs attributes
      let value := (attrs.lookup "value").join.or ((attrs.lookup "defaultvalue").join)
      let attrs := attrs.filter (·.1 != "defaultvalue")
      let void := ["area", "base", "br", "col", "embed", "hr", "img", "input", "link",
        "meta", "param", "source", "track", "wbr"].contains lower
      let attrs := if lower == "textarea" || lower == "select" then attrs.filter (·.1 != "value")
        else if lower == "input" then attrs.filter (·.1 != "value") ++ [("value", value)]
        else if lower == "option" && selection.isSome then
          let optionValue := value.getD (String.join (children.toList.map RenderedTree.textContent))
          attrs.filter (·.1 != "selected") ++ [("selected", if selection == some optionValue then some "" else none)]
        else attrs
      let start := "<" ++ tag ++ serializeAttrs attrs ++ ">"
      if void then (start, false)
      else
        let body := if lower == "textarea" then
            escapeHtml (value.getD (String.join (children.toList.map RenderedTree.textContent)))
          else (renderChildren children false (if lower == "select" then value else selection)).1
        let padding := if ["pre", "listing", "textarea"].contains lower && body.startsWith "\n" then "\n" else ""
        (start ++ padding ++ body ++ "</" ++ tag ++ ">", false)
where
  renderChildren (children : Array LeanReact.RenderedTree) (previousText : Bool) (selection : Option String) :
      String × Bool :=
    children.foldl (fun (html, previousText) child =>
      let (next, text) := htmlTree child previousText selection
      (html ++ next, text)) ("", previousText)

/-- Serialize a reference render for HTML. Child and keyed wrappers are transparent, including
    foreign components' native stand-ins. Compatible browser trees can hydrate the markup. -/
def RenderedTree.toHtml (tree : LeanReact.RenderedTree) : String :=
  (htmlTree tree false none).1

/-- Depth-first search for the first node accepted by `accept`, returning its recorded attributes. -/
partial def RenderedTree.findNode? (tree : LeanReact.RenderedTree) (accept : String → Array Attribute → Bool) :
    Option (Array Attribute) :=
  match tree with
  | .text _ => none
  | .node tag attributes children =>
    if accept tag attributes then some attributes else children.findSome? (findNode? · accept)
  | .fragment children => children.findSome? (findNode? · accept)
  | .keyed _ child | .child _ _ child => findNode? child accept

def attribute? (attributes : Array Attribute) (name : String) : Option String :=
  attributes.findSome? fun attr => match attr with
    | .string attrName value => if attrName == name then some value else none
    | _ => none

def RenderedTree.byId? (tree : LeanReact.RenderedTree) (id : String) : Option (Array Attribute) :=
  RenderedTree.findNode? tree fun _ attributes => attribute? attributes "id" == some id
def RenderedTree.byTag? (tree : LeanReact.RenderedTree) (tag : String) : Option (Array Attribute) :=
  RenderedTree.findNode? tree fun nodeTag _ => nodeTag == tag
def RenderedTree.byTestId? (tree : LeanReact.RenderedTree) (testId : String) : Option (Array Attribute) :=
  RenderedTree.findNode? tree fun _ attributes => attribute? attributes "data-testid" == some testId

/-- Event dispatch on one inspected node's attributes: every matching handler runs in attribute order.
This models a single target, not browser bubbling; `dispatchSubmit` stands for an already prevented default. -/
def dispatchPress (attributes : Array Attribute) (event : PressEvent := {}) : IO Unit := do
  for attr in attributes do
    match attr with
    | .press handler => (handler event).runIO
    | .activateRow work => work.runIO
    | _ => pure ()
def dispatchChange (attributes : Array Attribute) (event : ChangeEvent) : IO Unit := do
  for attr in attributes do if let .change handler := attr then (handler event).runIO
def dispatchInput (attributes : Array Attribute) (event : InputEvent) : IO Unit := do
  for attr in attributes do if let .input handler := attr then (handler event).runIO
def dispatchPaste (attributes : Array Attribute) (event : PasteEvent) : IO Unit := do
  for attr in attributes do if let .paste handler := attr then (handler event).runIO
def dispatchFocus (attributes : Array Attribute) (event : FocusEvent := {}) : IO Unit := do
  for attr in attributes do if let .focus handler := attr then (handler event).runIO
def dispatchBlur (attributes : Array Attribute) (event : FocusEvent := {}) : IO Unit := do
  for attr in attributes do if let .blur handler := attr then (handler event).runIO
def dispatchKeyUp (attributes : Array Attribute) (event : KeyEvent) : IO Unit := do
  for attr in attributes do if let .keyUp handler := attr then (handler event).runIO
def dispatchPointerDown (attributes : Array Attribute) (event : PointerEvent := {}) : IO Unit := do
  for attr in attributes do if let .pointerDown handler _ := attr then (handler event).runIO
def dispatchPointerMove (attributes : Array Attribute) (event : PointerEvent := {}) : IO Unit := do
  for attr in attributes do if let .pointerMove handler := attr then (handler event).runIO
def dispatchPointerUp (attributes : Array Attribute) (event : PointerEvent := {}) : IO Unit := do
  for attr in attributes do if let .pointerUp handler := attr then (handler event).runIO
def dispatchWheel (attributes : Array Attribute) (event : WheelEvent := {}) : IO Unit := do
  for attr in attributes do if let .wheel handler := attr then (handler event).runIO
def dispatchSubmit (attributes : Array Attribute) : IO Unit := do
  for attr in attributes do if let .submit handler := attr then handler.runIO
/-- Stands for an unmodified primary click on a router link. -/
def dispatchNavigate (attributes : Array Attribute) : IO Unit := do
  for attr in attributes do if let .navigate handler := attr then handler.runIO
/-- The recorded outcome: any handler asking to prevent the default wins, as in the browser. -/
def dispatchKeyDown (attributes : Array Attribute) (event : KeyEvent) : IO KeyOutcome := do
  let mut outcome := KeyOutcome.continue
  for attr in attributes do
    match attr with
    | .keyDown handler =>
      if (← (handler event).runIO) == .preventDefault then outcome := .preventDefault
    | .activateRow work =>
      if event.key == "Enter" || event.key == " " then
        if !event.«repeat» then work.runIO
        outcome := .preventDefault
    | _ => pure ()
  pure outcome

end LeanReact.Reference
