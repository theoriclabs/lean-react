import LeanReact.SVG
import LeanReact.Domain.ViewTable
import LeanReact.Widgets.CodeEditor
import LeanJS.Portable

/-! # Profiler views (frozen leaf-widget contract, LeanReact v0.6)

1. **Props:** `ProfilerMetric`, `StallBucket` and `HotspotTraceProps`/`HotspotTraceRow` are
   Lean records of exact integers (`bps` is basis points, `raw` is scaled by `decimals`). The
   only callback is the hotspot editor read, and none of them holds `Lean.Json`.
2. **Constructors:** `metricStrip`, `stallBreakdownChart`, `hotspotTraceTable`.
3. **Foreign ID:** none. These are plain DOM and SVG. A hotspot row with a `sourceLine`
   reveals that line through a `CodeEditorHandle` read at click time.
4. **Reference render:** the same DOM and SVG elements, so the SSR markup is what the browser
   hydrates. -/

namespace LeanReact

structure StallBucket where
  label : String
  bps : Nat
  stallCycles : Nat
  color : String := "currentColor"

private def percentText (bps : Nat) : String :=
  (Int.ofNat bps).formatFixed 2 "%"

/-- Draw shares on a 10,000-unit SVG axis. Overfull input is scaled proportionally. -/
def stallBreakdownChart (buckets : Array StallBucket) (label : String := "Stall breakdown") : Element :=
  let total := max 10000 (buckets.foldl (fun sum bucket => sum + bucket.bps) 0)
  let (_, bars) := buckets.foldl (fun (consumed, bars) bucket =>
    let start := consumed * 10000 / total
    let next := consumed + bucket.bps
    let width := next * 10000 / total - start
    (next, if width == 0 then bars else
      bars.push (SVG.rect { x := start, width, height := 20, fill := some bucket.color }
        #[SVG.title s!"{bucket.label} · {percentText bucket.bps}"]))) (0, #[])
  DOM.div {} #[
    SVG.svg {
      viewBox := some ⟨0, 0, 10000, 20⟩
      height := some 20
      preserveAspectRatio := some "none"
      style := #[(.width, "100%")]
      role := some "img"
      ariaLabel := some label } bars,
    DOM.ul {} (buckets.map fun bucket => DOM.li {} #[
      text s!"{bucket.label} · {percentText bucket.bps} · {bucket.stallCycles.formatGrouped} cycles"])]

structure ProfilerMetric where
  label : String
  raw : Int
  decimals : Nat := 0
  suffix : String := ""

def metricStrip (metrics : Array ProfilerMetric) : Element :=
  DOM.dl { style := #[(.display, "flex"), (.flexWrap, "wrap"), (.gap, "1rem")] }
    (metrics.map fun metric => DOM.div {} #[
      node "dt" #[] #[text metric.label],
      node "dd" #[.style #[("margin", "0"), ("fontVariantNumeric", "tabular-nums")]]
        #[text (metric.raw.formatFixed metric.decimals metric.suffix)]])

structure HotspotTraceRow where
  /-- The displayed PC and its stable, unique identity within this trace. -/
  pc : String
  instruction : String
  stallCycles : Nat
  bps : Nat
  sourceLine : Option Nat := none

structure HotspotTraceProps where
  rows : Array HotspotTraceRow
  height : Nat := 360
  rowHeight : Nat := 28
  /-- Read the editor handle when activating a row, so remounts can replace it. -/
  editor : Option (Action (Option CodeEditorHandle)) := none

def hotspotTraceTable (props : HotspotTraceProps) : Element :=
  Domain.viewTable (SortKey := Unit) {
    rows := props.rows
    rowKey := (·.pc)
    ariaLabel := some "Hotspot trace"
    empty := text "No hotspots"
    virtualize := some { height := props.height, rowHeight := props.rowHeight }
    columns := [
      { id := "pc", header := "PC", cell := fun row => text row.pc },
      { id := "instruction", header := "Instruction", cell := fun row => text row.instruction },
      { id := "cycles", header := "Stall cycles", align := .right, numeric := true,
        cell := fun row => text row.stallCycles.formatGrouped },
      { id := "share", header := "Stall share", align := .right, numeric := true,
        cell := fun row => text (percentText row.bps) }]
    onRowClick := props.editor.map fun current row => do
      if let some line := row.sourceLine then
        if let some handle ← current then
          let _ ← handle.ops.revealLine line
  }

end LeanReact
