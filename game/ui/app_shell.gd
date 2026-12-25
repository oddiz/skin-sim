class_name AppShell
extends Control
## The whole user interface around the skin, built in code. Two layouts,
## switched live as the window changes (a phone turning, a browser resized):
##
## Wide (a computer, a tablet on its side):
##   +------+---------------------------------------------------+
##   | tool | top bar: title  status  Cases  View  Tissue  ?  ⋯ |
##   | rail | [ the tool's settings ]               [ results ] |
##   |      |                                                   |
##   |      |                   the skin                        |
##   | undo |   [ legend ]    [ hint / messages ]      (RSTL)   |
##   +------+---------------------------------------------------+
##
## The tool's settings (context_panel.gd) are a strip under the top
## bar, always open; tools with nothing to set have none. The results card (results_card.gd) shows only while there
## is something to report. Tissue, View, Help and the flap card open over
## the skin on demand.
##
## Narrow (a phone upright): the skin fills the screen; the tools are a bar
## along the bottom, with the tool's settings in a strip above it (tapping
## the tool again folds it away).
##   +-------------------------------+
##   | top bar                       |
##   | [ results ]                   |
##   |           the skin            |
##   |      [ hint / messages ]      |
##   | [ the tool's settings ]       |
##   | tools (scroll sideways) | undo|
##   +-------------------------------+
##
## On touch screens the hand dock (hand_dock.gd: what fingers do, Pin,
## Release, Undo) stands at one side of the skin, the side away from the
## drawing hand; the skin is framed beside it.
##
## The shell itself lets clicks through (mouse_filter IGNORE): only its
## cards and buttons catch them, so touching the skin reaches main.gd.

signal tool_selected(tool: int)
## Plan | Operate switch (true = Plan).
signal mode_selected(plan: bool)
signal undo_requested
signal reset_requested
## Back to the original skin: no incisions, sutures, lesions, markings or hooks.
signal start_over_requested
signal fit_requested
## Let go of every forceps grab and skin hook (any tool: top bar, menu).
signal release_grabs_requested
signal look_changed(index: int)
signal effects_changed(on: bool)
signal skin_type_changed(index: int)
## Something was cleared from the ⋯ menu: "cuts", "sutures",
## "undermining", "lesions" or "markings" (main.gd trims its undo history).
signal cleared(what: String)
## Hand dock: what fingers do (main.gd's FingerMode), Pin the holds, the
## dock moved to the other side (the skin is framed again), and the dock
## dragged somewhere by its grip (only remembered: the view stays put).
signal finger_mode_selected(mode: int)
signal pin_requested
signal dock_moved
signal dock_dragged

const MAPS := [
	["Plain skin", "No colour map: just the skin and the wound."],
	["Tension", "Largest principal stress. Red = pulled, blue = squeezed (in the direction where that is largest). Strokes show which way the skin is pulled."],
	["Overall stress", "Von Mises stress: how much stress the skin carries, whatever its direction."],
	["Area change", "Red = skin stretched to a larger area, blue = compressed to a smaller one."],
	["Squeezing", "Smallest principal stress: blue where the skin is squeezed in some direction, where real skin puckers. Strokes show which way."],
	["Excess skin (dog-ears)", "How much extra skin is bunched into wrinkles: where dog-ears form."],
]
const SHORTCUTS := [
	["P", "Plan / Operate"],
	["G C S U E F", "Grab, Cut, Suture, Undermine, Excise, Flap"],
	["L M I B O D A N", "Lesion, Pen, Line, Rectangle, Circle, Ruler, Angle, Margin"],
	["Shift + drag", "Cut with any Operate tool"],
	["Wheel", "Zoom (around the pointer)"],
	["Right / middle drag", "Move the view"],
	["Home", "Fit the skin in the window"],
	["Z", "Undo"],
	["Del", "Cut the selected suture out"],
	["T", "Suture labels: smart / all / none"],
	["H", "Next colour map"],
	["W", "Wireframe on / off"],
	["R", "Reset the skin (incisions and sutures stay)"],
	["Ctrl+R", "Start over: fresh skin, everything cleared (also the ↺ button)"],
	["Esc", "Close panels, deselect"],
	["?", "This list"],
]
## Below this width (logical pixels) the phone layout is used.
const NARROW_WIDTH := 820.0
## Space between the hand dock and the edge of the skin area.
const DOCK_GAP := 8.0
const BAR_HEIGHT := 64.0
## Wide layout: the settings strip with one row of settings.
const STRIP_ROW := 48.0

var sheet: SkinSheet
## The current tool's settings strip.
var context: ContextPanel
## What the skin reports now (selected suture, lesions, flaps, lip contact).
var results: ResultsCard
var drawer: TissueDrawer
## Teaching cases: picker, brief and report card (main.gd connects to it).
var scenario_card: ScenarioCard
var _cases_button: Button
var _hooks_button: Button             # "Release hooks": shown while hooks hold the skin
var _hooks_shown := -1
## Phone layout in use.
var narrow := false
## View option (drawn by the overlay): tension direction strokes.
var show_tension_lines := true
## Blood from open incisions (looks that draw it).
var bleeding := true
## Load-coloured dots at the sutures' needle holes.
var show_suture_dots := false
## Labels on placed rulers and angles (off: only while drawing one).
var show_measurements := false
var _effects_switch: CheckButton
## The hand dock (touch screens), and which side of the skin it stands on.
var dock: HandDock
var _dock_right := false
var _dock_compact := -1
## Dragged by its grip, the dock floats over the skin: its bottom centre (the
## grip) as a fraction of the window, so it keeps its place when the window
## changes size or turns. Against a side otherwise.
var _dock_floating := false
var _dock_float := Vector2.ZERO
var _dock_grab := Vector2.ZERO          # grip point minus the press point
## Fitzpatrick skin type 0..5 (I-VI) for the Realistic look.
var skin_type := 1
var _skin_row: Control
var _skin_buttons: Array[Button] = []

var _rail: PanelContainer
var _rail_box: BoxContainer
var _tool_scroll: ScrollContainer
var _mode_box: VBoxContainer
var _mode_buttons: Array[Button] = []  # [Plan, Operate]
var _tool_box: BoxContainer
var _tool_buttons: Array[Button] = []
var _rail_spacer: Control
var _undo: Button
var _top: HBoxContainer
var _titles: VBoxContainer
var _subtitle: Label
var _status_dot: Label
var _view_button: Button
var _tissue_button: Button
var _help_button: Button
var _view_card: PanelContainer
var _map_buttons: Array[Button] = []
var _map_caption: Label
var _view_rows: Array[ParamRow] = []
var _view_content: VBoxContainer
var _look_buttons: Array[Button] = []
var _look_caption: Label
var _laid_out := false
var _range_row: ParamRow
var _stats_switch: CheckButton
var _menu: MenuButton
var _start_over: Button
var _start_over_armed_until := 0.0   # s: a second tap before this starts over
var _help_card: PanelContainer
var _stats_card: PanelContainer
var _stats_label: Label
var _hint_card: PanelContainer
var _hint_label: Label
var _toasts: VBoxContainer
var _help_content: VBoxContainer
var _drawer_open := false
var _tool_shown := 0
## Phone: the settings strip folded away (tap the selected tool again),
## whatever the tool. In the wide layout it is always open.
var _strip_folded := false
## A tool gesture is under way on the skin: the strip and the results card
## let the pointer through, and the strip fades while it is over it.
var _tool_busy := false
## Where the pointer (mouse, pen or a finger) last was, as input events give it.
var _pointer_at := Vector2(-1, -1)


func setup(p_sheet: SkinSheet) -> void:
	sheet = p_sheet
	theme = Style.theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_rail()
	_build_top_bar()
	context = ContextPanel.new()
	add_child(context)
	context.setup(sheet)
	results = ResultsCard.new()
	add_child(results)
	results.setup(sheet)
	drawer = TissueDrawer.new()
	add_child(drawer)
	drawer.setup(sheet)
	drawer.visible = false
	drawer.closed.connect(func(): set_drawer_open(false))
	drawer.preset_applied.connect(func(n: String):
		_subtitle.text = n
		context.refresh())
	_subtitle.text = drawer.current_preset
	_build_view_card()
	_build_help()
	scenario_card = ScenarioCard.new()
	add_child(scenario_card)
	_build_stats()
	_build_hint()
	# Above the other cards: a chip's slider, the flap's teaching card.
	add_child(context.flap_info)
	for p in context.popovers:
		add_child(p)
	dock = HandDock.new()
	add_child(dock)
	dock.setup()
	dock.show_tool(0)
	dock.visible = false
	dock.finger_mode_selected.connect(func(mode: int): finger_mode_selected.emit(mode))
	dock.pin_requested.connect(func(): pin_requested.emit())
	dock.release_requested.connect(func(): release_grabs_requested.emit())
	dock.undo_requested.connect(func(): undo_requested.emit())
	dock.side_toggled.connect(func():
		# Floating, it goes back against the side opposite the one it is over.
		var right := not _dock_right
		if _dock_floating:
			right = dock.position.x + 0.5 * dock.size.x < _skin_area().get_center().x
		_dock_floating = false
		set_dock_right(right)
		dock_moved.emit())
	dock.grip_pressed.connect(func(p: Vector2):
		_dock_grab = _dock_anchor() - _to_local(p))
	dock.grip_dragged.connect(func(p: Vector2):
		_dock_floating = true
		_dock_float = (_to_local(p) + _dock_grab) / get_viewport_rect().size
		_place_dock())
	dock.grip_released.connect(func():
		if not _dock_floating:
			return
		_place_dock()
		_dock_float = _dock_anchor() / get_viewport_rect().size  # where it was kept on screen
		dock_dragged.emit())
	get_viewport().size_changed.connect(_layout)
	_layout()


# --- tool rail / bottom bar --------------------------------------------------

func _build_rail() -> void:
	_rail = PanelContainer.new()
	_rail.theme_type_variation = "Rail"
	_rail.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_rail)
	_rail_box = BoxContainer.new()
	_rail_box.vertical = true
	_rail_box.add_theme_constant_override("separation", 4)
	_rail.add_child(_rail_box)
	# Plan | Operate: which set of tools the bar shows. At the head of the
	# bar (top of the rail; left end on a phone, where it doesn't scroll away).
	_mode_box = VBoxContainer.new()
	_mode_box.add_theme_constant_override("separation", 2)
	_rail_box.add_child(_mode_box)
	var modes := ButtonGroup.new()
	for plan in [true, false]:
		var m := Button.new()
		m.text = "Plan" if plan else "Operate"
		m.tooltip_text = "Planning: mark, measure and draw on the skin; the skin can't be pulled [P]" if plan \
			else "Operating: grab, cut, suture, undermine, excise, raise flaps [P]"
		m.theme_type_variation = "SegmentButton"
		m.toggle_mode = true
		m.button_group = modes
		m.focus_mode = Control.FOCUS_NONE
		m.add_theme_font_size_override("font_size", 11)
		m.pressed.connect(func(): mode_selected.emit(plan))
		_mode_box.add_child(m)
		_mode_buttons.append(m)
	_mode_buttons[1].set_pressed_no_signal(true)
	# The tools scroll if they do not fit (sideways on a phone).
	_tool_scroll = ScrollContainer.new()
	_tool_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tool_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_box.add_child(_tool_scroll)
	_tool_box = BoxContainer.new()
	_tool_box.vertical = true
	_tool_box.add_theme_constant_override("separation", 4)
	_tool_scroll.add_child(_tool_box)
	var group := ButtonGroup.new()
	for i in ContextPanel.TOOLS.size():
		var t: Dictionary = ContextPanel.TOOLS[i]
		var b := _rail_button(t.icon, t.name, "%s%s\n%s" % [t.name, " [%s]" % t.key if t.key != "" else "", t.how])
		b.toggle_mode = true
		b.button_group = group
		b.pressed.connect(func(): _on_tool_button(i))
		b.gui_input.connect(_tool_drag_input.bind(b))
		_tool_box.add_child(b)
		_tool_buttons.append(b)
		b.visible = not t.plan  # the app starts in Operate
	_rail_spacer = Control.new()
	_rail_spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_rail_box.add_child(_rail_spacer)
	_undo = _rail_button("undo", "Undo", "Undo [Z]")
	_undo.pressed.connect(func(): undo_requested.emit())
	_rail_box.add_child(_undo)
	_tool_buttons[0].set_pressed_no_signal(true)


## A tool's button: pick that tool. On a phone the tool already picked folds
## its settings strip away, or back.
func _on_tool_button(i: int) -> void:
	if i == _tool_shown and narrow:
		_strip_folded = not _strip_folded
		context.close_popovers()
		_layout_overlays()
		return
	tool_selected.emit(i)


## Swipe to scroll the tools, starting on a button.
## The buttons take the touch, so the ScrollContainer behind them never sees a
## drag that starts on one: on a phone, where the bar is nearly all buttons,
## it hardly scrolled. Each button forwards its drags here instead. Past a
## small dead zone the press is cancelled (so a swipe never switches tools)
## and the bar follows the finger; on release it coasts and slows down.
const TOOL_DRAG_DEADZONE := 10.0   # px before a press becomes a swipe
const TOOL_FLING_FRICTION := 6.0   # 1/s: how fast the coasting slows
var _tool_press_at := Vector2.ZERO
var _tool_scroll_at := Vector2.ZERO
var _tool_pressing := false
var _tool_swiping := false
var _tool_velocity := 0.0          # px/s along the bar, while coasting
var _tool_last_move := 0


func _tools_horizontal() -> bool:
	return _tool_scroll.horizontal_scroll_mode != ScrollContainer.SCROLL_MODE_DISABLED


func _tool_drag_input(event: InputEvent, b: Button) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_tool_pressing = true
			_tool_swiping = false
			_tool_velocity = 0.0
			_tool_press_at = event.global_position
			_tool_scroll_at = Vector2(_tool_scroll.scroll_horizontal, _tool_scroll.scroll_vertical)
			_tool_last_move = Time.get_ticks_msec()
		else:
			_tool_pressing = false
			# A finger that stopped before lifting should not coast.
			if Time.get_ticks_msec() - _tool_last_move > 80:
				_tool_velocity = 0.0
			_tool_swiping = false
	elif event is InputEventMouseMotion and _tool_pressing:
		var d: Vector2 = event.global_position - _tool_press_at
		var along := d.x if _tools_horizontal() else d.y
		if not _tool_swiping and absf(along) > TOOL_DRAG_DEADZONE:
			_tool_swiping = true
			# Cancel the button's press: disabling resets it, so the release
			# will not select the tool under the finger.
			b.disabled = true
			b.disabled = false
		if _tool_swiping:
			_set_tool_scroll(_tool_scroll_at - d)
			var now := Time.get_ticks_msec()
			var step := maxf((now - _tool_last_move) / 1000.0, 1.0 / 240.0)
			var rel: Vector2 = event.relative
			var v := -(rel.x if _tools_horizontal() else rel.y) / step
			_tool_velocity = lerpf(_tool_velocity, v, 0.5)
			_tool_last_move = now


func _set_tool_scroll(at: Vector2) -> void:
	if _tools_horizontal():
		_tool_scroll.scroll_horizontal = int(at.x)
	else:
		_tool_scroll.scroll_vertical = int(at.y)


## Coasting after a fling (called from _process).
func _coast_tools(delta: float) -> void:
	if _tool_pressing:
		return
	if absf(_tool_velocity) < 20.0:
		_tool_velocity = 0.0
		return
	var move := _tool_velocity * delta
	if _tools_horizontal():
		var before := _tool_scroll.scroll_horizontal
		_tool_scroll.scroll_horizontal = before + int(round(move))
		if _tool_scroll.scroll_horizontal == before:
			_tool_velocity = 0.0  # hit the end
	else:
		var before := _tool_scroll.scroll_vertical
		_tool_scroll.scroll_vertical = before + int(round(move))
		if _tool_scroll.scroll_vertical == before:
			_tool_velocity = 0.0
	_tool_velocity *= exp(-TOOL_FLING_FRICTION * delta)


func _rail_button(icon_name: String, text: String, tip: String) -> Button:
	var b := Button.new()
	b.theme_type_variation = "FlatButton"
	b.icon = Style.icon(icon_name)
	b.text = text
	b.tooltip_text = tip
	b.expand_icon = false
	b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
	b.add_theme_font_size_override("font_size", 11)
	b.add_theme_constant_override("icon_max_width", 22)
	b.custom_minimum_size = Vector2(Style.RAIL_WIDTH - 12, 54)
	b.focus_mode = Control.FOCUS_NONE
	return b


# --- top bar --------------------------------------------------------------

func _build_top_bar() -> void:
	_top = HBoxContainer.new()
	_top.add_theme_constant_override("separation", 6)
	_top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_top)
	_titles = VBoxContainer.new()
	_titles.add_theme_constant_override("separation", 0)
	_titles.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_titles.add_child(Style.label("skin-sim", "Title"))
	_subtitle = Style.label("", "Caption")
	_titles.add_child(_subtitle)
	_top.add_child(_titles)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top.add_child(spacer)
	_status_dot = Style.label("", "Caption")
	_status_dot.tooltip_text = "Settling: the skin is still moving towards equilibrium. At rest: it is in equilibrium."
	_status_dot.mouse_filter = Control.MOUSE_FILTER_PASS
	_top.add_child(_status_dot)
	# Skin hooks hold the skin while you cut or suture with other tools, so
	# letting them go must not need the Grab tool: this shows while any do.
	_hooks_button = Style.icon_button("close", "", "Let go of all skin hooks", "")
	_hooks_button.visible = false
	_hooks_button.pressed.connect(func(): release_grabs_requested.emit())
	_top.add_child(_hooks_button)
	_cases_button = Style.icon_button("scenarios", "Cases", "Teaching cases (scenarios)", "")
	_cases_button.pressed.connect(func(): scenario_card.toggle())
	_top.add_child(_cases_button)
	# Start over: two taps (it cannot be undone), the first one says what it does.
	_start_over = Style.icon_button("reset", "", "Start over: fresh skin, no surgery [Ctrl+R]", "")
	_start_over.pressed.connect(_on_start_over_pressed)
	_top.add_child(_start_over)
	var fit := Style.icon_button("fit", "", "Fit the skin in the window [Home]", "")
	fit.pressed.connect(func(): fit_requested.emit())
	_top.add_child(fit)
	_view_button = Style.icon_button("heatmap", "View", "Colour map and display [H]", "")
	_view_button.toggle_mode = true
	_view_button.toggled.connect(func(on: bool):
		_view_card.visible = on
		if on:
			_view_card.move_to_front()  # above hints and messages
			_help_card.visible = false)
	_top.add_child(_view_button)
	_tissue_button = Style.icon_button("tissue", "Tissue", "Body site and skin properties", "")
	_tissue_button.pressed.connect(func(): set_drawer_open(not _drawer_open))
	_top.add_child(_tissue_button)
	_help_button = Style.icon_button("help", "", "Help and shortcuts [?]", "")
	_help_button.pressed.connect(toggle_help)
	_top.add_child(_help_button)
	_menu = MenuButton.new()
	_menu.icon = Style.icon("menu")
	_menu.expand_icon = true
	_menu.add_theme_constant_override("icon_max_width", 20)
	_menu.custom_minimum_size = Vector2(Style.TOUCH, Style.TOUCH)
	_menu.tooltip_text = "More"
	_menu.flat = false
	_menu.focus_mode = Control.FOCUS_NONE
	for s in ["normal", "hover", "pressed"]:
		_menu.add_theme_stylebox_override(s, Style.box(Style.RAISED if s == "normal" else Style.HOVER))
	var popup := _menu.get_popup()
	popup.add_item("Start over (fresh skin)  Ctrl+R", 7)
	popup.add_separator()
	popup.add_item("Reset skin  (R)", 0)
	popup.add_item("Release forceps", 1)
	popup.add_separator()
	popup.add_item("Clear incisions", 2)
	popup.add_item("Clear sutures", 3)
	popup.add_item("Clear undermining", 4)
	popup.add_item("Clear lesions", 5)
	popup.add_item("Clear markings", 6)
	popup.add_separator()
	popup.add_item("Scenarios (teaching cases)", 8)
	popup.id_pressed.connect(_on_menu)
	_top.add_child(_menu)


func _on_menu(id: int) -> void:
	match id:
		0:
			reset_requested.emit()
		1:
			release_grabs_requested.emit()
		2:
			clear("cuts")
		3:
			clear("sutures")
		4:
			clear("undermining")
		5:
			clear("lesions")
		6:
			clear("markings")
		7:
			start_over_requested.emit()
		8:
			scenario_card.show_picker()


func _on_start_over_pressed() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if now < _start_over_armed_until:
		_start_over_armed_until = 0.0
		_start_over.modulate = Color.WHITE
		start_over_requested.emit()
		return
	_start_over_armed_until = now + 3.0
	_start_over.modulate = Color(1.0, 0.55, 0.45)
	toast("Tap again to start over: every incision, suture, lesion, marking and hook goes. Tissue settings and the view stay.", "warn")
	get_tree().create_timer(3.0).timeout.connect(func():
		if Time.get_ticks_msec() / 1000.0 >= _start_over_armed_until:
			_start_over.modulate = Color.WHITE)


func clear(what: String) -> void:
	match what:
		"cuts":
			sheet.clear_cuts()
			toast("Incisions cleared (excised skin is back).")
		"sutures":
			sheet.clear_sutures()
			toast("Sutures cleared.")
		"undermining":
			sheet.clear_undermining()
			toast("Undermining cleared.")
		"lesions":
			sheet.clear_lesions()
			toast("Lesions cleared.")
		"markings":
			toast("Markings cleared.")
	cleared.emit(what)


# --- view popover: colour map and display ---------------------------------

func _build_view_card() -> void:
	_view_card = PanelContainer.new()
	_view_card.theme_type_variation = "Card"
	_view_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_view_card.visible = false
	add_child(_view_card)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_view_card.add_child(scroll)
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(v)
	_view_content = v
	v.add_child(Style.label("LOOK", "SectionTitle"))
	var looks := HBoxContainer.new()
	looks.add_theme_constant_override("separation", 4)
	var look_group := ButtonGroup.new()
	for i in Look.NAMES.size():
		var lb := Button.new()
		lb.text = Look.NAMES[i]
		lb.theme_type_variation = "SegmentButton"
		lb.toggle_mode = true
		lb.button_group = look_group
		lb.focus_mode = Control.FOCUS_NONE
		lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lb.custom_minimum_size.y = 36
		lb.pressed.connect(func(): look_changed.emit(i))
		looks.add_child(lb)
		_look_buttons.append(lb)
	v.add_child(looks)
	_look_caption = Style.label("", "Caption", true)
	v.add_child(_look_caption)
	_skin_row = VBoxContainer.new()
	_skin_row.add_child(Style.label("Skin type (Fitzpatrick)", "Caption"))
	var types := HBoxContainer.new()
	types.add_theme_constant_override("separation", 4)
	var type_group := ButtonGroup.new()
	for i in 6:
		var tb := Button.new()
		tb.text = ["I", "II", "III", "IV", "V", "VI"][i]
		tb.theme_type_variation = "SegmentButton"
		tb.toggle_mode = true
		tb.button_group = type_group
		tb.focus_mode = Control.FOCUS_NONE
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size.y = 32
		tb.button_pressed = i == skin_type
		tb.tooltip_text = "Fitzpatrick type %s: skin tone and pigment. Blanching and redness show less on darker skin." % tb.text
		tb.pressed.connect(func():
			skin_type = i
			skin_type_changed.emit(i))
		types.add_child(tb)
		_skin_buttons.append(tb)
	_skin_row.add_child(types)
	v.add_child(_skin_row)
	var bleed := _switch_row(v, "Bleeding", bleeding, func(on: bool): bleeding = on)
	bleed.tooltip_text = "Blood pools in the open wound, darkening as it clots. Drawing only: it does not change the mechanics."
	_effects_switch = _switch_row(v, "Effects", false, func(on: bool): effects_changed.emit(on))
	_effects_switch.tooltip_text = "Game-style feedback: sparks while cutting, a pulse when a suture is tied, a whip and a shake when one snaps."
	v.add_child(Style.label("COLOUR MAP", "SectionTitle"))
	var group := ButtonGroup.new()
	for i in MAPS.size():
		var b := Button.new()
		b.text = MAPS[i][0]
		b.theme_type_variation = "SegmentButton"
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.toggle_mode = true
		b.button_group = group
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size.y = 36
		b.pressed.connect(func(): set_heatmap(i))
		v.add_child(b)
		_map_buttons.append(b)
	_map_caption = Style.label("", "Caption", true)
	v.add_child(_map_caption)
	v.add_child(Style.label("STRESS MAPS", "SectionTitle"))
	for spec in [
		{"prop": "heatmap_relative", "label": "Only what the surgery added", "type": "bool",
			"tip": "Subtract the tension living skin always has (its prestress). Untouched skin then shows neutral, and the colours show only what cutting, pulling and suturing changed."},
		{"prop": "heatmap_auto_range", "label": "Automatic scale", "type": "bool",
			"tip": "Fit the colour scale to the stresses on the skin now (a round number just above most of them), so a few extreme spots do not wash everything else out. Off: a fixed scale, to compare one closure with another."},
		{"prop": "heatmap_range_kpa", "label": "Fixed scale", "min": 1.0, "max": 2000.0, "step": 1.0,
			"exp": true, "fmt": "%.0f kPa", "tip": "Stress at the end of the colour scale, when the automatic scale is off."},
		{"prop": "heatmap_contours", "label": "Contour lines", "type": "bool",
			"tip": "Lines of equal stress, every tenth of the scale (ticks on the legend), like the contours of a map: close together where the stress changes fast. They carry on beyond the scale."},
	]:
		var r := ParamRow.make(sheet, spec)
		v.add_child(r)
		_view_rows.append(r)
		if spec.prop == "heatmap_range_kpa":
			_range_row = r
	var lines := _switch_row(v, "Tension direction strokes", show_tension_lines,
		func(on: bool): show_tension_lines = on)
	lines.tooltip_text = "Short strokes along the direction the skin is pulled (squeezed, on the Squeezing map)."
	v.add_child(Style.label("DISPLAY", "SectionTitle"))
	var wire := ParamRow.make(sheet, {"prop": "show_wireframe", "label": "Show the mesh", "type": "bool",
		"tip": "Draw the triangles the skin is computed on. [W]"})
	v.add_child(wire)
	_view_rows.append(wire)
	var dots := _switch_row(v, "Suture load dots", show_suture_dots,
		func(on: bool): show_suture_dots = on)
	dots.tooltip_text = "A dot at each needle hole coloured by the thread's load (green, yellow at 50%, red at its breaking strength)."
	var measures := _switch_row(v, "Measurements", show_measurements,
		func(on: bool): show_measurements = on)
	measures.tooltip_text = "Keep the labels on rulers and angles: the value as drawn, and what it measures now. Off: they show only while you draw."
	_stats_switch = _switch_row(v, "Solver details", false, func(on: bool): _stats_card.visible = on)
	set_heatmap(sheet.heatmap)


## A label and a switch on one row. Returns the switch.
func _switch_row(parent: Container, text: String, on: bool, toggled: Callable) -> CheckButton:
	var row := HBoxContainer.new()
	var l := Style.label(text)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(l)
	var sw := CheckButton.new()
	sw.focus_mode = Control.FOCUS_NONE
	sw.button_pressed = on
	sw.toggled.connect(toggled)
	row.add_child(sw)
	parent.add_child(row)
	return sw


func set_heatmap(i: int) -> void:
	sheet.heatmap = i
	for k in _map_buttons.size():
		_map_buttons[k].set_pressed_no_signal(k == i)
	_map_caption.text = MAPS[i][1]
	_view_button.text = "" if narrow else ("View" if i == 0 else MAPS[i][0].get_slice(" (", 0))


## Select a skin type (without emitting skin_type_changed).
func show_skin_type(i: int) -> void:
	skin_type = i
	for k in _skin_buttons.size():
		_skin_buttons[k].set_pressed_no_signal(k == i)


## The Effects switch follows the look's default when a look is picked.
func show_effects(on: bool) -> void:
	_effects_switch.set_pressed_no_signal(on)


## Show which look is on (the switch does not apply it: main.gd does).
func show_look(i: int) -> void:
	for k in _look_buttons.size():
		_look_buttons[k].set_pressed_no_signal(k == i)
	_look_caption.text = Look.BLURBS[i]
	_skin_row.visible = i == 2  # only the Realistic look has skin types


var _hooks_count := 0
var _holds_count := 0


## How many fingers hold the skin (Hold Skin): the dock's Pin and Release.
func show_holds(n: int) -> void:
	_holds_count = n
	dock.show_grips(n, _hooks_count)


## The hand dock on or off (main.gd: on touch screens, or once a touch or a
## pen is seen).
func show_dock(on: bool) -> void:
	dock.visible = on
	_layout()


## Which side of the skin the dock stands on (away from the drawing hand).
func set_dock_right(right: bool) -> void:
	_dock_right = right
	_layout()


func dock_right() -> bool:
	return _dock_right


## Where the dock floats (its grip as a fraction of the window), or null when
## it stands against a side; for main.gd's saved preferences.
func dock_float() -> Variant:
	return _dock_float if _dock_floating else null


func set_dock_float(at: Variant) -> void:
	_dock_floating = at is Vector2
	if _dock_floating:
		_dock_float = (at as Vector2).clamp(Vector2.ZERO, Vector2.ONE)
	_layout()


## The dock's grip point (its bottom centre), in this control's coordinates.
func _dock_anchor() -> Vector2:
	return dock.position + Vector2(0.5 * dock.size.x, dock.size.y)


func _to_local(canvas_point: Vector2) -> Vector2:
	return get_global_transform().affine_inverse() * canvas_point


func show_finger_mode(mode: int) -> void:
	dock.show_mode(mode)


## How many skin hooks hold the skin: the top-bar button shows while any do.
func show_hooks(n: int) -> void:
	_hooks_count = n
	if dock != null:
		dock.show_grips(_holds_count, n)
	if n == _hooks_shown or _hooks_button == null:
		return
	_hooks_shown = n
	_hooks_button.visible = n > 0
	if narrow:
		_hooks_button.text = str(n)
	else:
		_hooks_button.text = "Release hook" if n == 1 else "Release %d hooks" % n


func refresh() -> void:
	context.refresh()
	drawer.refresh()
	for r in _view_rows:
		r.refresh()
	set_heatmap(sheet.heatmap)


# --- help, stats, hint ----------------------------------------------------

func _build_help() -> void:
	_help_card = PanelContainer.new()
	_help_card.theme_type_variation = "Card"
	_help_card.mouse_filter = Control.MOUSE_FILTER_STOP
	_help_card.visible = false
	add_child(_help_card)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_help_card.add_child(scroll)
	var pad := MarginContainer.new()  # room for the scrollbar
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", 10)
	scroll.add_child(pad)
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_child(v)
	_help_content = v
	var head := HBoxContainer.new()
	var t := Style.label("Help", "Title")
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(t)
	var close := Style.icon_button("close", "", "Close [Esc]")
	close.pressed.connect(func(): _help_card.visible = false)
	head.add_child(close)
	v.add_child(head)
	v.add_child(Style.label("TOUCH", "SectionTitle"))
	v.add_child(Style.label("One finger uses the tool. Two fingers move the view and pinch to zoom.", "Caption", true))
	v.add_child(Style.label("PEN AND TOUCH", "SectionTitle"))
	var pen := Style.label("The pen (or mouse) uses the tool. The hand dock beside the skin sets what fingers do: Tool (a finger uses the tool too), Move (one finger pans, two pan and zoom) or Hold (a finger holds the skin while it is down, for countertraction; Pin keeps it as a skin hook). While the pen cuts or places a stitch the view holds still. Hovering shows where the tool would go in. If the tablet ignores touch while the pen is near, hold the skin with skin hooks instead (Grab tool: hold still), then change tools. The arrows at the foot of the dock move it to the other side.", "Caption", true)
	v.add_child(pen)
	v.add_child(Style.label("TOOL SETTINGS", "SectionTitle"))
	v.add_child(Style.label("A tool's settings show at the top of the skin (above the tool bar on a phone, where tapping the tool again folds them away). Tap a number for its slider, or drag sideways on it. Rarely changed settings are in Tissue → Instruments and technique. Results (the selected suture, excision margins, flaps) show in a card at the edge of the skin.", "Caption", true))
	v.add_child(Style.label("SKIN HOOKS", "SectionTitle"))
	v.add_child(Style.label("To hold the skin where it is, keep your finger still for a moment while grabbing (Grab tool): the ring fills and a hook is set. It stays when you let go, also while you suture. Drag a hook to move it; tap it to let go (in any tool). \"Release hooks\" in the top bar lets them all go.", "Caption", true))
	v.add_child(Style.label("STITCHING", "SectionTitle"))
	v.add_child(Style.label("1  Place: press at the needle's entry, drag across the wound, lift at the exit. The first throw of a surgeon's knot lies loose.\n"
		+ "2  Tighten: press again where you let go (the ring: the thread's end) and drag away from the wound. Each mm you pull closes the gap by about a mm, once the slack is taken up; move back to ease off.\n"
		+ "3  Let go: the knot is tied off (square) at that tension. Drag its knot again to pull it tighter; it eases back only to what it held.",
		"Caption", true))
	v.add_child(Style.label("KEYBOARD AND MOUSE", "SectionTitle"))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 18)
	grid.add_theme_constant_override("v_separation", 6)
	for s in SHORTCUTS:
		var k := Style.label(s[0], "Value")
		grid.add_child(k)
		var d := Style.label(s[1], "Caption", true)
		d.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(d)
	v.add_child(grid)


func _build_stats() -> void:
	_stats_card = PanelContainer.new()
	_stats_card.theme_type_variation = "Card"
	_stats_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stats_card.visible = false
	add_child(_stats_card)
	_stats_label = Style.label("", "Caption")
	_stats_label.add_theme_font_size_override("font_size", 11)
	_stats_card.add_child(_stats_label)


func _build_hint() -> void:
	_toasts = VBoxContainer.new()
	_toasts.alignment = BoxContainer.ALIGNMENT_END
	_toasts.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_toasts)
	_hint_card = PanelContainer.new()
	_hint_card.theme_type_variation = "Pill"
	_hint_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_hint_card)
	_hint_label = Style.label("", "")
	_hint_label.add_theme_color_override("font_color", Style.TEXT_DIM)
	_hint_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_card.add_child(_hint_label)


## The one-line instruction for what to do now.
func set_hint(text: String) -> void:
	_hint_label.text = text


## A short message about what just happened; fades after a few seconds.
func toast(text: String, kind := "info") -> void:
	if text == "":
		return
	var card := PanelContainer.new()
	card.theme_type_variation = "Pill"
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var color: Color = {"info": Style.ACCENT, "warn": Style.WARN, "danger": Style.DANGER}.get(kind, Style.ACCENT)
	card.add_theme_stylebox_override("panel", Style.box(Color(Style.SURFACE, 0.96), 18, color, 14, 8))
	card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER  # as wide as its text
	var l := Style.label(text, "")
	if narrow:
		# On a phone: wrap within the screen instead of running off it.
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size.x = minf(get_viewport_rect().size.x - 64.0, free_rect().size.x - 32.0)
		l.add_theme_font_size_override("font_size", 13)
	card.add_child(l)
	_toasts.add_child(card)
	while _toasts.get_child_count() > (1 if narrow else 3):
		var old := _toasts.get_child(0)
		_toasts.remove_child(old)
		old.queue_free()
	var tween := create_tween()
	tween.tween_interval(3.5)
	tween.tween_property(card, "modulate:a", 0.0, 0.6)
	tween.tween_callback(card.queue_free)


func set_status(converged: bool, stalled: bool) -> void:
	var at_rest := converged and not stalled
	_status_dot.text = "●" if narrow else ("● At rest" if at_rest else "● Settling")
	_status_dot.add_theme_color_override("font_color", Style.OK if at_rest else Style.WARN)


func set_stats(text: String) -> void:
	if _stats_card.visible:
		_stats_label.text = text


func set_undo_enabled(on: bool) -> void:
	_undo.disabled = not on
	dock.set_undo_enabled(on)


func show_tool(tool: int) -> void:
	# The bar shows the tools of the tool's mode (Plan or Operate).
	var plan: bool = ContextPanel.TOOLS[tool].plan
	var mode_changed := _mode_buttons[0].button_pressed != plan
	_mode_buttons[0].set_pressed_no_signal(plan)
	_mode_buttons[1].set_pressed_no_signal(not plan)
	for i in _tool_buttons.size():
		_tool_buttons[i].visible = ContextPanel.TOOLS[i].plan == plan
		_tool_buttons[i].set_pressed_no_signal(i == tool)
	_tool_shown = tool
	context.show_tool(tool)
	dock.show_tool(tool)
	if mode_changed:
		_tool_scroll.scroll_horizontal = 0
		_tool_scroll.scroll_vertical = 0
		_tool_velocity = 0.0
	if narrow:
		_tool_scroll.ensure_control_visible.call_deferred(_tool_buttons[tool])


func cycle_heatmap() -> void:
	set_heatmap((sheet.heatmap + 1) % MAPS.size())


func toggle_help() -> void:
	_help_card.visible = not _help_card.visible
	if _help_card.visible:
		_help_card.move_to_front()
		_view_button.button_pressed = false


func set_drawer_open(open: bool) -> void:
	_drawer_open = open
	drawer.visible = open
	if open:
		_view_button.button_pressed = false
		drawer.move_to_front()
		drawer.refresh()
	_layout()


## Open a panel by name (command line, for screenshots): "tissue", "view",
## "help", "flap-info" (the Flap tool's teaching card).
func open_panel(what: String) -> void:
	match what:
		"tissue":
			set_drawer_open(true)
		"view":
			_view_button.button_pressed = true
		"help":
			_help_card.visible = true
		"flap-info":
			context.show_flap_info(true)


## Esc: close whatever is open. True if something was closed.
func close_overlays() -> bool:
	var closed := false
	if context.open_chip() != null:
		context.close_popovers()
		closed = true
	if context.flap_info.visible:
		context.show_flap_info(false)
		closed = true
	if _help_card.visible:
		_help_card.visible = false
		closed = true
	if _view_card.visible:
		_view_button.button_pressed = false
		closed = true
	if _drawer_open:
		set_drawer_open(false)
		closed = true
	return closed


## True if a screen point is over a part of the UI (not over the skin).
func is_over_ui(p: Vector2) -> bool:
	var cards: Array = [_rail, context, results, drawer, _view_card, _help_card, scenario_card, dock,
		context.flap_info]
	if context.open_chip() != null:
		cards.append(context.open_chip().popover)
	for c in cards:
		if c.visible and c.get_global_rect().has_point(p):
			return true
	return _top.get_global_rect().has_point(p) and _over_top_button(p)


func _over_top_button(p: Vector2) -> bool:
	for c in _top.get_children():
		if c is BaseButton and c.get_global_rect().has_point(p):
			return true
	return false


## The part of the window where the skin is visible (not under the rail,
## the bottom bar and the settings strip above it, or the hand dock), for
## framing the camera and placing the legend. Cards that open over the skin
## (the settings strip in the wide layout, results, Tissue, View) do not
## count: they come and go without moving the skin.
func free_rect(beside_card := true) -> Rect2:
	var r := _skin_area(beside_card)
	if dock == null or not dock.visible or _dock_floating:
		return r
	var w := dock.get_combined_minimum_size().x + 2.0 * DOCK_GAP
	if not _dock_right:
		r.position.x += w
	r.size.x = maxf(r.size.x - w, 80.0)
	return r


## free_rect without the hand dock (where the dock goes).
func _skin_area(beside_card := true) -> Rect2:
	var vp := get_viewport_rect().size
	var card := beside_card and scenario_card != null and scenario_card.visible
	if narrow:
		var top := 8.0 + Style.TOUCH + 4.0
		if card:  # below the scenario card
			top = maxf(top, scenario_card.position.y + scenario_card.size.y + 4.0)
		var bottom := vp.y - BAR_HEIGHT - _strip_height() - 8.0
		return Rect2(0.0, top, vp.x, maxf(bottom - top, 80.0))
	var left := float(Style.RAIL_WIDTH)
	if card:  # beside the scenario card
		left = scenario_card.position.x + scenario_card.size.x + 8.0
	return Rect2(left, 0.0, maxf(vp.x - left, 100.0), vp.y)


## Phone: the height the settings strip takes above the tool bar.
func _strip_height() -> float:
	return context.size.y + 4.0 if context != null and context.visible else 0.0


## Phone: where the drawings at the top of the skin start (the colour map's
## legend, the RSTL compass): below the results card when it shows.
func overlay_top() -> float:
	var y := free_rect().position.y + 4.0
	if narrow and results.visible:
		y = maxf(y, results.position.y + results.size.y + 6.0)
	return y


## Where the camera frames the skin: the free area, minus the top bar and the
## settings strip that float over it in the wide layout, and the hint line at
## the bottom. A close fit then still keeps them clear of the skin. One row is
## always kept for the strip, so changing tools never moves the skin.
func frame_rect() -> Rect2:
	var fr := free_rect()
	if narrow:
		return fr  # (the top bar is already outside it)
	var bar := 12.0 + Style.TOUCH + 8.0
	return fr.grow_individual(0.0, -bar - STRIP_ROW - 8.0, 0.0, -bar)


# --- layout ------------------------------------------------------------------

func _layout() -> void:
	var vp := get_viewport_rect().size
	var was_narrow := narrow
	narrow = vp.x < NARROW_WIDTH
	if narrow != was_narrow or not _laid_out:
		_laid_out = true
		_switch_layout()
	if narrow:
		_layout_narrow(vp)
	else:
		_layout_wide(vp)
	var fr := free_rect()
	_fit_help(vp, fr)
	_stats_card.position = Vector2(fr.position.x + 16.0, 12.0 + Style.TOUCH + 8.0)


## Wide <-> narrow: everything that changes shape, not just position.
func _switch_layout() -> void:
	_rail_box.vertical = not narrow
	_tool_box.vertical = not narrow
	_rail_spacer.visible = false  # the tools' scroll area takes the room
	_tool_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER if narrow \
		else ScrollContainer.SCROLL_MODE_DISABLED
	_tool_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED if narrow \
		else ScrollContainer.SCROLL_MODE_SHOW_NEVER
	var buttons: Array[Button] = _tool_buttons.duplicate()
	buttons.append(_undo)
	for b in buttons:
		b.custom_minimum_size = Vector2(58, 52) if narrow else Vector2(Style.RAIL_WIDTH - 12, 54)
		b.add_theme_font_size_override("font_size", 10 if narrow else 11)
	for m in _mode_buttons:
		m.custom_minimum_size = Vector2(62, 25) if narrow else Vector2(Style.RAIL_WIDTH - 12, 30)
		m.add_theme_font_size_override("font_size", 10 if narrow else 11)
	_rail.add_theme_stylebox_override("panel", Style.box(Style.SURFACE, 0, Color(0, 0, 0, 0), 4, 4) if narrow \
		else Style.box(Style.SURFACE, 0, Color(0, 0, 0, 0), 6, 10))
	# Compact top bar: icons only, no subtitle.
	_titles.visible = not narrow
	_tissue_button.text = "" if narrow else "Tissue"
	_cases_button.text = "" if narrow else "Cases"
	_hooks_shown = -1  # the label is shorter on a phone
	show_hooks(_hooks_count)
	results.set_compact(narrow)
	set_heatmap(sheet.heatmap)


func _layout_wide(vp: Vector2) -> void:
	_rail.position = Vector2.ZERO
	_rail.size = Vector2(Style.RAIL_WIDTH, vp.y)
	# The Tissue drawer: down the right side, under the top bar.
	var below_bar := 12.0 + Style.TOUCH + 8.0
	drawer.position = Vector2(vp.x - Style.PANEL_WIDTH - 12.0, below_bar)
	drawer.size = Vector2(Style.PANEL_WIDTH, vp.y - below_bar - 12.0)
	var fr := free_rect(false)  # (the top bar and View card ignore the scenario card)
	_top.position = Vector2(fr.position.x + 16.0, 12.0)
	_top.size = Vector2(fr.size.x - 20.0, Style.TOUCH)
	_fit_view_card(300.0, vp.y - Style.TOUCH - 40.0)
	_view_card.position = Vector2(fr.end.x - _view_card.size.x - 4.0, 12.0 + Style.TOUCH + 8.0)
	_place_scenario_card(Vector2(Style.RAIL_WIDTH + 16.0, 12.0 + Style.TOUCH + 8.0), 340.0,
		vp.y - (12.0 + Style.TOUCH + 8.0) - 90.0)


## Top left, under the top bar (full width on a phone).
func _place_scenario_card(at: Vector2, width: float, max_h: float) -> void:
	scenario_card.position = at
	scenario_card.custom_minimum_size.x = width
	scenario_card.size.x = width
	scenario_card.max_height = maxf(max_h, 160.0)
	scenario_card.fit()


func _layout_narrow(vp: Vector2) -> void:
	_rail.position = Vector2(0.0, vp.y - BAR_HEIGHT)
	_rail.size = Vector2(vp.x, BAR_HEIGHT)
	_place_strip()
	# The tissue drawer covers the screen above the tool bar.
	drawer.position = Vector2(6.0, 6.0)
	drawer.size = Vector2(vp.x - 12.0, vp.y - BAR_HEIGHT - 12.0)
	_top.position = Vector2(8.0, 8.0)
	_top.size = Vector2(vp.x - 16.0, Style.TOUCH)
	_fit_view_card(minf(300.0, vp.x - 16.0), vp.y - BAR_HEIGHT - Style.TOUCH - 32.0)
	_view_card.position = Vector2(vp.x - _view_card.size.x - 8.0, 8.0 + Style.TOUCH + 8.0)
	var top := 8.0 + Style.TOUCH + 8.0
	_place_scenario_card(Vector2(8.0, top), vp.x - 16.0, vp.y - BAR_HEIGHT - _strip_height() - top - 50.0)


## The teaching case's card: its brief (null: hidden).
func show_scenario(s: Scenario) -> void:
	scenario_card.show_case(s)


func _process(delta: float) -> void:
	Prof.begin("shell")
	_coast_tools(delta)
	_layout_overlays()
	Prof.end("shell")


func _layout_overlays() -> void:
	_place_dock()
	_place_strip()
	# Hint pill and toasts: bottom centre of the skin area, sized to content.
	var fr := free_rect()
	var vp := get_viewport_rect().size
	_range_row.visible = not sheet.heatmap_auto_range
	# On a phone an open card or drawer covers the skin: hints and messages
	# about the skin would only clutter it.
	var covered := narrow and (_drawer_open or _view_card.visible or _help_card.visible)
	_hint_card.visible = _hint_label.text != "" and not covered
	_toasts.visible = not covered
	if narrow:
		_hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_hint_label.custom_minimum_size.x = minf(minf(vp.x - 48.0, fr.size.x - 24.0), 520.0)
		_hint_label.add_theme_font_size_override("font_size", 12)
	else:
		_hint_label.autowrap_mode = TextServer.AUTOWRAP_OFF
		_hint_label.custom_minimum_size.x = 0.0
		_hint_label.remove_theme_font_size_override("font_size")
	_hint_card.reset_size()
	var hint_bottom := fr.end.y - 8.0 if narrow else vp.y - 16.0
	_hint_card.position = Vector2(_centred_x(fr, _hint_card.size.x), hint_bottom - _hint_card.size.y)
	_toasts.reset_size()
	_toasts.position = Vector2(_centred_x(fr, _toasts.size.x),
		_hint_card.position.y - _toasts.size.y - 8.0)
	if _help_card.visible:
		_fit_help(vp, fr)
	_place_results(vp, fr)
	_place_popover(vp)
	if context.flap_info.visible:
		var below_bar := 8.0 + Style.TOUCH + 8.0
		if narrow:
			context.flap_info.fit(vp.x - 16.0, vp.y - BAR_HEIGHT - _strip_height() - below_bar - 8.0)
			context.flap_info.position = Vector2(8.0, below_bar)
		else:
			var w := minf(440.0, fr.size.x - 24.0)
			var top := _below_strip(fr.end.x - w - 12.0)
			context.flap_info.fit(w, vp.y - top - 64.0)
			context.flap_info.position = Vector2(fr.end.x - w - 12.0, top)
	if not narrow:
		# What opens on the right stays clear of the strip.
		if _drawer_open:
			drawer.position.y = _below_strip(drawer.position.x)
			drawer.size.y = vp.y - drawer.position.y - 12.0
		_stats_card.position.y = _below_strip(_stats_card.position.x)
	if _view_card.visible:
		if narrow:
			_fit_view_card(minf(300.0, vp.x - 16.0), vp.y - BAR_HEIGHT - Style.TOUCH - 32.0)
			_view_card.position.x = vp.x - _view_card.size.x - 8.0
		else:
			var x := fr.end.x - 304.0
			var top := _below_strip(x)
			_fit_view_card(300.0, vp.y - top - 12.0)
			_view_card.position = Vector2(x, top)


## Wide layout: where a card whose left edge is at `x` starts: under the top
## bar, or under the settings strip where that reaches so far.
func _below_strip(x: float) -> float:
	if context.visible and context.position.x + context.size.x + 8.0 > x:
		return context.position.y + context.size.y + 8.0
	return 12.0 + Style.TOUCH + 8.0


## The tool's settings strip. Wide: under the top bar, always open, from the
## left (past the hand dock or the scenario card there), as wide as its
## content allows, wrapping onto a second row rather than running off the
## skin. Narrow: across the screen above the tool bar. Hidden for tools
## with nothing to set, and on a phone while folded away.
func _place_strip() -> void:
	var show := context.has_strip(_tool_shown) and not (narrow and _strip_folded)
	context.visible = show
	if not show:
		return
	var vp := get_viewport_rect().size
	if narrow:
		context.size = Vector2(vp.x - 12.0, 0.0)  # (as tall as its rows)
		context.position = Vector2(6.0, vp.y - BAR_HEIGHT - context.size.y - 4.0)
	else:
		var left := float(Style.RAIL_WIDTH) + 8.0
		if dock.visible and not _dock_floating and not _dock_right:
			left = dock.position.x + dock.size.x + 8.0
		if scenario_card.visible:
			left = maxf(left, scenario_card.position.x + scenario_card.size.x + 8.0)
		var right := vp.x - 12.0
		if dock.visible and not _dock_floating and _dock_right:
			right = dock.position.x - 8.0
		context.size = Vector2(minf(context.natural_width(), maxf(right - left, 160.0)), 0.0)
		context.position = Vector2(left, 12.0 + Style.TOUCH + 8.0)
	# Faded while a stroke passes beneath it (it lets the pointer through then).
	context.modulate.a = 0.25 if _tool_busy and context.get_global_rect().has_point(_pointer_at) else 1.0


## The results card: top right of the skin, under the top bar (the legend,
## the hint and messages, and the RSTL compass take the bottom); on a phone
## across the top of the skin, compact.
func _place_results(vp: Vector2, fr: Rect2) -> void:
	if not results.visible:
		return
	var w := vp.x - 16.0 if narrow else minf(300.0, fr.size.x - 24.0)
	results.custom_minimum_size.x = w
	results.size = Vector2(w, 0.0)
	if narrow:
		results.position = Vector2(8.0, fr.position.y + 4.0)
	else:
		results.position = Vector2(fr.end.x - w - 12.0, _below_strip(fr.end.x - w - 12.0))
	results.modulate.a = 0.25 if _tool_busy and results.get_global_rect().has_point(_pointer_at) else 1.0


## The open chip's slider: under its chip, or above it near the bottom of
## the screen; kept on screen.
func _place_popover(vp: Vector2) -> void:
	var chip := context.open_chip()
	if chip == null:
		return
	if not chip.is_visible_in_tree():
		context.close_popovers()
		return
	var p := chip.popover
	p.reset_size()
	var r := Rect2(_to_local(chip.get_global_rect().position), chip.size)
	var at := Vector2(r.position.x, r.end.y + 6.0)
	if at.y + p.size.y > vp.y - 8.0:
		at.y = r.position.y - p.size.y - 6.0
	at.x = clampf(at.x, 8.0, maxf(8.0, vp.x - p.size.x - 8.0))
	p.position = at


## The Help card: centred on the skin, as tall as its content within the
## screen (it scrolls beyond that).
func _fit_help(vp: Vector2, fr: Rect2) -> void:
	var w := minf(520.0, vp.x - 24.0)
	var top := 8.0 + Style.TOUCH + 8.0
	var want := _help_content.get_combined_minimum_size().y + 2.0 * Style.PAD + 4.0
	_help_card.size = Vector2(w, minf(want, vp.y - top - 64.0))  # (clear of the hint line)
	_help_card.position = Vector2(clampf(fr.get_center().x - 0.5 * w, 12.0, maxf(12.0, vp.x - w - 12.0)),
		clampf(fr.get_center().y - 0.5 * _help_card.size.y, top, maxf(top, vp.y - _help_card.size.y - 8.0)))


## A tool gesture on the skin starts or ends (main.gd): meanwhile the strip
## and the results card let the pointer through, so a stroke passing over
## them carries on; they fade while it is over them.
func set_tool_busy(on: bool) -> void:
	if on == _tool_busy:
		return
	_tool_busy = on
	for card in [context, results]:
		_pass_pointer(card, on)


func _pass_pointer(root: Control, on: bool) -> void:
	var nodes: Array = root.find_children("*", "Control", true, false)
	nodes.append(root)
	for n in nodes:
		if on:
			n.set_meta("mouse_filter", n.mouse_filter)
			n.mouse_filter = Control.MOUSE_FILTER_IGNORE
		elif n.has_meta("mouse_filter"):
			n.mouse_filter = n.get_meta("mouse_filter")
			n.remove_meta("mouse_filter")


## Follows the pointer (for the fading cards), and a press anywhere but on
## the open chip or its slider closes the slider (the press still does
## whatever it does there).
func _input(event: InputEvent) -> void:
	if event is InputEventMouse or event is InputEventScreenTouch or event is InputEventScreenDrag:
		_pointer_at = event.position
	var chip := context.open_chip() if context != null else null
	if chip == null:
		return
	if not ((event is InputEventMouseButton or event is InputEventScreenTouch) and event.pressed):
		return
	var at: Vector2 = event.position
	for c in [chip, chip.popover]:
		if c.get_global_rect().has_point(at):
			return
	context.close_popovers()


## Left edge for something `width` wide centred on the skin area, kept on
## screen (wider than the area beside the dock, it slides over the skin).
func _centred_x(fr: Rect2, width: float) -> float:
	var vp := get_viewport_rect().size
	return clampf(fr.get_center().x - width * 0.5, 8.0, maxf(8.0, vp.x - width - 8.0))


## The hand dock: against one side of the skin area, in the middle of its
## height (within reach of a hand holding the tablet's edge), clear of the
## wide layout's top bar and hint line; or floating where its grip was
## dragged, kept whole on screen. Icons only on a short or narrow screen.
func _place_dock() -> void:
	if not dock.visible:
		return
	var vp := get_viewport_rect().size
	var compact := 1 if narrow or vp.y < 640.0 else 0
	if compact != _dock_compact:
		_dock_compact = compact
		dock.set_compact(compact == 1)
	var area := _skin_area()
	var s := dock.get_combined_minimum_size()
	dock.size = s
	if _dock_floating:
		var at := _dock_float * vp - Vector2(0.5 * s.x, s.y)
		dock.position = Vector2(clampf(at.x, 4.0, maxf(4.0, vp.x - s.x - 4.0)),
			clampf(at.y, 4.0, maxf(4.0, vp.y - s.y - 4.0)))
		return
	var top := area.position.y + (0.0 if narrow else 12.0 + Style.TOUCH + 8.0)
	var bottom := area.end.y - (8.0 if narrow else 64.0)
	var y := clampf(top + 0.5 * (bottom - top - s.y), 8.0, maxf(8.0, vp.y - s.y - 8.0))
	var x := area.end.x - s.x - DOCK_GAP if _dock_right else area.position.x + DOCK_GAP
	dock.position = Vector2(x, y)


## The view card: as tall as its content, but within the screen (it
## scrolls beyond that).
func _fit_view_card(width: float, max_height: float) -> void:
	var want := _view_content.get_combined_minimum_size().y + 2.0 * Style.PAD + 4.0
	_view_card.size = Vector2(width, minf(want, max_height))
