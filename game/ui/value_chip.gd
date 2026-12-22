class_name ValueChip
extends Button
## One number in a tool's flyout strip, as a compact chip: "Brush 6.0 mm".
## Tap it and the setting's slider drops out beneath it (a ParamRow, so the
## slider, the value and the (i) explanation are the same as in the Tissue
## drawer); drag sideways on the chip itself to scrub the value without
## opening anything.
##
## Built from a ParamRow spec plus "short", the chip's own name. The slider
## lives on a separate card (`popover`) that the shell places over the skin,
## so the strip keeps its size while it is open.

## The chip was tapped: open or close its popover (context_panel.gd decides).
signal popover_toggled(chip: ValueChip)

## Pixels of drag before a press becomes a scrub (and never opens the popover).
const SCRUB_DEADZONE := 8.0
## Pixels of drag across the setting's whole range.
const SCRUB_SPAN := 260.0

var sheet: SkinSheet
var spec: Dictionary
var popover: PanelContainer
var row: ParamRow
var _pressing := false
var _scrubbing := false
var _press_x := 0.0
var _press_t := 0.0


static func make(p_sheet: SkinSheet, p_spec: Dictionary) -> ValueChip:
	var c := ValueChip.new()
	c.sheet = p_sheet
	c.spec = p_spec
	c._build()
	return c


func _build() -> void:
	theme_type_variation = "Chip"
	toggle_mode = true  # pressed while its popover is open
	focus_mode = Control.FOCUS_NONE
	custom_minimum_size.y = 36
	tooltip_text = spec.get("tip", "")
	mouse_default_cursor_shape = Control.CURSOR_HSIZE
	pressed.connect(func(): popover_toggled.emit(self))
	gui_input.connect(_on_input)
	popover = PanelContainer.new()
	popover.theme_type_variation = "Card"
	popover.mouse_filter = Control.MOUSE_FILTER_STOP
	popover.visible = false
	popover.custom_minimum_size.x = 260
	row = ParamRow.make(sheet, spec)
	row.changed.connect(_show)
	popover.add_child(row)
	_show()


## Pull the value from the sheet (after a preset, a scenario, a keyboard change).
func refresh() -> void:
	row.refresh()
	_show()


func set_open(open: bool) -> void:
	popover.visible = open
	set_pressed_no_signal(open)
	if open:
		row.refresh()


func _show() -> void:
	var v: float = sheet.get(spec.prop)
	var fmt: String = spec.get("fmt", "%.2f")
	text = "%s  %s" % [spec.short, fmt % (int(v) if fmt.contains("%d") else v)]


## The value as a fraction of the slider's travel (logarithmic for "exp").
func _to_t(v: float) -> float:
	if spec.get("exp", false) and spec.min > 0.0:
		return log(v / spec.min) / log(spec.max / spec.min)
	return (v - spec.min) / (spec.max - spec.min)


func _from_t(t: float) -> float:
	t = clampf(t, 0.0, 1.0)
	var v: float
	if spec.get("exp", false) and spec.min > 0.0:
		v = spec.min * pow(spec.max / spec.min, t)
	else:
		v = lerpf(spec.min, spec.max, t)
	var step: float = spec.get("step", 0.0)
	if step > 0.0:
		v = spec.min + snappedf(v - spec.min, step)  # as a Range snaps
	return clampf(v, spec.min, spec.max)


## A press that moves sideways scrubs the value; the press is then cancelled,
## so letting go does not open the popover.
func _on_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_pressing = true
			_scrubbing = false
			_press_x = event.global_position.x
			_press_t = _to_t(sheet.get(spec.prop))
		else:
			_pressing = false
			_scrubbing = false
	elif event is InputEventMouseMotion and _pressing:
		var dx: float = event.global_position.x - _press_x
		if not _scrubbing and absf(dx) > SCRUB_DEADZONE:
			_scrubbing = true
			# Disabling resets the button's press: the release won't toggle it.
			var was_pressed := button_pressed
			disabled = true
			disabled = false
			set_pressed_no_signal(was_pressed)
		if _scrubbing:
			sheet.set(spec.prop, _from_t(_press_t + dx / SCRUB_SPAN))
			row.refresh()
			_show()
