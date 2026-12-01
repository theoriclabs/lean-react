import LeanReact.Virtual
import LeanReact.Program.KeyedTable
import LeanDb.Model.ScaledInt
import LeanJS.Portable

namespace LeanDb.Model

/-- Format the exact fixed-point value without converting to a floating-point number. -/
def ScaledInt.format (value : ScaledInt decimals) (suffix : String := "") (showPlus : Bool := false) : String :=
  value.raw.formatFixed decimals suffix showPlus

end LeanDb.Model

namespace LeanReact.Domain
open LeanReact

inductive Align where
  | left | right | center

private def Align.css : Align → String
  | .left => "left"
  | .right => "right"
  | .center => "center"

/-- The displayed order. The caller owns the sort state and supplies rows in that order. -/
abbrev OrderDir := LeanDb.Model.OrderDir

namespace OrderDir
export LeanDb.Model.OrderDir (asc desc)
end OrderDir

structure Column (Row SortKey : Type) where
  id : String
  header : String
  sortKey : Option SortKey := none
  align : Align := .left
  numeric : Bool := false
  cell : Row → Element

/-- A table's sort state and how to change it (`sortControl view` for a published view):
the active order key and direction, and what clicking a sortable header does. -/
structure SortControl (O : Type) where
  current : O × OrderDir
  onSort : O → Action Unit

structure VirtualConfig where
  /-- The fixed data-row height in CSS pixels. -/
  rowHeight : Nat
  /-- The scroll viewport height in CSS pixels, including the header. -/
  height : Nat
  overscan : Nat := 4

structure ViewTableProps (Row SortKey : Type) where
  rows : Array Row
  /-- A unique, stable identity across sorts, filtering and updates. -/
  rowKey : Row → String
  /-- Column IDs are unique. Assign a sort key to at most one column. -/
  columns : List (Column Row SortKey)
  /-- Deprecated: use `sorting`. -/
  sort : Option (SortKey × OrderDir) := none
  /-- Deprecated: use `sorting`. -/
  onSort : Option (SortKey → Action Unit) := none
  /-- The sort state and its control (`sorting := some (sortControl view)`); wins over `sort`/`onSort`. -/
  sorting : Option (SortControl SortKey) := none
  isFetching : Bool := false
  empty : Element
  onRowClick : Option (Row → Action Unit) := none
  virtualize : Option VirtualConfig := none
  ariaLabel : Option String := none

attribute [deprecated ViewTableProps.sorting "use `sorting := some control` (`sortControl view`)" +typeChanged (since := "0.6.0")]
  ViewTableProps.sort ViewTableProps.onSort

set_option linter.deprecated false in
/-- The active sort and its handler: `sorting` when given, else the deprecated `sort`/`onSort`. -/
private def ViewTableProps.activeSort (props : ViewTableProps Row SortKey) :
    Option (SortKey × OrderDir) × Option (SortKey → Action Unit) :=
  match props.sorting with
  | some control => (some control.current, some control.onSort)
  | none => (props.sort, props.onSort)

/-- Read a reconciled keyed table into the typed view, retaining the stored identities. -/
def ViewTableProps.ofKeyedTable {Id : Type} (table : Program.KeyedTable Id Row) (key : Id → String)
    (columns : List (Column Row SortKey)) (empty : Element) : ViewTableProps (Id × Row) SortKey :=
  { rows := table.entries.toArray
    rowKey := fun entry => key entry.1
    columns := columns.map fun col => {
      id := col.id
      header := col.header
      sortKey := col.sortKey
      align := col.align
      numeric := col.numeric
      cell := fun entry => col.cell entry.2 }
    empty }

private def Column.style (col : Column Row SortKey) : Array (DOM.StyleProp × String) :=
  #[(.textAlign, col.align.css)] ++ (if col.numeric then #[(.fontVariantNumeric, "tabular-nums")] else #[])

private def header [BEq SortKey] (props : ViewTableProps Row SortKey)
    (columns : Array (Column Row SortKey)) (virtual : Bool) : Element :=
  let (active, onSort) := props.activeSort
  DOM.thead (if virtual then { style := #[(.position, "sticky"), (.top, "0"), (.background, "Canvas"), (.zIndex, "1")] }
    else {}) #[node "tr" (if virtual then #[.string "aria-rowindex" "1"] else #[]) (columns.map fun col =>
    let attrs : Array Attribute := match col.sortKey with
      | none => #[]
      | some key =>
        let direction := match active with
          | some (active, .asc) => if active == key then "ascending" else "none"
          | some (active, .desc) => if active == key then "descending" else "none"
          | none => "none"
        #[.string "aria-sort" direction]
    let label := #[text col.header]
    let children := match col.sortKey, onSort with
      | some key, some onSort => #[DOM.button { onPress := some (onSort key) } label]
      | _, _ => label
    let dom : DOM.Props := { style := col.style }
    keyed (Key.string col.id) (node "th" (dom.attributes ++ #[.string "scope" "col"] ++ attrs) children))]

private def px (n : Nat) : String := toString n ++ "px"

private def dataRow (columns : Array (Column Row SortKey)) (onRowClick : Option (Row → Action Unit))
    (row : Row) (position : Option (Nat × Nat)) : Element :=
  let attrs : Array Attribute := match position with
    | some (index, _) => #[.string "aria-rowindex" (toString (index + 2))]
    | none => #[]
  let attrs := match onRowClick with
    | some callback => attrs.push (.activateRow (callback row))
    | none => attrs
  node "tr" attrs (columns.map fun col =>
    let cell := col.cell row
    let (style, body) := match position with
      | none => (col.style, cell)
      | some (_, height) => (col.style.push (.padding, "0"),
          DOM.div { style := #[(.height, px height), (.overflow, "hidden"), (.whiteSpace, "nowrap")] } #[cell])
    keyed (Key.string col.id) (DOM.td { style } #[body]))

private def spacer (columns height : Nat) : Element :=
  if height == 0 then empty else
  node "tr" #[.bool "aria-hidden" true] #[DOM.td {
    colSpan := some columns
    style := #[(.height, px height), (.padding, "0"), (.border, "0")] } #[]]

/-- A table of typed cells. When virtualized, cells are single-line and clipped to the fixed
row height. Use a positive row height and a viewport tall enough to show the header and rows. -/
def viewTable [BEq SortKey] (props : ViewTableProps Row SortKey) : Element :=
  let columns := props.columns.toArray
  let colSpan := max 1 columns.size
  let renderRow := dataRow columns props.onRowClick
  let table := fun virtual body =>
    let dom : DOM.Props := { ariaLabel := props.ariaLabel, style := if virtual then
      #[(.width, "100%"), (.tableLayout, "fixed"), (.borderSpacing, "0")] else #[] }
    let attrs := dom.attributes.push (.bool "aria-busy" props.isFetching)
    let attrs := if virtual then attrs.push (.string "aria-rowcount" (toString (props.rows.size + 1))) else attrs
    node "table" attrs #[header props columns virtual, DOM.tbody {} body]
  if props.rows.isEmpty then
    table false #[DOM.tr {} #[DOM.td { colSpan := some colSpan } #[props.empty]]]
  else match props.virtualize with
  | some cfg =>
    let rowHeight := max 1 cfg.rowHeight
    virtualList {
      count := props.rows.size
      rowHeight
      height := cfg.height
      overscan := cfg.overscan
      ariaLabel := props.ariaLabel
      key := fun i => match props.rows[i]? with
        | some row => Key.string (props.rowKey row)
        | none => Key.nat i
      row := fun i => match props.rows[i]? with
        | some row => renderRow row (some (i, rowHeight))
        | none => empty
      layout := some fun before after rows =>
        table true #[spacer colSpan before, fragment rows, spacer colSpan after] }
  | none =>
    table false (props.rows.map fun row => keyed (Key.string (props.rowKey row)) (renderRow row none))

structure FacetOption (Facet : Type) where
  value : Facet
  id : String
  label : String

structure FacetProps (Facet : Type) where
  label : String
  /-- Provide one option per value, with unique IDs. -/
  options : Array (FacetOption Facet)
  selected : Facet
  onChange : Facet → Action Unit

/-- A group of toggle buttons for selecting one facet value. -/
def facetTabs [BEq Facet] (props : FacetProps Facet) : Element :=
  DOM.div { role := some "group", ariaLabel := some props.label } (props.options.map fun item =>
    keyed (Key.string item.id) (DOM.button {
      ariaPressed := some (item.value == props.selected)
      onPress := some (props.onChange item.value) } #[text item.label]))

/-- A controlled, labeled select. Only values supplied by the caller can be selected. -/
def facetSelect [BEq Facet] (props : FacetProps Facet) : Element :=
  let selected := props.options.find? (·.value == props.selected)
  DOM.select {
    ariaLabel := some props.label
    value := some ((selected.map (·.id)).getD "")
    onChange := some fun event => match props.options.find? (·.id == event.value) with
      | some item => props.onChange item.value
      | none => pure () }
    (props.options.map fun item => keyed (Key.string item.id) (DOM.option { value := item.id } #[text item.label]))

end LeanReact.Domain
