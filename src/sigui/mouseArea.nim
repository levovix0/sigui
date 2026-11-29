import pkg/[vmath]
import ./[events, properties, uiobj, uibase, window]
export MouseButton, MouseMoveEvent

type
  UiMouseArea* {.deprecated: "use MouseArea instead".} = MouseArea
  MouseArea* = ref object of Uiobj
    acceptedButtons*: Property[set[MouseButton]] = {MouseButton.left}.property
      ## handle only events of these buttons
    
    pressed*: Property[bool]
      ## is mouse button (any of accepted) pressed inside this area (or was pressed inside) and is pressed now
    
    hovered*: Property[bool]
      ## is mouse over this area now

    mouseX*, mouseY*: Property[float32]
      ## current mouse position, relative to this area (see also: mouseXy)

    grabbed*: Property[bool]
      ## sets to true when mouse was pressed inside and started moving while in this area
      ## sets to false when mouse was released

    mouseButton*: Event[MouseButtonEvent]
      ## mouse pressed or released inside this area (doesn't require pressed[] to be true)

    clicked*: Event[void]
      ## mouse button pressed and released inside this area (also if pressed, leaved, re-entered and released)
    
    scrolled*: Event[Vec2]
      ## mouse scrolled inside this area
      ## emits scroll delta (both x and y)
      ## y > 0 - scroll down (clockwise on default mouse wheel, looking from left side)
      ## y < 0 - scroll up (anti-clockwise on default mouse wheel, looking from left side)
      ## x > 0 - scroll right
      ## x < 0 - scroll left
      ## scroll delta is usualy -1, 0, or 1
    
    moved*: Event[MouseMoveEvent]
      ## mouse moved to position while hovered or pressed(grabbed) over this area
      ## emits when mouse entered the area, with .hovered[] == true
      ## does NOT emit when mouse leaved the area
      ## use `on this.hovered[] == false: ...` to track mouse leaving
      ## use `on this.hovered[] == true: ...` to track mouse entering
      ## if mouse leaves the area with .pressed[] == true, this event will still trigger (until mouse button is released)
      ## event pos is relative to the window,
      ##   use `posToLocal(this)` to convert it to same coordinates as this.mouseXy, or use mouseXy directly
      ## emits only on physical (non-fake) mouse moves

    cursor*: Property[ref Cursor]
      ## cursor for mouse when inside this area
      ## if nil, this mouse area will not affect mouse cursor in any way
    
    allowEventFallthrough*: Property[bool]
      ## if true, this mouse area will not mark MouseButton window events as handled
    
    pressedButtons*: set[MouseButton]
    pressWindowPos*: Vec2  # press pos relative to window


proc handleMouseMoveEvent(this: MouseArea, e: MouseMoveEvent, signal: Signal)


template mouseDownAndUpInside*(this: MouseArea): var Event[void] {.
  deprecated: "renamed to clicked. old `clicked` event was unnacessary duplicate of `on ClickEvent: if this.hovered[]:`"
.} =
  this.clicked


proc parentCollapsed(this: Uiobj): Uiobj =
  var p = this
  while p != nil:
    if p.visibility[] == collapsed:
      return p
    p = p.parent


disableAutoRedrawHook MouseArea

addFirstHandHandler MouseArea, "globalX":
  superHook()
  if (not this.globalTransform[]) and (this.root != nil):
    handleMouseMoveEvent(this, MouseMoveEvent(pos: this.root.mouseState.pos), nil)

addFirstHandHandler MouseArea, "globalY":
  superHook()
  if (not this.globalTransform[]) and (this.root != nil):
    handleMouseMoveEvent(this, MouseMoveEvent(pos: this.root.mouseState.pos), nil)

proc onHoveredOrCursorChanged(this: MouseArea)

addFirstHandHandler MouseArea, "hovered":
  onHoveredOrCursorChanged(this)
  autoredraw(this)

addFirstHandHandler MouseArea, "cursor":
  onHoveredOrCursorChanged(this)
  autoredraw(this)
  
addFirstHandHandler MouseArea, "visibility":
  if this.visibility[] == collapsed:
    this.pressed[] = false
    this.hovered[] = false
    this.grabbed[] = false
  superHook()


registerComponent MouseArea


proc mouseXy*(this: MouseArea): CustomProperty[Vec2] =
  CustomProperty[Vec2](
    get: proc(): Vec2 = vec2(this.mouseX[], this.mouseY[]),
    set: proc(v: Vec2) = this.mouseX[] = v.x; this.mouseY[] = v.y,
  )


proc visibleRect(this: MouseArea): Rect =
  ## the part of this area that is actually visible on screen — its rect
  ## intersected with all ancestor ClipRects.
  ## An object may occupy space outside of the visible region: for example,
  ## content of a scrolled ScrollArea extends past its ClipRect. The mouse
  ## must not work in clipped out parts — nothing is drawn there.
  result = rect(this.globalXy, this.wh)
  var p = this.parent
  while p != nil:
    if p of ClipRect:
      let clip = rect(p.globalXy, p.wh)
      let x2 = min(result.x + result.w, clip.x + clip.w)
      let y2 = min(result.y + result.h, clip.y + clip.h)
      result.x = max(result.x, clip.x)
      result.y = max(result.y, clip.y)
      result.w = x2 - result.x
      result.h = y2 - result.y
      if result.w <= 0 or result.h <= 0:
        return rect(0, 0, -1, -1)  # fully clipped out, matches no mouse position
    p = p.parent


proc handleMouseMoveEvent(this: MouseArea, e: MouseMoveEvent, signal: Signal) =
  let visible = this.visibleRect()
  if (
    e.kind != MouseMoveKind.leave and
    e.pos.x.float32 in visible.x..(visible.x + visible.w) and
    e.pos.y.float32 in visible.y..(visible.y + visible.h)
  ):
    this.hovered[] = true
  else:
    this.hovered[] = false

  let d = this.globalXy

  if signal != nil and signal.WindowEvent.handled == false and signal.WindowEvent.fake == false:
    if this.pressed[]:
      if not this.grabbed[]:
        this.grabbed[] = true
        if not this.allowEventFallthrough[]:
          signal.WindowEvent.handled = true

  this.mouseX[] = e.pos.x.float32 - d.x
  this.mouseY[] = e.pos.y.float32 - d.y

  if signal != nil and signal.WindowEvent.fake == false:
    if this.hovered[] or this.pressed[]:
      this.moved.emit(e)


proc handleMouseButtonEvent(this: MouseArea, e: MouseButtonEvent, signal: Signal) =
  if e.button in this.acceptedButtons[]:
    if e.pressed and signal.WindowEvent.handled == false:
      if this.hovered[]:
        this.pressedButtons.incl e.button
        this.pressed[] = true
        # e.window.mouse is in device pixels, mouseState is in logical pixels
        this.pressWindowPos = this.root.mouseState.pos
        if not this.allowEventFallthrough[]:
          signal.WindowEvent.handled = true
    else:
      this.pressedButtons.excl e.button
      if this.pressedButtons == {}:
        if this.pressed[]:
          this.pressed[] = false
          this.grabbed[] = false
          
          if (
            signal.WindowEvent.handled == false and
            this.hovered[] and
            not e.generated
          ):
            this.clicked.emit()
          
          if this.hovered[] and not this.allowEventFallthrough[]:
            signal.WindowEvent.handled = true


proc onHoveredOrCursorChanged(this: MouseArea) =
  if (let win = this.root; win != nil):
    var activeCursor = GetActiveCursor()
    win.recieve(activeCursor)
    if activeCursor.handled and activeCursor.cursor != nil:
      win.root.cursor = activeCursor.cursor[]
    else:
      win.root.cursor = Cursor()


method recieve*(this: MouseArea, signal: Signal) =
  procCall this.super.recieve(signal)

  if this.parentCollapsed == nil:
    signal.match MouseButtonEvent:
      handleMouseButtonEvent(this, e[], signal)
      if this.hovered[]: this.mouseButton.emit(e[])

    signal.match MouseMoveEvent:
      handleMouseMoveEvent(this, e[], signal)
    
    signal.match GetActiveCursor:
      if not signal.handled and this.hovered[]:
        if this.cursor[] != nil:
          signal.cursor = this.cursor[]
          if not this.allowEventFallthrough[]:
            signal.handled = true

    signal.match ScrollEvent:
      if not signal.handled and this.parentCollapsed == nil:
        if this.hovered[]:
          this.scrolled.emit(vec2(e.deltaX, e.delta))
          if this.scrolled.hasHandlers:
            signal.handled = true
  

  if signal of VisibilityChanged:
    if signal.VisibilityChanged.visibility == collapsed:
      this.pressed[] = false
      this.hovered[] = false
      this.grabbed[] = false


proc newMouseArea*(): MouseArea = new result
