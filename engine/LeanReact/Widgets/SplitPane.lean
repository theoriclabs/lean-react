import LeanReact.Widgets.CodeEditor

/-! # Split pane (frozen leaf-widget contract, LeanReact v0.6)

1. **Props:** `SplitPaneProps` holds the two panes, the initial and bounding percentages, and
   `onSubmitShortcut : Option (Action Unit)` for Cmd/Ctrl+Enter anywhere inside the panes.
   It has no `Lean.Json`.
2. **Constructor:** `splitPane props`.
3. **Foreign ID:** none. It is a hook component (`stable:LeanReact.SplitPane`), resizable with
   the pointer and with the keyboard (arrows ±5, Home, End) on a `separator`.
4. **Reference render:** the same CSS grid, with the divider's `aria-valuenow` at the clamped
   initial percentage. -/

namespace LeanReact

inductive SplitDirection where
  | horizontal
  | vertical
  deriving BEq

structure SplitPaneProps where
  first : Element
  second : Element
  direction : SplitDirection := .horizontal
  /-- Percentage of the space available to the two panes, excluding the divider. -/
  initialPercent : Nat := 50
  minimumPercent : Nat := 10
  maximumPercent : Nat := 90
  height : Option String := none
  ariaLabel : String := "Resize panes"
  onSubmitShortcut : Option (Action Unit) := none

private structure PaneDrag where
  pointer : Int
  grabOffset : Int

def SplitPane : Component SplitPaneProps :=
  Component.named "stable:LeanReact.SplitPane" <| component fun props => do
    let lo := min props.minimumPercent 100
    let hi := max lo (min props.maximumPercent 100)
    let clamp := fun n => max lo (min hi n)
    let size ← useState (clamp props.initialPercent) "split.size"
    let drag ← useCell (none : Option PaneDrag) "split.drag"
    let dividerWidth := 12
    let horizontal := props.direction == .horizontal
    let axis := fun (event : PointerEvent) => if horizontal then (event.x, event.width) else (event.y, event.height)
    let resize := fun (event : PointerEvent) => do
      let some current ← drag.read | return
      let (pos, extent) := axis event
      if event.pointerId == current.pointer && extent > dividerWidth then
        size.set (clamp (((pos - current.grabOffset) * 100 / (extent - dividerWidth)).toNat))
    let stop := fun (event : PointerEvent) =>
      drag.modifyGet fun current => ((), current.filter (fun active => active.pointer != event.pointerId))
    let keyboard := fun (event : KeyEvent) => do
      let previous := if horizontal then "ArrowLeft" else "ArrowUp"
      let next := if horizontal then "ArrowRight" else "ArrowDown"
      if event.key == previous then size.modify (fun n => clamp (n - 5))
      else if event.key == next then size.modify (fun n => clamp (n + 5))
      else if event.key == "Home" then size.set lo
      else if event.key == "End" then size.set hi
      else return KeyOutcome.continue
      return KeyOutcome.preventDefault
    let percent := clamp size.value
    let tracks := s!"minmax(0, {percent}fr) {dividerWidth}px minmax(0, {100 - percent}fr)"
    let divider : DOM.Props := {
      role := some "separator"
      tabIndex := some 0
      ariaLabel := some props.ariaLabel
      style := #[(.background, "CanvasText"), (.opacity, ".3"), (.touchAction, "none"),
        (.cursor, if horizontal then "col-resize" else "row-resize")]
      onKeyDown := some keyboard
      capturePointer := true
      onPointerDown := some fun event => do
        if event.button == 0 then
          drag.modifyGet fun current => ((), current.orElse fun _ =>
            some ⟨event.pointerId, (axis event).1⟩) }
    let pane : DOM.Props := { style := #[(.minWidth, "0"), (.minHeight, "0"), (.overflow, "auto")] }
    pure <| DOM.div {
      style := #[(.display, "grid"), (if horizontal then .gridTemplateColumns else .gridTemplateRows, tracks),
        (.height, props.height.getD "auto")]
      onPointerMove := some resize
      onPointerUp := some stop
      onPointerCancel := some stop
      onKeyDown := props.onSubmitShortcut.map Internal.submitShortcut } #[
      DOM.div pane #[props.first],
      node "div" (divider.attributes ++ #[
        .string "aria-orientation" (if horizontal then "vertical" else "horizontal"),
        .string "aria-valuemin" (toString lo), .string "aria-valuemax" (toString hi),
        .string "aria-valuenow" (toString percent)]) #[],
      DOM.div pane #[props.second]]

def splitPane (props : SplitPaneProps) : Element := element SplitPane props

end LeanReact
