class_name FlapInfoCard
extends PanelContainer
## The teaching card of the flap picked in the Flap tool: how the skin moves,
## where it is used, how it is drawn and what to watch for; and, folded at
## the bottom, the local flaps this simulator does not design. Opened from
## the ⓘ button in the Flap tool's strip; it follows the picker while open.
## Its drawing (flap_diagram.gd) carries the measurements; the numbered steps
## under it match the numbers on it.

signal closed

var _title: Label
var _text := {}  # "short", "moves", "uses", "watch" -> Label
var _content: VBoxContainer
var _steps: Array[Label] = []
var _basis: Label
var _sheet: SkinSheet


func setup(p_sheet: SkinSheet) -> void:
	_sheet = p_sheet
	theme_type_variation = "Card"
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	var pad := MarginContainer.new()  # room for the scrollbar
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", 10)
	scroll.add_child(pad)
	_content = VBoxContainer.new()
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_theme_constant_override("separation", 6)
	pad.add_child(_content)
	var head := HBoxContainer.new()
	_title = Style.label("", "Title", true)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_title)
	var close := Style.icon_button("close", "", "Close [Esc]")
	close.pressed.connect(func(): closed.emit())
	head.add_child(close)
	_content.add_child(head)
	_text["short"] = Style.label("", "Caption", true)
	_content.add_child(_text["short"])
	_build_drawing()
	var titles := {"moves": "HOW IT MOVES", "uses": "USED FOR", "watch": "WATCH FOR"}
	for key in titles:
		_content.add_child(Style.label(titles[key], "SectionTitle"))
		var body := Style.label("", "Caption", true)
		_content.add_child(body)
		_text[key] = body

	# Flaps this simulator does not design.
	var more := Button.new()
	more.text = "Other local flaps"
	more.theme_type_variation = "FlatButton"
	more.toggle_mode = true
	more.focus_mode = Control.FOCUS_NONE
	more.alignment = HORIZONTAL_ALIGNMENT_LEFT
	more.icon = Style.icon("chevron_down")
	more.expand_icon = true
	more.add_theme_constant_override("icon_max_width", 16)
	more.custom_minimum_size.y = 36
	_content.add_child(more)
	var others := VBoxContainer.new()
	others.visible = false
	others.add_theme_constant_override("separation", 6)
	others.add_child(Style.label("Not simulated: interpolation flaps pass their pedicle over intact skin (a third dimension); the others are variants of the designs above.",
		"Caption", true))
	for o in FlapCatalog.OTHERS:
		var n := Style.label(o[0])
		n.add_theme_font_override("font", Style.FONT_SEMIBOLD)
		others.add_child(n)
		others.add_child(Style.label(o[1], "Caption", true))
	_content.add_child(others)
	more.toggled.connect(func(on: bool):
		others.visible = on
		more.icon = Style.icon("chevron_up" if on else "chevron_down"))


func _build_drawing() -> void:
	_content.add_child(Style.label("HOW TO DRAW IT", "SectionTitle"))
	var board := PanelContainer.new()
	board.add_theme_stylebox_override("panel", Style.box(Style.RAISED, Style.RADIUS, Color(0, 0, 0, 0), 0, 0))
	var drawing := FlapDiagram.new()
	drawing.setup(_sheet)
	board.add_child(drawing)
	_content.add_child(board)
	var key := HFlowContainer.new()
	key.add_theme_constant_override("h_separation", 12)
	for k in [["Cut", FlapDiagram.CUT], ["Removed", FlapDiagram.REMOVED], ["Flap", FlapDiagram.FLAP],
			["Uncut base", FlapDiagram.BASE]]:
		var l := Style.label("■ " + k[0], "Caption")
		l.add_theme_color_override("font_color", k[1])
		key.add_child(l)
	_content.add_child(key)
	_basis = Style.label("", "Caption", true)
	_content.add_child(_basis)
	for i in 3:
		var row := HBoxContainer.new()
		var n := Style.label(str(i + 1), "Value")
		n.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		n.custom_minimum_size.x = 10
		row.add_child(n)
		var text := Style.label("", "Caption", true)
		text.add_theme_color_override("font_color", Style.TEXT)
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(text)
		_content.add_child(row)
		_steps.append(text)


## What the drawing's sizes are for (they follow the strip's settings).
func _process(_delta: float) -> void:
	if not visible:
		return
	if _sheet.flap_type == 10:
		_basis.text = "L is the length of your drag; the angles follow the strip."
	else:
		var margin: float = _sheet.flap_margin
		_basis.text = "Sizes for a %.1f mm lesion with a %.1f mm margin: W = %.1f mm." % [
			_sheet.lesion_diameter, margin, _sheet.lesion_diameter + 2.0 * margin]


func show_flap(type: int) -> void:
	var f: Dictionary = FlapCatalog.by_type(type)
	_title.text = f.name
	for key in _text:
		_text[key].text = f[key]
	for i in _steps.size():
		_steps[i].text = f.steps[i]


## As tall as its content at `width`, within `max_height` (it scrolls beyond).
func fit(width: float, max_height: float) -> void:
	var want := _content.get_combined_minimum_size().y + 2.0 * Style.PAD + 4.0
	size = Vector2(width, minf(want, max_height))
