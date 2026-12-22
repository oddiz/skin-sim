class_name ContextPanel
extends PanelContainer
## The current tool's settings, as a slim strip across the top of the skin,
## under the top bar (above the tool bar on a phone): only what a tool needs at
## hand while working, e.g. the Suture tool's thread, the Pen's colour. Tools
## with nothing to set (Cut, Erase) have no strip. One "page" per tool, built
## once; switching tools only swaps which page is visible.
##
## Numbers are chips (value_chip.gd): tap one for its slider, or drag on it.
## Rarely changed settings live in the Tissue drawer (tissue_drawer.gd), view
## options in the top bar's View card, readouts in the results card
## (results_card.gd), and the flap teaching text in its own card
## (flap_info_card.gd).

signal thread_changed(usp_size: int)
signal label_mode_changed(mode: int)
signal tie_key_sutures_requested
signal hold_all_changed(on: bool)
signal pen_color_changed(index: int)
signal line_style_changed(index: int)
signal snap_changed(on: bool)
signal margin_changed(mm: float)
signal margin_style_changed(index: int)
## Pen tool: a pen's pressure sets the marker line's weight.
signal pressure_width_changed(on: bool)

## Matches main.gd's Tool enum (the numbers are used by --tool: only add at
## the end). "plan" tools are in the Plan mode's bar, the others in Operate.
## "how" is the rail button's tooltip.
const TOOLS := [
	{"name": "Grab", "icon": "grab", "key": "G", "plan": false,
		"how": "Drag the skin with forceps. The pull is spread over a small patch, like forceps jaws."},
	{"name": "Cut", "icon": "cut", "key": "C", "plan": false,
		"how": "Draw an incision; it is made when you lift. Start near an existing cut to join it."},
	{"name": "Suture", "icon": "suture", "key": "S", "plan": false,
		"how": "Press where the needle goes in, drag, lift where it comes out. Then pull the thread's end to tighten, and let go to tie the knot."},
	{"name": "Undermine", "icon": "undermine", "key": "U", "plan": false,
		"how": "Paint where the skin is freed from the tissue below; it then moves more easily."},
	{"name": "Lesion", "icon": "lesion", "key": "L", "plan": true,
		"how": "Tap to mark a lesion. Excise it with the Excise or Flap tool (Operate)."},
	{"name": "Excise", "icon": "excise", "key": "E", "plan": false,
		"how": "Drag from one tip of a fusiform excision to the other. Or tap inside an outline you cut, to remove it."},
	{"name": "Flap", "icon": "flap", "key": "F", "plan": false,
		"how": "Drag from a lesion outward, towards where the flap should come from. Release to cut and raise it."},
	{"name": "Pen", "icon": "mark", "key": "M", "plan": true,
		"how": "Draw freehand on the skin with a surgical marker. Markings belong to the skin: they move and stretch with it."},
	{"name": "Line", "icon": "line", "key": "I", "plan": true,
		"how": "Drag to draw a straight line. With Snap, it clicks to 15° steps."},
	{"name": "Rectangle", "icon": "rect", "key": "B", "plan": true,
		"how": "Drag from one corner to the opposite one."},
	{"name": "Circle", "icon": "circle", "key": "O", "plan": true,
		"how": "Drag from the centre outward."},
	{"name": "Ruler", "icon": "ruler", "key": "D", "plan": true,
		"how": "Drag to measure a distance; the length shows while you drag. To keep the labels (the length as drawn, and now once the skin has moved): View → Measurements."},
	{"name": "Angle", "icon": "angle", "key": "A", "plan": true,
		"how": "Drag the first arm out from the corner, then drag again for the second arm; the angle shows while you drag. To keep the labels (as drawn, and now): View → Measurements."},
	{"name": "Erase", "icon": "eraser", "key": "", "plan": true,
		"how": "Tap a marking, or rub across several, to erase them. Undo brings them back."},
	{"name": "Margin", "icon": "margin", "key": "N", "plan": true,
		"how": "Tap a lesion to draw its excision margin around it, or drag outward from it for any margin."},
]
## Margin tool: quick choices, mm.
const MARGINS := [2.0, 4.0, 5.0, 10.0, 20.0]
## The drawing tools of the Plan mode (they share colour, line style, snap).
const DRAW_TOOLS := [7, 8, 9, 10, 11, 12]
const LINE_STYLES := ["Solid", "Dashed", "Dotted"]
## Lesion types (SkinSheet.lesion_kind; drawn by looks/lesions.gdshaderinc).
const LESION_TYPES := [
	["BCC", "Nodular basal cell carcinoma: a pearly, translucent dome with a rolled edge and fine vessels (telangiectasia); larger ones ulcerate in the middle."],
	["SCC", "Squamous cell carcinoma: a keratin crust (yellow-white to brown, cracked) on a raised, inflamed pink base."],
	["Melanoma", "Melanoma: asymmetric, with an irregular, partly blurred border and several colours: brown, black, blue-grey, pale regression."],
]
## USP thread sizes offered (5 = 5-0).
const THREADS := [6, 5, 4, 3]
const PEN_COLORS := [Color("#7b3fe4"), Color("#1f6feb"), Color("#1a1a1a")]
const PEN_NAMES := ["Violet", "Blue", "Black"]
const FLAP := 6

var sheet: SkinSheet
## Every chip's slider card; the shell adds them over the skin and places
## the open one under its chip.
var popovers: Array[Control] = []
## The flap teaching card (the shell adds and places it).
var flap_info: FlapInfoCard
## Flap tool: draw the design with the marker instead of cutting it.
var flap_plan_only := false

var _tool := 0
var _pages: Array[Control] = []
var _chips: Array[ValueChip] = []
var _open_chip: ValueChip
var _prop_toggles: Array = []  # [Button, prop]: switches bound to a SkinSheet bool
var _thread_buttons: Array[Button] = []
var _label_buttons: Array[Button] = []
var _flap_picker: OptionButton
var _flap_info_button: Button
var _flap_parts := {}  # prop -> the chip or switch (shown only for the flaps it applies to)
var _tie_button: Button
var _pen_buttons: Array[Button] = []    # every drawing page's colour buttons, in turn
var _style_buttons: Array[Button] = []  # ...line style buttons
var _snap_switches: Array[Button] = []
var _color_shown := 0
var _style_shown := 0
var _snap_shown := true
var _margin_buttons: Array[Button] = []
var _pressure_switch: Button


func setup(p_sheet: SkinSheet) -> void:
	sheet = p_sheet
	mouse_filter = Control.MOUSE_FILTER_STOP  # clicks here never reach the skin
	add_theme_stylebox_override("panel", Style.box(Color(Style.SURFACE, 0.96), Style.RADIUS_CARD, Style.BORDER, 8, 6))
	flap_info = FlapInfoCard.new()
	flap_info.setup(sheet)
	flap_info.closed.connect(func(): show_flap_info(false))
	for i in TOOLS.size():
		var page := HFlowContainer.new()
		page.add_theme_constant_override("h_separation", 12)
		page.add_theme_constant_override("v_separation", 6)
		add_child(page)
		_pages.append(page)
	_build_grab(_pages[0])
	_build_suture(_pages[2])
	_build_undermine(_pages[3])
	_build_lesion(_pages[4])
	_build_excise(_pages[5])
	_build_flap(_pages[FLAP])
	for t in DRAW_TOOLS:
		_build_draw(_pages[t])
	_build_pressure(_pages[7])
	_build_margin(_pages[14])
	show_thread(sheet.suture_thread)
	show_tool(0)


## Does this tool have settings to show?
func has_strip(tool: int) -> bool:
	return _pages[tool].get_child_count() > 0


## The strip's width with the current tool's settings on one row.
func natural_width() -> float:
	var w := 0.0
	var n := 0
	for c in _pages[_tool].get_children():
		if c is Control and c.visible:
			w += c.get_combined_minimum_size().x
			n += 1
	var box := get_theme_stylebox("panel")
	return w + 12.0 * maxf(n - 1, 0) + box.get_minimum_size().x + 1.0


# --- building blocks ------------------------------------------------------

## Controls that belong together on one line of the strip, with an optional
## caption before them ("Thread", "Labels").
func _group(page: Container, caption: String) -> HBoxContainer:
	var g := HBoxContainer.new()
	g.add_theme_constant_override("separation", 3)
	if caption != "":
		var l := Style.label(caption, "Caption")
		l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		g.add_child(l)
		var gap := Control.new()
		gap.custom_minimum_size.x = 3
		g.add_child(gap)
	page.add_child(g)
	return g


func _chip(page: Container, spec: Dictionary) -> ValueChip:
	var c := ValueChip.make(sheet, spec)
	c.popover_toggled.connect(_toggle_popover)
	page.add_child(c)
	_chips.append(c)
	popovers.append(c.popover)
	return c


## A switch as a chip, filled while on.
func _switch(page: Container, text: String, tip: String, on: bool, toggled: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.theme_type_variation = "Chip"
	b.toggle_mode = true
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size.y = 36
	b.button_pressed = on
	b.toggled.connect(toggled)
	page.add_child(b)
	return b


## A switch bound to a SkinSheet bool property.
func _prop_switch(page: Container, prop: String, text: String, tip: String) -> Button:
	var b := _switch(page, text, tip, sheet.get(prop), func(on: bool): sheet.set(prop, on))
	_prop_toggles.append([b, prop])
	return b


func _segment_row(parent: Container, options: Array, on_pick: Callable) -> Array[Button]:
	var buttons: Array[Button] = []
	var group := ButtonGroup.new()
	for i in options.size():
		var b := Button.new()
		b.text = options[i]
		b.theme_type_variation = "SegmentButton"
		b.toggle_mode = true
		b.button_group = group
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(40, 36)
		b.pressed.connect(func(): on_pick.call(i))
		parent.add_child(b)
		buttons.append(b)
	return buttons


## The marker's colour: a swatch per pen, no text.
func _color_row(parent: Container) -> Array[Button]:
	var pens := _segment_row(parent, ["", "", ""], func(i: int):
		pen_color_changed.emit(i)
		show_plan_settings(i, _style_shown, _snap_shown))
	for i in pens.size():
		pens[i].icon = Style.icon("mark")
		pens[i].expand_icon = true
		pens[i].icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		pens[i].add_theme_constant_override("icon_max_width", 16)
		pens[i].tooltip_text = PEN_NAMES[i] + " marker"
		pens[i].add_theme_color_override("icon_normal_color", PEN_COLORS[i].lightened(0.3))
		pens[i].add_theme_color_override("icon_hover_color", PEN_COLORS[i].lightened(0.45))
		pens[i].add_theme_color_override("icon_pressed_color", PEN_COLORS[i].lightened(0.3))
		pens[i].add_theme_color_override("icon_hover_pressed_color", PEN_COLORS[i].lightened(0.45))
	pens[0].set_pressed_no_signal(true)
	_pen_buttons.append_array(pens)
	return pens


# --- pages ----------------------------------------------------------------

func _build_grab(page: Container) -> void:
	_chip(page, {"prop": "grab_radius", "short": "Forceps", "label": "Forceps size", "min": 0.0, "max": 10.0,
		"step": 0.1, "fmt": "%.1f mm",
		"tip": "Radius of the patch of skin the pull is spread over. Applies to the next grab. 0 = a single point."})
	_switch(page, "Every grab holds",
		"Each grab becomes a skin hook when you let go, without waiting. (Otherwise: keep still for a moment while grabbing.) Tap a hook to let it go.",
		false, func(on: bool): hold_all_changed.emit(on))


func _build_suture(page: Container) -> void:
	var g := _group(page, "Thread")
	var names: Array = []
	for t in THREADS:
		names.append("%d-0" % t)
	_thread_buttons = _segment_row(g, names, func(i: int): thread_changed.emit(THREADS[i]))
	for i in THREADS.size():
		_thread_buttons[i].tooltip_text = "USP %d-0: breaks at %.1f N (knot-pull)" % [THREADS[i],
			SkinSheet.thread_strength(THREADS[i])]
	var l := _group(page, "Labels")
	_label_buttons = _segment_row(l, ["Smart", "All", "None"], func(i: int): label_mode_changed.emit(i))
	for b in _label_buttons:
		b.tooltip_text = "Labels on the skin. Smart: the selected suture, any near breaking point, and the one under the pointer. [T]"
	_label_buttons[0].set_pressed_no_signal(true)


func _build_undermine(page: Container) -> void:
	_chip(page, {"prop": "undermine_radius", "short": "Brush", "label": "Brush size", "min": 1.0, "max": 30.0,
		"step": 0.5, "fmt": "%.1f mm", "tip": "Radius of the undermining brush."})


func _build_lesion(page: Container) -> void:
	var g := _group(page, "")
	var kinds := _segment_row(g, LESION_TYPES.map(func(t): return t[0]), func(i: int): sheet.lesion_kind = i)
	for i in kinds.size():
		kinds[i].tooltip_text = LESION_TYPES[i][1]
	kinds[clampi(sheet.lesion_kind, 0, kinds.size() - 1)].set_pressed_no_signal(true)
	_chip(page, {"prop": "lesion_diameter", "short": "Diameter", "label": "Lesion diameter", "min": 0.5,
		"max": 40.0, "step": 0.5, "fmt": "%.1f mm", "tip": "Size of the next lesion you mark."})


func _build_excise(page: Container) -> void:
	_chip(page, {"prop": "ellipse_ratio", "short": "Length : width", "label": "Length : width", "min": 1.0,
		"max": 6.0, "step": 0.1, "fmt": "%.1f : 1",
		"tip": "Shape of the fusiform excision. 3 : 1 is classic; shorter ellipses leave dog-ears. (Tip angle: Tissue → Instruments and technique.)"})


func _build_flap(page: Container) -> void:
	# The picker: every flap, grouped by how the skin moves; its card beside it.
	var g := _group(page, "")
	_flap_picker = OptionButton.new()
	_flap_picker.focus_mode = Control.FOCUS_NONE
	_flap_picker.custom_minimum_size = Vector2(250, 36)
	_flap_picker.fit_to_longest_item = false
	_flap_picker.clip_text = true
	for fam in FlapCatalog.FAMILIES.size():
		_flap_picker.add_separator(FlapCatalog.FAMILIES[fam].to_upper())
		for f in FlapCatalog.FLAPS:
			if f.family == fam:
				_flap_picker.add_item(f.name, f.type)
	_flap_picker.item_selected.connect(func(index: int): _pick_flap(_flap_picker.get_item_id(index)))
	g.add_child(_flap_picker)
	_flap_info_button = Style.icon_button("info", "", "About this flap: how it moves, where it is used, how to draw it")
	_flap_info_button.custom_minimum_size = Vector2(36, 36)
	_flap_info_button.toggle_mode = true
	_flap_info_button.toggled.connect(show_flap_info)
	g.add_child(_flap_info_button)

	_flap_parts["flap_margin"] = _chip(page, {"prop": "flap_margin", "short": "Margin", "label": "Excision margin",
		"min": 0.0, "max": 10.0, "step": 0.5, "fmt": "%.1f mm",
		"tip": "Normal skin removed all round the lesion: the defect is the lesion plus this margin."})
	_flap_parts["flap_length_ratio"] = _chip(page, {"prop": "flap_length_ratio", "short": "Length : width",
		"label": "Length : width", "min": 0.5, "max": 6.0, "step": 0.1, "fmt": "%.1f : 1",
		"tip": "Advancement: a longer flap advances with less tension, but a long narrow flap risks the blood supply of its tip. V-Y: length of the V over the defect's width."})
	_flap_parts["flap_arc_deg"] = _chip(page, {"prop": "flap_arc_deg", "short": "Arc", "label": "Arc",
		"min": 30.0, "max": 240.0, "step": 1.0, "fmt": "%.0f°",
		"tip": "Angle the arc sweeps around its centre. Longer arcs spread the tension."})
	_flap_parts["flap_rhombus_deg"] = _chip(page, {"prop": "flap_rhombus_deg", "short": "Rhombus",
		"label": "Rhombus angle", "min": 50.0, "max": 90.0, "step": 1.0, "fmt": "%.0f°",
		"tip": "The defect's acute angle. 60° is Limberg's rhombus; the Dufourmentel design works for any."})
	_flap_parts["flap_z_angle_deg"] = _chip(page, {"prop": "flap_z_angle_deg", "short": "Limbs",
		"label": "Limb angle", "min": 30.0, "max": 90.0, "step": 5.0, "fmt": "%.0f°",
		"tip": "Angle between the lateral limbs and the central one. 60° is classic (about 75% longer)."})
	_flap_parts["flap_burow"] = _prop_switch(page, "flap_burow", "Burow's",
		"Burow's triangles: excise a small triangle beside the end of each incision, so the longer outer lip has no dog-ear.")
	_flap_parts["flap_mirror"] = _prop_switch(page, "flap_mirror", "Mirror",
		"Build the flap on the other side of the drag direction.")
	_switch(page, "Plan with marker",
		"On: the design is drawn on the skin instead of cut. Then cut along it yourself (Cut tool) and remove the defect (Excise tool, tap inside).",
		false, func(on: bool): flap_plan_only = on)
	_tie_button = Button.new()
	_tie_button.text = "Tie key sutures"
	_tie_button.icon = Style.icon("suture")
	_tie_button.expand_icon = true
	_tie_button.add_theme_constant_override("icon_max_width", 18)
	_tie_button.theme_type_variation = "PrimaryButton"
	_tie_button.focus_mode = Control.FOCUS_NONE
	_tie_button.custom_minimum_size.y = 36
	_tie_button.tooltip_text = "Lays the last flap's key sutures as loose first throws (thread from the Suture tool): tighten and tie each one with the Suture tool to pull the flap into place."
	_tie_button.pressed.connect(func(): tie_key_sutures_requested.emit())
	_tie_button.visible = false
	page.add_child(_tie_button)
	show_flap_type(sheet.flap_type)


## The picker chose a flap: set it, and start its length : width where that
## flap is usually drawn (the slider means different things per flap).
func _pick_flap(type: int) -> void:
	sheet.flap_type = type
	var f: Dictionary = FlapCatalog.by_type(type)
	if f.has("ratio"):
		sheet.flap_length_ratio = f.ratio
	refresh()


func show_flap_type(type: int) -> void:
	var f: Dictionary = FlapCatalog.by_type(type)
	for i in _flap_picker.item_count:
		if not _flap_picker.is_item_separator(i) and _flap_picker.get_item_id(i) == type:
			_flap_picker.select(i)
	_flap_picker.tooltip_text = f.short
	flap_info.show_flap(type)
	for prop in ["flap_length_ratio", "flap_arc_deg", "flap_rhombus_deg", "flap_z_angle_deg", "flap_burow",
			"flap_mirror"]:
		_flap_parts[prop].visible = prop in f.shape
	_flap_parts["flap_margin"].visible = type != 10  # the Z-plasty removes no skin


func show_flap_info(on: bool) -> void:
	flap_info.visible = on
	_flap_info_button.set_pressed_no_signal(on)
	if on:
		flap_info.move_to_front()


## How many flaps are raised: "Tie key sutures" shows once there is one.
func show_flap_count(n: int) -> void:
	_tie_button.visible = n > 0


## Colour, line style and snap: the same settings on every drawing tool's
## page (each page has its own buttons; show_plan_settings keeps them in step).
func _build_draw(page: Container) -> void:
	_color_row(_group(page, ""))
	var styles := _segment_row(_group(page, ""), LINE_STYLES, func(i: int):
		line_style_changed.emit(i)
		show_plan_settings(_color_shown, i, _snap_shown))
	styles[0].set_pressed_no_signal(true)
	_style_buttons.append_array(styles)
	var sw := _switch(page, "Snap 15°",
		"Lines, rulers and angles click to 15° steps when close to one (30°, 45°, 60°, 90°...).", true,
		func(on: bool):
			snap_changed.emit(on)
			show_plan_settings(_color_shown, _style_shown, on))
	_snap_switches.append(sw)


## The Pen tool: line weight from a pen's pressure.
func _build_pressure(page: Container) -> void:
	_pressure_switch = _switch(page, "Pressure",
		"Pressure sets the weight: with a pen that reports pressure, pressing harder draws a bolder line. A mouse or a finger draws the usual weight.",
		true, func(on: bool): pressure_width_changed.emit(on))


func show_pressure_width(on: bool) -> void:
	_pressure_switch.set_pressed_no_signal(on)


func _build_margin(page: Container) -> void:
	var g := _group(page, "")
	_margin_buttons = _segment_row(g, MARGINS.map(func(m): return "%d" % m), func(i: int): margin_changed.emit(MARGINS[i]))
	for b in _margin_buttons:
		b.tooltip_text = "mm of normal skin round the lesion. Drag outward from a lesion for any other margin (0.5 mm steps)."
	var mm := Style.label("mm", "Caption")
	mm.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	g.add_child(mm)
	_margin_buttons[1].set_pressed_no_signal(true)  # 4 mm
	_color_row(_group(page, ""))
	var styles := _segment_row(_group(page, ""), LINE_STYLES, func(i: int): margin_style_changed.emit(i))
	styles[2].set_pressed_no_signal(true)  # margins: dotted unless chosen otherwise


## The Margin tool's current margin (a scenario sets it): its quick button
## pressed, or none if it isn't one of them.
func show_margin(mm: float) -> void:
	for i in _margin_buttons.size():
		_margin_buttons[i].button_group.allow_unpress = true
		_margin_buttons[i].set_pressed_no_signal(is_equal_approx(MARGINS[i], mm))


## Keep every drawing tool's page showing the same colour, style and snap.
func show_plan_settings(color: int, style: int, snap: bool) -> void:
	_color_shown = color
	_style_shown = style
	_snap_shown = snap
	for i in _pen_buttons.size():
		_pen_buttons[i].set_pressed_no_signal(i % PEN_NAMES.size() == color)
	for i in _style_buttons.size():
		_style_buttons[i].set_pressed_no_signal(i % LINE_STYLES.size() == style)
	for sw in _snap_switches:
		sw.set_pressed_no_signal(snap)


# --- chips' sliders ---------------------------------------------------------

func _toggle_popover(chip: ValueChip) -> void:
	var open := chip != _open_chip
	close_popovers()
	if open:
		_open_chip = chip
		chip.set_open(true)


## The chip whose slider is open, or null.
func open_chip() -> ValueChip:
	return _open_chip


func close_popovers() -> void:
	if _open_chip != null:
		_open_chip.set_open(false)
	_open_chip = null


# --- updates from main.gd -------------------------------------------------

func show_tool(tool: int) -> void:
	_tool = tool
	for i in _pages.size():
		_pages[i].visible = i == tool
	close_popovers()
	if tool != FLAP:
		show_flap_info(false)
	reset_size()


## Pull every setting from the sheet (after a preset or keyboard change).
func refresh() -> void:
	for c in _chips:
		c.refresh()
	for t in _prop_toggles:
		t[0].set_pressed_no_signal(sheet.get(t[1]))
	if _flap_picker != null:
		show_flap_type(sheet.flap_type)


func show_thread(usp_size: int) -> void:
	var i := THREADS.find(usp_size)
	for k in _thread_buttons.size():
		_thread_buttons[k].set_pressed_no_signal(k == i)


func show_label_mode(mode: int) -> void:
	for k in _label_buttons.size():
		_label_buttons[k].set_pressed_no_signal(k == mode)
