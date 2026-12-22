class_name Demos
extends Node
## Command-line options: demos, scripted checks, screenshots and benchmarks.
##
## main.gd adds one Demos node and calls run(). Demos drive the app through
## its real input path: they inject the touch (and mouse) events a finger
## would make, so the whole chain from screen pixels to the solver is
## exercised. Checks read main's state (undo history, hooks, markings...) to
## print what happened.
##
## Everything after a lone "--" on the command line goes to the game:
##   --screenshot <path.png>   save a screenshot after a moment, then quit
##     [--frames N]            after N frames (default 120)
##     [--zoom X [--zoom-at X Y]]  zoom in X times on the middle [on this skin point, mm]
##     [--bench [--bench-frames N]]  vsync off; after N frames (default 600) print
##                             the mean GPU, render CPU and process time of the
##                             last 60, the profiler sections (Prof) and the solver state
##     [--bench-drag]          with --bench: a finger drags the skin in a slow loop
##                             over those 60 frames, so the solver works every frame
##     [--then-start-over]     check: Start over at frame 100 clears everything
##   --ui-scale <x>            size of the interface (default: the screen's
##                             pixel density, e.g. 3 on a phone)
##   --tablet                  show the hand dock without a touchscreen
##   --fingers <tool|move|hold>  what fingers do on the skin (the dock's
##                             Fingers switch; otherwise the saved choice)
##   --input-log               diagnostic: print every input event, what the
##                             skin made of each contact, and on Windows the
##                             native pen / touch / mouse messages behind them
##                             ("WIN" lines; add --log-file <path> to keep them)
##   --look <n>                visual style (0 classic, 1 illustration, 2 realistic = default, 3 game)
##   --skin-type <n>           1..6 (Fitzpatrick I-VI)
##   --msaa <0|1|2>, --fxaa    override the look's anti-aliasing (off, 2x, 4x; FXAA)
##   --plain                   demos leave the colour map off
##   --open <panel>            open tissue | view | help | flap-info
##   --tool <n>                pick a tool (0 grab .. 14 margin: Main.Tool)
##   --mode plan               start in the Plan mode
##   --cases                   show the scenario picker
##   --scenario <n>            start teaching case n (1-based, game/scenarios)
##     [--approach] [--check]  draw its suggested approach / check the closure
##     [--card-test]           check: the case card's list, back, hide and Cases
##   --probe-scenario <n>      carry out case n's suggested approach in the
##                             simulator, print reference values, quit
## Demos (most for checks, with --screenshot):
##   --demo-pull               grab the centre and pull it 15 mm right
##   --demo-cut                cut a 30 mm vertical incision, then pull its
##                             right lip 8 mm right so it gapes
##   --demo-suture             cut, close with three sutures (3 mm bites, the
##                             middle one tied 30% tight), then pull the right
##                             side; heatmap on
##   --demo-snap               close a cut with three 6-0 sutures and pull hard:
##                             they snap, worst first
##   --demo-stitch [--stitch-stage N]  a stitch tied by hand with the real
##                             gestures: 0 placed (loose), 1 pulling (held),
##                             2 eased back (held), 3 let go: tied, 4 taken
##                             hold of again and pulled tighter (default),
##                             5 then fiddled with, grab after grab, and cut
##                             (frame times: --frames 2400); prints each step
##   --demo-hook               cut, set a skin hook on one lip, suture while it holds
##     [--tap-hook] [--tap-hook-suture] [--release-button]  then let the hook go:
##                             by a tap (Grab tool / Suture tool) or the top bar's button
##   --demo-mark               a pen stroke, a line and a ring; cut through them
##                             and pull: the markings stop at the lips
##   --demo-flap [--flap-type N] [--flap-plan]  mark a lesion, raise a flap to its
##                             right (N: skinsim FlapType, 0..10; default 2,
##                             rhomboid; --flap-plan: drawn with the marker
##                             first, then cut along it), tie its key sutures
##   --demo-m6                 prestressed skin: an incision across the RSTL
##                             gapes by itself; one side undermined; max
##                             principal stress heatmap
##   --demo-excise             a 6 mm lesion, fusiform excision along the
##                             RSTL with a 2 mm margin, closed with five
##                             sutures; min principal stress heatmap
##     [--plan-line]           plus a dashed violet planning line above it
##   --demo-wrinkle            a short, blunt ellipse (1.5:1, 90 degree tips)
##                             excised and closed: dog-ears at both ends;
##                             excess skin heatmap
##   --demo-lesions [--margins]  one lesion of each type (BCC, SCC, melanoma)
##                             [then margins: 4 mm tapped, 6 mm dragged, 10 mm]
##   --demo-plan               draw one of each planning shape, cut through
##                             them and pull the wound open
##   --demo-nav                two fingers: pinch out (zoom in) and pan, with
##                             the Cut tool on; prints what happened
##   --demo-tablet             pen and fingers together, as on a tablet (the
##                             pen as Windows Ink delivers it: the mouse, with
##                             pressure): navigate then mark; hold the skin
##                             while the pen cuts, a second finger ignored,
##                             undo; suture and pull with the pen; one finger
##                             to two; focus loss and a cancelled touch
##                             mid-gesture; Pin. Prints one line per step
##   --demo-swipe              swipe the tool bar, then tap a tool (run at a phone
##                             size, e.g. --resolution 390x844); prints what happened
##   --demo-fx                 fire every effect (with --screenshot)

var main: Main

var _bench_gpu := 0.0
var _bench_cpu := 0.0
var _bench_proc := 0.0
var _bench_step := 0.0  # solver ms, summed over the measured frames
var _bench_mesh := 0.0  # render mesh building ms, same


## The value after `option` on the command line, or `fallback` if it is not there.
static func arg(option: String, fallback := "") -> String:
	var args := OS.get_cmdline_user_args()
	var i := args.find(option)
	return args[i + 1] if i != -1 and i + 1 < args.size() else fallback


## Whether `option` is on the command line.
static func flag(option: String) -> bool:
	return OS.get_cmdline_user_args().has(option)


## A scripted run (a demo, check, screenshot or benchmark): it starts the
## same every time, whatever the preferences the user saved.
static func scripted() -> bool:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--demo") or a.begins_with("--probe") or a in ["--screenshot", "--bench"]:
			return true
	return false


## Carry out the command-line options, in this order: demos, mode, scenario,
## probe, panel, tool, screenshot.
func run() -> void:
	if flag("--bench"):
		# Run flat out: with vsync the GPU idles between frames, clocks down,
		# and its timings swing widely.
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	if flag("--demo-pull"):
		_pull()
	if flag("--demo-cut"):
		_cut()
	if flag("--demo-suture"):
		_suture()
	if flag("--demo-mark"):
		_mark()
	if flag("--demo-snap"):
		_snap()
	if flag("--demo-stitch"):
		_stitch(int(arg("--stitch-stage", "4")))
	if flag("--demo-flap"):
		_flap(int(arg("--flap-type", "2")))
	if flag("--demo-m6"):
		_prestress()
	if flag("--demo-excise"):
		_excise()
	if flag("--demo-wrinkle"):
		_wrinkle()
	if flag("--demo-hook"):
		_hook()
	if flag("--demo-nav"):
		_nav()
	if flag("--demo-swipe"):
		_swipe()
	if flag("--demo-tablet"):
		_tablet()
	var mode := arg("--mode")
	if mode != "":
		main.set_planning(mode == "plan")
	if flag("--demo-plan"):
		_plan()
	if flag("--demo-lesions"):
		_lesions()
	if flag("--cases"):
		main.ui.scenario_card.show_picker()
	var sc := arg("--scenario")  # 1-based
	if sc != "":
		main.start_scenario(int(sc) - 1)
		if main.scenario != null and flag("--approach"):
			main.scenario.draw_approach(main)
		if main.scenario != null and flag("--check"):
			await _wait(60)
			main.check_closure()
		if main.scenario != null and flag("--card-test"):
			var c := main.ui.scenario_card
			c.show_picker()
			await _wait(1)
			c.show_case(main.scenario, true)
			c.visible = false
			c.toggle()
			print("card-test: visible %s, list %s, result kept %s" % [c.visible, c._picking, not c._last_report.is_empty()])
	var pr := arg("--probe-scenario")
	if pr != "":
		var s := Scenario.make(int(pr) - 1)
		if s != null:
			await s.probe(main)
		get_tree().quit()
	var panel_name := arg("--open")
	if panel_name != "":
		main.ui.open_panel(panel_name)
	var tool_index := arg("--tool")
	if tool_index != "":
		main._set_tool(int(tool_index))
	var shot := arg("--screenshot")
	if shot != "":
		_screenshot_and_quit(shot)


# ---------------------------------------------------------------------------
# Injected input
# ---------------------------------------------------------------------------

func _wait(frames: int) -> void:
	for _f in frames:
		await get_tree().process_frame


## Solver coordinates (mm, y up) -> screen point (viewport coordinates, as
## Camera3D.unproject_position and the input handlers see them). Godot's 3D
## z is the solver's -y.
func _to_screen(p: Vector2) -> Vector2:
	return main.camera.unproject_position(main.sheet.to_global(Vector3(p.x, 0, -p.y)))


## Viewport coordinates -> window pixels. Injected events are given in window
## pixels, as the OS delivers them; with a UI scale other than 1 (a high-DPI
## screen) the two differ by that scale.
func _to_window(p: Vector2) -> Vector2:
	return get_viewport().get_final_transform() * p


## A finger down or up at a screen point (viewport coordinates).
func _touch_px(index: int, pos: Vector2, pressed: bool) -> void:
	var touch := InputEventScreenTouch.new()
	touch.index = index
	touch.pressed = pressed
	touch.position = _to_window(pos)
	Input.parse_input_event(touch)


func _drag_px(index: int, pos: Vector2) -> void:
	var drag := InputEventScreenDrag.new()
	drag.index = index
	drag.position = _to_window(pos)
	Input.parse_input_event(drag)


## A finger down or up at a point of the skin (sheet mm).
func _touch(index: int, sheet_mm: Vector2, pressed: bool) -> void:
	_touch_px(index, _to_screen(sheet_mm), pressed)


func _drag(index: int, sheet_mm: Vector2) -> void:
	_drag_px(index, _to_screen(sheet_mm))


## Mouse events at window pixels (see _to_window).
func _mouse_button(at: Vector2, pressed: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	e.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	e.position = at
	e.global_position = at
	Input.parse_input_event(e)


func _mouse_motion(at: Vector2, rel: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.button_mask = MOUSE_BUTTON_MASK_LEFT
	e.position = at
	e.global_position = at
	e.relative = rel
	Input.parse_input_event(e)


## The pen, as Windows Ink (and a desktop browser) delivers it: the left
## mouse button, at a screen point (viewport coordinates).
func _pen_px(pos: Vector2, pressed: bool) -> void:
	_mouse_button(_to_window(pos), pressed)


## The pen moving: touching (with a pressure, 0..1) or hovering.
func _pen_move_px(pos: Vector2, pressure := 0.5, touching := true) -> void:
	var e := InputEventMouseMotion.new()
	e.button_mask = MOUSE_BUTTON_MASK_LEFT if touching else 0
	e.pressure = pressure if touching else 0.0
	e.position = _to_window(pos)
	e.global_position = e.position
	Input.parse_input_event(e)


## A pen stroke through screen points, one sample per frame.
func _pen_stroke(points: Array, pressure := 0.5) -> void:
	_pen_px(points[0], true)
	await _wait(1)
	for k in range(1, points.size()):
		_pen_move_px(points[k], pressure)
		await _wait(1)
	_pen_px(points[points.size() - 1], false)
	await _wait(1)


## A tap on a button with a finger (a real touch, as the hand dock takes it).
func _tap_button(b: Control, index := 5) -> void:
	var at: Vector2 = b.get_global_rect().get_center()
	_touch_px(index, at, true)
	await _wait(1)
	_touch_px(index, at, false)
	await _wait(1)


## One finger: down at the first point, through the others, up at the last
## (one event per frame, like a real finger), in sheet mm.
func _gesture(points: Array) -> void:
	_touch(0, points[0], true)
	await _wait(1)
	for k in range(1, points.size()):
		var a: Vector2 = points[k - 1]
		var b: Vector2 = points[k]
		for j in range(1, 9):
			_drag(0, a.lerp(b, j / 8.0))
			await _wait(1)
	_touch(0, points[points.size() - 1], false)
	await _wait(1)


## The 30 mm vertical incision through the middle that most demos start
## with, drawn with the scalpel. per_frame: one drag event per frame, like a
## real finger (Godot merges drags that arrive in the same frame). Returns the
## live pieces cut before the blade was lifted.
func _vertical_incision(per_frame := false) -> int:
	main._set_tool(Main.Tool.CUT)
	_touch(0, Vector2(0, -15), true)
	for k in range(1, 31):
		_drag(0, Vector2(0, -15 + k))
		if per_frame:
			await _wait(1)
	var pieces: int = main._cut_pieces
	_touch(0, Vector2(0, 15), false)
	return pieces


## A finished knot at once, as tied by an expert, with the given knot
## tightness (0 = the edges just meet). Sheet mm; one undo step.
func _tie(entry: Vector2, exit: Vector2, tightness: float) -> int:
	var sheet := main.sheet
	var id := sheet.suture(sheet.to_global(Vector3(entry.x, 0, -entry.y)),
		sheet.to_global(Vector3(exit.x, 0, -exit.y)), tightness)
	if id >= 0:
		main._history.append({"kind": "suture", "id": id})
	return id


## Demos turn a colour map on at the end; --plain keeps the plain skin
## (for screenshots of the looks).
func _map(i: int) -> void:
	main.sheet.heatmap = 0 if flag("--plain") else i


# ---------------------------------------------------------------------------
# Demos
# ---------------------------------------------------------------------------

## Simulate a finger pressing the sheet centre and dragging 15 mm right.
func _pull() -> void:
	await _wait(1)  # let the camera settle on its first frame
	_touch(0, Vector2.ZERO, true)
	_drag(0, Vector2(15, 0))


## Draw a vertical incision through the centre with the scalpel, then grab
## just right of it and pull right: the incision should gape.
func _cut() -> void:
	await _wait(1)
	var pieces: int = await _vertical_incision(true)  # the incision opens as it goes
	await _wait(1)  # the release is handled
	print("demo-cut: %d live pieces, %d undo step(s), %.1f ms per re-mesh" % [
		pieces, main.sheet.get_cut_count(), main.sheet.get_last_cut_ms()])
	main._set_tool(Main.Tool.GRAB)
	_touch(0, Vector2(3, 0), true)
	_drag(0, Vector2(11, 0))


## Cut, close it with three sutures (needle 3 mm either side of the wound,
## the middle one tied 30% tight), then pull the right side away: the
## sutures hold the wound closed. Von Mises heatmap on.
func _suture() -> void:
	await _wait(1)
	await _vertical_incision()
	await _wait(1)
	main._set_tool(Main.Tool.SUTURE)
	for y in [-8.0, 0.0, 8.0]:
		_tie(Vector2(-3, y), Vector2(3, y), 0.3 if y == 0.0 else 0.0)
		await _wait(1)
	main._set_tool(Main.Tool.GRAB)
	_touch(0, Vector2(8, 0), true)
	_drag(0, Vector2(15, 0))
	_map(2)
	main.ui.refresh()


## Close an incision with three fine 6-0 sutures, then pull one side hard:
## the most loaded suture snaps first, then possibly the next.
func _snap() -> void:
	await _wait(1)
	await _vertical_incision()
	await _wait(1)
	main._set_tool(Main.Tool.SUTURE)
	main.sheet.suture_thread = 6
	main.panel.show_thread(6)
	for y in [-8.0, 0.0, 8.0]:
		_tie(Vector2(-3, y), Vector2(3, y), 0.0)
		await _wait(1)
	main._set_tool(Main.Tool.GRAB)
	main.sheet.max_pull_force = 20.0
	_touch(0, Vector2(6, 0), true)
	_drag(0, Vector2(18, 0))


## A stitch tied by hand, with the same touch gestures a finger makes:
## cut (the prestressed skin gapes), place a stitch across the middle,
## pull its thread away from the wound, ease back, let go (the knot is
## tied), then take hold of the knot and pull it tighter. Stops after
## `stage` (0 placed, 1 pulling, 2 eased back, 3 let go: tied, 4 pulled
## tighter, 5 fiddled with and cut) and prints each step.
func _stitch(stage: int) -> void:
	await _wait(1)
	await _vertical_incision()
	await _wait(40)  # let it gape
	main._set_tool(Main.Tool.SUTURE)
	_touch(0, Vector2(-4, 0), true)
	_drag(0, Vector2(4, 0))
	_touch(0, Vector2(4, 0), false)
	await _wait(40)  # the thread drops into place
	_print_stitch("placed")
	if stage < 1 or main._selected_suture < 0:
		return
	# Pull: from the thread's end, straight away from the knot, in mm on the
	# skin (1:1: the slack plus the gap closes it).
	var camera := main.camera
	var th: Dictionary = main._thread_of(main._selected_suture)
	var knot := camera.unproject_position(th.knot)
	var end := camera.unproject_position(th.tail_end)
	var out := (end - knot).normalized()
	var px_mm := _to_screen(Vector2(1, 0)).distance_to(_to_screen(Vector2.ZERO))
	_touch_px(0, end, true)
	var at := end
	for k in range(1, 25):
		at = end + out * px_mm * 0.25 * k  # 6 mm, in 0.25 mm steps
		_drag_px(0, at)
		await _wait(1)
	await _wait(40)
	_print_stitch("pulling (finger %.1f mm out)" % ((at - end).length() / px_mm))
	if stage < 2:
		return
	# Ease back: the wound opens again (nothing is tied yet).
	for k in range(1, 5):
		at = end + out * px_mm * (6.0 - 0.25 * k)
		_drag_px(0, at)
		await _wait(1)
	await _wait(40)
	_print_stitch("eased back (finger %.1f mm out)" % ((at - end).length() / px_mm))
	if stage < 3:
		return
	_touch_px(0, at, false)
	await _wait(40)
	_print_stitch("let go")
	if stage < 4:
		return
	# Take hold of the tied knot again and pull 1.5 mm further.
	if main._selected_suture < 0:
		return
	th = main._thread_of(main._selected_suture)
	knot = camera.unproject_position(th.knot)
	_touch_px(0, knot, true)
	for k in range(1, 13):
		at = knot + out * px_mm * 0.125 * k
		_drag_px(0, at)
		await _wait(1)
	await _wait(40)
	_print_stitch("held again, pulled 1.5 mm")
	_touch_px(0, at, false)
	await _wait(40)
	_print_stitch("let go again")
	if stage < 5:
		return
	# Stage 5 (a performance check): fiddle with the knot for a while, grab
	# after grab, then cut the stitch; the frame time must stay flat.
	var fid: int = main._selected_suture
	for cycle in 12:
		if main._suture_of(fid).is_empty():
			print("FIDDLE: the stitch is gone (snapped?)")
			break
		main._select_suture(fid)
		th = main._thread_of(main._selected_suture)
		knot = camera.unproject_position(th.knot)
		var t0 := Time.get_ticks_usec()
		Prof.totals.clear()
		var step_sum := 0.0
		var thread_sum := 0.0
		var proc_sum := 0.0
		var its := 0
		_touch_px(0, knot, true)
		for k in 60:
			# Out and back and round about, a little (any move away from the
			# knot draws thread): the tension stays about where it was.
			at = knot + out * px_mm * (0.1 * absf(sin(k * 0.3))) + out.orthogonal() * px_mm * 0.3 * sin(k * 0.2)
			_drag_px(0, at)
			await _wait(1)
			var fi: Dictionary = main.sheet.get_step_info()
			step_sum += fi.step_ms
			thread_sum += fi.threads_ms
			its += fi.iterations
			proc_sum += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		_touch_px(0, at, false)
		await _wait(20)
		var top: Array = Prof.totals.keys()
		top.sort_custom(func(x, y): return Prof.totals[x] > Prof.totals[y])
		print("  held 60 frames: solver %.2f ms, threads %.3f ms, %.1f it, process %.2f ms /frame; %s" % [step_sum / 60.0,
			thread_sum / 60.0, its / 60.0, proc_sum / 60.0,
			", ".join(top.slice(0, 4).map(func(x): return "%s %.2f" % [x, Prof.totals[x] / 80000.0]))])
		print("FIDDLE cycle %d: %.2f ms/frame, tension %.2f N" % [cycle,
			(Time.get_ticks_usec() - t0) / 80000.0, main._suture_of(fid).get("tension_n", -1.0)])
	main._select_suture(fid)
	main._cut_selected_suture()
	for c in 3:
		var t1 := Time.get_ticks_usec()
		await _wait(60)
		var si: Dictionary = main.sheet.get_step_info()
		print("AFTER CUT %d: %.2f ms/frame, step %.2f ms, %d it, %s, sutures %d" % [c, (Time.get_ticks_usec() - t1) / 60000.0,
			si.step_ms, si.iterations, "at rest" if si.converged else "solving", main.sheet.get_suture_count()])


func _print_stitch(what: String) -> void:
	var su: Dictionary = main._selected_info()
	if su.is_empty():
		print("STITCH %s: no stitch selected" % what)
		return
	print("STITCH %s: %s, tension %.2f N, pull %.2f N, gap %.2f mm, slack %.2f mm, loop stress %+.0f kPa" % [
		what, "locked" if su.locked else "loose", su.tension_n, su.pull_n, su.lip_gap_mm,
		su.slack_mm, su.loop_stress_kpa])


## Skin hooks: cut, grab the right lip and hold still until a hook is set,
## let go (the hook keeps holding), then suture while it holds.
func _hook() -> void:
	await _wait(1)
	await _vertical_incision()
	await _wait(1)
	main._set_tool(Main.Tool.GRAB)
	_touch(0, Vector2(4, -6), true)
	_drag(0, Vector2(12, -6))
	await get_tree().create_timer(Main.HOOK_HOLD_S + 0.2).timeout
	_touch(0, Vector2(12, -6), false)
	_touch(0, Vector2(4, 6), true)
	_drag(0, Vector2(12, 6))
	_touch(0, Vector2(12, 6), false)  # a quick grab: released, no hook
	main._set_tool(Main.Tool.SUTURE)
	# Bites 5 mm from the incision: the hook holds the right lip open.
	_touch(0, Vector2(-5, 6), true)
	_drag(0, Vector2(5, 6))
	_touch(0, Vector2(5, 6), false)
	var sheet := main.sheet
	print("demo-hook: %d grabs, %d hooks" % [sheet.get_grab_info().size(), main._hooks.size()])
	if flag("--tap-hook"):  # check: a tap on the hook lets it go
		await _wait(1)
		main._set_tool(Main.Tool.GRAB)
		_touch(0, Vector2(12, -6), true)
		_touch(0, Vector2(12, -6), false)
		await _wait(2)
		print("after tap: %d grabs, %d hooks" % [sheet.get_grab_info().size(), main._hooks.size()])
	if flag("--tap-hook-suture"):  # the same in another tool
		await _wait(1)
		var sutures := sheet.get_suture_count()
		_touch(0, Vector2(12, -6), true)
		_touch(0, Vector2(12, -6), false)
		await _wait(2)
		print("after tap (Suture tool): %d grabs, %d hooks, sutures %d -> %d" % [
			sheet.get_grab_info().size(), main._hooks.size(), sutures, sheet.get_suture_count()])
	if flag("--release-button"):  # a mouse click on the top bar
		await _wait(2)
		var b: Button = main.ui._hooks_button
		var at := _to_window(b.get_global_rect().get_center())
		print("release button: visible %s at %s" % [b.is_visible_in_tree(), at])
		for pressed in [true, false]:
			_mouse_button(at, pressed)
			await _wait(1)
		await _wait(1)
		print("after button: %d grabs, %d hooks" % [sheet.get_grab_info().size(), main._hooks.size()])


## Draw a planning line with the pen, then pull the skin: the line stretches
## with it.
func _mark() -> void:
	await _wait(1)
	main._set_tool(Main.Tool.MARK)
	# One event per frame, like a real finger (Godot merges drags that
	# arrive in the same frame).
	_touch(0, Vector2(-20, -10), true)
	for k in range(1, 41):
		await _wait(1)
		_drag(0, Vector2(-20 + k, -10 + 6.0 * sin(k / 6.0)))
	await _wait(1)
	_touch(0, Vector2(20, -10 + 6.0 * sin(40 / 6.0)), false)
	await _wait(1)
	print("demo-mark: %d marks after the pen stroke" % main.marks.size())
	# A long straight line (2 points only) and a ring: then cut through all
	# three and pull the wound open. The marks must stop at the lips, not
	# bridge the wound, and the straight line must bend with the skin.
	main.marks.append({"rest": PackedVector2Array([Vector2(-30, 6), Vector2(30, 6)]), "color": 1})
	var ring := PackedVector2Array()
	for k in 33:
		ring.append(Vector2(8, 0) + 6.0 * Vector2.from_angle(TAU * k / 32.0))
	main.marks.append({"rest": ring, "color": 2})
	main._set_tool(Main.Tool.CUT)
	_touch(0, Vector2(4, -18), true)
	for k in range(1, 37):
		await _wait(1)
		_drag(0, Vector2(4, -18 + k))
	await _wait(1)
	_touch(0, Vector2(4, 18), false)
	await _wait(1)
	main._set_tool(Main.Tool.GRAB)
	_touch(0, Vector2(10, -2), true)
	await _wait(1)
	_drag(0, Vector2(20, -6))


## Lesion in the middle, a flap of the given type harvested to its right,
## key sutures tied with 4-0 (for checks and screenshots).
func _flap(type: int) -> void:
	await _wait(1)
	main.sheet.flap_type = type
	main.ui.refresh()
	main._set_tool(Main.Tool.LESION)
	_touch(0, Vector2(0, 0), true)
	_touch(0, Vector2(0, 0), false)
	await _wait(1)
	main._set_tool(Main.Tool.FLAP)
	# --flap-plan: draw the design with the marker first, then cut along it
	# (the markings then lie exactly on the incisions).
	var passes := 2 if flag("--flap-plan") else 1
	for p in passes:
		main.panel.flap_plan_only = passes == 2 and p == 0
		_touch(0, Vector2(0, 0), true)
		await _wait(1)
		_drag(0, Vector2(12, 0))
		await _wait(1)
		_touch(0, Vector2(12, 0), false)
		await _wait(1)
	main.panel.flap_plan_only = false
	await _wait(30)  # let the defect open (prestress) before pulling the flap in
	# Finished knots at once, as _tie does (the app's 'Tie key sutures' lays
	# them loose, for tightening by hand, which would leave the flap open).
	for id in main.sheet.tie_key_sutures(0.0, false):
		main._history.append({"kind": "suture", "id": id})
	_map(1)
	main.ui.refresh()


## Prestressed skin, RSTL horizontal: an incision across them gapes on its
## own. Then undermine the right side and show the max principal stress.
func _prestress() -> void:
	await _wait(1)
	await _vertical_incision()
	await _wait(1)
	main._set_tool(Main.Tool.UNDERMINE)
	_touch(0, Vector2(8, -18), true)
	for k in range(1, 19):
		_drag(0, Vector2(8, -18 + 2 * k))
	_touch(0, Vector2(8, 18), false)
	await _wait(1)
	_map(1)
	main.ui.refresh()


## Excise a fusiform ellipse from tip to tip along the x axis (sheet mm),
## let the defect open (prestress), then close it with finished sutures at
## `xs`, needles 3 mm outside the opened edge.
func _excise_and_close(half_length: float, xs: Array) -> void:
	main._set_tool(Main.Tool.EXCISE)
	_touch(0, Vector2(-half_length, 0), true)
	for k in range(1, int(2 * half_length) + 1):
		_drag(0, Vector2(-half_length + k, 0))
	_touch(0, Vector2(half_length, 0), false)
	await _wait(31)
	main._set_tool(Main.Tool.SUTURE)
	for x in xs:
		var hw := 6.0 * (1.0 - pow(absf(x) / half_length, 2))
		_tie(Vector2(x, hw + 3.0), Vector2(x, -hw - 3.0), 0.0)
		await _wait(1)
	main._set_tool(Main.Tool.GRAB)


## A 6 mm lesion, excised along the RSTL (horizontal) with a 2 mm margin:
## a 10 x 30 mm fusiform (3:1, 30 degree tips), then closed with five
## sutures, 3 mm bites. The min principal stress heatmap shows where the
## closure squeezes the skin: at the ends (where dog-ears form).
func _excise() -> void:
	await _wait(1)
	main._set_tool(Main.Tool.LESION)
	for c in [Vector2.ZERO, Vector2(28, 14)]:  # the second one is left in place
		_touch(0, c, true)
		_touch(0, c, false)
		await _wait(1)
	await _excise_and_close(15.0, [-8.0, -4.0, 0.0, 4.0, 8.0])
	if flag("--plan-line"):  # (screenshots of the looks: incision, sutures, marker)
		main._add_mark({"kind": "line", "rest": PackedVector2Array([Vector2(-22, 13), Vector2(22, 13)]),
			"color": 0, "style": 1})
	_map(4)
	main.ui.refresh()


## A short, blunt ellipse (15 x 10 mm: 1.5:1, 90 degree tips) excised along
## the RSTL and closed with four sutures. The skin at its ends has nowhere to
## go: it bunches up (dog-ears). The excess skin heatmap shows how much.
func _wrinkle() -> void:
	await _wait(1)
	main.sheet.ellipse_ratio = 1.5
	main.sheet.tip_angle_deg = 90.0
	main.ui.refresh()
	await _excise_and_close(7.5, [-4.5, -1.5, 1.5, 4.5])
	_map(5)
	main.ui.refresh()


## One lesion of each type side by side: BCC 8 mm, SCC 8 mm, melanoma 10 mm.
func _lesions() -> void:
	await _wait(1)
	var sheet := main.sheet
	var spots := [[0, 8.0, Vector2(-16, 0)], [1, 8.0, Vector2(0, 0)], [2, 10.0, Vector2(17, 0)]]
	for s in spots:
		sheet.lesion_kind = s[0]
		sheet.lesion_diameter = s[1]
		sheet.add_lesion(sheet.to_global(Vector3(s[2].x, 0, -s[2].y)))
		main._history.append({"kind": "lesion"})
	sheet.lesion_kind = 0
	sheet.lesion_diameter = 6.0
	if not flag("--margins"):
		return
	# Margins: a tap (4 mm), a drag out to 6 mm, a tap with 10 mm chosen.
	await _wait(3)  # lesion info reaches main
	main.set_planning(true)
	main._set_tool(Main.Tool.MARGIN)
	await _gesture([Vector2(-16, 0)])
	await _gesture([Vector2(0, 0), Vector2(0, 7.0), Vector2(0, 10.0)])  # 4 mm radius + 6
	main._margin_mm = 10.0
	await _gesture([Vector2(17, 1)])
	print("demo-lesions: margins %s" % [main.marks.map(func(m): return m.get("margin", -1.0))])


## Plan mode: one of each shape (dotted line, dashed rectangle, circle, ruler,
## 60 degree angle), then an incision through them, pulled open: the
## markings must stop at the lips, and the ruler and angle show "now".
func _plan() -> void:
	await _wait(5)  # let a screenshot's --zoom apply first
	main.set_planning(true)
	main._line_style = 2
	main._set_tool(Main.Tool.LINE)
	await _gesture([Vector2(-24, 10), Vector2(0, 11), Vector2(30, 11.5)])  # snaps level
	main._line_style = 1
	main._set_tool(Main.Tool.RECT)
	await _gesture([Vector2(-26, -14), Vector2(-12, -4)])
	main._line_style = 0
	main._set_tool(Main.Tool.CIRCLE)
	await _gesture([Vector2(14, -6), Vector2(20, -6)])
	main._set_tool(Main.Tool.RULER)
	await _gesture([Vector2(-4, 18), Vector2(26, 18)])
	main._set_tool(Main.Tool.ANGLE)
	await _gesture([Vector2(-2, -20), Vector2(18, -20)])
	await _gesture([Vector2(5, 0), Vector2(4.2, -9.8)])  # about 60 degrees: snaps
	var marks: Array[Dictionary] = main.marks
	print("demo-plan: %d markings: %s" % [marks.size(), ", ".join(marks.map(func(m): return m.kind))])
	# Rub out the rectangle, then undo.
	main._set_tool(Main.Tool.ERASE)
	await _gesture([Vector2(-20, -17), Vector2(-20, -11)])
	var after_erase := marks.size()
	main._undo()
	print("demo-plan: erase rubbed out %d, undo brought back %d" % [5 - after_erase, marks.size() - after_erase])
	main.set_planning(false)
	main._set_tool(Main.Tool.CUT)
	await _gesture([Vector2(8, -24), Vector2(8, 0), Vector2(8, 24)])
	main._set_tool(Main.Tool.GRAB)
	_touch(0, Vector2(13, 2), true)
	await _wait(1)
	_drag(0, Vector2(21, 2))


## Two fingers land together with the Cut tool on, spread apart and move:
## the view zooms in and pans, and nothing is cut. Prints the result.
func _nav() -> void:
	await _wait(1)
	main._set_tool(Main.Tool.CUT)
	var camera := main.camera
	var size_before := camera.size
	var cuts_before := main.sheet.get_cut_count()
	_touch(0, Vector2(-10, 0), true)
	_touch(1, Vector2(10, 0), true)
	await _wait(1)
	# Spread the fingers and move them right (screen pixels).
	var a0 := _to_screen(Vector2(-10, 0))
	var b0 := _to_screen(Vector2(10, 0))
	for k in range(1, 11):
		_drag_px(0, a0 + Vector2(-6.0 * k + 3.0 * k, 0))
		_drag_px(1, b0 + Vector2(6.0 * k + 3.0 * k, 0))
		await _wait(1)
	_touch(0, Vector2(-10, 0), false)
	_touch(1, Vector2(10, 0), false)
	await _wait(1)
	print("nav demo: camera size %.1f -> %.1f mm, camera x %.1f, cuts %d -> %d, navigating %s" % [
		size_before, camera.size, camera.position.x, cuts_before, main.sheet.get_cut_count(), main._navigating])


## Swipe the tool bar starting on a button, then tap a button: the swipe must
## scroll without switching tools, the tap must switch. Run at a phone size
## (--resolution 390x844) so the bar is the sideways one.
func _swipe() -> void:
	await _wait(2)
	var ui := main.ui
	var scroll: ScrollContainer = ui._tool_scroll
	var scale := get_window().content_scale_factor if get_window().content_scale_factor > 0 else 1.0
	var b: Control = ui._tool_buttons[1]
	var start := _to_window(b.get_global_rect().get_center())
	var tool_before := main.tool
	_mouse_button(start, true)
	for k in 4:
		await _wait(1)
		_mouse_motion(start + Vector2(-15.0 * (k + 1), 0), Vector2(-15, 0))
	await _wait(1)
	_mouse_button(start + Vector2(-60, 0), false)
	await _wait(1)
	var after_swipe := scroll.scroll_horizontal
	await _wait(30)
	print("swipe: scroll %d -> %d after coasting; tool %d -> %d (want unchanged)" \
		% [after_swipe, scroll.scroll_horizontal, tool_before, main.tool])
	# Tap the last tool (now in view).
	var want := -1  # the last tool shown in this mode
	for i in ui._tool_buttons.size():
		if ui._tool_buttons[i].visible:
			want = i
	var last: Control = ui._tool_buttons[want]
	var tap := _to_window(last.get_global_rect().get_center())
	_mouse_button(tap, true)
	await _wait(1)
	_mouse_button(tap, false)
	await _wait(1)
	print("tap: tool %d (want %d), scale %.2f" % [main.tool, want, scale])


## Fire every effect around the middle of the view (for screenshots of the
## Effects; --demo-fx with --screenshot, which captures a few frames later).
func _fx() -> void:
	var fx := main.fx
	fx.enabled = true
	var c := main.camera.position * Vector3(1, 0, 1)
	fx.snap(c + Vector3(-6, 0, -4), c + Vector3(6, 0, -4))
	fx.tie_pulse(c + Vector3(-12, 0, 8))
	fx.big_pulse(c + Vector3(12, 0, 8))
	for k in 4:
		fx.cut_spark(c + Vector3(-4 + k * 0.6, 0, 12), 0.05)


# ---------------------------------------------------------------------------
# Screenshots and benchmarks
# ---------------------------------------------------------------------------

func _screenshot_and_quit(path: String) -> void:
	var zoom := arg("--zoom")  # closer look at the middle of the skin
	if zoom != "":
		var about := get_viewport().get_visible_rect().size * 0.5
		var args := OS.get_cmdline_user_args()
		var za := args.find("--zoom-at")  # --zoom-at X Y: about this skin point (mm)
		if za != -1 and za + 2 < args.size():
			about = _to_screen(Vector2(float(args[za + 1]), float(args[za + 2])))
		main._zoom_about(about, 1.0 / float(zoom))
	# Let the solver run for a moment (about 2 s at 60 fps), then capture.
	# --bench: let the skin come to rest first, then average the last 60 frames.
	var bench := flag("--bench")
	var frames := int(arg("--frames", "120"))  # a demo that takes longer (e.g. --demo-stitch: 400)
	if bench:
		frames = int(arg("--bench-frames", "600"))
	var vp := get_viewport().get_viewport_rid()
	var drag_bench := bench and flag("--bench-drag")
	var drag_from := Vector2(-20, 10)
	for frame in frames:
		if drag_bench and frame == frames - 61:
			main._set_tool(Main.Tool.GRAB)
			_touch(0, drag_from, true)
		elif drag_bench and frame > frames - 61:
			var t := (frame - frames + 61) / 60.0
			_drag(0, drag_from + Vector2(6.0 * sin(2.0 * t), 4.0 * sin(3.0 * t)))
		if bench and frame == frames - 60:
			Prof.totals.clear()  # sections: averaged over the measured frames only
		await RenderingServer.frame_post_draw
		if frame >= frames - 60 and bench:
			var step: Dictionary = main.sheet.get_step_info()
			_bench_step += float(step.step_ms)
			_bench_mesh += float(step.mesh_ms)
			_bench_gpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
			_bench_cpu += RenderingServer.viewport_get_measured_render_time_cpu(vp)
			_bench_proc += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
		if frame == 100 and flag("--then-start-over"):  # check: Start over clears everything
			main.start_over()
			await _wait(1)
			var sheet := main.sheet
			print("after start over: cuts %d, sutures %d, lesions %d, grabs %d, hooks %d, marks %d, history %d" % [
				sheet.get_cut_count(), sheet.get_suture_count(), sheet.get_lesion_info().size(),
				sheet.get_grab_info().size(), main._hooks.size(), main.marks.size(), main._history.size()])
		if frame == 108 and flag("--demo-fx"):
			_fx()
	if bench:
		print("BENCH fps %d, gpu %.3f ms, render cpu %.3f ms, process (scripts + solver) %.3f ms (mean of 60 frames)" % [Engine.get_frames_per_second(),
			_bench_gpu / 60.0, _bench_cpu / 60.0, _bench_proc / 60.0])
		var keys: Array = Prof.totals.keys()
		keys.sort_custom(func(x, y): return Prof.totals[x] > Prof.totals[y])
		for k in keys:
			print("PROF %-16s %.3f ms/frame" % [k, Prof.totals[k] / 1000.0 / 60.0])
		var si: Dictionary = main.sheet.get_step_info()
		print("BENCH solver: %s, %d it/frame, step %.2f ms (last frame), %.2f ms mean of 60 frames%s; render mesh %.2f ms mean" % [
			"at rest" if si.converged else "solving", si.iterations, si.step_ms, _bench_step / 60.0,
			" while dragging" if drag_bench else "", _bench_mesh / 60.0])
	var err := get_viewport().get_texture().get_image().save_png(path)
	print("Screenshot saved to %s (error code %d)" % [path, err])
	get_tree().quit()


## Pen and fingers together, as on a tablet. Prints one line per step.
func _tablet() -> void:
	await _wait(3)
	var sheet := main.sheet
	var camera := main.camera
	var px_mm := _to_screen(Vector2(1, 0)).distance_to(_to_screen(Vector2.ZERO))
	main.ui.show_dock(true)

	# 1. Navigate: one finger pans. The pen comes down while it is still
	# moving: the view holds still and the pen marks a line (pressure from
	# light to firm: the line's weight follows it).
	main.set_finger_mode(Main.FingerMode.NAVIGATE)
	var x0 := camera.position.x
	var f := _to_screen(Vector2(0, -12))
	_touch_px(0, f, true)
	await _wait(1)
	for k in range(1, 11):
		_drag_px(0, f + Vector2(3.0 * k, 0))
		await _wait(1)
	var panned := absf(camera.position.x - x0)
	main.set_planning(true)
	main._set_tool(Main.Tool.MARK)
	var held_at := camera.position
	var a := _to_screen(Vector2(-15, 8))
	var b := _to_screen(Vector2(15, 8))
	_pen_px(a, true)
	for k in range(1, 21):
		_pen_move_px(a.lerp(b, k / 20.0), 0.15 + 0.04 * k)
		_drag_px(0, f + Vector2(30.0 + 3.0 * k, 0))  # the finger keeps going
		await _wait(1)
	_pen_px(b, false)
	_drag_px(0, f + Vector2(120.0, 0))
	await _wait(1)
	var view_held := camera.position.is_equal_approx(held_at)
	_touch_px(0, f + Vector2(120.0, 0), false)
	await _wait(1)
	var line: Dictionary = main.marks.back() if not main.marks.is_empty() else {}
	print("tablet 1 navigate+mark: finger panned %.1f mm; pen drew %d marking(s), %d points, weight %.2f; view held while the pen drew: %s" % [
		panned / 1.0, main.marks.size(), (line.get("rest", []) as Array).size(),
		line.get("weight", 1.0), view_held])

	# 2. Hold: a finger holds the skin right of the line to be cut; the pen
	# cuts a vertical incision sample by sample; a second finger lands and
	# moves meanwhile (ignored: no pan, no zoom, no grab); undo takes the
	# whole incision back in one step (the dock's Undo, tapped).
	main.set_planning(false)
	main.set_finger_mode(Main.FingerMode.HOLD)
	main._set_tool(Main.Tool.CUT)
	var cuts0 := sheet.get_cut_count()
	var steps0: int = main._history.size()
	var h := _to_screen(Vector2(10, 0))
	_touch_px(0, h, true)
	await get_tree().create_timer(Main.HOLD_ARM_S + 0.1).timeout
	for k in range(1, 6):
		_drag_px(0, h + Vector2(0.6 * px_mm * k, 0))  # draw the lip 3 mm right
		await _wait(1)
	var holding: int = main._holds.size()
	var cam0 := camera.position
	var size0 := camera.size
	a = _to_screen(Vector2(0, -15))
	b = _to_screen(Vector2(0, 15))
	_pen_px(a, true)
	var g := _to_screen(Vector2(-20, 0))
	var live := 0
	for k in range(1, 31):
		_pen_move_px(a.lerp(b, k / 30.0), 0.6)
		if k == 8:
			_touch_px(1, g, true)
		elif k > 8:
			_drag_px(1, g + Vector2(-4.0 * (k - 8), 0))
		await _wait(1)
		live = maxi(live, main._cut_pieces)
	var grabs_cutting := sheet.get_grab_info().size()
	_pen_px(b, false)
	await _wait(1)
	var still := camera.position.is_equal_approx(cam0) and is_equal_approx(camera.size, size0)
	_touch_px(1, g + Vector2(-90, 0), false)
	_touch_px(0, h + Vector2(3.0 * px_mm, 0), false)
	await _wait(2)
	var cuts1 := sheet.get_cut_count()
	var steps := int(main._history.size()) - steps0
	var grabs_after := sheet.get_grab_info().size()
	await _tap_button(main.ui.dock._undo)
	await _wait(2)
	print("tablet 2 hold+cut: finger holding %d (grabs while cutting %d); second finger: view still %s; incision %d live pieces, %d undo step(s); grabs after lifting %d; dock Undo: cuts %d -> %d -> %d" % [
		holding, grabs_cutting, still, live, steps, grabs_after, cuts0, cuts1, sheet.get_cut_count()])

	# 3. The pen sutures: an incision, a hover over the skin (the needle's
	# preview), a stitch across it, a hover over the thread's end (the
	# handle), then a pull that tightens it and a lift that ties it.
	await _pen_stroke([_to_screen(Vector2(0, -15)), _to_screen(Vector2(0, -5)),
		_to_screen(Vector2(0, 5)), _to_screen(Vector2(0, 15))])
	await _wait(40)
	main._set_tool(Main.Tool.SUTURE)
	_pen_move_px(_to_screen(Vector2(-4, 0)), 0.0, false)
	await _wait(2)
	var hover_needle: String = main.overlay.hover.get("kind", "none")
	await _pen_stroke([_to_screen(Vector2(-4, 0)), _to_screen(Vector2(0, 0)), _to_screen(Vector2(4, 0))])
	await _wait(40)
	_print_stitch("tablet 3 placed with the pen")
	if main._selected_suture >= 0:
		var th: Dictionary = main._thread_of(main._selected_suture)
		var knot := camera.unproject_position(th.knot)
		var end := camera.unproject_position(th.tail_end)
		var out := (end - knot).normalized()
		_pen_move_px(end, 0.0, false)
		await _wait(2)
		var hover_end: String = main.overlay.hover.get("kind", "none")
		var pts := [end]
		for k in range(1, 21):
			pts.append(end + out * px_mm * 0.25 * k)
		_pen_px(end, true)
		await _wait(1)
		for k in range(1, pts.size()):
			_pen_move_px(pts[k], 0.5)
			await _wait(1)
		await _wait(30)
		_print_stitch("tablet 3 pulled 5 mm with the pen")
		_pen_px(pts.back(), false)
		await _wait(30)
		_print_stitch("tablet 3 let go")
		print("tablet 3 hover: over the skin '%s', over the thread's end '%s'" % [hover_needle, hover_end])

	# 4. One finger to two: no jump as the second finger lands or the first
	# lifts, no grab left behind; in Hold, the second finger lets go of the
	# first one's hold and both move the view.
	main.set_finger_mode(Main.FingerMode.NAVIGATE)
	var p0 := _to_screen(Vector2(-12, -8))
	var p1 := _to_screen(Vector2(12, -8))
	_touch_px(0, p0, true)
	for k in range(1, 6):
		_drag_px(0, p0 + Vector2(0, 3.0 * k))
		await _wait(1)
	var before_land := camera.position
	_touch_px(1, p1, true)
	await _wait(1)
	var land_jump := camera.position.distance_to(before_land)
	var size_a := camera.size
	for k in range(1, 8):
		_drag_px(0, p0 + Vector2(-5.0 * k, 15.0))
		_drag_px(1, p1 + Vector2(5.0 * k, 0))
		await _wait(1)
	var zoom := size_a / camera.size
	var before_lift := camera.position
	_touch_px(0, p0 + Vector2(-35, 15), false)
	await _wait(1)
	var lift_jump := camera.position.distance_to(before_lift)
	_drag_px(1, p1 + Vector2(45, 0))  # the remaining finger still pans
	await _wait(1)
	var follows := not camera.position.is_equal_approx(before_lift)
	_touch_px(1, p1 + Vector2(45, 0), false)
	await _wait(1)
	main.set_finger_mode(Main.FingerMode.HOLD)
	var cuts_b := sheet.get_cut_count()
	_touch(0, Vector2(-12, 6), true)
	await get_tree().create_timer(Main.HOLD_ARM_S + 0.1).timeout
	await _wait(1)
	var holds_one: int = main._holds.size()
	_touch(1, Vector2(12, 6), true)
	await _wait(1)
	var holds_two: int = main._holds.size()
	var grabs_two := sheet.get_grab_info().size()
	var cam_b := camera.position
	_drag(0, Vector2(-10, 6))
	_drag(1, Vector2(14, 6))
	await _wait(1)
	var moved := not camera.position.is_equal_approx(cam_b)
	_touch(0, Vector2(-10, 6), false)
	_touch(1, Vector2(14, 6), false)
	await _wait(1)
	print("tablet 4 one->two: Navigate: view moved %.2f px as the second finger landed, %.2f px as the first lifted, zoom x%.2f, the last finger pans on: %s; Hold: holds %d -> %d with two fingers (grabs %d), they move the view: %s, cuts %d -> %d, grabs after %d" % [
		land_jump, lift_jump, zoom, follows, holds_one, holds_two, grabs_two, moved,
		cuts_b, sheet.get_cut_count(), sheet.get_grab_info().size()])

	# 5. Interruptions: the window loses focus while a finger holds and the
	# pen cuts: the hold lets go, the incision cut so far stays as one undo
	# step, and the contacts' late releases make nothing. Then the pen pulls
	# a thread and focus goes: the pull is eased back. Then a cancelled
	# touch (a palm) lets its hold go.
	main._set_tool(Main.Tool.CUT)
	var steps_c: int = main._history.size()
	var cuts_c := sheet.get_cut_count()
	_touch(0, Vector2(-14, -4), true)
	await get_tree().create_timer(Main.HOLD_ARM_S + 0.1).timeout
	await _wait(1)
	var held_c: int = main._holds.size()
	a = _to_screen(Vector2(-6, -15))
	b = _to_screen(Vector2(-6, 15))
	_pen_px(a, true)
	for k in range(1, 16):
		_pen_move_px(a.lerp(b, k / 30.0), 0.5)
		await _wait(1)
	main.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	await _wait(1)
	var after_focus := [main._holds.size(), sheet.get_grab_info().size(), main._touches.size(),
		int(main._history.size()) - steps_c, sheet.get_cut_count() - cuts_c]
	_pen_move_px(a.lerp(b, 0.8), 0.5)  # what arrives after: nothing new
	_pen_px(b, false)
	_touch(0, Vector2(-14, -4), false)
	await _wait(2)
	var late := [int(main._history.size()) - steps_c, sheet.get_cut_count() - cuts_c]
	var pull_line := "no stitch selected"
	main._set_tool(Main.Tool.SUTURE)
	if main._selected_suture >= 0:
		var th2: Dictionary = main._thread_of(main._selected_suture)
		var e2 := camera.unproject_position(th2.tail_end)
		var o2 := (e2 - camera.unproject_position(th2.knot)).normalized()
		var tension0: float = main._selected_info().tension_n
		_pen_px(e2, true)
		for k in range(1, 9):
			_pen_move_px(e2 + o2 * px_mm * 0.4 * k, 0.5)
			await _wait(1)
		var pulling := main._pull_touch != -1
		var tension1: float = main._selected_info().tension_n
		main.notification(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
		await _wait(5)
		pull_line = "pulling %s (tension %.2f -> %.2f N), after focus loss pulling %s, tension %.2f N" % [
			pulling, tension0, tension1, main._pull_touch != -1, main._selected_info().tension_n]
		_pen_px(e2 + o2 * px_mm * 3.2, false)
		await _wait(1)
	_touch(2, Vector2(-14, -4), true)
	await get_tree().create_timer(Main.HOLD_ARM_S + 0.1).timeout
	await _wait(1)
	var held_palm: int = main._holds.size()
	var cancel := InputEventScreenTouch.new()
	cancel.index = 2
	cancel.pressed = false
	cancel.canceled = true
	cancel.position = _to_window(_to_screen(Vector2(-14, -4)))
	Input.parse_input_event(cancel)
	await _wait(1)
	print("tablet 5 interruptions: focus loss with %d hold and a cut under way: holds %d, grabs %d, contacts %d, undo steps +%d, cuts +%d; late releases: steps +%d, cuts +%d; thread: %s; cancelled touch: holds %d -> %d, grabs %d" % [
		held_c, after_focus[0], after_focus[1], after_focus[2], after_focus[3], after_focus[4],
		late[0], late[1], pull_line, held_palm, main._holds.size(), sheet.get_grab_info().size()])

	# 6. Pin: a finger holds, the other hand taps Pin on the dock: lifting
	# the finger leaves a skin hook; the dock's Release lets it go.
	main._set_tool(Main.Tool.CUT)
	_touch(0, Vector2(14, -10), true)
	await get_tree().create_timer(Main.HOLD_ARM_S + 0.1).timeout
	_drag(0, Vector2(17, -10))
	await _wait(2)
	var pin_visible: bool = main.ui.dock._pin.is_visible_in_tree()
	await _tap_button(main.ui.dock._pin)
	_touch(0, Vector2(17, -10), false)
	await _wait(2)
	var hooks: int = main._hooks.size()
	var grabs_pinned := sheet.get_grab_info().size()
	var release_visible: bool = main.ui.dock._release.is_visible_in_tree()
	await _tap_button(main.ui.dock._release)
	await _wait(2)
	print("tablet 6 pin: Pin shown while holding %s; after Pin and lifting: hooks %d, grabs %d; Release shown %s; after Release: hooks %d, grabs %d" % [
		pin_visible, hooks, grabs_pinned, release_visible, main._hooks.size(), sheet.get_grab_info().size()])
