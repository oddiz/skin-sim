class_name Main
extends Node3D
## Main scene logic: pen, touch and mouse input -> grabs, incisions and
## sutures, camera framing, HUD.
##
## Every contact on the skin (a finger, a pen, the mouse) is a "contact" with
## an id: a touch's index, or MOUSE_ID for the mouse and a pen reported as one
## (pointer_input.gd: what each platform tells about the device). Godot's
## emulated copies (a touch copied as the mouse for the buttons, and the
## reverse) are ignored here, so one physical action makes one operation.
##
## Pen and touch: the pen (or the mouse) always uses the selected tool. What
## fingers do is chosen in the hand dock (ui/hand_dock.gd, FingerMode):
##   TOOL      a finger uses the tool too (phones, finger-only use);
##   NAVIGATE  one finger pans the view, two pan and pinch-zoom;
##   HOLD      one finger holds the skin while it is down (countertraction);
##             two fingers pan and pinch (the hold is let go first). Pin in
##             the dock turns holds into skin hooks.
## While the pen works (cutting, placing a stitch, ...) the view holds still:
## fingers that land then do nothing, and navigating fingers stop until they
## lift. A hold already on the skin when the pen comes down carries on.
## A contact the platform cancels, or any contact when the window loses
## focus or changes size (the screen turns), is interrupted: holds and
## thread pulls are let go; an incision keeps what was cut, as one undo step;
## nothing new is made from it.
##
## Two modes, switched at the head of the tool bar (or P): Operate and Plan.
## Each tool belongs to one (ContextPanel.TOOLS "plan"); picking a tool picks
## its mode. In Plan, one finger on the skin only draws: nothing pulls it.
##
## Operate tools:
##   GRAB    touches grab and pull the skin (forceps).
##   CUT     a touch draws an incision (scalpel); the skin opens behind the
##           blade as it moves (cut in short pieces, one undo step).
##   SUTURE  press where the needle goes in, drag, release where it comes out:
##           the thread is laid with the first throw of a surgeon's knot,
##           loose. Drag the thread's end (its ring, where you let go) away from
##           the wound to pull it tight: the wound closes as the thread slides
##           through the knot; move back and it eases off. Let go and the knot is tied
##           off at that tension (square). Take hold of a tied knot again to
##           pull it tighter (it eases back only to what it held). Tap a
##           suture to select it; Del cuts it out (Z ties it again). T cycles
##           the suture labels. A thread pulled beyond its knot-pull
##           strength snaps.
##   UNDERMINE paint the areas where the skin is freed from the underlying
##           tissue (brush size in its strip); they are shaded darker.
##   EXCISE  drag from one tip of a fusiform (elliptical) excision to the
##           other: it is cut and removed on release (shape in its strip).
##           Or tap inside any outline already cut free (e.g. a rhomboid
##           drawn with the scalpel) to remove it.
##   FLAP    drag from a lesion outward: designs the excision around it and
##           a local flap (one of eleven designs, ui/flap_catalog.gd) in the
##           drag's direction, previewed while dragging; on release it is
##           cut, the defect removed and the area undermined ("Plan with the
##           marker": drawn with the pen instead). "Tie key sutures" then
##           lays the key sutures loose, to tighten and lock by hand.
## On desktop, Shift + drag cuts whatever the Operate tool.
##
## Plan tools (markings: kept in rest (tissue) coordinates, so they stretch
## and move with the skin; colour, solid / dashed / dotted and snap in the strip):
##   LESION  tap to mark a lesion (diameter in its strip).
##   MARK    the pen: draw freehand.
##   LINE    drag a straight line; RECT corner to corner; CIRCLE centre out.
##   RULER   drag to measure: labelled with the length as drawn and now.
##   ANGLE   drag the first arm from the corner, then drag the second arm:
##           labelled with the angle as drawn and now.
##   ERASE   tap or rub across markings to erase them (undoable).
##   MARGIN  tap a lesion: a circle at the strip's margin round it; or drag
##           outward from it for any margin.
##
## Navigation: two fingers pan and pinch-zoom the view. With fingers on the
## tool (TOOL), a second finger that lands soon after the first (or before
## the first has moved) turns both into navigation and cancels what the
## first had started; once a finger is busy with a tool, more fingers are
## ignored. Mouse: the wheel zooms about the pointer, right or middle drag
## pans (a pen's barrel button arrives as the right button), Home (or the
## Fit button) fits the skin in the window.
##
## Pen extras where the platform reports them: hovering previews the tool at
## the tip; the eraser end rubs out markings whatever the tool; a pressure
## that varies along a Pen stroke sets its line weight (Pen strip switch).
##
## The user interface around the skin (tool rail, panels, hints) is built by
## ui/app_shell.gd; this script handles the skin: input, tools and undo.
## Command-line options (demos, checks, screenshots, benchmarks): demos.gd.

## Append only: `--tool` selects a tool by its number.
enum Tool { GRAB, CUT, SUTURE, UNDERMINE, LESION, EXCISE, FLAP, MARK, LINE, RECT, CIRCLE, RULER, ANGLE, ERASE, MARGIN }
## The Plan tools that draw a shape by dragging.
const SHAPE_TOOLS := [Tool.LINE, Tool.RECT, Tool.CIRCLE, Tool.RULER, Tool.ANGLE]

@onready var sheet: SkinSheet = $SkinSheet
@onready var camera: Camera3D = $Camera3D
@onready var ui: AppShell = $HUD/AppShell
@onready var overlay: GrabOverlay = $HUD/GrabOverlay
@onready var sun: DirectionalLight3D = $Sun
@onready var world_env: WorldEnvironment = $WorldEnvironment
## The visual style (game/looks/look.gd).
var look: Look
## The surgical drape around the skin (shown by looks that have one).
var drape: MeshInstance3D
## Bleeding: how much blood has come out so far (0..1), across all cuts.
var _blood := 0.0
## Game-style effects (game/fx/feedback.gd), drawn over the 3D view.
var fx: Feedback
var _measuring := false
var _panels_version := -1
var _numbers_version := -1  # the same for contact and flap read-outs
var _numbers_ms := 0  # when those were last shown
var _lesions: Array = []
## The current tool's settings (part of ui; kept as a short name).
var panel: ContextPanel
## The teaching case being worked on (game/scenario.gd), or null.
var scenario: Scenario

## A new point is added to the scalpel path once the finger has moved this
## many pixels: enough to follow curves, few enough to keep the path short.
const CUT_SAMPLE_PX := 4.0
## Live incision: a piece is cut once the blade has gone this far past the
## tip (mm, at least; see _cut_step_mm).
const CUT_LIVE_MM := 1.0
## A suture gesture shorter than this is a tap: it selects a suture instead.
const TAP_PX := 10.0
## A tap within this many pixels of a suture's thread selects it.
const PICK_PX := 14.0
## Stitching by hand. A press this close to the selected stitch's thread end
## (or its knot) takes hold of the thread.
const HANDLE_PX := 34.0
## The tension gauge's full scale, relative to the thread's strength (an
## unbreakable thread: UNBREAKABLE_PULL_N).
const PULL_OVER_STRENGTH := 1.25
const UNBREAKABLE_PULL_N := 5.0
## The thread's end is lifted this high off the skin while held (mm).
const LIFT_MM := 5.0
## A second finger within this time (s) of the first, or before the first
## has moved this far (px), makes a two-finger navigation gesture.
const NAV_WINDOW_S := 0.25
const NAV_STILL_PX := 10.0
## Zoom limits, relative to the size that fits the skin in the window.
const ZOOM_IN_MAX := 10.0
const ZOOM_OUT_MAX := 2.0

var tool: Tool = Tool.GRAB
var _cut_touch := -1                      # touch index drawing the incision, -1 = none
# The part of the stroke not cut yet, on the sheet's plane (world): stored
# there, not in screen pixels, so it stays put if the view moves meanwhile.
var _cut_path := PackedVector3Array()
# Live incision: the skin opens behind the blade while the finger moves.
# The stroke is cut in short pieces, each one a re-mesh, at most one per
# frame (from _process); each piece starts at the tip of the previous one,
# followed where the skin has since moved (tracked in rest coordinates,
# NAN = no tip). _commit_cut merges the pieces into one undo step
# (sheet.merge_last_cuts).
var _cut_tip_rest := Vector2(NAN, NAN)
var _cut_pieces := 0                      # pieces cut in this stroke (one undo step)
var _suture_touch := -1                   # touch index placing a suture, -1 = none
var _suture_start := Vector2.ZERO
var _selected_suture := -1                # id, -1 = none
var _pull_touch := -1                     # touch index holding a stitch's thread, -1 = none
## The thread being held: id, knot (where it was at the press, world),
## start_mm (finger to knot at the press), tightness and locked (before: for
## undo), n (the thread's tension, N), ticks (haptic steps given).
var _pull := {}
var _edges_met := {}                      # suture id -> tension (N) when its wound edges met
var _undermine_touch := -1                # touch index painting, -1 = none
var _undermine_new := true                # next stamp starts a new stroke (undo step)
var _last_paint_pos := Vector2.ZERO
var _excise_touch := -1                   # touch index designing an excision, -1 = none
var _excise_start := Vector2.ZERO
var _flap_touch := -1                     # touch index designing a flap, -1 = none
var _flap_start := Vector2.ZERO
var _history: Array[Dictionary] = []      # undo stack: {"kind": "cut"}, {"kind": "suture", "id": n}, ...
## Last action's result: setting it shows a short message (a "toast").
var _status := "":
	set(v):
		_status = v
		if ui != null and ui.context != null:
			ui.toast(v, "danger" if v.contains("snapped") else ("warn" if v.begins_with("No") \
				or v.begins_with("Nothing") else "info"))
## Markings: {"kind": "pen" | "line" | "rect" | "circle" | "ruler" | "angle",
## "rest": PackedVector2Array (the line to draw, tissue coordinates; a ruler
## is its 2 ends, an angle [arm end, corner, arm end]), "color": int
## (ContextPanel.PEN_COLORS), "style": 0 solid, 1 dashed, 2 dotted}.
var marks: Array[Dictionary] = []
var _line_style := 0
var _snap := true                         # lines, rulers, angles click to 15 degree steps
var _shape_touch := -1                    # touch index drawing a shape, -1 = none
var _shape_start := Vector2.ZERO          # its start, rest coordinates
var _shape_end := Vector2.ZERO            # its end so far (last point over skin)
var _angle_pending := {}                  # {"v": corner, "a": first arm's end}: waiting for the second arm
var _erase_touch := -1                    # touch index rubbing out markings
var _margin_touch := -1                   # touch index drawing a lesion's margin
var _margin_lesion := {}                  # that lesion (get_lesion_info entry)
var _margin_start := Vector2.ZERO         # screen, to tell a tap from a drag
var _margin_mm := 4.0                     # strip choice (a tap uses it)
var _margin_style := 2                    # dotted
var _last_tool := {true: Tool.MARK, false: Tool.GRAB}  # per mode (true = Plan), to return to
var _mark_touch := -1                     # touch index drawing with the pen, -1 = none
var _mark_rest := PackedVector2Array()    # the stroke so far, rest coordinates
var _mark_screen := PackedVector2Array()  # and on screen, while drawing
var _mark_pressures := PackedFloat32Array()  # the pen's pressure at those points
var _mark_start := Vector2.ZERO
var _pen_color := 0
var _suture_buttons: HBoxContainer        # floating Cut button next to the selected suture
var _lesion_touch := -1                   # touch index about to mark a lesion (on release)

## What fingers do on the skin (hand dock). Stored by number in
## user://input.cfg: append only.
enum FingerMode { TOOL, NAVIGATE, HOLD }
var finger_mode: FingerMode = FingerMode.TOOL
## The contact id of the mouse, and of a pen the platform reports as the
## mouse (touch indices are never negative; -1 means "none" everywhere).
const MOUSE_ID := -2
## Hold Skin: a finger holds the skin once it has been down this long
## without a second finger joining it (which would make a pan / pinch
## instead), so a two-finger gesture never tugs the skin first.
const HOLD_ARM_S := 0.12
## Hover preview: shown while the pen (or mouse) hovers, faded out after it
## has been still this long (a pen leaving the screen sends no event).
const HOVER_HOLD_S := 1.5
const HOVER_FADE_S := 0.5
const INPUT_PREFS := "user://input.cfg"

## What the platform says about each contact's device (pointer_input.gd).
var pointers := PointerInput.new()
## Diagnostic (--input-log): every input event Godot delivers, what the skin
## made of each contact, and (Windows) the native messages behind them.
var _input_log := false
var _log_motion_at := {}                  # event class -> usec of its last logged motion
## Contacts on the skin: id -> position (screen), and id -> PointerInput.Kind.
var _touches := {}
var _kinds := {}
## The contact using the tool (pen, mouse, or a finger in TOOL), -1 = none.
## One at a time: the tools keep one gesture's state.
var _tool_id := -1
var _first_time := 0.0                    # s: when the tool contact came down
var _first_start := Vector2.ZERO
var _first_moved := false
var _ignored := {}                        # contact ids that do nothing until they lift
var _idle := {}                           # support fingers holding nothing (off the skin)
## Contacts moving the view: one (Navigate: pan) or two (pan and pinch).
var _nav_ids: Array = []
var _nav_follow := false                  # one finger left of two keeps panning (Navigate)
var _leftover := {}                       # the finger left from a two-finger gesture
var _navigating: bool:
	get:
		return not _nav_ids.is_empty()
var _nav_centre := Vector2.ZERO           # their midpoint, last event
var _nav_span := 0.0                      # distance between them, last event
var _holds := {}                          # finger id -> grab id: Hold Skin, let go on lift
var _hold_pending := {}                   # finger id -> {"pos", "t"}: about to hold
## Moves applied once per frame (latest position): previews and the thread
## pull, which need no more. Strokes (cut, pen, undermine, erase) take every
## sample, so curves and corners are kept as drawn.
var _pending := {}                        # contact id -> latest position
var _pressure := {}                       # contact id -> latest pressure (0..1)
var _pen_inverted := false                # the pen's eraser end is towards the screen
var _hover_pos := Vector2(-1, -1)         # where the pen or mouse hovers (x < 0: not)
var _hover_t := 0.0                       # s, its last move
var _hover_key: Array = []                # (when the hover's on-skin test was done)
var _hover_on_skin := false
var _pen_seen := false                    # a pen the platform named has touched the skin
var _finger_mode_chosen := false          # the user picked a finger mode (prefs)
var _dock_wanted := false
## Pen strip: a pressure that varies along a stroke sets its weight.
var pressure_width := true
var _spark_at := Vector2(-1, -1)          # where the last cutting spark flew
## When the system last took away a finger that held the skin (s), and
## whether why was said: on Windows, palm rejection lifts fingers as the pen
## comes near, which would otherwise look like the hold failing.
var _hold_lost_at := -10.0
var _hold_lost_explained := false
var _pan_button := false                  # right / middle mouse drag
var _fit_size := 100.0                    # camera.size that fits the skin

# Grabs and skin hooks. Every forceps grab gets its own id (not the touch
# index), so a grab can outlive the finger that made it: a skin hook, like
# an assistant's hook holding the skin where you left it. Keep the finger
# still for HOOK_HOLD_S to set a hook; in the Grab tool, drag a hook to move
# it, tap it to let go.
const HOOK_HOLD_S := 0.6
const HOOK_STILL_PX := 8.0                # finger "still" if it stays within this
const HOOK_PICK_PX := 26.0                # how close a press must be to pick up a hook
const HOOK_TAP_PX := 18.0                 # other tools: a tap this close lets a hook go
var _grab_of := {}                        # touch index -> grab id
var _grab_still := {}                     # grab id -> {"pos", "t"}: finger down, not hooked yet
var _hooks := {}                          # grab id -> true: held without a finger
var _hook_tap := {}                       # touch index -> {"hook", "start"}: pressed on a hook, other tool
var _picked := {}                         # touch index -> {"start", "target"}: moving a hook
var _next_grab_id := 1000
## Grab strip: every grab stays as a hook when released.
var hold_all := false


func _ready() -> void:
	_apply_ui_scale()
	get_window().size_changed.connect(_apply_ui_scale)
	# Children are ready before their parent, so the sheet already exists.
	ui.setup(sheet)
	panel = ui.context
	# Every pen and mouse sample as it comes (Godot otherwise merges a
	# frame's moves into one): incisions and pen strokes follow the hand,
	# corners included. Previews and the thread pull still update once a frame.
	Input.use_accumulated_input = false
	# A resize (the screen turning) reframes the view: whatever was being
	# done on the skin is interrupted first (before _frame_sheet, below).
	get_viewport().size_changed.connect(_interrupt_all)
	_load_input_prefs()
	if Demos.flag("--input-log"):
		_input_log = true
		pointers.set_logging(true)
		_log("input log on; device source: %s; screen scale %.2f (dpi %d), window %s, viewport %s" % [
			pointers.source(), DisplayServer.screen_get_scale(), DisplayServer.screen_get_dpi(),
			get_window().size, get_viewport().get_visible_rect().size])
	_dock_wanted = DisplayServer.is_touchscreen_available() or Demos.flag("--tablet")
	ui.show_dock(_dock_wanted)
	ui.show_finger_mode(finger_mode)
	ui.finger_mode_selected.connect(set_finger_mode)
	ui.pin_requested.connect(pin_holds)
	ui.dock_moved.connect(func():
		_frame_sheet()
		_save_input_prefs())
	ui.dock_dragged.connect(_save_input_prefs)
	panel.pressure_width_changed.connect(func(on: bool):
		pressure_width = on
		_save_input_prefs())
	panel.show_pressure_width(pressure_width)
	ui.reset_requested.connect(sheet.reset_simulation)
	ui.start_over_requested.connect(func():
		if scenario != null:
			scenario.start(self)  # a fresh start of the same case
		else:
			start_over())
	ui.tool_selected.connect(_set_tool)
	ui.undo_requested.connect(_undo)
	ui.fit_requested.connect(_frame_sheet)
	ui.release_grabs_requested.connect(release_all_grabs)
	ui.look_changed.connect(apply_look)
	panel.hold_all_changed.connect(func(on: bool): hold_all = on)
	ui.skin_type_changed.connect(func(i: int): look.set_skin_type(i))
	var skin_type := Demos.arg("--skin-type")  # 1..6 (Fitzpatrick I-VI)
	if skin_type != "":
		ui.show_skin_type(clampi(int(skin_type) - 1, 0, 5))
	ui.cleared.connect(_on_cleared)
	panel.pen_color_changed.connect(func(i: int): _pen_color = i)
	panel.line_style_changed.connect(func(i: int): _line_style = i)
	panel.snap_changed.connect(func(on: bool): _snap = on)
	panel.margin_changed.connect(func(mm: float): _margin_mm = mm)
	panel.margin_style_changed.connect(func(i: int): _margin_style = i)
	ui.mode_selected.connect(set_planning)
	var card := ui.scenario_card
	card.start_requested.connect(start_scenario)
	card.check_requested.connect(check_closure)
	card.draw_approach_requested.connect(func():
		if scenario != null:
			scenario.draw_approach(self)
			_status = "Suggested approach drawn with the marker (dashed: cut along it; Undo removes it).")
	card.restart_requested.connect(func():
		if scenario != null:
			scenario.start(self))
	card.end_requested.connect(end_scenario)
	card.folded_changed.connect(func():
		for _f in 3:  # (the card measures itself over two frames)
			await get_tree().process_frame
		_frame_sheet())
	ui.results.remove_suture_requested.connect(_cut_selected_suture)
	panel.thread_changed.connect(func(size: int):
		sheet.suture_thread = size
		if _selected_suture >= 0:
			sheet.set_suture_thread_of(_selected_suture, size))
	panel.label_mode_changed.connect(func(mode: int): overlay.label_mode = mode)
	sheet.suture_snapped.connect(_on_suture_snapped)
	panel.tie_key_sutures_requested.connect(_tie_key_sutures)
	_build_suture_buttons()
	overlay.sheet = sheet
	overlay.camera = camera
	overlay.ui = ui
	overlay.main = self
	sheet.mesh_rebuilt.connect(_frame_sheet)
	sheet.mesh_rebuilt.connect(func(): _history.clear())  # new geometry: nothing to undo
	get_viewport().size_changed.connect(_frame_sheet)

	fx = Feedback.new()
	fx.camera = camera
	overlay.add_sibling(fx)  # above the overlay, under the UI
	ui.effects_changed.connect(func(on: bool): fx.enabled = on)

	drape = MeshInstance3D.new()
	drape.position.y = -1.5  # below the wound bed: never seen through a wound
	add_child(drape)
	_build_drape()
	sheet.mesh_rebuilt.connect(_build_drape)  # the sheet's size may have changed

	apply_look(int(Demos.arg("--look", "2")))  # default: Realistic
	_frame_sheet()  # (after the look: it sets how closely the skin is framed)

	var demos := Demos.new()
	demos.main = self
	add_child(demos)
	demos.run()


## The plane around the skin (drape or background): a large frame with a
## hole under the skin, so the GPU does not shade it where the skin covers it
## (it would be drawn there and then hidden: wasted work on every pixel).
## The hole is a little smaller than the skin, so a skin edge pulled inwards
## never opens a gap.
func _build_drape() -> void:
	var outer := 2000.0
	# The hole: the opening the drape is glued round (Look.apply's margin),
	# under the skin's margin. If the skin's edges are free and prestressed
	# skin draws back from them, cloth shows there, not the wound bed.
	var margin := clampf(0.12 * minf(sheet.width, sheet.height), 4.0, 15.0)
	var hx := maxf(1.0, sheet.width * 0.5 - margin)
	var hz := maxf(1.0, sheet.height * 0.5 - margin)
	var o := [Vector3(-outer, 0, -outer), Vector3(outer, 0, -outer), Vector3(outer, 0, outer), Vector3(-outer, 0, outer)]
	var h := [Vector3(-hx, 0, -hz), Vector3(hx, 0, -hz), Vector3(hx, 0, hz), Vector3(-hx, 0, hz)]
	var verts := PackedVector3Array()
	for k in 4:  # one quad per side, between the outer and inner corners
		var n := (k + 1) % 4
		verts.append_array(PackedVector3Array([o[k], o[n], h[n], o[k], h[n], h[k]]))
	var normals := PackedVector3Array()
	normals.resize(verts.size())
	normals.fill(Vector3.UP)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	drape.mesh = mesh


## Switch the visual style (0 Classic, 1 Illustration, ...).
func apply_look(i: int) -> void:
	look = Look.make(i)
	look.apply(sheet, sun, world_env.environment, overlay, drape)
	look.set_skin_type(ui.skin_type)
	look.set_lesions(_lesions)
	overlay.lesions_in_skin = look.draws_lesions()
	# For performance tests, override the look's anti-aliasing:
	# --msaa 0 / 1 (2x) / 2 (4x), --fxaa.
	var msaa := Demos.arg("--msaa")
	if msaa != "":
		get_viewport().msaa_3d = int(msaa) as Viewport.MSAA
	if Demos.flag("--fxaa"):
		get_viewport().screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
	ui.show_effects(look.effects_default)
	fx.enabled = look.effects_default
	ui.show_look(look.index)


func _set_tool(t: int) -> void:
	if t != tool:
		_cancel_plan_drawing()
	tool = t as Tool
	_last_tool[is_planning()] = tool
	ui.show_tool(tool)


## In the Plan mode (its tools only draw on the skin)?
func is_planning() -> bool:
	return ContextPanel.TOOLS[tool].plan


## Plan | Operate: back to the tool last used in that mode.
func set_planning(plan: bool) -> void:
	if plan != is_planning():
		_set_tool(_last_tool[plan])
	else:
		ui.show_tool(tool)  # keep the switch showing the mode


## Something was cleared (the ⋯ menu): drop its steps from the undo history.
func _on_cleared(what: String) -> void:
	var kinds: Array = {
		"cuts": ["cut", "excise", "flap"],  # clearing the incisions also puts excised skin back
		"sutures": ["suture", "suture_cut"],
		"undermining": ["undermine"],
		"lesions": ["lesion"],
		"markings": ["mark", "mark_erase", "mark_group"],
	}.get(what, [])
	_history = _history.filter(func(h): return not h.kind in kinds)
	if what == "sutures":
		_select_suture(-1)
	if what == "markings":
		marks.clear()
		_cancel_plan_drawing()


func _unhandled_input(event: InputEvent) -> void:
	# Godot's emulated copies of events (a finger's touch copied as the mouse,
	# so that buttons work by touch; and the reverse) carry this device id.
	# The skin takes each contact from its own events only: one physical
	# action, one operation.
	var emulated := event.device == InputEvent.DEVICE_ID_EMULATION
	if event is InputEventScreenTouch:
		if emulated:
			return
		if event.pressed:
			if _over_ui(event.position):
				return  # meant for a button or slider, not for the skin underneath
			_saw_device(true)
			_contact_down(event.index, event.position, pointers.touch_kind(event.index))
			_log_contact("down", event.index)
		elif event.canceled or pointers.touch_cancelled(event.index):
			_log_contact("cancelled", event.index)
			_contact_cancel(event.index)
			_log_contact("done", event.index)
		else:
			_log_contact("up", event.index)
			_contact_up(event.index, event.position)
			_log_contact("done", event.index)
	elif event is InputEventScreenDrag:
		if emulated:
			return
		var pressure: float = event.pressure
		if _kinds.get(event.index, PointerInput.Kind.FINGER) == PointerInput.Kind.PEN:
			pressure = pointers.pen_pressure()  # (a pen reported as a touch: the page knows it)
		_contact_move(event.index, event.position, pressure)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if emulated:
			return  # a finger, taken as a touch
		var kind := pointers.mouse_kind()
		if kind == PointerInput.Kind.FINGER:
			return  # the system's mouse copy of a finger: the touch itself is handled
		if event.pressed:
			if _over_ui(event.position):
				return
			_contact_down(MOUSE_ID, event.position, kind)
			_log_contact("down", MOUSE_ID)
		elif event.canceled or pointers.mouse_cancelled():
			_log_contact("cancelled", MOUSE_ID)
			_contact_cancel(MOUSE_ID)
			_log_contact("done", MOUSE_ID)
		else:
			_log_contact("up", MOUSE_ID)
			_contact_up(MOUSE_ID, event.position)
			_log_contact("done", MOUSE_ID)
	elif event is InputEventMouseButton and event.pressed and not ui.is_over_ui(event.position) \
			and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		if _tool_id != -1:
			return  # the view holds still while the tool works
		var steps: float = event.factor if event.factor > 0.0 else 1.0
		_zoom_about(event.position, pow(0.88, steps) if event.button_index == MOUSE_BUTTON_WHEEL_UP \
			else pow(1.0 / 0.88, steps))
	elif event is InputEventMouseButton and event.button_index in [MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		# (Not a finger's press-and-hold, which the system may turn into a
		# right click: fingers are handled as touches.)
		if not emulated and pointers.mouse_kind() != PointerInput.Kind.FINGER:
			_pan_button = event.pressed and not ui.is_over_ui(event.position)
	elif event is InputEventMagnifyGesture:  # trackpad pinch (macOS)
		if _tool_id == -1:
			_zoom_about(event.position, 1.0 / maxf(event.factor, 0.01))
	elif event is InputEventPanGesture:  # trackpad two-finger scroll
		if _tool_id == -1:
			_pan_by(-event.delta * 4.0)
	elif event is InputEventMouseMotion:
		overlay.probe_pos = event.position  # read the colour map there (any pointer)
		if emulated or pointers.mouse_kind() == PointerInput.Kind.FINGER:
			return
		if not _hold_lost_explained and pointers.mouse_kind() == PointerInput.Kind.PEN:
			_explain_lost_hold()
		_pen_inverted = event.pen_inverted
		if _pan_button and _tool_id == -1:
			_pan_by(event.relative)
		if event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			_contact_move(MOUSE_ID, event.position, event.pressure)
		elif event.button_mask == 0:
			_hover(event.position)
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_W:
				sheet.show_wireframe = not sheet.show_wireframe
				ui.refresh()
			KEY_R:
				if event.ctrl_pressed or event.meta_pressed:
					start_over()
				else:
					sheet.reset_simulation()
			KEY_G:
				_set_tool(Tool.GRAB)
			KEY_C:
				_set_tool(Tool.CUT)
			KEY_S:
				_set_tool(Tool.SUTURE)
			KEY_U:
				_set_tool(Tool.UNDERMINE)
			KEY_L:
				_set_tool(Tool.LESION)
			KEY_E:
				_set_tool(Tool.EXCISE)
			KEY_F:
				_set_tool(Tool.FLAP)
			KEY_H:
				ui.cycle_heatmap()
			KEY_M:
				_set_tool(Tool.MARK)
			KEY_P:
				set_planning(not is_planning())
			KEY_I:
				_set_tool(Tool.LINE)
			KEY_B:
				_set_tool(Tool.RECT)
			KEY_O:
				_set_tool(Tool.CIRCLE)
			KEY_D:
				_set_tool(Tool.RULER)
			KEY_A:
				_set_tool(Tool.ANGLE)
			KEY_N:
				_set_tool(Tool.MARGIN)
			KEY_ESCAPE:
				if not _angle_pending.is_empty():
					_cancel_plan_drawing()
				elif not ui.close_overlays():
					_select_suture(-1)
			KEY_SLASH, KEY_QUESTION:
				ui.toggle_help()
			KEY_HOME:
				_frame_sheet()
			KEY_Z:
				_undo()
			KEY_DELETE, KEY_BACKSPACE, KEY_X:
				_cut_selected_suture()
			KEY_T:
				overlay.label_mode = (overlay.label_mode + 1) % 3
				panel.show_label_mode(overlay.label_mode)


# --- Input diagnostic (--input-log) -----------------------------------------

func _log(text: String) -> void:
	print("[%d] GDT %s" % [Time.get_ticks_usec(), text])


## Every event, as Godot delivers it (before the interface takes any). Moves
## are logged at most every 100 ms per kind, and whenever the buttons change.
func _input(event: InputEvent) -> void:
	if not _input_log:
		return
	var dev := "emulated" if event.device == InputEvent.DEVICE_ID_EMULATION else str(event.device)
	if event is InputEventScreenTouch:
		_log("ScreenTouch index=%d %s%s at %s dev=%s kind=%s" % [event.index,
			"pressed" if event.pressed else "released", " CANCELED" if event.canceled else "",
			event.position, dev, PointerInput.Kind.keys()[pointers.touch_kind(event.index)]])
	elif event is InputEventScreenDrag:
		if _log_motion("drag%d" % event.index, 0):
			_log("ScreenDrag index=%d at %s dev=%s" % [event.index, event.position, dev])
	elif event is InputEventMouseButton:
		_log("MouseButton %d %s%s at %s mask=%d dev=%s kind=%s cancelled=%s" % [event.button_index,
			"pressed" if event.pressed else "released", " CANCELED" if event.canceled else "",
			event.position, event.button_mask, dev, PointerInput.Kind.keys()[pointers.mouse_kind()],
			event.canceled or pointers.mouse_cancelled()])
	elif event is InputEventMouseMotion:
		if _log_motion("motion" + dev, event.button_mask):
			_log("MouseMotion at %s mask=%d pressure=%.3f tilt=%s inverted=%s dev=%s kind=%s" % [
				event.position, event.button_mask, event.pressure, event.tilt, event.pen_inverted, dev,
				PointerInput.Kind.keys()[pointers.mouse_kind()]])


func _log_motion(key: String, buttons: int) -> bool:
	var now := Time.get_ticks_usec()
	var last: Array = _log_motion_at.get(key, [0, -1])
	if buttons == last[1] and now - int(last[0]) < 100000:
		return false
	_log_motion_at[key] = [now, buttons]
	return true


## What the skin made of a contact's event: tool, navigation, hold, ignored.
func _log_contact(what: String, id: int) -> void:
	if not _input_log:
		return
	var role := "-"
	if id == _tool_id:
		role = "tool %s" % Tool.keys()[tool]
	elif id in _nav_ids:
		role = "navigation"
	elif _holds.has(id):
		role = "hold"
	elif _hold_pending.has(id):
		role = "hold (arming)"
	elif _ignored.has(id):
		role = "ignored"
	_log("contact %s %s: %s; fingers %s, holds %d, undo steps %d, incisions %d, sutures %d" % [
		"mouse/pen" if id == MOUSE_ID else "touch %d" % id, what, role,
		FingerMode.keys()[finger_mode], _holds.size(), _history.size(), sheet.get_cut_count(),
		sheet.get_suture_count()])


## True over the user interface (rail, panels, dock, the floating suture
## button): a press there is for a control, not for the skin underneath.
func _over_ui(pos: Vector2) -> bool:
	return ui.is_over_ui(pos) \
		or (_suture_buttons.visible and _suture_buttons.get_global_rect().has_point(pos))


## A contact comes down on the skin: the pen or the mouse uses the tool; a
## finger does what the finger mode says.
func _contact_down(id: int, pos: Vector2, kind: PointerInput.Kind) -> void:
	if _touches.has(id):
		_contact_cancel(id)  # (a press without its release: start afresh)
	_touches[id] = pos
	_kinds[id] = kind
	_pressure.erase(id)
	_hover_pos = Vector2(-1, -1)
	if kind == PointerInput.Kind.FINGER:
		if finger_mode == FingerMode.TOOL:
			_tool_finger_down(id, pos)
		else:
			_support_down(id, pos)
		return
	if kind == PointerInput.Kind.PEN:
		_saw_device(false, true)
	# The pen or the mouse. One tool gesture at a time: busy, it does nothing.
	if _tool_id != -1:
		_ignored[id] = true
		return
	# The view holds still while the pen works: fingers moving it stop, and
	# must lift and come down again to move it afterwards.
	_freeze_navigation()
	_start_tool(id, pos)


## A finger in TOOL: the first one uses the tool. A second one, soon after or
## while the first is still, turns both into a two-finger pan / pinch (the
## first one's action is cancelled); otherwise it is ignored, as are any
## further fingers, and fingers while the pen or mouse uses the tool.
func _tool_finger_down(id: int, pos: Vector2) -> void:
	if not _nav_ids.is_empty():
		_ignored[id] = true
		return
	if _tool_id == -1:
		for o in _touches:
			if o != id and _kinds.get(o) == PointerInput.Kind.FINGER:
				_ignored[id] = true  # another finger still down (after a pinch): lift them all first
				return
		_start_tool(id, pos)
		return
	var now := Time.get_ticks_msec() / 1000.0
	if _kinds.get(_tool_id) == PointerInput.Kind.FINGER \
			and (now - _first_time < NAV_WINDOW_S or not _first_moved):
		var first := _tool_id
		_tool_id = -1
		_cancel_action(first)
		_start_navigation([first, id], false)
	else:
		_ignored[id] = true


func _start_tool(id: int, pos: Vector2) -> void:
	_tool_id = id
	_first_time = Time.get_ticks_msec() / 1000.0
	_first_start = pos
	_first_moved = false
	_on_press(id, pos)


## A finger in NAVIGATE or HOLD. The first one pans (NAVIGATE) or, after a
## moment, holds the skin (HOLD); a second one makes a two-finger pan /
## pinch, letting go of the first one's hold. Further fingers, and fingers
## that land while the pen or mouse uses the tool, do nothing until lifted.
func _support_down(id: int, pos: Vector2) -> void:
	if _tool_id != -1:
		_ignored[id] = true
		return
	if not _leftover.is_empty():
		# A finger put back down beside the one left from a pan / pinch:
		# the two-finger gesture carries on.
		var left: int = _leftover.keys()[0]
		_leftover.erase(left)
		_ignored.erase(left)
		_start_navigation([left, id], finger_mode == FingerMode.NAVIGATE)
		return
	var others: Array = []
	for o in _touches:
		if o != id and not _ignored.has(o) and _kinds.get(o) == PointerInput.Kind.FINGER:
			others.append(o)
	if others.is_empty():
		if finger_mode == FingerMode.NAVIGATE:
			_start_navigation([id], true)
		else:
			_hold_pending[id] = {"pos": pos, "t": Time.get_ticks_msec() / 1000.0}
	elif others.size() == 1:
		var first: int = others[0]
		_end_hold(first)
		_idle.erase(first)
		_start_navigation([first, id], finger_mode == FingerMode.NAVIGATE)
	else:
		_ignored[id] = true


## A contact moves (pressure: 0..1 where the device reports it).
func _contact_move(id: int, pos: Vector2, pressure := 0.0) -> void:
	if not _touches.has(id):
		return
	_touches[id] = pos
	_pressure[id] = pressure
	if _ignored.has(id):
		return
	if id in _nav_ids:
		_navigate()
		return
	if _holds.has(id):
		sheet.move_grab(_holds[id], _screen_to_sheet_plane(pos))
		return
	if id != _tool_id:
		return  # (a hold about to start, or a finger holding nothing)
	if pos.distance_to(_first_start) > NAV_STILL_PX:
		_first_moved = true
	if id == _cut_touch:
		var last := camera.unproject_position(_cut_path[_cut_path.size() - 1])
		if pos.distance_to(last) >= CUT_SAMPLE_PX:
			_cut_path.append(_screen_to_sheet_plane(pos))
		_show_cut_path()
	elif id == _undermine_touch:
		_paint_undermining(pos)
	elif id == _mark_touch:
		_extend_mark(pos)
	elif id == _erase_touch:
		_erase_mark_at(pos)
	elif id == _suture_touch:
		overlay.suture_line = PackedVector2Array([_suture_start, pos])
		overlay.suture_line_ok = _on_skin(_suture_start) and _on_skin(pos)
	elif id in [_excise_touch, _flap_touch, _shape_touch, _margin_touch, _pull_touch]:
		_pending[id] = pos  # previews and the pull: once a frame (_flush_moves)
	elif _grab_of.has(id):
		_move_grab(id, pos)


## The latest position of each contact whose moves are applied once a frame.
func _flush_moves() -> void:
	for id in _pending:
		_apply_move(id, _pending[id])
	_pending.clear()


func _apply_move(id: int, pos: Vector2) -> void:
	if id == _excise_touch:
		_preview_excision(pos)
	elif id == _flap_touch:
		_preview_flap(pos)
	elif id == _shape_touch:
		_update_shape(pos)
	elif id == _margin_touch:
		_update_margin(pos)
	elif id == _pull_touch:
		_move_pull(pos)


func _contact_up(id: int, pos: Vector2) -> void:
	if not _touches.has(id):
		return
	if _pending.has(id):
		_apply_move(id, _pending[id])
		_pending.erase(id)
	_touches.erase(id)
	_kinds.erase(id)
	if _ignored.has(id):
		_ignored.erase(id)
	elif id in _nav_ids:
		_nav_lift(id)
	elif _holds.has(id) or _hold_pending.has(id):
		_end_hold(id)
	elif id == _tool_id:
		_tool_id = -1
		_on_release(id, pos)
	_idle.erase(id)
	_leftover.erase(id)
	if _touches.is_empty():
		_ignored.clear()
		_nav_ids.clear()


## The platform cancelled a contact (a palm, a system gesture): it is
## interrupted, not released (see _interrupt_action).
func _contact_cancel(id: int) -> void:
	if not _touches.has(id):
		return
	if _holds.has(id):
		_hold_lost_at = Time.get_ticks_msec() / 1000.0
	_pending.erase(id)
	_touches.erase(id)
	_kinds.erase(id)
	if _ignored.has(id):
		_ignored.erase(id)
	elif id in _nav_ids:
		_nav_lift(id)
	elif _holds.has(id) or _hold_pending.has(id):
		_end_hold(id)
	elif id == _tool_id:
		_tool_id = -1
		_interrupt_action(id)
	_idle.erase(id)
	_leftover.erase(id)
	if _touches.is_empty():
		_ignored.clear()
		_nav_ids.clear()


## Every contact is interrupted: the window lost focus, or changed size (a
## screen turning reframes the view, so positions would jump).
func _interrupt_all() -> void:
	_pan_button = false
	_hover_pos = Vector2(-1, -1)
	for id in _touches.keys():
		_contact_cancel(id)


func _notification(what: int) -> void:
	if _input_log and what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT,
			NOTIFICATION_WM_CLOSE_REQUEST]:
		_log("notification %d (focus out / close): contacts %s, holds %d; native counts %s" % [
			what, _touches.keys(), _holds.size(), pointers.stats()])
	match what:
		NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT:
			_interrupt_all()
		NOTIFICATION_WM_MOUSE_EXIT:
			_hover_pos = Vector2(-1, -1)


## A contact using the tool ended abnormally: nothing new is made from it.
## What the stroke already did stays, as one undo step: the incision cut so
## far (the part not yet cut is dropped), the undermining painted, markings
## erased, a skin hook already set. Everything else is dropped: a stitch
## being placed, an excision, flap, shape or margin being designed, a
## marking being drawn, the forceps (let go), a hook being moved (put back
## where it was), a thread being pulled (eased back to before the pull).
func _interrupt_action(index: int) -> void:
	_hook_tap.erase(index)
	if index == _cut_touch:
		if _cut_pieces > 0:
			sheet.merge_last_cuts(_cut_pieces)
			_history.append({"kind": "cut"})
			_status = "Interrupted: the incision cut so far is kept (Undo removes it)."
		_end_cut_stroke()
	elif index == _undermine_touch:
		_undermine_touch = -1
		overlay.brush_pos = Vector2(-1, -1)
		if not _undermine_new:
			_history.append({"kind": "undermine"})
	elif index == _erase_touch:
		_erase_touch = -1
	elif _picked.has(index):
		var hook: int = _grab_of[index]
		sheet.move_grab(hook, _picked[index].target)
		_picked.erase(index)
		_grab_of.erase(index)
	elif _grab_of.has(index) and _hooks.has(_grab_of[index]):
		_grab_still.erase(_grab_of[index])
		_grab_of.erase(index)
	else:
		_cancel_action(index)


## Contacts start moving the view; `follow`: if one of two lifts, the other
## keeps panning (Navigate), else it then does nothing until lifted.
func _start_navigation(ids: Array, follow: bool) -> void:
	_nav_ids = ids.duplicate()
	_nav_follow = follow
	_rebase_navigation()


## Measure from where the fingers are now: a finger joining or leaving the
## gesture never makes the view jump.
func _rebase_navigation() -> void:
	_nav_centre = _nav_point()
	_nav_span = _nav_spread()


func _nav_lift(id: int) -> void:
	_nav_ids.erase(id)
	if _nav_ids.is_empty():
		return
	if _nav_follow and _touches.has(_nav_ids[0]):
		_rebase_navigation()
	else:
		# The finger left behind does nothing (with fingers off the tool, a
		# finger put back beside it resumes the gesture: _support_down).
		_ignored[_nav_ids[0]] = true
		if _kinds.get(_nav_ids[0]) == PointerInput.Kind.FINGER and finger_mode != FingerMode.TOOL:
			_leftover[_nav_ids[0]] = true
		_nav_ids.clear()


## The pen or mouse starts using the tool: navigating fingers stop (and do
## nothing until they lift); so does a finger holding nothing. Holds carry on.
func _freeze_navigation() -> void:
	for id in _nav_ids:
		_ignored[id] = true
	_nav_ids.clear()
	_leftover.clear()
	for id in _idle:
		_ignored[id] = true
	_idle.clear()


# --- Hold Skin: a finger holds the skin while it is down ---------------------
# A temporary forceps grab under the finger (same grip and force cap as the
# Grab tool), never a hook by itself: it is let go when the finger lifts, a
# second finger joins (pan / pinch), the platform cancels the touch or the
# window loses focus. Pin (the dock) turns the holds into skin hooks.

## Holds about to start: they start once the finger has been down HOLD_ARM_S
## (a second finger before then makes a pan / pinch, and nothing was pulled).
func _arm_holds() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	for id in _hold_pending.keys():
		var p: Dictionary = _hold_pending[id]
		if now - p.t < HOLD_ARM_S:
			continue
		_hold_pending.erase(id)
		var grab_id := _next_grab_id
		_next_grab_id += 1
		# Taken where the finger first touched, then drawn to where it is now.
		if sheet.grab(grab_id, _screen_to_sheet_plane(p.pos)):
			_holds[id] = grab_id
			if _input_log:
				_log("hold %d taken (finger %d)" % [grab_id, id])
			sheet.move_grab(grab_id, _screen_to_sheet_plane(_touches.get(id, p.pos)))
			_haptic(10)
		else:
			_idle[id] = true  # not on the skin: it holds nothing


func _end_hold(id: int) -> void:
	_hold_pending.erase(id)
	if _holds.has(id):
		if _input_log:
			_log("hold %d let go (finger %d)" % [_holds[id], id])
		sheet.release_grab(_holds[id])
		_holds.erase(id)


## Pin: every finger's hold becomes a skin hook, holding the skin where the
## finger has it when the finger lifts.
func pin_holds() -> void:
	_arm_holds()
	if _holds.is_empty():
		_status = "Nothing to pin: hold the skin with a finger first (Fingers: Hold)."
		return
	for id in _holds.keys():
		var grab_id: int = _holds[id]
		_hooks[grab_id] = true
		fx.tie_pulse(_world_of_grab(grab_id), 0.0, Color(0.95, 0.95, 1.0))
		_holds.erase(id)
		_ignored[id] = true  # lifting the finger now leaves the hook
	_haptic(25)
	_status = "Pinned: a skin hook holds the skin there. Tap it to let go, or Release."


## What fingers do on the skin (the hand dock).
func set_finger_mode(mode: int) -> void:
	finger_mode = mode as FingerMode
	_finger_mode_chosen = true
	ui.show_finger_mode(mode)
	_save_input_prefs()
	_status = [
		"Fingers use the tool, as the pen does. Two fingers move the view.",
		"Fingers move the view: one pans, two pan and zoom. The pen uses the tool.",
		"A finger holds the skin while it is down; Pin keeps it as a hook. Two fingers move the view.",
	][mode]


## The first real touch, or a pen the platform names: show the hand dock. A
## named pen also moves fingers off the tool (to Navigate) unless a finger
## mode was chosen, so the hand resting on the screen does not draw.
func _saw_device(touch: bool, pen := false) -> void:
	if (touch or pen) and not _dock_wanted:
		# No reframe here: the view would jump under the contact that
		# brought the dock. It sits over the skin's edge until the next Fit.
		_dock_wanted = true
		ui.show_dock(true)
	if pen and not _pen_seen:
		_pen_seen = true
		if pointers.names_devices() and finger_mode == FingerMode.TOOL and not _finger_mode_chosen:
			finger_mode = FingerMode.NAVIGATE
			ui.show_finger_mode(finger_mode)
			ui.toast("Pen detected: fingers now move the view (one pans, two zoom). Fingers: Hold to hold the skin.")


## Input preferences kept between sessions (user://input.cfg): finger mode,
## the dock's side, pressure for the marker. Scripted runs (demos, checks)
## neither read nor write them, so they always start the same.
func _load_input_prefs() -> void:
	var forced := Demos.arg("--fingers")  # tool | move | hold
	if forced != "":
		finger_mode = {"tool": FingerMode.TOOL, "move": FingerMode.NAVIGATE,
			"hold": FingerMode.HOLD}.get(forced, FingerMode.TOOL)
		_finger_mode_chosen = true
	if Demos.scripted():
		return
	var cfg := ConfigFile.new()
	if cfg.load(INPUT_PREFS) != OK:
		return
	if forced == "" and cfg.has_section_key("input", "finger_mode"):
		finger_mode = clampi(int(cfg.get_value("input", "finger_mode")), 0, 2) as FingerMode
		_finger_mode_chosen = true
	ui.set_dock_right(bool(cfg.get_value("input", "dock_right", false)))
	if cfg.has_section_key("input", "dock_float"):
		ui.set_dock_float(cfg.get_value("input", "dock_float"))
	pressure_width = bool(cfg.get_value("input", "pressure_width", true))


func _save_input_prefs() -> void:
	if Demos.scripted():
		return
	var cfg := ConfigFile.new()
	cfg.set_value("input", "finger_mode", int(finger_mode))
	cfg.set_value("input", "dock_right", ui.dock_right())
	if ui.dock_float() != null:
		cfg.set_value("input", "dock_float", ui.dock_float())
	cfg.set_value("input", "pressure_width", pressure_width)
	cfg.save(INPUT_PREFS)


## Stop what a finger started, without committing it (it became part of a
## two-finger gesture).
func _cancel_action(index: int) -> void:
	_hook_tap.erase(index)
	if index == _cut_touch:
		# The pieces already cut were the start of a pinch: take them back.
		if _cut_pieces > 0 and sheet.merge_last_cuts(_cut_pieces):
			sheet.undo_cut()
		_end_cut_stroke()
	elif index == _suture_touch:
		_suture_touch = -1
		overlay.suture_line = PackedVector2Array()
	elif index == _pull_touch:
		_end_pull(true)
	elif index == _undermine_touch:
		_undermine_touch = -1
		if not _undermine_new:
			sheet.undo_undermine()  # the few stamps already painted
		overlay.brush_pos = Vector2(-1, -1)
	elif index == _excise_touch:
		_excise_touch = -1
		overlay.excise_outline = PackedVector2Array()
	elif index == _flap_touch:
		_flap_touch = -1
		overlay.flap_preview = {}
	elif index == _mark_touch:
		_mark_touch = -1
		overlay.pen_path = PackedVector2Array()
	elif index == _shape_touch:
		_shape_touch = -1
		_show_pending_angle()  # back to the first arm, or nothing
	elif index == _erase_touch:
		_erase_touch = -1
	elif index == _margin_touch:
		_margin_touch = -1
		overlay.plan_preview = {}
	elif index == _lesion_touch:
		_lesion_touch = -1
	else:
		_end_grab(index, true)


## The navigating fingers' midpoint (one finger: where it is).
func _nav_point() -> Vector2:
	var sum := Vector2.ZERO
	for id in _nav_ids:
		sum += _touches.get(id, Vector2.ZERO)
	return sum / maxf(1.0, _nav_ids.size())


## The distance between two navigating fingers (0 for one).
func _nav_spread() -> float:
	if _nav_ids.size() < 2:
		return 0.0
	return (_touches.get(_nav_ids[0], Vector2.ZERO) as Vector2).distance_to(_touches.get(_nav_ids[1], Vector2.ZERO))


## The view follows the fingers' midpoint and, with two, zooms with their spread.
func _navigate() -> void:
	var centre := _nav_point()
	var span := _nav_spread()
	_pan_by(centre - _nav_centre)
	if _nav_span > 1.0 and span > 1.0:
		_zoom_about(centre, _nav_span / span)
	_nav_centre = centre
	_nav_span = span


## Move the view so the skin follows a drag of `delta` pixels.
func _pan_by(delta: Vector2) -> void:
	var a := _screen_to_sheet_plane(Vector2.ZERO)
	var b := _screen_to_sheet_plane(delta)
	camera.position.x -= b.x - a.x
	camera.position.z -= b.z - a.z


## Zoom by `factor` (< 1 = in) keeping the skin under `screen_pos` in place.
func _zoom_about(screen_pos: Vector2, factor: float) -> void:
	var before := _screen_to_sheet_plane(screen_pos)
	camera.size = clampf(camera.size * factor, _fit_size / ZOOM_IN_MAX, _fit_size * ZOOM_OUT_MAX)
	var after := _screen_to_sheet_plane(screen_pos)
	camera.position.x += before.x - after.x
	camera.position.z += before.z - after.z


## Interface size: the screen's pixel density (a phone draws 2-3 pixels per
## "point"), so text and buttons are the same physical size everywhere.
## The window's content is laid out at (window size / scale) and scaled up.
func _apply_ui_scale() -> void:
	var w := get_window()
	var scale := DisplayServer.screen_get_scale()
	if OS.get_name() == "Windows" or OS.get_name() == "Linux":
		# These report 1 here; the DPI says how dense the screen is.
		scale = DisplayServer.screen_get_dpi() / 96.0
	var forced := Demos.arg("--ui-scale")
	if forced != "":
		scale = float(forced)
	scale = clampf(scale, 1.0, 4.0)
	var logical := Vector2i((Vector2(w.size) / scale).round())
	if w.content_scale_mode != Window.CONTENT_SCALE_MODE_CANVAS_ITEMS or w.content_scale_size != logical:
		w.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		w.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
		w.content_scale_size = logical


func _on_press(index: int, pos: Vector2) -> void:
	# The pen's eraser end rubs out markings, whatever the tool (where the
	# platform reports it: Windows Ink's pen_inverted, the page's pen buttons).
	if _kinds.get(index, PointerInput.Kind.FINGER) != PointerInput.Kind.FINGER \
			and (_pen_inverted or pointers.eraser()):
		if _erase_touch == -1:
			_erase_touch = index
			_erase_mark_at(pos)
		return
	var cutting := tool == Tool.CUT or (Input.is_key_pressed(KEY_SHIFT) and not is_planning())
	# A press on a skin hook's ring in another tool: if it stays a tap, it
	# lets the hook go (on release). The tool still starts as usual, so a
	# drag from there cuts / sutures / paints normally.
	if not is_planning() and (tool != Tool.GRAB or cutting):
		var hook := _hook_at(pos, HOOK_TAP_PX)
		if hook != -1:
			_hook_tap[index] = {"hook": hook, "start": pos}
	if cutting:
		if _cut_touch == -1:
			_cut_touch = index
			_cut_path = PackedVector3Array([_screen_to_sheet_plane(pos)])
			_cut_tip_rest = Vector2(NAN, NAN)
			_cut_pieces = 0
	elif tool == Tool.SUTURE:
		if _pull_touch == -1 and _suture_touch == -1 and _try_start_pull(index, pos):
			pass  # took hold of the selected stitch's thread
		elif _suture_touch == -1 and _pull_touch == -1:
			_suture_touch = index
			_suture_start = pos
	elif tool == Tool.UNDERMINE:
		if _undermine_touch == -1:
			_undermine_touch = index
			_undermine_new = true
			_paint_undermining(pos)
	elif tool == Tool.LESION:
		_lesion_touch = index  # marked on release: the finger may yet start a pinch
	elif tool == Tool.EXCISE:
		if _excise_touch == -1:
			_excise_touch = index
			_excise_start = pos
	elif tool == Tool.FLAP:
		if _flap_touch == -1:
			_flap_touch = index
			_flap_start = pos
	elif tool == Tool.MARK:
		if _mark_touch == -1:
			_mark_touch = index
			_mark_start = pos
			_mark_rest = PackedVector2Array()
			_mark_screen = PackedVector2Array()
			_mark_pressures = PackedFloat32Array()
			_extend_mark(pos)
	elif tool in SHAPE_TOOLS:
		if _shape_touch == -1:
			_start_shape(index, pos)
	elif tool == Tool.ERASE:
		if _erase_touch == -1:
			_erase_touch = index
			_erase_mark_at(pos)
	elif tool == Tool.MARGIN:
		if _margin_touch == -1:
			_start_margin(index, pos)
	elif not is_planning():
		_start_grab(index, pos)


func _on_release(index: int, pos: Vector2) -> void:
	if _hook_tap.has(index):
		var tap: Dictionary = _hook_tap[index]
		_hook_tap.erase(index)
		if pos.distance_to(tap.start) < TAP_PX:
			_cancel_action(index)  # the tap was for the hook, not for the tool
			_release_hook(tap.hook)
			_status = "Skin hook removed."
			return
	if index == _cut_touch:
		_cut_path.append(_screen_to_sheet_plane(pos))
		_commit_cut()
	elif index == _suture_touch:
		_commit_suture(pos)
	elif index == _pull_touch:
		_end_pull(false)
	elif index == _excise_touch:
		_commit_excision(pos)
	elif index == _flap_touch:
		_commit_flap(pos)
	elif index == _mark_touch:
		_commit_mark(pos)
	elif index == _shape_touch:
		_commit_shape(pos)
	elif index == _erase_touch:
		_erase_touch = -1
	elif index == _margin_touch:
		_commit_margin(pos)
	elif index == _lesion_touch:
		_lesion_touch = -1
		if sheet.add_lesion(_screen_to_sheet_plane(pos)):
			_history.append({"kind": "lesion"})
			_status = "Lesion marked (%.1f mm)." % sheet.lesion_diameter
		else:
			_status = "A lesion must be on the skin."
	elif index == _undermine_touch:
		_undermine_touch = -1
		overlay.brush_pos = Vector2(-1, -1)  # (the hover preview shows the brush again)
		if not _undermine_new:  # something was painted: one undo step
			_history.append({"kind": "undermine"})
			_status = "Undermined (%d areas)." % sheet.get_undermine_count()
	else:
		_end_grab(index, false, pos)


## The finger lifts: cut what is left of the stroke, and make the whole
## stroke (all its live pieces) one undo step.
func _commit_cut() -> void:
	_cut_live_piece(true)
	if _cut_pieces > 0:
		sheet.merge_last_cuts(_cut_pieces)
		_history.append({"kind": "cut"})
		_status = "Incision made (re-meshed in %.1f ms per piece)." % sheet.get_last_cut_ms()
	else:
		_status = "Nothing cut (too short, or not on the skin)."
	_end_cut_stroke()


func _end_cut_stroke() -> void:
	_cut_touch = -1
	_cut_path = PackedVector3Array()
	_cut_tip_rest = Vector2(NAN, NAN)
	_cut_pieces = 0
	_show_cut_path()


## The blade's trail still to be cut, in screen pixels for the overlay.
func _show_cut_path() -> void:
	var screen := PackedVector2Array()
	for p in _cut_path:
		screen.append(camera.unproject_position(p))
	overlay.cut_path = screen


## Shortest piece of a live incision, mm: over the cutter's point spacing (a
## quarter of an element). In practice every frame cuts what the blade covered
## since the last one.
func _cut_step_mm() -> float:
	return maxf(CUT_LIVE_MM, 0.4 * sheet.get_element_size())


## Cut the part of the stroke drawn since the last piece. The solver maps it
## onto the (possibly deformed) skin, cleans it and re-meshes; its start
## snaps onto the previous piece's tip, so the pieces make one incision.
## Mid-stroke (`final` false) only once the piece is long enough.
func _cut_live_piece(final: bool) -> void:
	if _cut_touch == -1 or _cut_path.size() < 2:
		return
	var world := _cut_path.duplicate()
	# Start at the tip as it is now: the skin may have moved (the incision
	# gapes) since the finger passed there.
	if not is_nan(_cut_tip_rest.x):
		var now: Dictionary = sheet.rest_point_now(_cut_tip_rest)
		if not now.is_empty():
			world[0] = now.world
	var length := 0.0
	for i in range(1, world.size()):
		length += world[i - 1].distance_to(world[i])
	if length < (_cut_step_mm() if not final else 0.25 * _cut_step_mm()):
		return
	# Where the new tip lies in the tissue: read before the re-mesh moves things.
	var tip := sheet.to_rest(world[world.size() - 1])
	# Mid-stroke the end must not "click" back onto the tip it started from;
	# the stroke's real end does click onto an incision it ends on.
	if sheet.cut(world, final) > 0:
		_cut_pieces += 1
	elif not is_nan(tip.x) and not final:
		# Too short once mapped to the tissue (stretched skin has less of it
		# under the same distance on screen): keep it, and cut it together
		# with what the blade covers next. Nothing drawn is lost.
		return
	_cut_tip_rest = tip  # NAN if the blade is off the skin: the next piece starts afresh
	_cut_path = PackedVector3Array([world[world.size() - 1]])


func _commit_suture(end: Vector2) -> void:
	_suture_touch = -1
	overlay.suture_line = PackedVector2Array()
	if end.distance_to(_suture_start) < TAP_PX:
		# A tap: select the suture under the finger (or deselect).
		var pick_mm := PICK_PX * camera.size / get_viewport().get_visible_rect().size.y
		_select_suture(sheet.pick_suture(_screen_to_sheet_plane(end), pick_mm))
		return
	var id := sheet.stitch(_screen_to_sheet_plane(_suture_start), _screen_to_sheet_plane(end))
	if id >= 0:
		_history.append({"kind": "suture", "id": id})
		_select_suture(id)
		_status = "Surgeon's throw laid, loose. Press again where you let go (the ring) and pull away to tighten it."
	else:
		_status = "No suture: the needle must go in and come out on skin."


# ---------------------------------------------------------------------------
# Stitching by hand: pulling the thread tight
# ---------------------------------------------------------------------------
# The selected stitch's thread is taken by pressing on its end (the ring) or
# its knot. While held, every mm the finger moves away from the knot (on
# the skin, past where it pressed) draws a mm of thread through the knot:
# sheet.set_suture_drawn(id, mm). The loop shortens by as much (1:1): the
# slack goes first, then the gap closes at about the finger's speed, and the
# tension is whatever the skin resists with. Moving back gives thread back
# and the wound opens again, but only down to what the knot held when the
# grab began: the first grab can ease right off, a later one only back to
# the tension already tied. Letting go after pulling ties the knot off (the
# two locking throws, square) at the tension reached; a tied knot can be
# taken hold of again to pull it tighter. A cancelled grab clears the pull
# (set_suture_pull(id, 0.0)), lets go and restores the earlier tightness.

## The drawn thread of a suture (SkinSheet.get_threads entry), or {}.
func _thread_of(id: int) -> Dictionary:
	for t in sheet.get_threads():
		if t.id == id:
			return t
	return {}


func _suture_of(id: int) -> Dictionary:
	for su in sheet.get_suture_info():
		if su.id == id:
			return su
	return {}


## The strongest pull the hand can give this thread, N.
func _max_pull(su: Dictionary) -> float:
	return PULL_OVER_STRENGTH * su.strength_n if su.strength_n > 0.0 else UNBREAKABLE_PULL_N


## A press on the selected stitch's thread end or knot takes hold of the
## thread. False if the press is elsewhere.
func _try_start_pull(index: int, pos: Vector2) -> bool:
	var su := _selected_info()
	if su.is_empty():
		return false
	var th := _thread_of(su.id)
	if th.is_empty():
		return false
	var knot := camera.unproject_position(th.knot)
	if pos.distance_to(camera.unproject_position(th.tail_end)) > HANDLE_PX and pos.distance_to(knot) > HANDLE_PX:
		return false
	_pull_touch = index
	# Measured on the skin (mm) from where the knot was when the hand took
	# hold, so the gearing is the same at any zoom (1:1).
	var k0: Vector3 = th.knot
	k0.y = 0.0
	_pull = {"id": su.id, "knot": k0, "start_mm": _screen_to_sheet_plane(pos).distance_to(k0),
		"tightness": su.tightness, "locked": su.locked, "n": 0.0, "ticks": 0, "drawn": 0.0}
	_move_pull(pos)
	return true


func _move_pull(pos: Vector2) -> void:
	var id: int = _pull.id
	var su := _suture_of(id)
	if su.is_empty():  # it snapped
		_end_pull(true)
		return
	var finger := _screen_to_sheet_plane(pos)
	sheet.set_thread_hold(id, finger, LIFT_MM)
	var drawn := maxf(0.0, finger.distance_to(_pull.knot) - _pull.start_mm)
	sheet.set_suture_drawn(id, drawn)
	_pull.drawn = drawn
	var n: float = su.tension_n  # (a frame behind: the skin answers as it settles)
	_pull.n = n
	# A tick in the hand for every half newton (either way).
	var ticks := int(n / 0.5)
	if ticks != _pull.ticks:
		_haptic(8)
	_pull.ticks = ticks
	# The moment the wound edges meet: worth feeling, and marked on the gauge.
	if not _edges_met.has(id) and su.lip_gap_mm >= 0.0 and su.lip_gap_mm < 0.2:
		_edges_met[id] = maxf(n, su.tension_n)
		_haptic(35)


## The finger lets go of the thread. Cancelled (it became a two-finger
## gesture): the grab is taken back, by clearing the pull with
## set_suture_pull(id, 0.0) and restoring the tightness from before it.
func _end_pull(cancelled: bool) -> void:
	var id: int = _pull.get("id", -1)
	var before: float = _pull.get("tightness", 0.0)
	var locked_before: bool = _pull.get("locked", false)
	_pull_touch = -1
	_pull = {}
	if id < 0:
		return
	sheet.release_thread_hold(id)
	if _suture_of(id).is_empty():
		return  # snapped (the toast says so)
	if cancelled:
		sheet.set_suture_pull(id, 0.0)
		sheet.release_suture_pull(id)
		sheet.set_suture_tightness(id, before)
		return
	sheet.release_suture_pull(id)  # the knot keeps what the pull gained
	var su := _suture_of(id)
	if su.tightness <= before + 1e-6:
		return  # let go without pulling: nothing changed
	_history.append({"kind": "suture_pull", "id": id, "tightness": before, "locked": locked_before})
	var th := _thread_of(id)
	var at: Vector3 = th.knot if not th.is_empty() else (su.a + su.b) * 0.5
	if not su.locked:
		sheet.lock_suture(id)  # tied off: the two locking throws, square
		fx.tie_pulse(at)
		_haptic(25)
		_status = "Knot tied at %.2f N. Take hold of the knot again to pull it tighter." % su.tension_n
	else:
		fx.tie_pulse(at, 0.0, Color(0.6, 0.85, 1.0))
		_status = "Pulled tighter: %.2f N." % su.tension_n


## What the overlay needs to draw the selected stitch's handle and tension
## gauge; {} when there is none.
func _stitch_ui(su: Dictionary) -> Dictionary:
	if su.is_empty():
		return {}
	var holding: bool = _pull_touch != -1 and _pull.get("id", -1) == su.id
	return {"id": su.id, "tied": su.locked, "holding": holding,
		"tightening": holding and _pull.get("drawn", 0.0) > 0.0,
		"n": _pull.get("n", 0.0) if holding else 0.0,
		"max_n": _max_pull(su), "strength": su.strength_n, "tension": su.tension_n,
		"gap": su.lip_gap_mm, "loop_kpa": su.loop_stress_kpa, "met": _edges_met.get(su.id, -1.0)}


## A short buzz on phones (and in browsers that allow it); nothing on desktop.
func _haptic(ms: int) -> void:
	Input.vibrate_handheld(ms)


func _select_suture(id: int) -> void:
	_selected_suture = id
	overlay.selected_suture = id
	if id >= 0:
		for su in sheet.get_suture_info():
			if su.id == id:
				# The selected suture's thread becomes the one for new
				# sutures too: what the strip shows is what you get.
				sheet.suture_thread = su.thread
				panel.show_thread(su.thread)


## Cut the selected suture out (undo ties it again).
func _cut_selected_suture() -> void:
	if _selected_suture < 0:
		return
	if sheet.remove_suture(_selected_suture):
		_history.append({"kind": "suture_cut", "id": _selected_suture})
		_status = "Suture #%d cut." % _selected_suture
	_select_suture(-1)


func _on_suture_snapped(id: int, a: Vector3, b: Vector3, tension_n: float, thread: int) -> void:
	if scenario != null:
		scenario.snapped += 1
	overlay.add_snap(a, b, "SNAPPED %d-0 at %.1f N" % [thread, tension_n])
	fx.snap(a, b)
	_status = "Suture #%d (%d-0) snapped: thread tension %.1f N, over its %.1f N strength." % [
		id, thread, tension_n, SkinSheet.thread_strength(thread)]
	if id == _selected_suture:
		_select_suture(-1)
	_haptic(120)


## A small Cut button that floats next to the selected suture, so it can be
## cut out without going to the results card (handy on touch).
func _build_suture_buttons() -> void:
	_suture_buttons = HBoxContainer.new()
	_suture_buttons.add_theme_constant_override("separation", 4)
	for spec in [["", "Cut the suture [Del]", 0]]:
		var b := Button.new()
		b.text = spec[0]
		b.tooltip_text = spec[1]
		b.custom_minimum_size = Vector2(Style.TOUCH, Style.TOUCH)
		b.add_theme_font_size_override("font_size", 20)
		b.focus_mode = Control.FOCUS_NONE  # keep keyboard shortcuts working
		if spec[2] == 0:
			b.icon = Style.icon("scissors")
			b.expand_icon = true
			b.add_theme_constant_override("icon_max_width", 20)
		b.pressed.connect(_cut_selected_suture)
		_suture_buttons.add_child(b)
	_suture_buttons.visible = false
	ui.add_child(_suture_buttons)  # inside the UI: it gets the app's look


func _place_suture_buttons(su: Dictionary) -> void:
	# Not while the thread is held (the gauge owns that space).
	_suture_buttons.visible = not su.is_empty() and _pull_touch == -1
	if not _suture_buttons.visible:
		return
	var a := camera.unproject_position(su.a)
	var b := camera.unproject_position(su.b)
	# Just past one end of the thread, in line with it: neighbouring sutures
	# sit side by side along the wound, so this spot is usually clear. The
	# left end, or the entry while the stitch is loose: its thread is taken
	# hold of at the exit.
	var size := _suture_buttons.get_combined_minimum_size()
	var near := a if a.x <= b.x or not su.locked else b
	var far := b if near == a else a
	var dir := (near - far).normalized() if near.distance_to(far) > 1.0 else Vector2.LEFT
	var centre := near + dir * (22.0 + 0.5 * size.x)
	var anchor := centre - 0.5 * size
	var vp := get_viewport().get_visible_rect().size
	var fr := ui.free_rect()
	anchor.x = clampf(anchor.x, fr.position.x + 4.0, fr.end.x - size.x - 4.0)
	anchor.y = clampf(anchor.y, 4.0, vp.y - size.y - 4.0)
	_suture_buttons.position = anchor


## Back to the original skin, as when the app starts: everything done to it
## goes (incisions and excisions, flaps, sutures, undermining, lesions,
## markings, hooks, bleeding), the skin comes to rest, the view fits it.
## The tissue settings, look and view options stay.
func start_over(quiet := false) -> void:
	_cancel_all_touches()
	release_all_grabs()
	sheet.clear_sutures()
	sheet.clear_cuts()
	sheet.clear_undermining()
	sheet.clear_lesions()
	marks.clear()
	_cancel_plan_drawing()
	overlay.snaps.clear()
	_history.clear()
	_select_suture(-1)
	_blood = 0.0
	sheet.reset_simulation()
	_frame_sheet()
	if not quiet:
		_status = "Fresh skin: everything cleared."


## Start teaching case i (0-based, Scenario.list() order).
func start_scenario(i: int) -> void:
	var s := Scenario.make(i)
	if s == null:
		_status = "No such scenario."
		return
	s.start(self)


## The skin patch changed size (a scenario): the drape and the look's
## glued window follow.
func on_sheet_resized() -> void:
	_build_drape()
	apply_look(look.index)


## Called by Scenario.start once the skin and the lesion are ready.
func on_scenario_started(s: Scenario) -> void:
	scenario = s
	_margin_mm = s.margin_mm()
	panel.show_margin(_margin_mm)
	set_planning(true)
	_set_tool(Tool.MARGIN)
	ui.show_scenario(s)
	# Frame the skin beside the card, once the card has its size.
	await get_tree().process_frame
	_frame_sheet()
	_status = "%s: plan first (Plan), then operate." % s.title()


## Score the closure (Scenario.score) and show the report card.
func check_closure() -> void:
	if scenario == null:
		return
	var r := scenario.score(self)
	ui.scenario_card.show_report(r)
	_status = "%s: %d of 3 stars." % [scenario.title(), r.stars]


## Leave the teaching case (the skin stays as it is).
func end_scenario() -> void:
	scenario = null
	ui.show_scenario(null)
	_frame_sheet()


func _cancel_all_touches() -> void:
	if _tool_id != -1:
		_cancel_action(_tool_id)
	_tool_id = -1
	for id in _holds.keys() + _hold_pending.keys():
		_end_hold(id)
	_touches.clear()
	_kinds.clear()
	_pending.clear()
	_ignored.clear()
	_idle.clear()
	_leftover.clear()
	_nav_ids.clear()


## A press in the Grab tool: pick up the skin hook under the finger, or
## grab the skin with the forceps.
func _start_grab(index: int, pos: Vector2) -> void:
	var hook := _hook_at(pos)
	if hook != -1:
		_picked[index] = {"start": pos, "target": _world_of_grab(hook)}
		_grab_of[index] = hook
		return
	var id := _next_grab_id
	_next_grab_id += 1
	if sheet.grab(id, _screen_to_sheet_plane(pos)):
		_grab_of[index] = id
		_grab_still[id] = {"pos": pos, "t": Time.get_ticks_msec() / 1000.0}


func _move_grab(index: int, pos: Vector2) -> void:
	var id: int = _grab_of[index]
	if _picked.has(index):
		# Moving a hook: by as much as the finger moved (no jump to the finger).
		var p: Dictionary = _picked[index]
		sheet.move_grab(id, p.target + _screen_to_sheet_plane(pos) - _screen_to_sheet_plane(p.start))
		return
	sheet.move_grab(id, _screen_to_sheet_plane(pos))
	if _grab_still.has(id) and pos.distance_to(_grab_still[id].pos) > HOOK_STILL_PX:
		_grab_still[id] = {"pos": pos, "t": Time.get_ticks_msec() / 1000.0}  # moving: start again


## The finger lifts (or the touch turns into navigation: `cancelled`).
## A hooked grab stays; a tap on a hook lets it go.
func _end_grab(index: int, cancelled: bool, pos := Vector2.ZERO) -> void:
	if not _grab_of.has(index):
		return
	var id: int = _grab_of[index]
	_grab_of.erase(index)
	_grab_still.erase(id)
	if _picked.has(index):
		var start: Vector2 = _picked[index].start
		_picked.erase(index)
		if not cancelled and pos.distance_to(start) < TAP_PX:
			_release_hook(id)
			_status = "Skin hook removed."
		return
	if not cancelled and (hold_all or _hooks.has(id)):
		if not _hooks.has(id):
			fx.tie_pulse(_world_of_grab(id), 0.0, Color(0.95, 0.95, 1.0))
		_hooks[id] = true
		_status = "Skin hook set: it holds the skin there. Drag it to move it, tap it to let go."
		return
	sheet.release_grab(id)


func _release_hook(id: int) -> void:
	_hooks.erase(id)
	sheet.release_grab(id)


func release_all_grabs() -> void:
	if not _hooks.is_empty() or not _holds.is_empty():
		_status = "Skin hooks released." if _holds.is_empty() else "Skin let go."
	# Fingers holding the skin let go too, and do nothing until lifted.
	for id in _holds.keys() + _hold_pending.keys():
		_ignored[id] = true
	_holds.clear()
	_hold_pending.clear()
	_hooks.clear()
	_grab_still.clear()
	_picked.clear()
	_grab_of.clear()
	sheet.release_all_grabs()


## The skin hook whose holding point (where the finger left it) is under
## the screen point, or -1.
func _hook_at(pos: Vector2, radius := HOOK_PICK_PX) -> int:
	var best := -1
	var best_d := radius
	for g in sheet.get_grab_info():
		if not _hooks.has(g.id):
			continue
		var d := pos.distance_to(camera.unproject_position(g.target))
		if d < best_d:
			best_d = d
			best = g.id
	return best


## Each frame: a finger held still long enough turns its grab into a hook
## (marked now; it stays when the finger lifts). Progress feeds the
## overlay's filling ring.
func _update_hooks() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var progress := {}
	for id in _grab_still:
		var k: float = (now - _grab_still[id].t) / HOOK_HOLD_S
		if k >= 1.0 and not _hooks.has(id):
			_hooks[id] = true
			fx.tie_pulse(_world_of_grab(id), 0.0, Color(0.95, 0.95, 1.0))
		progress[id] = clampf(k, 0.0, 1.0)
	# Hooks gone from the solver (their skin cut away, or reset) are forgotten.
	var alive := {}
	for g in sheet.get_grab_info():
		alive[g.id] = true
	for id in _hooks.keys():
		if not alive.has(id):
			_hooks.erase(id)
	overlay.hooks = _hooks
	overlay.hook_progress = progress
	ui.show_hooks(_hooks.size())  # the top-bar button: any tool can let them go


func _world_of_grab(id: int) -> Vector3:
	for g in sheet.get_grab_info():
		if g.id == id:
			return g.target
	return Vector3.ZERO


## True if the screen point is over skin (not over an open wound or outside).
func _on_skin(screen_pos: Vector2) -> bool:
	return sheet.is_on_skin(_screen_to_sheet_plane(screen_pos))


## Undo the most recent cut or suture.
func _undo() -> void:
	if _history.is_empty():
		_status = "Nothing to undo."
		return
	var last: Dictionary = _history.pop_back()
	if last.kind == "cut":
		sheet.undo_cut()
		_status = "Incision undone."
	elif last.kind == "undermine":
		sheet.undo_undermine()
		_status = "Undermining undone."
	elif last.kind == "lesion":
		sheet.undo_lesion()
		_status = "Lesion removed."
	elif last.kind == "mark":
		marks.pop_back()
		_status = "Marking removed."
	elif last.kind == "mark_group":
		for _k in last.count:
			marks.pop_back()
		_status = "Planned flap removed."
	elif last.kind == "mark_erase":
		marks.insert(mini(last.index, marks.size()), last.mark)
		_status = "Marking restored."
	elif last.kind == "flap":
		sheet.undo_flap()
		_status = "Flap undone."
	elif last.kind == "excise":
		sheet.undo_excise()
		if last.with_cut:
			sheet.undo_cut()
		_status = "Excision undone."
	elif last.kind == "suture_pull":
		if not sheet.set_suture_tightness(last.id, last.tightness):
			_undo()  # it snapped or was cut since: undo the step before
			return
		# Untie the locking throws laid when it was let go (none if it was
		# already tied then).
		if not last.locked:
			sheet.unlock_suture(last.id)
		_select_suture(last.id)
		_status = "Pull undone: the knot is as loose as before."
	elif last.kind == "suture_cut":
		if sheet.restore_suture(last.id):
			_select_suture(last.id)
			_status = "Suture #%d tied again." % last.id
		else:
			_status = "That suture's skin is gone; nothing to tie."
	else:
		if not sheet.remove_suture(last.id):
			# It snapped since: nothing left to remove, undo the step before.
			_undo()
			return
		if last.id == _selected_suture:
			_select_suture(-1)
		_status = "Suture removed."


## Turn a screen position into the 3D point on the sheet's plane under it:
## cast a ray from the camera through that pixel and intersect it with the
## horizontal plane y = 0 that the sheet lies in.
func _screen_to_sheet_plane(screen_pos: Vector2) -> Vector3:
	var origin := camera.project_ray_origin(screen_pos)
	var direction := camera.project_ray_normal(screen_pos)
	var hit = Plane(Vector3.UP, 0.0).intersects_ray(origin, direction)
	return hit if hit != null else origin


func _process(delta: float) -> void:
	Prof.begin("main")
	_flush_moves()
	_arm_holds()
	# Contacts the system took away without a release (Windows: capture lost).
	for lost in pointers.take_lost():
		var id: int = MOUSE_ID if lost.mouse else int(lost.id)
		_log_contact("lost", id)
		_contact_cancel(id)
	if _cut_touch != -1:
		Prof.begin("live cut")
		if _touches.has(_cut_touch) and _touches[_cut_touch] != _spark_at:
			_spark_at = _touches[_cut_touch]
			fx.cut_spark(_screen_to_sheet_plane(_spark_at))
		_cut_live_piece(false)  # at most one re-mesh per frame
		# The drawn tail starts at the incision's tip, wherever the skin took it.
		if not is_nan(_cut_tip_rest.x) and _cut_path.size() > 0:
			var now: Dictionary = sheet.rest_point_now(_cut_tip_rest)
			if not now.is_empty():
				_cut_path[0] = now.world
		_show_cut_path()
		Prof.end("live cut")
	Prof.begin("bleed+hooks")
	_update_bleeding(delta)
	_update_hooks()
	_show_contacts()
	Prof.end("bleed+hooks")
	var s: Dictionary = sheet.get_step_info()
	Prof.begin("sutures panel")
	var selected := _selected_info()
	overlay.stitch = _stitch_ui(selected)
	ui.results.show_selected_suture(selected)
	ui.set_tool_busy(_tool_id != -1)
	_place_suture_buttons(selected)
	Prof.end("sutures panel")
	Prof.begin("panels")
	# Lesion, flap and contact read-outs change only with the skin: skip
	# them while it is at rest (SkinSheet's render version unchanged).
	var version := sheet.get_render_version()
	if version != _panels_version:
		_panels_version = version
		_lesions = sheet.get_lesion_info()
		ui.results.show_lesions(_lesions)
		look.set_lesions(_lesions)
	# These are numbers to read, and searching the mesh for them takes several
	# milliseconds with a flap raised: ten times a second is enough while the
	# skin moves, and once more when it comes to rest.
	var now := Time.get_ticks_msec()
	if version != _numbers_version and (s.converged or now - _numbers_ms >= 100):
		_numbers_version = version
		_numbers_ms = now
		ui.results.show_contact(sheet.get_contact_info())
		var flaps := sheet.get_flap_info()
		ui.results.show_flaps(flaps)
		panel.show_flap_count(flaps.size())
	var lesions := _lesions
	Prof.end("panels")
	Prof.begin("hint+stats")
	overlay.show_tension_lines = ui.show_tension_lines
	overlay.show_suture_dots = ui.show_suture_dots
	overlay.show_measurements = ui.show_measurements
	ui.set_status(s.converged, s.stalled)
	ui.set_undo_enabled(not _history.is_empty())
	ui.set_hint(_hint(selected, lesions))
	var flags := ""
	if s.projected:
		flags += " projected"
	if s.regularized:
		flags += " regularized"
	ui.set_stats("%s\n%d vertices, %d triangles, %d incisions, %d sutures\n" % [
			sheet.get_solver_info(), sheet.get_vertex_count(), sheet.get_triangle_count(),
			sheet.get_cut_count(), sheet.get_suture_count()] \
		+ "%s: %d it/frame, %.2f ms (+ mesh %.2f ms), residual %s N%s\n" % [
			"at rest" if s.converged else "solving", s.iterations, s.step_ms, s.mesh_ms, _sci(s.residual), flags] \
		+ "energy %.3f N·mm, area ratio %.2f–%.2f, grabs %d\n" % [
			s.energy, s.min_area_ratio, s.max_area_ratio, s.grabs] \
		+ _render_stats())
	Prof.end("hint+stats")
	Prof.end("main")


## The pen or mouse hovers (no button): the tool is previewed at the tip.
## A hold the system cancelled just before the pen arrived: say why, once.
func _explain_lost_hold() -> void:
	if Time.get_ticks_msec() / 1000.0 - _hold_lost_at > 0.5:
		return
	_hold_lost_explained = true
	if _input_log:
		_log("a hold was cancelled as the pen came near: said why")
	ui.toast("The system let go of your finger as the pen came near (palm rejection). " \
		+ "Hold, tap Pin, then use the pen; or turn off \"Ignore touch input when I'm using my pen\" " \
		+ "in Windows' pen settings.", "warn")


func _hover(pos: Vector2) -> void:
	if _over_ui(pos):
		_hover_pos = Vector2(-1, -1)
		return
	_hover_pos = pos
	_hover_t = Time.get_ticks_msec() / 1000.0


## What the overlay draws for the fingers (hold, pan / pinch, resting) and
## the hover preview; the dock's Pin and Release follow the holds.
func _show_contacts() -> void:
	var contacts: Array = []
	for id in _touches:
		if _kinds.get(id) != PointerInput.Kind.FINGER or id == _tool_id:
			continue  # (the tool draws its own feedback)
		var role := "rest"
		if _holds.has(id):
			role = "hold"
		elif _hold_pending.has(id):
			role = "arming"
		elif id in _nav_ids:
			role = "nav"
		var c := {"pos": _touches[id], "role": role}
		if role == "arming":
			c.k = clampf((Time.get_ticks_msec() / 1000.0 - _hold_pending[id].t) / HOLD_ARM_S, 0.0, 1.0)
		contacts.append(c)
	overlay.contacts = contacts
	overlay.hover = _hover_preview()
	ui.show_holds(_holds.size())


## The tool at the hovering pen's tip: where the blade or needle would go in
## (red when off the skin), the brush, forceps or eraser size, the marker's
## nib, or the thread's end it would take hold of. Fades out once the pen
## has been still for HOVER_HOLD_S (a pen leaving the screen sends nothing).
func _hover_preview() -> Dictionary:
	if _hover_pos.x < 0.0 or _tool_id != -1:
		return {}
	var age := Time.get_ticks_msec() / 1000.0 - _hover_t
	var alpha := clampf(1.0 - (age - HOVER_HOLD_S) / HOVER_FADE_S, 0.0, 1.0)
	if alpha <= 0.0:
		return {}
	var key := [_hover_pos, camera.position, camera.size, sheet.get_render_version()]
	if key != _hover_key:
		_hover_key = key
		_hover_on_skin = _on_skin(_hover_pos)
	var px_mm := get_viewport().get_visible_rect().size.y / camera.size
	var h := {"pos": _hover_pos, "alpha": alpha, "ok": _hover_on_skin, "kind": "cross", "r": 0.0}
	if _pen_inverted or pointers.eraser():
		h.kind = "eraser"
		h.r = PICK_PX
		return h
	if tool == Tool.CUT or (Input.is_key_pressed(KEY_SHIFT) and not is_planning()):
		h.kind = "blade"
	elif tool == Tool.SUTURE:
		var handle := _thread_handle_near(_hover_pos)
		if handle.x >= 0.0:
			h.kind = "handle"
			h.pos = handle
		else:
			h.kind = "needle"
	elif tool == Tool.UNDERMINE:
		h.kind = "brush"
		h.r = sheet.undermine_radius * px_mm
	elif tool == Tool.GRAB:
		var hook := _hook_at(_hover_pos)
		if hook != -1:
			h.kind = "hook"
			h.pos = camera.unproject_position(_world_of_grab(hook))
		else:
			h.kind = "forceps"
			h.r = sheet.grab_radius * px_mm
	elif tool == Tool.LESION:
		h.kind = "lesion"
		h.r = 0.5 * sheet.lesion_diameter * px_mm
	elif tool == Tool.ERASE:
		h.kind = "eraser"
		h.r = PICK_PX
	elif tool == Tool.MARK or tool == Tool.MARGIN or tool in SHAPE_TOOLS:
		h.kind = "nib"
		h.color = ContextPanel.PEN_COLORS[_pen_color]
	return h


## The selected stitch's thread end or knot within reach of `pos` (where a
## press would take hold of the thread: _try_start_pull), or (-1, -1).
func _thread_handle_near(pos: Vector2) -> Vector2:
	var su := _selected_info()
	if su.is_empty():
		return Vector2(-1, -1)
	var th := _thread_of(su.id)
	if th.is_empty():
		return Vector2(-1, -1)
	for p in [th.tail_end, th.knot]:
		var s := camera.unproject_position(p)
		if pos.distance_to(s) <= HANDLE_PX:
			return s
	return Vector2(-1, -1)


## Frame rate and where the time goes: CPU (scripts + solver + building the
## mesh) and GPU (drawing). The GPU time comes from timer queries, which
## some browsers do not offer (then it shows "n/a").
func _render_stats() -> String:
	var vp := get_viewport().get_viewport_rid()
	if not _measuring:
		RenderingServer.viewport_set_measure_render_time(vp, true)
		_measuring = true
	var gpu := RenderingServer.viewport_get_measured_render_time_gpu(vp)
	var cpu := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	return "%d fps, frame CPU %.1f ms, GPU %s, %s px" % [
		Engine.get_frames_per_second(), cpu, "%.2f ms" % gpu if gpu > 0.0 else "n/a",
		"%dx%d" % [get_viewport().get_texture().get_width(), get_viewport().get_texture().get_height()]]


## Blood comes out of open incisions over about 15 s and stays (no
## physics: a level the looks' shaders turn into ooze and pooling). Fresh
## blood is bright; it darkens over the half minute after the last cut.
func _update_bleeding(delta: float) -> void:
	var w: Dictionary = sheet.get_wound_info()
	if w.has_cuts:
		_blood = minf(1.0, _blood + delta / 15.0)
	else:
		_blood = 0.0
	var fresh := exp(-float(w.since_cut_s) / 30.0)
	look.update_wound(_blood if ui.bleeding else 0.0, fresh)


## What to do next, in one line, for the current tool and state.
func _hint(selected: Dictionary, lesions: Array) -> String:
	match tool:
		Tool.GRAB:
			if not _picked.is_empty():
				return "Move the hook; let go and it holds there. A tap lets it go."
			if not _grab_of.is_empty():
				return "Let go to release, or hold still for a moment to set a skin hook."
			if not _hooks.is_empty():
				return "Skin hooks hold the skin (also while you suture). Drag a hook to move it, tap it to let go."
			return "Drag the skin with the forceps. Hold still for a moment to leave a skin hook."
		Tool.CUT:
			return "Draw an incision: the skin opens behind the blade as you go."
		Tool.SUTURE:
			if _pull_touch != -1:
				if not selected.is_empty() and selected.locked:
					return "Pull further to tighten; it eases back only to the tension already tied. Let go to keep it."
				return "Pull away to tighten, move back to ease off. Let go to tie the knot at this tension."
			if not selected.is_empty():
				if not selected.locked:
					return "Drag the thread's end (ring) or its knot away from the wound to tighten; let go to tie the knot."
				return "Stitch #%d: knot tied. Drag its knot to pull tighter; scissors cut it out; tap elsewhere to deselect." % selected.id
			if sheet.get_cut_count() == 0 and sheet.get_flap_count() == 0:
				return "Make an incision first (Cut tool), then suture it here."
			return "Press at the needle entry, drag across the wound, lift at the exit."
		Tool.UNDERMINE:
			return "Paint over the skin to free it from the tissue below."
		Tool.LESION:
			return "Tap on the skin to mark a lesion."
		Tool.EXCISE:
			if lesions.is_empty():
				return "Drag tip to tip to design an ellipse. (Mark a lesion first to check the margins.)"
			return "Drag across the lesion from one tip of the ellipse to the other, along the tension lines."
		Tool.FLAP:
			if sheet.flap_type == 10:
				return "Z-plasty: drag along the scar (the central limb)."
			if lesions.is_empty():
				return "Mark a lesion first (Plan → Lesion), then drag outward from it."
			if sheet.get_flap_count() > 0:
				return "Flap raised: 'Tie key sutures' lays its key sutures; tighten and tie each one with the Suture tool."
			if sheet.flap_type == 4:
				return "A-T: drag from the lesion towards the line the T's bar should lie in."
			return "Drag from the lesion outward, towards where the flap should come from."
		Tool.MARK:
			return "Draw freehand on the skin. The markings move with it."
		Tool.LINE:
			return "Drag to draw a straight line."
		Tool.RECT:
			return "Drag from one corner to the opposite one."
		Tool.CIRCLE:
			return "Drag from the centre outward."
		Tool.RULER:
			return "Drag to measure."
		Tool.ANGLE:
			if not _angle_pending.is_empty():
				return "Now drag the second arm (start anywhere). Esc cancels."
			return "Drag the first arm out from the corner."
		Tool.ERASE:
			return "Tap a marking, or rub across several, to erase them."
		Tool.MARGIN:
			if lesions.is_empty():
				return "Mark a lesion first (Lesion tool), then tap it here."
			return "Tap a lesion for a %.0f mm margin, or drag outward from it." % _margin_mm
	return ""


## Compact scientific notation, e.g. 1.2e-14 (GDScript's % has no %e).
func _sci(x: float) -> String:
	if x == 0.0:
		return "0"
	var exponent := floori(log(absf(x)) / log(10.0))
	return "%.1fe%d" % [x / pow(10.0, exponent), exponent]


## An orthographic camera's `size` is the visible *height* in world units (mm).
## Fit the sheet into the part of the window not covered by the tool rail and strip,
## then slide the camera right so the sheet is centred in that free area.
func _frame_sheet() -> void:
	var vp := get_viewport().get_visible_rect().size
	var fr := ui.frame_rect()
	var free_width := fr.size.x
	# Fit both ways: the sheet's height in the free height, its width in the
	# free width (camera.size is the height of the whole window, in mm).
	var margin: float = look.frame_margin if look != null else 1.3
	camera.size = maxf(sheet.height * vp.y / fr.size.y, sheet.width * vp.y / free_width) * margin
	_fit_size = camera.size
	var mm_per_px := camera.size / vp.y
	# Put the sheet's centre (world 0, 0) in the middle of the free area:
	# a world point x shows at screen x = vp.x / 2 + (x - camera.x) / mm_per_px,
	# and z likewise downwards.
	camera.position.x = (0.5 * vp.x - fr.get_center().x) * mm_per_px
	camera.position.z = (0.5 * vp.y - fr.get_center().y) * mm_per_px


func _selected_info() -> Dictionary:
	if _selected_suture < 0:
		return {}
	for su in sheet.get_suture_info():
		if su.id == _selected_suture:
			return su
	_select_suture(-1)  # it disappeared (e.g. its skin was re-meshed away)
	return {}


## Paint from the previous brush position to this one. Godot merges drag
## events ("accumulated input": one per frame), so a quick stroke arrives as
## a few far-apart points; stamping only those would leave gaps. Instead,
## stamps are laid every quarter radius along the way.
func _paint_undermining(screen_pos: Vector2) -> void:
	var radius_px := sheet.undermine_radius * get_viewport().get_visible_rect().size.y / camera.size
	overlay.brush_pos = screen_pos
	overlay.brush_radius_px = radius_px
	var from := screen_pos if _undermine_new else _last_paint_pos
	var spacing := maxf(2.0, 0.25 * radius_px)
	var steps := maxi(1, ceili(from.distance_to(screen_pos) / spacing))
	for k in range(1 if not _undermine_new else 0, steps + 1):
		var p := from.lerp(screen_pos, float(k) / steps)
		if sheet.undermine_at(_screen_to_sheet_plane(p), _undermine_new):
			_undermine_new = false
	_last_paint_pos = screen_pos


## Show the fusiform excision that releasing here would cut.
func _preview_excision(screen_pos: Vector2) -> void:
	if screen_pos.distance_to(_excise_start) < TAP_PX:
		overlay.excise_outline = PackedVector2Array()
		return
	var pts := PackedVector2Array()
	for p in sheet.get_fusiform_outline(_screen_to_sheet_plane(_excise_start), _screen_to_sheet_plane(screen_pos)):
		pts.append(camera.unproject_position(p))
	overlay.excise_outline = pts


## While dragging with the Flap tool: preview the design (screen space).
func _preview_flap(screen_pos: Vector2) -> void:
	if screen_pos.distance_to(_flap_start) < TAP_PX:
		overlay.flap_preview = {}
		return
	var d: Dictionary = sheet.get_flap_preview(_screen_to_sheet_plane(_flap_start),
		_screen_to_sheet_plane(screen_pos))
	if not d.valid:
		overlay.flap_preview = {}
		return
	var screen := func(pts: PackedVector3Array) -> PackedVector2Array:
		var out := PackedVector2Array()
		for p in pts:
			out.append(camera.unproject_position(p))
		return out
	var all := func(list: Array) -> Array:
		var out: Array = []
		for p in list:
			out.append(screen.call(p))
		return out
	overlay.flap_preview = {
		"defect": screen.call(d.defect), "flaps": all.call(d.flaps), "bases": all.call(d.bases),
		"burow": all.call(d.burow), "incisions": all.call(d.incisions),
		"key_sutures": all.call(d.key_sutures), "text": _flap_text(d),
	}


## One line describing a flap design (preview or made).
func _flap_text(d: Dictionary) -> String:
	var kind: int = d.type
	var name: String = FlapCatalog.by_type(kind).name
	match kind:
		0, 3:
			return "%s · %.0f mm defect · %.1f : 1" % [name, d.diameter_mm, d.ratio]
		1, 7:
			return "%s · %.0f mm defect · arc %.1f x width · turns %.0f°" % [name, d.diameter_mm, d.ratio, d.turn_deg]
		10:
			return "%s · +%.0f%% length" % [name, d.lengthening * 100.0]
		2, 8, 9:
			return "%s · %.0f mm defect · turns %.0f°" % [name, d.diameter_mm, d.turn_deg]
	return "%s · %.0f mm defect" % [name, d.diameter_mm]


## Release of the flap gesture: cut it, remove the defect, undermine. Or,
## with "Plan with the marker", draw the design on the skin instead.
func _commit_flap(end: Vector2) -> void:
	_flap_touch = -1
	overlay.flap_preview = {}
	if end.distance_to(_flap_start) < TAP_PX:
		_status = "Flap: drag from the lesion outward, towards where the flap should come from."
		return
	var a := _screen_to_sheet_plane(_flap_start)
	var b := _screen_to_sheet_plane(end)
	if panel.flap_plan_only or sheet.flap_type == 10:
		# (The Z-plasty is always planned: its two flaps cross over each
		# other, which a flat sheet cannot do. See FlapCatalog.)
		_plan_flap(a, b)
		return
	var result := sheet.make_flap(a, b)
	if result == 1:
		_history.append({"kind": "flap"})
		fx.big_pulse(a)
		_status = "Flap raised and undermined. 'Tie key sutures' lays its key sutures, ready to tighten. " \
			+ _lesion_summary()
	elif result == 0:
		_status = "No flap: start on the skin, and keep the design on the sheet."
	else:
		_status = "No flap: the defect's outline did not close (too near the edge of the sheet?)."


## Draw a flap design with the marker: incisions in violet, key sutures in
## blue. One undo step.
func _plan_flap(a: Vector3, b: Vector3) -> void:
	var d: Dictionary = sheet.get_flap_design_rest(a, b)
	if d.is_empty():
		_status = "No plan: start on the skin."
		return
	var n := 0
	for line in d.cuts:
		marks.append({"kind": "pen", "rest": line, "color": 0, "style": 0})
		n += 1
	for k in d.key_sutures:
		marks.append({"kind": "line", "rest": k, "color": 1, "style": 1})  # dashed: not a cut
		n += 1
	_history.append({"kind": "mark_group", "count": n})
	_status = "Flap planned on the skin: violet = cut, blue = key sutures. Cut along it, then excise the defect."


## Lay the last flap's key sutures (the Suture strip's thread) as loose first
## throws, for tightening and locking by hand with the Suture tool.
func _tie_key_sutures() -> void:
	if sheet.get_flap_count() == 0:
		_status = "Make a flap first (Flap tool)."
		return
	var ids: Array = sheet.tie_key_sutures(0.0, true)
	for id in ids:
		_history.append({"kind": "suture", "id": id})
	var k := 0
	for su in sheet.get_suture_info():
		if ids.has(su.id):
			fx.tie_pulse((su.a + su.b) * 0.5, 0.12 * k)
			k += 1
	_status = "%d key sutures laid (%d-0), loose: tighten and tie each with the Suture tool." % [
		ids.size(), sheet.suture_thread]
	_set_tool(Tool.SUTURE)
	if not ids.is_empty():
		_select_suture(ids[0])


## Pen: add the point under the finger to the stroke (rest coordinates, so
## the line belongs to the tissue and follows it as it moves).
func _extend_mark(screen_pos: Vector2) -> void:
	if not _mark_screen.is_empty() and screen_pos.distance_to(_mark_screen[_mark_screen.size() - 1]) < CUT_SAMPLE_PX:
		return
	var X: Vector2 = sheet.to_rest(_screen_to_sheet_plane(screen_pos))
	if is_nan(X.x):
		return  # not over skin
	_mark_rest.append(X)
	_mark_screen.append(screen_pos)
	_mark_pressures.append(_pressure.get(_mark_touch, -1.0))
	overlay.pen_path = _mark_screen
	overlay.pen_color = ContextPanel.PEN_COLORS[_pen_color]
	overlay.pen_weight = _mark_weight()


## The marker line's weight from the pen's pressure (Pen strip switch):
## pressing harder draws a bolder line, 0.6 to 1.8 times the usual. Only a
## pressure that changes along the stroke counts: a mouse reports a constant
## (or none), so its lines keep the usual weight.
func _mark_weight() -> float:
	if not pressure_width:
		return 1.0
	var lo := INF
	var hi := -INF
	var sum := 0.0
	var n := 0
	for p in _mark_pressures:
		if p < 0.0:
			continue  # no reading (the press itself)
		lo = minf(lo, p)
		hi = maxf(hi, p)
		sum += p
		n += 1
	if n < 3 or hi - lo < 0.05:
		return 1.0
	return lerpf(0.6, 1.8, clampf(sum / n, 0.0, 1.0))


func _commit_mark(end: Vector2) -> void:
	_mark_touch = -1
	if end.distance_to(_mark_start) < TAP_PX:
		overlay.pen_path = PackedVector2Array()
		return  # a tap draws nothing (erase with the Erase tool)
	_extend_mark(end)
	# Only now: _extend_mark sets the preview again. (Cleared before it, a
	# ghost of every stroke stayed frozen on screen, not following the skin.)
	overlay.pen_path = PackedVector2Array()
	if _mark_rest.size() >= 2:
		var m := {"kind": "pen", "rest": _mark_rest, "color": _pen_color, "style": _line_style}
		var weight := _mark_weight()
		if weight != 1.0:
			m.weight = weight
		_add_mark(m)


func _add_mark(m: Dictionary) -> void:
	marks.append(m)
	_history.append({"kind": "mark"})


## Erase tool: erase the marking under the finger (undoable). Called for the
## press and for every move, so rubbing across several erases them all.
func _erase_mark_at(screen_pos: Vector2) -> void:
	var shown: Array = overlay.marks_on_screen()  # same order as marks
	for i in range(mini(marks.size(), shown.size()) - 1, -1, -1):
		for pts in shown[i].pieces:
			for k in range(pts.size() - 1):
				var q := Geometry2D.get_closest_point_to_segment(screen_pos, pts[k], pts[k + 1])
				if q.distance_to(screen_pos) < PICK_PX:
					_history.append({"kind": "mark_erase", "mark": marks[i], "index": i})
					marks.remove_at(i)
					_status = "Marking erased."
					return


# --- Plan: shapes (line, rectangle, circle, ruler, angle) -------------------
# Built in rest (tissue) coordinates from the drag's two ends, so a 10 mm
# square is 10 mm of skin as it is at rest, wherever the skin has been
# pulled. While dragging, the shape is previewed exactly as it will be drawn.

const SNAP_STEP_DEG := 15.0
const SNAP_WITHIN_DEG := 3.0
const CIRCLE_SEGMENTS := 64
const MIN_SHAPE_MM := 0.5  # smaller is a tap: nothing is drawn


func _start_shape(index: int, pos: Vector2) -> void:
	if tool == Tool.ANGLE and not _angle_pending.is_empty():
		# The second arm comes out of the corner, wherever the finger starts:
		# no need to hit the corner exactly.
		_shape_touch = index
		_shape_start = _angle_pending.v
		_shape_end = _angle_pending.a
		_update_shape(pos)
		return
	var X: Vector2 = sheet.to_rest(_screen_to_sheet_plane(pos))
	if is_nan(X.x):
		_status = "Start on the skin."
		return
	_shape_touch = index
	_shape_start = X
	_shape_end = X
	_update_shape(pos)


func _update_shape(pos: Vector2) -> void:
	var E: Vector2 = sheet.to_rest(_screen_to_sheet_plane(pos))
	if not is_nan(E.x):
		_shape_end = E  # off the skin: keep the last end over skin
	overlay.plan_preview = _shape_mark()


## The shape from _shape_start to _shape_end, as a marking.
func _shape_mark() -> Dictionary:
	var S := _shape_start
	var E := _shape_end
	var m := {"color": _pen_color, "style": _line_style}
	match tool:
		Tool.LINE, Tool.RULER:
			if _snap:
				E = _snapped(S, E, 0.0)
			m.kind = "line" if tool == Tool.LINE else "ruler"
			m.rest = PackedVector2Array([S, E])
			if tool == Tool.LINE:
				m.preview_label = "%.1f mm" % S.distance_to(E)
		Tool.RECT:
			m.kind = "rect"
			m.rest = PackedVector2Array([S, Vector2(E.x, S.y), E, Vector2(S.x, E.y), S])
			m.preview_label = "%.1f × %.1f mm" % [absf(E.x - S.x), absf(E.y - S.y)]
		Tool.CIRCLE:
			m.kind = "circle"
			var r := S.distance_to(E)
			var ring := PackedVector2Array()
			for k in CIRCLE_SEGMENTS + 1:
				ring.append(S + r * Vector2.from_angle(TAU * k / CIRCLE_SEGMENTS))
			m.rest = ring
			m.preview_label = "⌀ %.1f mm" % (2.0 * r)
		Tool.ANGLE:
			if _angle_pending.is_empty():  # the first arm, out of the corner S
				if _snap:
					E = _snapped(S, E, 0.0)
				m.kind = "line"
				m.rest = PackedVector2Array([S, E])
			else:  # the second arm: the angle between the arms snaps
				var v: Vector2 = _angle_pending.v
				var a: Vector2 = _angle_pending.a
				if _snap:
					E = _snapped(v, E, rad_to_deg((a - v).angle()))
				m.kind = "angle"
				m.rest = PackedVector2Array([a, v, E])
	return m


## E moved round S onto the nearest 15 degree step (counted from base_deg),
## if it is within 3 degrees of one; the length is kept.
func _snapped(S: Vector2, E: Vector2, base_deg: float) -> Vector2:
	var d := E - S
	if d.length() < 1e-6:
		return E
	var rel := wrapf(rad_to_deg(d.angle()) - base_deg, -180.0, 180.0)
	var step := roundf(rel / SNAP_STEP_DEG) * SNAP_STEP_DEG
	if absf(rel - step) > SNAP_WITHIN_DEG:
		return E
	return S + d.length() * Vector2.from_angle(deg_to_rad(step + base_deg))


func _commit_shape(pos: Vector2) -> void:
	_update_shape(pos)
	_shape_touch = -1
	var m: Dictionary = overlay.plan_preview
	overlay.plan_preview = {}
	if m.is_empty():
		return
	var r: PackedVector2Array = m.rest
	var extent := Rect2(r[0], Vector2.ZERO)
	for p in r:
		extent = extent.expand(p)
	if tool == Tool.ANGLE and not _angle_pending.is_empty():
		var v: Vector2 = _angle_pending.v
		if r[2].distance_to(v) < MIN_SHAPE_MM:
			_show_pending_angle()  # a tap: still waiting for the second arm
			return
		_angle_pending = {}
	elif extent.size.length() < MIN_SHAPE_MM:
		return  # a tap
	elif tool == Tool.ANGLE:
		# First arm done: wait for the second.
		_angle_pending = {"v": r[0], "a": r[1]}
		_show_pending_angle()
		return
	m.erase("preview_label")
	_add_mark(m)


# --- Plan: lesion margins -------------------------------------------------

## The lesion under a screen point (a little beyond its edge counts), or {}.
func _lesion_at(pos: Vector2) -> Dictionary:
	var X: Vector2 = sheet.to_rest(_screen_to_sheet_plane(pos))
	if is_nan(X.x):
		return {}
	var best := {}
	var best_d := INF
	for l in _lesions:
		var d: float = X.distance_to(l.centre) - l.radius
		if d < maxf(1.5, 0.25 * l.radius) and d < best_d:
			best = l
			best_d = d
	return best


func _start_margin(index: int, pos: Vector2) -> void:
	_margin_lesion = _lesion_at(pos)
	if _margin_lesion.is_empty():
		_status = "Tap a lesion (mark one with the Lesion tool)."
		return
	_margin_touch = index
	_margin_start = pos
	overlay.plan_preview = _margin_mark(_margin_mm)


## Dragging: the margin reaches the finger (0.5 mm steps).
func _update_margin(pos: Vector2) -> void:
	if pos.distance_to(_margin_start) < TAP_PX:
		overlay.plan_preview = _margin_mark(_margin_mm)
		return
	var X: Vector2 = sheet.to_rest(_screen_to_sheet_plane(pos))
	if is_nan(X.x):
		return
	var m := maxf(0.5, snappedf(X.distance_to(_margin_lesion.centre) - _margin_lesion.radius, 0.5))
	overlay.plan_preview = _margin_mark(m)


func _commit_margin(pos: Vector2) -> void:
	_update_margin(pos)
	_margin_touch = -1
	var m: Dictionary = overlay.plan_preview
	overlay.plan_preview = {}
	if m.is_empty():
		return
	m.erase("preview_label")
	_add_mark(m)
	_status = "Margin %.1f mm drawn." % m.margin


## A circle `mm` outside the lesion's edge, as a marking.
func _margin_mark(mm: float) -> Dictionary:
	var c: Vector2 = _margin_lesion.centre
	var r: float = _margin_lesion.radius + mm
	var ring := PackedVector2Array()
	for k in CIRCLE_SEGMENTS + 1:
		ring.append(c + r * Vector2.from_angle(TAU * k / CIRCLE_SEGMENTS))
	return {"kind": "margin", "rest": ring, "color": _pen_color, "style": _margin_style, "margin": mm,
		"preview_label": "%.1f mm margin" % mm}


## While an angle waits for its second arm, its first arm stays on show.
func _show_pending_angle() -> void:
	if _angle_pending.is_empty():
		overlay.plan_preview = {}
	else:
		overlay.plan_preview = {"kind": "line", "color": _pen_color, "style": _line_style,
			"rest": PackedVector2Array([_angle_pending.v, _angle_pending.a])}


## Drop a shape being drawn and a half-made angle (tool or mode change, Esc).
func _cancel_plan_drawing() -> void:
	_shape_touch = -1
	_margin_touch = -1
	_angle_pending = {}
	if overlay != null:
		overlay.plan_preview = {}


## Release of the excision gesture: a drag cuts and removes a fusiform
## excision; a tap removes the piece of skin under the finger, if it has
## been cut free all round.
func _commit_excision(end: Vector2) -> void:
	_excise_touch = -1
	overlay.excise_outline = PackedVector2Array()
	var fusiform := end.distance_to(_excise_start) >= TAP_PX
	var result: int
	if fusiform:
		result = sheet.excise_fusiform(_screen_to_sheet_plane(_excise_start), _screen_to_sheet_plane(end))
	else:
		result = sheet.excise(_screen_to_sheet_plane(end))
	if result == 1:
		_history.append({"kind": "excise", "with_cut": fusiform})
		_status = "Excised. " + _lesion_summary()
	elif result == 0:
		_status = "Nothing excised: not on the skin."
	elif fusiform:
		_status = "Nothing excised: the outline could not be closed (off the skin, or across a defect)."
	else:
		_status = "Nothing excised: this skin is not cut free all round. Close the outline first."


## One line about the lesions: excised completely (with margin) or not.
func _lesion_summary() -> String:
	var parts: Array[String] = []
	var i := 0
	for l in sheet.get_lesion_info():
		i += 1
		if not l.excised:
			continue
		if l.complete:
			parts.append("Lesion %d: complete, margin %.1f mm." % [i, l.margin_mm])
		else:
			parts.append("Lesion %d: INCOMPLETE, the edge runs through it." % i)
	return " ".join(parts)
