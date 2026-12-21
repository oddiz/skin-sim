class_name HandDock
extends PanelContainer
## The hand dock: what fingers do on the skin, beside the controls the other
## hand needs most while the pen works. A column at the edge of the skin, on
## the side away from the drawing hand (the last button moves it across).
## Shown on touch screens (main.gd decides).
##
##   [tool]     the tool the pen uses, at a glance
##   FINGERS
##   [Tool]     a finger uses the tool too (as on a phone)
##   [Move]     one finger pans, two pan and zoom
##   [Hold]     a finger holds the skin while it is down
##   [Pin]      the holds become skin hooks (shown while holding)
##   [Release]  let go of every hook and hold (shown while there are any)
##   [Undo]
##   [<->]      move the dock to the other side, back against the edge
##   [ = ]      grip: drag it to put the dock anywhere over the skin
##
## Its buttons answer any finger, not only the first on the screen: Godot's
## buttons follow the first touch only (through the mouse it emulates from
## it), and a hand holding the skin may tap Pin with another finger. Each
## button acts once per tap: on the touch itself, ignoring the emulated
## mouse copy; a pen or mouse click goes through the button as usual. The
## grip follows one pointer at a time the same way: any finger, the pen or
## the mouse, by its own events, never the emulated mouse copy.

signal finger_mode_selected(mode: int)
signal pin_requested
signal release_requested
signal undo_requested
signal side_toggled
## The grip: pressed, dragged and let go, at a point in canvas coordinates
## (app_shell.gd moves the dock, which it lays out every frame).
signal grip_pressed(point: Vector2)
signal grip_dragged(point: Vector2)
signal grip_released

## main.gd's FingerMode order.
const MODES := [
	["Tool", "pointer", "Fingers use the tool, as the pen does (finger-only use)"],
	["Move", "move", "Fingers move the view: one pans, two pan and zoom"],
	["Hold", "grab", "A finger holds the skin while it is down (countertraction). Two fingers move the view"],
]

var _tool_icon: TextureRect
var _tool_label: Label
var _captions: Array[Label] = []
var _buttons: Array[Button] = []        # every button, for the compact switch
var _modes: Array[Button] = []
var _pin: Button
var _release: Button
var _undo: Button
var _holding := 0
var _hooks := 0
var _grip: Control
## Who drags the grip: GRIP_NONE, GRIP_MOUSE (mouse or pen) or a touch index.
var _grip_pointer := GRIP_NONE
const GRIP_NONE := -2
const GRIP_MOUSE := -1


func setup() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", Style.box(Color(Style.SURFACE, 0.94), Style.RADIUS_CARD, Style.BORDER, 5, 8))
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 3)
	add_child(box)
	# The pen's tool.
	_captions.append(_caption(box, "PEN"))
	_tool_icon = TextureRect.new()
	_tool_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_tool_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_tool_icon.custom_minimum_size = Vector2(22, 22)
	_tool_icon.modulate = Style.ACCENT
	_tool_icon.tooltip_text = "The tool the pen (or mouse) uses: pick it in the tool bar"
	box.add_child(_tool_icon)
	_tool_label = Style.label("", "Caption")
	_tool_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_tool_label.add_theme_font_size_override("font_size", 10)
	_tool_label.add_theme_color_override("font_color", Style.ACCENT)
	box.add_child(_tool_label)
	# What fingers do.
	var fingers := _caption(box, "FINGERS")
	fingers.custom_minimum_size.y = 18  # a little air above the finger modes
	fingers.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_captions.append(fingers)
	var group := ButtonGroup.new()
	for i in MODES.size():
		var b := _button(box, MODES[i][1], MODES[i][0], MODES[i][2], func(): finger_mode_selected.emit(i))
		b.theme_type_variation = "SegmentButton"
		b.toggle_mode = true
		b.button_group = group
		_modes.append(b)
	_pin = _button(box, "pin", "Pin", "Keep the skin held where the fingers have it, as skin hooks, when they lift",
		func(): pin_requested.emit())
	_release = _button(box, "close", "Release", "Let go of every skin hook and hold",
		func(): release_requested.emit())
	_undo = _button(box, "undo", "Undo", "Undo [Z]", func(): undo_requested.emit())
	var swap := _button(box, "swap", "", "Move this dock to the other side, back against the edge (away from the hand that draws)",
		func(): side_toggled.emit())
	swap.custom_minimum_size.y = 30
	_grip = Control.new()
	_grip.custom_minimum_size = Vector2(0, 26)
	_grip.mouse_filter = Control.MOUSE_FILTER_STOP
	_grip.mouse_default_cursor_shape = Control.CURSOR_MOVE
	_grip.tooltip_text = "Drag to move this dock over the skin"
	_grip.draw.connect(_draw_grip)
	_grip.gui_input.connect(_on_grip_input)
	_grip.mouse_entered.connect(_grip.queue_redraw)
	_grip.mouse_exited.connect(_grip.queue_redraw)
	box.add_child(_grip)
	_pin.visible = false
	_release.visible = false
	set_compact(false)


func _caption(box: VBoxContainer, text: String) -> Label:
	var l := Style.label(text, "SectionTitle")
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", 9)
	box.add_child(l)
	return l


func _button(box: VBoxContainer, icon_name: String, text: String, tip: String, action: Callable) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FlatButton"
	b.icon = Style.icon(icon_name)
	b.text = text
	b.set_meta("label", text)
	b.tooltip_text = tip
	b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
	b.add_theme_constant_override("icon_max_width", 22)
	b.add_theme_font_size_override("font_size", 10)
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(action)
	b.gui_input.connect(_on_button_input.bind(b, action))
	box.add_child(b)
	_buttons.append(b)
	return b


## A finger's tap acts on its touch (any finger); the mouse Godot emulates
## from the first finger is dropped, so the tap acts once.
func _on_button_input(event: InputEvent, b: Button, action: Callable) -> void:
	var emulated := event.device == InputEvent.DEVICE_ID_EMULATION
	if event is InputEventMouse and emulated:
		accept_event()
	elif event is InputEventScreenTouch and not emulated:
		accept_event()
		if event.pressed and not b.disabled:
			action.call()
			b.modulate = Color(1.4, 1.4, 1.4)
			create_tween().tween_property(b, "modulate", Color.WHITE, 0.25)


## A rule across the dock and a "=" mark: the strip that moves it. Brighter
## under the mouse or while dragged.
func _draw_grip() -> void:
	var w := _grip.size.x
	var c := _grip.size * 0.5
	_grip.draw_line(Vector2(4, 1), Vector2(w - 4, 1), Style.BORDER, 1.0)
	var lit := _grip_pointer != GRIP_NONE or _grip.get_global_rect().has_point(_grip.get_global_mouse_position())
	var col := Style.TEXT_DIM if lit else Style.TEXT_FAINT
	for dy in [-2.5, 2.5]:
		_grip.draw_line(Vector2(c.x - 10, c.y + dy), Vector2(c.x + 10, c.y + dy), col, 2.0, true)


## One pointer drags the grip from press to release; other pointers and the
## mouse Godot emulates from the first finger are ignored meanwhile. A
## cancelled touch ends the drag where it is.
func _on_grip_input(event: InputEvent) -> void:
	var emulated := event.device == InputEvent.DEVICE_ID_EMULATION
	if event is InputEventMouse and emulated:
		accept_event()
		return
	var point := _grip.get_global_transform() * (event.position as Vector2) if "position" in event else Vector2.ZERO
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		accept_event()
		if event.pressed and _grip_pointer == GRIP_NONE:
			_grip_begin(GRIP_MOUSE, point)
		elif not event.pressed and _grip_pointer == GRIP_MOUSE:
			_grip_end()
	elif event is InputEventMouseMotion:
		if _grip_pointer == GRIP_MOUSE:
			accept_event()
			grip_dragged.emit(point)
	elif event is InputEventScreenTouch:
		accept_event()
		if event.pressed and _grip_pointer == GRIP_NONE:
			_grip_begin(event.index, point)
		elif not event.pressed and _grip_pointer == event.index:
			_grip_end()
	elif event is InputEventScreenDrag:
		if _grip_pointer == event.index:
			accept_event()
			grip_dragged.emit(point)


func _grip_begin(pointer: int, point: Vector2) -> void:
	_grip_pointer = pointer
	_grip.queue_redraw()
	grip_pressed.emit(point)


func _grip_end() -> void:
	_grip_pointer = GRIP_NONE
	_grip.queue_redraw()
	grip_released.emit()


## Icons only (a short or narrow screen), or icons with labels.
func set_compact(on: bool) -> void:
	for l in _captions:
		l.visible = not on
	_tool_label.visible = not on
	for b in _buttons:
		var label: String = b.get_meta("label")
		b.text = "" if on else label
		if label != "":
			b.custom_minimum_size = Vector2(Style.TOUCH, Style.TOUCH) if on else Vector2(60, 50)
	reset_size()


func show_tool(tool: int) -> void:
	var t: Dictionary = ContextPanel.TOOLS[tool]
	_tool_icon.texture = Style.icon(t.icon)
	_tool_label.text = t.name


func show_mode(mode: int) -> void:
	for i in _modes.size():
		_modes[i].set_pressed_no_signal(i == mode)


## Fingers holding the skin and skin hooks: Pin and Release show while useful.
func show_grips(holding: int, hooks: int) -> void:
	if holding == _holding and hooks == _hooks:
		return
	_holding = holding
	_hooks = hooks
	_pin.visible = holding > 0
	_release.visible = holding > 0 or hooks > 0
	reset_size()


func set_undo_enabled(on: bool) -> void:
	_undo.disabled = not on
