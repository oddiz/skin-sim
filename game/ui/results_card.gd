class_name ResultsCard
extends PanelContainer
## What the skin reports now: the selected suture (where its knot is, its
## load, tension and loop stress), the lips pressed together, each lesion's
## excision margin and each flap's design. Shown only while there is
## something to report, whatever the tool; the shell places it at the edge
## of the skin.
##
## Compact (on a phone): the suture's title and load bar, the lesion and flap
## lines; its chevron unfolds the rest.

signal remove_suture_requested

var sheet: SkinSheet
var _box: VBoxContainer
var _suture: VBoxContainer
var _suture_title: Label
var _expand: Button
var _suture_steps: Label
var _suture_detail: Label
var _load_bar: ProgressBar
var _cut: Button
var _contact_label: Label
var _lesion_label: Label
var _flap_label: Label
var compact := false
var _expanded := false
var _contact_off := false   # lip contact turned off: noted only beside a selected suture


func setup(p_sheet: SkinSheet) -> void:
	sheet = p_sheet
	mouse_filter = Control.MOUSE_FILTER_STOP
	add_theme_stylebox_override("panel", Style.box(Color(Style.SURFACE, 0.96), Style.RADIUS_CARD, Style.BORDER, 12, 10))
	_box = VBoxContainer.new()
	_box.add_theme_constant_override("separation", 6)
	add_child(_box)

	# The selected suture.
	_suture = VBoxContainer.new()
	_suture.add_theme_constant_override("separation", 5)
	_box.add_child(_suture)
	var head := HBoxContainer.new()
	_suture.add_child(head)
	_suture_title = Style.label("", "")
	_suture_title.add_theme_font_override("font", Style.FONT_SEMIBOLD)
	_suture_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_suture_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	head.add_child(_suture_title)
	_expand = Style.icon_button("chevron_down", "", "Show more / less")
	_expand.custom_minimum_size = Vector2(32, 28)
	_expand.add_theme_constant_override("icon_max_width", 16)
	_expand.pressed.connect(func():
		_expanded = not _expanded
		_apply_compact())
	head.add_child(_expand)
	_cut = Style.icon_button("scissors", "", "Cut the suture out [Del]; undo ties it again")
	_cut.custom_minimum_size = Vector2(36, 32)
	_cut.add_theme_constant_override("icon_max_width", 18)
	_cut.pressed.connect(func(): remove_suture_requested.emit())
	head.add_child(_cut)
	_suture_steps = Style.label("", "Caption", true)
	_suture.add_child(_suture_steps)
	_load_bar = ProgressBar.new()
	_load_bar.min_value = 0.0
	_load_bar.max_value = 1.0
	_load_bar.show_percentage = false
	_load_bar.custom_minimum_size.y = 8
	_load_bar.add_theme_stylebox_override("background", Style.box(Color("#323a47"), 4, Color(0, 0, 0, 0), 0, 0))
	_suture.add_child(_load_bar)
	_suture_detail = Style.label("", "Caption", true)
	_suture.add_child(_suture_detail)

	_contact_label = Style.label("", "Caption", true)
	_box.add_child(_contact_label)
	_lesion_label = Style.label("", "Caption", true)
	_box.add_child(_lesion_label)
	_flap_label = Style.label("", "Caption", true)
	_box.add_child(_flap_label)
	show_selected_suture({})
	show_contact({"pairs": 0})
	show_lesions([])
	show_flaps([])


## Phone: fold the details away (the chevron unfolds them).
func set_compact(on: bool) -> void:
	compact = on
	_expanded = false
	_apply_compact()


func _apply_compact() -> void:
	var details := not compact or _expanded
	_expand.visible = compact
	_expand.icon = Style.icon("chevron_up" if _expanded else "chevron_down")
	_suture_steps.visible = details and _suture_steps.text != ""
	_suture_detail.visible = details and _suture_detail.text != ""
	_contact_label.visible = details and _contact_label.text != "" and (_suture.visible or not _contact_off)
	_update_visible()


## The card shows while any part of it has something to say.
func _update_visible() -> void:
	var any := _suture.visible or (_contact_label.text != "" and not _contact_off)
	for l in [_lesion_label, _flap_label]:
		any = any or l.text != ""
	visible = any
	reset_size()


func show_selected_suture(info: Dictionary) -> void:
	_suture.visible = not info.is_empty()
	if info.is_empty():
		_apply_compact()
		return
	# Where the stitch is in its life: placed, tightened, tied.
	var tight: bool = info.locked or info.force > 0.0
	var steps := ["Place ✓", "Tighten" + (" ✓" if tight else ""), "Knot tied" + (" ✓" if info.locked else "")]
	_suture_steps.text = "  ·  ".join(steps)
	var load: float = info.load if info.strength_n > 0.0 else 0.0
	_load_bar.value = clampf(load, 0.0, 1.0)
	var c := Style.OK if load < 0.5 else (Style.WARN if load < 0.9 else Style.DANGER)
	_load_bar.add_theme_stylebox_override("fill", Style.box(c, 4, Color(0, 0, 0, 0), 0, 0))
	if info.slack:
		_suture_title.text = "Suture #%d · %d-0 · loose" % [info.id, info.thread]
	else:
		_suture_title.text = "Suture #%d · %d-0 · %.0f%% of breaking" % [info.id, info.thread, load * 100.0]
	var gap := ""
	if info.lip_gap_mm >= 0.0:
		gap = " Edges together." if info.lip_gap_mm < 0.2 else " Edges %.1f mm apart." % info.lip_gap_mm
	_suture_detail.text = "Thread tension %.2f N (closing force %.2f N).%s Loop stress %+.0f kPa%s." % [
		info.tension_n, info.force, gap, info.loop_stress_kpa,
		" (squeezed)" if info.loop_stress_kpa < -20.0 else ""]
	_apply_compact()


func show_contact(info: Dictionary) -> void:
	_contact_off = not sheet.lip_contact
	if _contact_off:
		_contact_label.text = "Lip contact is off (Tissue → Advanced): wound lips can overlap."
	elif info.pairs == 0:
		_contact_label.text = ""
	else:
		_contact_label.text = "Lips pressed together (blue): up to %.0f kPa, %.2f N in total." % [
			info.max_pressure_kpa, info.force_n]
	_apply_compact()


## Lesions are reported once one has been excised (or cut into): a lesion
## merely marked has nothing to report yet.
func show_lesions(info: Array) -> void:
	var lines: Array[String] = []
	var any_excised := false
	var i := 0
	for l in info:
		i += 1
		if not l.excised:
			lines.append("Lesion %d: in place." % i)
		elif l.complete:
			any_excised = true
			lines.append("Lesion %d: excised, margin %.1f mm." % [i, l.margin_mm])
		else:
			any_excised = true
			lines.append("Lesion %d: INCOMPLETE excision." % i)
	_lesion_label.text = "\n".join(lines) if any_excised else ""
	_lesion_label.visible = _lesion_label.text != ""
	_update_visible()


func show_flaps(info: Array) -> void:
	var lines: Array[String] = []
	var i := 0
	for f in info:
		i += 1
		var c: Dictionary = FlapCatalog.by_type(f.type)
		var kind: String = c.name.get_slice(" (", 0)
		var shape := ""
		match int(f.type):
			0, 3:
				shape = ", %.1f : 1" % f.ratio
			1, 7:
				shape = ", arc %.1f × width" % f.ratio
			10:
				shape = ", +%.0f%% length" % (f.lengthening * 100.0)
		var size := "" if f.type == 10 else ", %.0f mm defect" % f.diameter_mm
		# Base stress: a rough sign of how hard the closure pulls on the
		# pedicle; not a model of its blood supply. Island flaps have no base.
		var base := "" if f.type in [5, 6] else " Base stress %+.0f kPa." % f.base_stress_kpa
		lines.append("Flap %d: %s%s%s.%s" % [i, kind, size, shape, base])
	_flap_label.text = "\n".join(lines)
	_flap_label.visible = not lines.is_empty()
	_update_visible()
