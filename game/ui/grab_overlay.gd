class_name GrabOverlay
extends Control
## Draws each active grab on top of the 3D view:
##   - a circle around the grabbed patch (its radius),
##   - a line from the patch to the finger,
##   - the pulling force in newtons, orange when capped at max_force
##     (the skin is lagging behind the finger: it won't come further).
## and, while an incision is being drawn, the scalpel's path.
## Also each suture (coloured by how close it is to breaking, labelled where
## it helps), recently snapped sutures, the suture being placed, and the
## heatmap's colour bar.
##
## 3D world points are turned into screen pixels with
## Camera3D.unproject_position(), the reverse of the picking ray in main.gd.

var sheet: SkinSheet
var camera: Camera3D
var ui: AppShell
var main: Node            # main.gd: holds the pen markings
## The pen stroke being drawn (screen), its colour and weight (pressure).
var pen_path := PackedVector2Array()
var pen_color := Color.BLACK
var pen_weight := 1.0
## Fingers on the skin that are not using the tool (main.gd): {"pos",
## "role": "hold" | "arming" (k: 0..1) | "nav" | "rest"}.
var contacts: Array = []
## The tool previewed under a hovering pen or mouse (main._hover_preview):
## {"pos", "alpha", "ok" (over skin), "kind", "r" (px), "color"}; {} = none.
var hover := {}
## Screen positions of the incision being drawn (empty when not cutting).
var cut_path := PackedVector2Array()
## Needle entry and current finger (screen) of a stitch being placed (empty otherwise).
var suture_line := PackedVector2Array()
var suture_line_ok := true   # both ends on skin
var selected_suture := -1
## The selected stitch, from main.gd (_stitch_ui): id, tied, holding,
## tightening (held, and thread is being drawn through), n
## (hand's pull), max_n, strength, tension, gap, loop_kpa, met. Empty when
## there is none.
var stitch := {}
## Fusiform excision being designed (screen points, closed; empty otherwise).
var excise_outline := PackedVector2Array()
## Flap being designed (screen points): defect (PackedVector2Array); flaps,
## bases, burow, incisions, key_sutures (Arrays of them); text. Empty when
## not designing.
var flap_preview: Dictionary = {}
## Stress maps: short strokes along the direction of the tension.
var show_tension_lines := true
## Load dots at each suture's needle holes (View panel; off by default).
var show_suture_dots := false
## Labels on placed rulers and angles (View → Measurements). Off, a label
## shows only on the shape being drawn and goes once it is placed.
var show_measurements := false
## Skin hooks (main.gd): grab id -> true; and for fingers still held, how far
## the ring has filled towards setting a hook (id -> 0..1).
var hooks := {}
var hook_progress := {}
var _probe_key: Array = []
var _probe_text := ""
## The look's way of drawing (Look.overlay_style): thread_width,
## thread_color (a real thread; load as rings at the needle holes), ink_bleed,
## outline
## (dark edge under the thread). Empty: plain.
var style := {}
## Where to read the colour map's value (mouse or finger; x < 0: nowhere).
var probe_pos := Vector2(-1, -1)
## Undermining brush outline (x < 0: hidden).
var brush_pos := Vector2(-1, -1)
var brush_radius_px := 0.0

## Suture labels: 0 smart (selected, near breaking, under the mouse), 1 all, 2 none.
var label_mode := 0
## Sutures that snapped recently: {"a", "b" (world), "time" (s, counts down), "text"}.
var snaps: Array[Dictionary] = []

## Smart labels show sutures loaded beyond this fraction of their strength.
const LABEL_LOAD := 0.75
## A snapped suture's mark stays this long (s).
const SNAP_MARK_TIME := 4.0
## An unbreakable thread is coloured green -> red up to this closing force.
const SUTURE_HIGH_N := 3.0

const COLOR_NORMAL := Color(1, 1, 1, 0.9)
const COLOR_LIMITED := Color(1.0, 0.55, 0.1, 0.95)
const COLOR_SCALPEL := Color(0.9, 0.1, 0.15, 0.95)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE  # purely visual; let input through


func _process(delta: float) -> void:
	for s in snaps:
		s.time -= delta
	snaps = snaps.filter(func(s): return s.time > 0.0)
	queue_redraw()  # ask Godot to call _draw() again this frame


## Mark a suture that just snapped (called by main.gd on SkinSheet.suture_snapped).
func add_snap(a: Vector3, b: Vector3, text: String) -> void:
	snaps.append({"a": a, "b": b, "time": SNAP_MARK_TIME, "text": text})


func _draw() -> void:
	if sheet == null or camera == null:
		return
	Prof.begin("draw")
	Prof.begin("draw tension lines")
	if show_tension_lines:
		_draw_tension_lines()
	Prof.end("draw tension lines")
	if cut_path.size() >= 2:
		# Dark halo underneath so the line shows on skin and background alike.
		draw_polyline(cut_path, Color(0, 0, 0, 0.6), 5.0, true)
		draw_polyline(cut_path, COLOR_SCALPEL, 2.5, true)
	var font: Font = Style.FONT_REGULAR
	Prof.begin("draw lesions+marks")
	_draw_lesions()
	_draw_marks()
	Prof.end("draw lesions+marks")
	if excise_outline.size() >= 2:
		draw_polyline(excise_outline, Color(0, 0, 0, 0.6), 4.0, true)
		draw_polyline(excise_outline, Color(0.55, 0.2, 0.85, 0.95), 2.0, true)
	_draw_flap_preview(font)
	Prof.begin("draw sutures")
	_draw_sutures(font)
	Prof.end("draw sutures")
	Prof.begin("draw legend+rstl+probe")
	Prof.begin("legend")
	_draw_legend(font)
	Prof.end("legend")
	Prof.begin("rstl")
	_draw_rstl(font)
	Prof.end("rstl")
	_draw_probe(font)
	Prof.end("draw legend+rstl+probe")
	if brush_pos.x >= 0.0:
		draw_arc(brush_pos, brush_radius_px, 0.0, TAU, 48, Color(0.35, 0.15, 0.45, 0.9), 2.0, true)
		draw_arc(brush_pos, 0.6 * brush_radius_px, 0.0, TAU, 48, Color(0.35, 0.15, 0.45, 0.5), 1.0, true)
	# Orthographic camera: `size` mm spans the viewport height in pixels.
	var px_per_mm := get_viewport_rect().size.y / camera.size
	for g in sheet.get_grab_info():
		var p := camera.unproject_position(g.point)
		var t := camera.unproject_position(g.target)
		var color := COLOR_LIMITED if g.force_limited else COLOR_NORMAL
		draw_line(p, t, color, 2.0, true)
		if g.radius > 0.0:
			draw_arc(p, g.radius * px_per_mm, 0.0, TAU, 48, color, 2.0, true)
		else:
			draw_circle(p, 4.0, color)
		var label := "%.2f N%s" % [g.force, "  (max)" if g.force_limited else ""]
		var pos := t + Vector2(10, -10)
		if hooks.has(g.id):
			_draw_hook(t, p, color)
			# Hooks stay for long: a smaller label, beside the hook.
			_pill(font, t + Vector2(18, 5), label, 12, Color(color, 0.85))
			continue
		draw_circle(t, 5.0, color)
		var k: float = hook_progress.get(g.id, 0.0)
		if k > 0.08:
			# The finger is still: a ring fills up; when full, a hook is set.
			draw_arc(t, 20.0, -PI * 0.5, -PI * 0.5 + TAU * k, 40, Color(1, 1, 1, 0.9), 3.0, true)
			draw_arc(t, 20.0, 0.0, TAU, 40, Color(1, 1, 1, 0.2), 3.0, true)
		_pill(font, pos, label, 16, color)
	_draw_contacts(font)
	_draw_hover()
	Prof.end("draw")


## Fingers not using the tool, so it is clear what each one is moving: a
## hold (teal, filled ring: it moves the skin), a hold about to start (the
## ring filling), a pan / pinch (hollow white ring with arrow ticks: it
## moves the view), a resting finger (faint: it does nothing).
func _draw_contacts(font: Font) -> void:
	for c in contacts:
		var p: Vector2 = c.pos
		match c.role:
			"hold":
				draw_circle(p, 26.0, Color(Style.ACCENT, 0.22))
				draw_arc(p, 26.0, 0.0, TAU, 40, Color(0, 0, 0, 0.5), 6.0, true)
				draw_arc(p, 26.0, 0.0, TAU, 40, Style.ACCENT, 3.5, true)
				_pill(font, p + Vector2(-22, 46), "Holding", 12, Style.ACCENT)
			"arming":
				draw_arc(p, 26.0, 0.0, TAU, 40, Color(Style.ACCENT, 0.25), 3.0, true)
				draw_arc(p, 26.0, -PI * 0.5, -PI * 0.5 + TAU * float(c.get("k", 0.0)), 40, Style.ACCENT, 3.0, true)
			"nav":
				draw_arc(p, 24.0, 0.0, TAU, 40, Color(0, 0, 0, 0.45), 5.0, true)
				draw_arc(p, 24.0, 0.0, TAU, 40, Color(1, 1, 1, 0.8), 2.0, true)
				for k in 4:  # arrow ticks: this finger moves the view
					var u := Vector2.from_angle(k * PI * 0.5)
					draw_line(p + u * 29.0, p + u * 35.0, Color(1, 1, 1, 0.8), 2.0, true)
			_:
				draw_arc(p, 20.0, 0.0, TAU, 32, Color(1, 1, 1, 0.22), 1.5, true)


## The tool under a hovering pen or mouse: nothing changes until it touches.
## Light strokes on a dark halo, readable on skin and on every colour map.
func _draw_hover() -> void:
	if hover.is_empty():
		return
	var a: float = hover.alpha
	var p: Vector2 = hover.pos
	var halo := Color(0, 0, 0, 0.55 * a)
	var white := Color(1, 1, 1, 0.95 * a)
	var bad := Color(0.95, 0.2, 0.2, 0.95 * a)
	var ok: bool = hover.ok
	var r: float = hover.r
	match hover.kind:
		"blade":  # where the blade goes in: a sharp red point in a ring
			var c := Color(COLOR_SCALPEL, a) if ok else Color(0.6, 0.6, 0.6, 0.8 * a)
			draw_arc(p, 9.0, 0.0, TAU, 28, halo, 4.0, true)
			draw_arc(p, 9.0, 0.0, TAU, 28, white, 1.5, true)
			draw_circle(p, 3.0, halo)
			draw_circle(p, 2.2, c)
		"needle":  # the needle's entry point
			var c := Color(0.25, 0.45, 1.0, a) if ok else bad
			draw_circle(p, 5.5, halo)
			draw_circle(p, 3.8, c)
			draw_arc(p, 10.0, 0.0, TAU, 28, Color(c, 0.6 * a), 1.5, true)
		"handle":  # the thread end (or knot) a press takes hold of
			draw_arc(p, 16.0, 0.0, TAU, 32, halo, 5.0, true)
			draw_arc(p, 16.0, 0.0, TAU, 32, white, 2.5, true)
		"brush", "forceps", "lesion", "eraser":
			var c := white if ok or hover.kind == "eraser" else bad
			if r < 2.0:  # a single-point grab
				draw_circle(p, 4.0, halo)
				draw_circle(p, 2.5, c)
			else:
				draw_arc(p, r, 0.0, TAU, 48, halo, 4.0, true)
				draw_arc(p, r, 0.0, TAU, 48, c, 1.5, true)
			draw_circle(p, 1.8, c)
		"hook":  # a hook a press would pick up
			draw_arc(p, 15.0, 0.0, TAU, 32, halo, 5.0, true)
			draw_arc(p, 15.0, 0.0, TAU, 32, white, 2.5, true)
		"nib":  # the marker's tip, in its ink
			var ink: Color = hover.get("color", Color.BLACK)
			draw_circle(p, 5.0, Color(1, 1, 1, 0.7 * a))
			draw_circle(p, 3.2, Color(ink, a))
		_:  # crosshair
			for d in [Vector2(1, 0), Vector2(0, 1)]:
				draw_line(p - d * 9.0, p + d * 9.0, halo, 4.0, true)
				draw_line(p - d * 9.0, p + d * 9.0, white if ok else bad, 1.5, true)


## A skin hook: a ring where it holds (tap or drag it there) with a small
## hook shape pointing at the skin it pulls.
func _draw_hook(at: Vector2, skin: Vector2, color: Color) -> void:
	var dir := (skin - at).normalized() if at.distance_to(skin) > 2.0 else Vector2.DOWN
	draw_circle(at + Vector2(1.5, 2), 11.0, Color(0, 0, 0, 0.3))
	draw_circle(at, 11.0, Color(0.12, 0.13, 0.16, 0.92))
	draw_arc(at, 11.0, 0.0, TAU, 32, color, 2.0, true)
	# The hook: a shank towards the skin ending in a curl.
	var side := Vector2(-dir.y, dir.x)
	var pts := PackedVector2Array()
	for i in 10:
		var u := i / 9.0
		pts.append(at - dir * 5.0 + dir * 9.0 * minf(u * 1.6, 1.0) + side * 3.5 * maxf(0.0, u * 1.6 - 1.0) * 1.6)
	pts.append(at + dir * 4.0 + side * 3.5)
	pts.append(at + dir * 1.0 + side * 4.0)
	draw_polyline(pts, Color(0.92, 0.94, 1.0), 2.0, true)


func _draw_sutures(font: Font) -> void:
	if suture_line.size() == 2:
		_draw_needle(suture_line[0], suture_line[1], suture_line_ok)
	var mouse := get_viewport().get_mouse_position()
	var hovered := -1
	var best := 12.0  # px
	var infos: Array = sheet.get_suture_info()
	var by_id := {}
	for su in infos:
		by_id[su.id] = su
		var d := Geometry2D.get_closest_point_to_segment(mouse, camera.unproject_position(su.a),
			camera.unproject_position(su.b)).distance_to(mouse)
		if d < best:
			best = d
			hovered = su.id
	# World ground plane (x, z) -> screen: affine for the orthographic camera,
	# so whole polylines are mapped natively (xf * PackedVector2Array).
	var o := camera.unproject_position(Vector3.ZERO)
	var xf := Transform2D(camera.unproject_position(Vector3.RIGHT) - o,
		camera.unproject_position(Vector3.BACK) - o, o)
	var threads := {}
	for th in sheet.get_threads():
		if by_id.has(th.id):
			threads[th.id] = th
			_draw_thread(th, by_id[th.id], xf)
	for su in infos:
		# Text only where it helps (see label_mode): with many sutures, labels
		# on every one cover the wound.
		var show := label_mode == 1
		if label_mode == 0:
			show = su.id == selected_suture or su.id == hovered or su.load >= LABEL_LOAD
		if not show:
			continue
		var a := camera.unproject_position(su.a)
		var b := camera.unproject_position(su.b)
		var label: String
		if su.slack:
			label = "loose"
		elif su.strength_n > 0.0:
			label = "%.1f N  %.0f%%" % [su.tension_n, su.load * 100.0]
		else:
			label = "%.1f N" % su.tension_n
		if su.load > 1.0:
			label += "  OVER"
		if su.id == selected_suture and not su.slack:
			# Loop stress: stress along the thread in the tissue the loop
			# holds (+ stretched, - squeezed).
			label += "  %+.0f kPa" % su.loop_stress_kpa
		if threads.has(su.id) and su.id == selected_suture and not threads[su.id].locked:
			# Clear of the ring at the exit, where the thread is taken hold of.
			var clear := (b - a).normalized() * 12.0
			a -= clear
			b += clear
		_pill(font, _beyond_end(font, a, b, label, 12), label, 12, _suture_color(su))
	if not stitch.is_empty() and threads.has(stitch.id):
		_draw_stitch_ui(font, threads[stitch.id])
	_draw_snaps(font)


## Colour by load: how close the thread is to its breaking strength (green,
## yellow at 50%, red at 100%; over 100% it flashes). An unbreakable thread
## is coloured by its tension instead; a loose one is grey.
func _suture_color(su: Dictionary) -> Color:
	if su.slack:
		return Color(0.7, 0.7, 0.7)
	var color := _load_color(su.load if su.strength_n > 0.0 else su.force / SUTURE_HIGH_N)
	if su.load > 1.0 and fmod(Time.get_ticks_msec() / 250.0, 2.0) < 1.0:
		color = Color(1, 1, 1)
	return color


## One stitch's thread (SkinSheet.get_threads entry): the loop over the
## wound and the two tails, as polylines with a shadow that falls further
## from the thread the higher it is off the skin (a lifted tail). The knot is
## drawn between the strands and the tails: see _knot_ropes.
func _draw_thread(th: Dictionary, su: Dictionary, xf: Transform2D) -> void:
	var tw: float = style.get("thread_width", 2.5)
	var real: Variant = style.get("thread_color")
	var color := _suture_color(su)
	var col: Color = real if real != null else color
	# The shadow: where the extension says it falls (further for a lifted
	# thread), plus a small constant offset so a thread lying on the skin
	# still shows one.
	var xs := xf.translated(Vector2(0.9, 1.5))
	var loop_pts: PackedVector2Array = xf * (th.loop_2d as PackedVector2Array)
	var loop_sh: PackedVector2Array = xs * (th.loop_shadow_2d as PackedVector2Array)
	var knot := camera.unproject_position(th.knot)
	var at := _nearest_point(loop_pts, knot)
	var fr := _knot_frame(loop_pts, at, tw)
	var knot_w := minf(tw, fr[0].length() / 3.5)
	var side := fr[1] * knot_w
	# While the thread is pulled only the first throw is there to slide, also
	# on a stitch tied before; let go, and the knot is tied.
	var square: bool = th.locked and not (stitch.get("id", -1) == su.id and stitch.get("tightening", false))
	var ropes := _knot_ropes(loop_pts[at], fr[0], side, square)
	# [points, shadow, width]: the strands from the holes, the tails, the knot.
	var polys := []
	var strands := _join_knot(loop_pts, at, -fr[0], fr[0])
	var strands_sh := _join_knot(loop_sh, at, -fr[0], fr[0])
	var tails: PackedVector2Array = xf * (th.tails_2d as PackedVector2Array)
	var mid := _nearest_point(tails, knot)
	var top := side * (2.0 * (KNOT_LEG if square else KNOT_TWIST))
	var ears := _join_knot(tails, mid, top - fr[0], top + fr[0], square)
	var ears_sh := _join_knot(xs * (th.tails_shadow_2d as PackedVector2Array), mid, top - fr[0], top + fr[0], square)
	for n in 2:
		polys.append([strands[n], strands_sh[n], tw])
		polys.append([ears[n], ears_sh[n], tw])
	for rope in ropes:
		polys.append([rope, Transform2D(0.0, Vector2(0.9, 1.5)) * rope, knot_w])
	# Needle holes, under the thread.
	if loop_pts.size() >= 2:
		for h in [loop_pts[0], loop_pts[loop_pts.size() - 1]]:
			draw_circle(h, 2.2, Color(0.25, 0.04, 0.04, 0.9))
			if show_suture_dots:
				draw_arc(h, 4.5 if su.load > 1.0 else 4.0, 0.0, TAU, 20, Color(color, 0.85), 1.5, true)
	# (Anti-aliasing builds extra geometry per call: only where it shows,
	# not on the soft shadow or the thin highlight.)
	for pp in polys:
		if pp[0].size() >= 2:
			draw_polyline(pp[1], Color(0, 0, 0, 0.25), pp[2] + 1.0)
	if su.id == selected_suture:
		for pp in polys:
			if pp[0].size() >= 2:
				draw_polyline(pp[0], Color(1, 1, 1, 0.85), pp[2] + 4.5, true)
	for pp in polys:
		if pp[0].size() >= 2:
			_draw_strand(pp[0], col, pp[2], real != null, style.get("glow", false))
	# The crossings, over what is drawn already: the second rope passes over
	# the first everywhere but in the middle, where the first is on top.
	var middle := ropes[0].slice(int(ropes[0].size() * 0.36), int(ropes[0].size() * 0.64) + 1)
	var over := [ropes[1], middle]
	if square:  # the bight crosses the middle twice, going and coming back
		var n: int = ropes[0].size()
		over = [ropes[1], ropes[0].slice(KNOT_MID - 2, KNOT_MID + 3),
			ropes[0].slice(n - KNOT_MID - 3, n - KNOT_MID + 2)]
	# An edge between the strands, or a black thread's crossings would not show.
	var edge := Color(0.78, 0.74, 0.72) if real != null else Color(0.08, 0.04, 0.04)
	for pts in over:
		draw_polyline(pts, edge, knot_w + maxf(0.8, 0.4 * knot_w), true)
		draw_polyline(pts, col, knot_w, true)
	if not th.locked:
		# Not tied off yet: an amber ring until it is.
		draw_arc(knot + 0.5 * top, fr[0].length() + 6.0, 0.0, TAU, 28, Color(1.0, 0.72, 0.2, 0.8), 1.5, true)


func _draw_strand(pts: PackedVector2Array, col: Color, width: float, real: bool, glow: bool) -> void:
	if glow:
		draw_polyline(pts, Color(col, 0.18), width + 10.0, true)
		draw_polyline(pts, Color(col, 0.3), width + 5.0, true)
	if not real:
		draw_polyline(pts, Color(0.08, 0.04, 0.04, 0.75), width + 2.0, true)
	draw_polyline(pts, col, width, true)
	if real:
		# Monofilament catches the light: a thin highlight along it.
		var hl := Transform2D(0.0, Vector2(-0.4, -0.5)) * pts
		draw_polyline(hl, Color(1, 1, 1, 0.22), maxf(0.8, width * 0.35))


## The knot's shape, in thread widths: its greatest half length; half the
## distance between a bight's two legs, and between them where it wraps the
## other bight; and half the height of the loose throw's twist.
const KNOT_HALF := 4.5
const KNOT_LEG := 0.6
const KNOT_WRAP := 1.65
const KNOT_TWIST := 0.8
## The point of a tied rope (see _knot_ropes) at the middle of the knot.
const KNOT_MID := 9


func _nearest_point(pts: PackedVector2Array, p: Vector2) -> int:
	var best := 0
	for i in pts.size():
		if pts[i].distance_squared_to(p) < pts[best].distance_squared_to(p):
			best = i
	return best


## Half the knot's extent along the stitch (px), and the unit vector across
## it towards the tails' side, with the knot at loop[at].
func _knot_frame(loop: PackedVector2Array, at: int, tw: float) -> Array[Vector2]:
	var a := loop[0]
	var b := loop[loop.size() - 1]
	var dir := (b - a).normalized() if a.distance_to(b) > 1.0 else Vector2.RIGHT
	# Zoomed out, or on a small bite: smaller, so some thread shows either side.
	var half := minf(minf(KNOT_HALF * tw, 0.25 * a.distance_to(b)),
		0.8 * minf(loop[at].distance_to(a), loop[at].distance_to(b)))
	return [dir * maxf(half, 1.0), dir.orthogonal()]


## The two ropes of the knot, seen from above; the first comes from the entry
## (left, say), the second is its mirror image. `side`: one thread width across.
##
## Tied: a square (reef) knot, two interlocked bights. Each rope comes in,
## wraps round the other bight's legs and goes back out beside itself, so
## each ear lies next to its own strand and both ears are on the same side of
## the stitch (on opposite sides it would be a thief knot; an ear and its
## strand on different sides of the other bight, a granny).
##
## Loose, or being tightened: the first throw, the two ropes twisted round each other, so each
## goes on to the far side: three crossings, the middle one the other way up.
func _knot_ropes(k: Vector2, half: Vector2, side: Vector2, tied: bool) -> Array[PackedVector2Array]:
	var pts := PackedVector2Array()  # x along (-1..1), y across (thread widths, 0 = the strands' line)
	if tied:
		for i in 13:  # the strand's leg, widening round the other bight
			var x := lerpf(-1.0, 0.3, i / 12.0)
			pts.append(Vector2(x, -lerpf(KNOT_LEG, KNOT_WRAP, smoothstep(-0.3, 0.3, x))))
		for i in range(1, 12):  # the bend
			var ang := PI * (i / 12.0 - 0.5)
			pts.append(Vector2(0.3 + 0.3 * cos(ang), KNOT_WRAP * sin(ang)))
		for i in range(12, -1, -1):  # back out as the ear
			pts.append(Vector2(pts[i].x, -pts[i].y))
	else:
		for i in 25:
			var t := i / 24.0
			pts.append(Vector2(2.0 * t - 1.0, -KNOT_TWIST * cos(3.0 * PI * t)))
	var base := k + side * (KNOT_LEG if tied else KNOT_TWIST)
	return [Transform2D(half, side, base) * pts, Transform2D(-half, side, base) * pts]


## A thread through the knot (its point `at`) opened up to make room for it:
## the parts before and after, ending `before` and `after` from where the
## knot was. The shift fades towards their far ends, which stay put; `whole`:
## it does not (trimmed ears stick out of the knot, whatever the zoom).
func _join_knot(line: PackedVector2Array, at: int, before: Vector2, after: Vector2,
		whole := false) -> Array[PackedVector2Array]:
	var first := line.slice(0, at + 1)
	var second := line.slice(at)
	if whole:
		return [Transform2D(0.0, before) * first, Transform2D(0.0, after) * second]
	for i in first.size():
		first[i] += before * (float(i) / maxi(first.size() - 1, 1))
	for i in second.size():
		second[i] += after * (1.0 - float(i) / maxi(second.size() - 1, 1))
	return [first, second]


## The selected stitch: where to take hold (a pulsing ring on the thread's
## end until the knot is tied, then a quiet one on the knot), and while the
## thread is held, a tension gauge round the knot.
func _draw_stitch_ui(font: Font, th: Dictionary) -> void:
	var k := camera.unproject_position(th.knot)
	var end := camera.unproject_position(th.tail_end)
	var t := Time.get_ticks_msec() / 1000.0
	var white := Color(1, 1, 1, 0.92)
	if not stitch.holding:
		if stitch.tied:
			# Round the knot, not through it (as large as _knot_frame draws it).
			var span := camera.unproject_position(th.loop[0]).distance_to(
				camera.unproject_position(th.loop[th.loop.size() - 1]))
			var half := minf(KNOT_HALF * float(style.get("thread_width", 2.5)), 0.25 * span)
			draw_arc(k, maxf(half + 5.0, 13.0), 0.0, TAU, 32, Color(1, 1, 1, 0.55), 1.5, true)
		else:
			var pulse := 0.5 + 0.5 * sin(t * 4.0)
			draw_arc(end, 12.0 + 3.0 * pulse, 0.0, TAU, 32, Color(1, 1, 1, 0.45 + 0.4 * pulse), 2.5, true)
			draw_circle(end, 4.0, white)
		return

	# Tension gauge: a 270 degree arc round the knot, filled to the thread's
	# tension; a white tick for the hand's pull, a red one at the thread's
	# breaking strength, a green one where the wound edges met.
	var r := GAUGE_R
	var start := PI * 0.75
	var sweep := PI * 1.5
	var cap: float = stitch.max_n
	var frac := clampf(maxf(stitch.tension, stitch.n) / cap, 0.0, 1.0)
	var load: float = stitch.tension / stitch.strength if stitch.strength > 0.0 else stitch.tension / cap
	draw_arc(k, r, start, start + sweep, 40, Color(0, 0, 0, 0.45), 7.0, true)
	draw_arc(k, r, start, start + sweep, 40, Color(1, 1, 1, 0.15), 5.0, true)
	if frac > 0.0:
		draw_arc(k, r, start, start + sweep * frac, 40, _load_color(load), 5.0, true)
	var tick := func(value: float, c: Color, w: float):
		var a := start + sweep * clampf(value / cap, 0.0, 1.0)
		var u := Vector2(cos(a), sin(a))
		draw_line(k + u * (r - 7.0), k + u * (r + 7.0), c, w, true)
	if stitch.strength > 0.0:
		tick.call(stitch.strength, Color(0.95, 0.15, 0.1), 2.5)
	if stitch.met > 0.0:
		tick.call(stitch.met, Color(0.3, 1.0, 0.45), 2.5)
	tick.call(stitch.n, white, 2.0)
	var state: String
	if stitch.gap < 0.0:
		state = ""
	elif stitch.gap >= 0.2:
		state = "gap %.1f mm" % stitch.gap
	elif stitch.loop_kpa < -20.0:
		state = "squeezing (%+.0f kPa)" % stitch.loop_kpa
	else:
		state = "edges together"
	var text := "%.2f N" % stitch.tension + ("  ·  " + state if state != "" else "")
	_pill(font, k + Vector2(-0.5 * font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x, r + 24.0),
		text, 13, _load_color(load))


const GAUGE_R := 40.0  # px, the tension gauge round a held stitch's knot


## Placing a stitch: a curved needle (3/8 of a circle) from where it went in
## to the finger, blue while both ends are on skin, red otherwise.
func _draw_needle(a: Vector2, b: Vector2, ok: bool) -> void:
	var c := Color(0.2, 0.35, 1.0) if ok else Color(0.9, 0.15, 0.15)
	draw_circle(a, 3.5, c)
	var chord := b - a
	var length := chord.length()
	if length < 3.0:
		return
	# The arc through a and b bulging by s: radius from the chord and sagitta.
	var n := Vector2(-chord.y, chord.x) / length
	var s := 0.35 * length
	var radius := (length * length * 0.25 + s * s) / (2.0 * s)
	var centre := (a + b) * 0.5 - n * (radius - s)
	var ang_a := (a - centre).angle()
	var delta := wrapf((b - centre).angle() - ang_a, -PI, PI)
	var pts := PackedVector2Array()
	for i in 21:
		var ang := ang_a + delta * i / 20.0
		pts.append(centre + Vector2(cos(ang), sin(ang)) * radius)
	draw_polyline(pts, Color(0, 0, 0, 0.55), 5.0, true)
	draw_polyline(pts, Color(0.86, 0.88, 0.92).lerp(c, 0.25), 2.6, true)
	draw_circle(b, 3.5, c)


## Where a suture's label goes: past the thread's right-hand end, in line
## with the thread, so it sits on intact skin beside the wound rather than
## over it (the selected suture's buttons go past the other end). Returns
## the text's baseline start for _pill.
func _beyond_end(font: Font, a: Vector2, b: Vector2, text: String, size: int) -> Vector2:
	var right := b if b.x >= a.x else a
	var left := a if b.x >= a.x else b
	var dir := (right - left).normalized() if left.distance_to(right) > 1.0 else Vector2.RIGHT
	var p := right + dir * 16.0
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	# A thread pointing up or down: put the text beside the end, centred.
	if absf(dir.x) < 0.35:
		p.x -= 0.5 * w
		p.y += 6.0 if dir.y > 0.0 else -2.0
		if dir.y > 0.0:
			p.y += font.get_ascent(size)
	else:
		p.y += 0.35 * font.get_ascent(size)
	return p


## Green (0) -> yellow (0.5) -> red (1 and beyond).
func _load_color(t: float) -> Color:
	t = clampf(t, 0.0, 1.0)
	if t < 0.5:
		return Color(0.1, 0.8, 0.2).lerp(Color(1.0, 0.85, 0.1), 2.0 * t)
	return Color(1.0, 0.85, 0.1).lerp(Color(0.95, 0.1, 0.1), 2.0 * t - 1.0)


## A snapped suture: the two needle holes with short loose thread ends,
## fading out, and what happened.
func _draw_snaps(font: Font) -> void:
	for s in snaps:
		var alpha := clampf(s.time / SNAP_MARK_TIME * 2.0, 0.0, 1.0)
		var red := Color(0.95, 0.15, 0.1, alpha)
		var a := camera.unproject_position(s.a)
		var b := camera.unproject_position(s.b)
		var dir := (b - a).normalized() if a.distance_to(b) > 1.0 else Vector2.RIGHT
		var side := Vector2(-dir.y, dir.x)
		# Each end: a hole and a curled thread end pointing back at the wound.
		draw_circle(a, 3.0, red)
		draw_circle(b, 3.0, red)
		draw_polyline(PackedVector2Array([a, a + dir * 7.0 + side * 3.0, a + dir * 10.0 - side * 2.0]),
			red, 2.0, true)
		draw_polyline(PackedVector2Array([b, b - dir * 7.0 - side * 3.0, b - dir * 10.0 + side * 2.0]),
			red, 2.0, true)
		var pos := (a + b) * 0.5 + Vector2(8, 14)
		_pill(font, pos, s.text, 13, red)


## The flap design under the finger: the flaps shaded, the defect (purple,
## removed) and any Burow's triangles, the incisions (red), the uncut bases
## (green, what the flaps stay attached by) and dotted lines for the key
## sutures.
func _draw_flap_preview(font: Font) -> void:
	if flap_preview.is_empty():
		return
	for flap in flap_preview.flaps:
		_fill(flap, Color(0.3, 0.6, 1.0, 0.25))
	var defect: PackedVector2Array = flap_preview.defect
	var removed: Array = [defect]
	removed.append_array(flap_preview.burow)
	for d in removed:
		if d.size() >= 2:
			_fill(d, Color(0.55, 0.2, 0.85, 0.25))
			draw_polyline(d, Color(0, 0, 0, 0.6), 4.0, true)
			draw_polyline(d, Color(0.55, 0.2, 0.85, 0.95), 2.0, true)
	for inc in flap_preview.incisions:
		if inc.size() >= 2:
			draw_polyline(inc, Color(0, 0, 0, 0.6), 4.0, true)
			draw_polyline(inc, COLOR_SCALPEL, 2.0, true)
	for base in flap_preview.bases:
		for k in range(base.size() - 1):
			draw_dashed_line(base[k], base[k + 1], Color(0.2, 0.85, 0.3, 0.95), 2.0, 6.0)
	for k in flap_preview.key_sutures:
		if k.size() == 2:
			draw_dashed_line(k[0], k[1], Color(0.2, 0.35, 1.0, 0.9), 1.5, 4.0)
			draw_circle(k[0], 3.0, Color(0.2, 0.35, 1.0))
			draw_circle(k[1], 3.0, Color(0.2, 0.35, 1.0))
	var anchor := defect[0] if defect.size() > 0 else Vector2.ZERO
	if defect.is_empty() and not flap_preview.incisions.is_empty() and flap_preview.incisions[0].size() > 0:
		anchor = flap_preview.incisions[0][0]
	_pill(font, anchor + Vector2(10, -12), flap_preview.text, 13, Color(0.95, 0.95, 0.95))


## Fill a closed outline (its last point repeats the first) if it is a
## proper polygon.
func _fill(outline: PackedVector2Array, color: Color) -> void:
	if outline.size() < 4:
		return
	var poly := outline.slice(0, outline.size() - 1)
	if Geometry2D.triangulate_polygon(poly).size() > 0:
		draw_colored_polygon(poly, color)


## Stress maps: a stroke along the principal direction every few mm, longer
## and darker where the stress is higher. Around a flap they show the lines
## of tension: where the closure pulls, and which way.
func _draw_tension_lines() -> void:
	if sheet.heatmap not in [1, 2, 4]:
		return
	var px_per_mm := get_viewport_rect().size.y / camera.size
	# About 22 px apart on screen, whatever the zoom (but not finer than 1.5 mm).
	var spacing := maxf(22.0 / px_per_mm, 1.5)
	var d: Dictionary = sheet.get_tension_lines(snappedf(spacing, 0.5))
	if d.is_empty():
		return
	var seg: PackedVector3Array = d.segments
	var strength: PackedFloat32Array = d.strength
	for i in strength.size():
		var a := camera.unproject_position(seg[2 * i])
		var b := camera.unproject_position(seg[2 * i + 1])
		var t := clampf(strength[i], 0.0, 1.0)
		draw_line(a, b, Color(0.05, 0.04, 0.08, 0.45 + 0.45 * t), 1.2 + 2.0 * t, true)


## The colour map's value under the mouse or finger, in a small pill.
func _draw_probe(font: Font) -> void:
	if probe_pos.x < 0.0 or sheet.heatmap == 0 or ui.is_over_ui(probe_pos):
		return
	# Looking up the point on the mesh is not free: ask again only when the
	# pointer, the view or the skin changed.
	var key := [probe_pos, camera.position, camera.size, sheet.get_render_version(), sheet.heatmap]
	if key != _probe_key:
		_probe_key = key
		_probe_text = ""
		var origin := camera.project_ray_origin(probe_pos)
		var hit = Plane(Vector3.UP, 0.0).intersects_ray(origin, camera.project_ray_normal(probe_pos))
		if hit != null:
			var r: Dictionary = sheet.sample_heatmap(hit)
			if r.ok:
				_probe_text = r.text
	if _probe_text != "":
		_pill(font, probe_pos + Vector2(16, 28), _probe_text, 12, Style.TEXT)


## The colour map's legend: a compact horizontal bar in a card at the
## bottom-left of the skin area, low values on the left. Ticks mark the
## contour lines drawn on the skin.
func _draw_legend(font: Font) -> void:
	var legend: Dictionary = sheet.get_heatmap_legend()
	if legend.is_empty():
		return
	var colors: PackedColorArray = legend.colors
	var fr := ui.free_rect()
	var w := clampf(fr.size.x * 0.45, 170.0, 240.0)
	var h := 10.0
	# Bottom-left of the skin area; on a phone, top-left, below the results
	# card (the bottom is busy with hints and the settings strip).
	var y := ui.overlay_top() if ui.narrow else fr.end.y - 104.0
	var card := Rect2(Vector2(fr.position.x + 12.0, y), Vector2(w + 28.0, 92.0))
	draw_style_box(Style.box(Color(Style.SURFACE, 0.94), Style.RADIUS_CARD, Style.BORDER), card)
	var origin := card.position + Vector2(14, 36)
	var n := colors.size()
	for i in n:
		draw_rect(Rect2(origin + Vector2(w * i / n, 0), Vector2(w / n + 1.0, h)), colors[i])
	var ticks: int = legend.get("ticks", 0)
	for k in range(1, ticks):
		var x := origin.x + w * k / ticks
		draw_line(Vector2(x, origin.y), Vector2(x, origin.y + h), Color(0, 0, 0, 0.45), 1.0)
	var dim := Style.TEXT_DIM
	var title: String = legend.title
	if legend.get("auto", false):
		title += "  ·  auto scale"
	draw_string(font, card.position + Vector2(14, 24), title, HORIZONTAL_ALIGNMENT_LEFT, w, 13, Style.TEXT)
	draw_string(font, origin + Vector2(0, h + 16), legend.low, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, dim)
	draw_string(font, origin + Vector2(0, h + 16), legend.high, HORIZONTAL_ALIGNMENT_RIGHT, w, 11, dim)
	var note: String = legend.extreme
	if show_tension_lines and sheet.heatmap in [1, 2, 4]:
		note += "  ·  strokes: " + ("squeeze" if sheet.heatmap == 4 else "pull")
	draw_string(font, origin + Vector2(0, h + 32), note, HORIZONTAL_ALIGNMENT_LEFT, w, 11, dim)


## Small compass, top-right of the 3D view: the RSTL (fibre) direction.
func _draw_rstl(font: Font) -> void:
	if sheet.fibre_stiffness_kpa <= 0.0 and sheet.prestretch_along_pct <= 0.0 \
			and sheet.prestretch_across_pct <= 0.0:
		return
	# Bottom-right corner of the skin area (clear of the top bar and panel);
	# on a phone, smaller and top-right (the bottom is busy).
	var fr := ui.free_rect()
	var k := 0.75 if ui.narrow else 1.0
	var centre := Vector2(fr.end.x - 32.0, ui.overlay_top() + 32.0) if ui.narrow \
		else Vector2(fr.end.x - 52.0, fr.end.y - 64.0)
	# Screen y points down while the sheet's y points up: flip the angle.
	var a := deg_to_rad(sheet.fibre_angle_deg)
	var d := Vector2(cos(a), -sin(a)) * 28.0 * k
	draw_circle(centre, 40.0 * k, Color(0, 0, 0, 0.45))
	for off in [-10.0, 0.0, 10.0]:
		var n: Vector2 = Vector2(-d.y, d.x).normalized() * off * k
		draw_line(centre - d + n, centre + d + n, Color(0.95, 0.85, 0.7, 0.9), 2.0, true)
	draw_string(font, centre + Vector2(-16, 34) * k, "RSTL", HORIZONTAL_ALIGNMENT_LEFT, -1, int(12 * k),
		Color(0.95, 0.85, 0.7))


## Lesions: the looks' skin shaders draw them (lesions.gdshaderinc). Here:
## a brown disc instead where they can't (the Classic look, or a colour map
## on), following the skin as it deforms (parts cut out are not drawn); and
## a red outline round an incompletely excised lesion, whatever the look.
## Set by main.gd from Look.draws_lesions().
var lesions_in_skin := false
## Disc colours by type (BCC pearly pink, SCC crusted tan, melanoma dark brown).
const LESION_FILL := [Color(0.88, 0.66, 0.66, 0.9), Color(0.78, 0.62, 0.42, 0.9), Color(0.27, 0.16, 0.1, 0.9)]


func _draw_lesions() -> void:
	var discs := not lesions_in_skin or sheet.heatmap != 0
	for l in sheet.get_lesion_info():
		var pieces: Array = l.outline
		var incomplete: bool = l.excised and not l.complete
		if not discs and not incomplete:
			continue
		var edge := Color(0.9, 0.1, 0.1, 0.95) if incomplete else Color(0.2, 0.1, 0.05, 0.9)
		for piece in pieces:
			var pts := PackedVector2Array()
			for p in piece:
				pts.append(camera.unproject_position(p))
			if pts.size() < 2:
				continue
			if discs and pieces.size() == 1 and pts.size() > 40:  # whole lesion still on skin: fill it
				# (Without the repeated closing point: the polygon fill wants each corner once.)
				draw_colored_polygon(pts.slice(0, pts.size() - 1), LESION_FILL[clampi(int(l.get("kind", 0)), 0, 2)])
			draw_polyline(pts, edge, 2.0, true)


## A text label on a rounded dark pill (readable over skin and heatmaps).
## `pos` is the text's baseline start, as for draw_string.
func _pill(font: Font, pos: Vector2, text: String, size: int, color: Color) -> void:
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var asc := font.get_ascent(size)
	var r := Rect2(pos + Vector2(-7, -asc - 4), Vector2(w + 14, asc + font.get_descent(size) + 8))
	var bg := Style.box(Color(Style.BG, 0.82 * color.a), 9)
	draw_style_box(bg, r)
	draw_string(font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


## Markings (main.marks): each is kept in rest coordinates and drawn where
## that tissue is now, so it stretches with the skin; parts over a wound or
## an excised area are not drawn. Rulers and angles get their scale, arc and
## a label: the value as drawn, and what it measures now if that differs.
## Then the shape and the pen stroke being drawn.
##
## The markings on screen are cached: mapping them (dense, ~2 points per mm)
## and projecting every point each frame would cost a phone real time. They
## only change when the skin moves, the view moves or a marking is edited.
var _marks_key: Array = []
var _marks_screen: Array = []  # one _mark_on_screen() per marking
## The shape being drawn in the Plan mode (main.gd), drawn like a marking.
var plan_preview: Dictionary = {}

const DASH_PX := 9.0
const GAP_PX := 6.0
const DOT_PX := 7.0       # dot spacing


## The markings as drawn on screen, in the order of main.marks (the Erase
## tool picks from these).
func marks_on_screen() -> Array:
	var key: Array = [sheet.get_render_version(), camera.position, camera.size,
		get_viewport_rect().size, main.marks.size(), main.marks.hash()]
	if key == _marks_key:
		return _marks_screen
	_marks_key = key
	_marks_screen = []
	for m in main.marks:
		_marks_screen.append(_mark_on_screen(m))
	return _marks_screen


## One marking on screen: {"color", "style", "pieces": [PackedVector2Array],
## "extra": [PackedVector2Array] (thin solid strokes: ruler ticks, angle
## arc), "label", "label_at"}.
func _mark_on_screen(m: Dictionary) -> Dictionary:
	var pieces: Array = []
	for piece in sheet.rest_to_world(m.rest):
		if piece.size() < 2:
			continue
		var pts := PackedVector2Array()
		pts.resize(piece.size())
		for k in piece.size():
			pts[k] = camera.unproject_position(piece[k])
		pieces.append(pts)
	var d := {"color": ContextPanel.PEN_COLORS[m.color], "style": m.get("style", 0), "pieces": pieces,
		"extra": [], "label": "", "label_at": Vector2.ZERO, "weight": m.get("weight", 1.0)}
	match m.get("kind", "pen"):
		"ruler":
			_ruler_extras(m.rest, d)
		"angle":
			_angle_extras(m.rest, d)
	if m.has("preview_label") and not pieces.is_empty():
		var last: PackedVector2Array = pieces[pieces.size() - 1]
		d.label = m.preview_label
		d.label_at = last[last.size() - 1] + Vector2(0, -24)
	return d


## Where rest point X is now: {"screen": Vector2, "mm": Vector2}, or {} off the skin.
func _now(X: Vector2) -> Dictionary:
	var p: Dictionary = sheet.rest_point_now(X)
	if p.is_empty():
		return p
	return {"screen": camera.unproject_position(p.world), "mm": p.mm}


## Ruler: a tick every mm (longer every 5 and 10), on one side of the line,
## and the length as drawn -> now.
func _ruler_extras(r: PackedVector2Array, d: Dictionary) -> void:
	var a := r[0]
	var b := r[r.size() - 1]
	var planned := a.distance_to(b)
	if planned < 1e-3:
		return
	var ea := _now(a)
	var eb := _now(b)
	# Ticks at least ~5 px apart: every mm zoomed in, every 5 or 10 mm out.
	var px_per_mm := 10.0
	if not ea.is_empty() and not eb.is_empty():
		px_per_mm = (ea.screen as Vector2).distance_to(eb.screen) / maxf((ea.mm as Vector2).distance_to(eb.mm), 1e-3)
	var step := 1.0 if px_per_mm >= 5.0 else (5.0 if px_per_mm >= 1.0 else 10.0)
	var n := int(floor(planned / step + 1e-6))
	var marks_now: Array = []
	for k in n + 1:
		marks_now.append(_now(a.lerp(b, k * step / planned)))
	for k in marks_now.size():
		if marks_now[k].is_empty():
			continue
		# Along the ruler here (from its neighbours), on screen.
		var prev: Dictionary = marks_now[k - 1] if k > 0 and not marks_now[k - 1].is_empty() else marks_now[k]
		var next: Dictionary = marks_now[k + 1] if k + 1 < marks_now.size() and not marks_now[k + 1].is_empty() \
			else marks_now[k]
		var along: Vector2 = next.screen - prev.screen
		if along.length() < 1e-3:
			continue
		var side := along.normalized().orthogonal()
		var mm := k * step
		var len_px := 10.0 if is_zero_approx(fmod(mm, 10.0)) else (7.0 if is_zero_approx(fmod(mm, 5.0)) else 4.0)
		d.extra.append(PackedVector2Array([marks_now[k].screen, marks_now[k].screen + side * len_px]))
	var text := "%.1f mm" % planned
	if not ea.is_empty() and not eb.is_empty():
		var now: float = (ea.mm as Vector2).distance_to(eb.mm)
		if absf(now - planned) > 0.2:
			text += " → %.1f now" % now
		var mid: Vector2 = (ea.screen + eb.screen) * 0.5
		var dir: Vector2 = (eb.screen - ea.screen).normalized()
		d.label_at = mid - dir.orthogonal() * 18.0  # on the side away from the ticks
	elif not d.pieces.is_empty():
		d.label_at = d.pieces[0][0]
	d.label = text


## Angle [arm end a, corner v, arm end b]: an arc at the corner and the angle
## as drawn -> now.
func _angle_extras(r: PackedVector2Array, d: Dictionary) -> void:
	var a := r[0]
	var v := r[1]
	var b := r[2]
	var planned := rad_to_deg(absf((a - v).angle_to(b - v)))
	var text := "%.0f°" % planned
	var na := _now(a)
	var nv := _now(v)
	var nb := _now(b)
	if na.is_empty() or nv.is_empty() or nb.is_empty():
		d.label = text
		if not d.pieces.is_empty():
			d.label_at = d.pieces[0][0]
		return
	var now := rad_to_deg(absf(((na.mm as Vector2) - nv.mm).angle_to((nb.mm as Vector2) - nv.mm)))
	if absf(now - planned) > 1.0:
		text += " → %.0f° now" % now
	# The arc on screen, between the arms' directions out of the corner.
	var sv: Vector2 = nv.screen
	var ta: float = ((na.screen as Vector2) - sv).angle()
	var sweep := wrapf(((nb.screen as Vector2) - sv).angle() - ta, -PI, PI)
	var arc := PackedVector2Array()
	for k in 25:
		arc.append(sv + 26.0 * Vector2.from_angle(ta + sweep * k / 24.0))
	d.extra.append(arc)
	d.label = text
	d.label_at = sv + 50.0 * Vector2.from_angle(ta + sweep * 0.5)


func _draw_marks() -> void:
	if main == null:
		return
	var font: Font = Style.FONT_REGULAR
	var shown: Array = marks_on_screen().duplicate()
	var labelled: Array = shown.duplicate() if show_measurements else []
	if not plan_preview.is_empty():
		var preview := _mark_on_screen(plan_preview)
		shown.append(preview)
		labelled.append(preview)
	for m in shown:
		var c: Color = m.color
		for pts in m.pieces:
			_draw_styled(pts, c, m["style"], m.get("weight", 1.0))
		for e in m.extra:
			draw_polyline(e, Color(c, 0.9), 1.5, true)
	# Labels on top of every line.
	for m in labelled:
		if m.label != "":  # centred on label_at
			var w := font.get_string_size(m.label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
			_pill(font, m.label_at + Vector2(-0.5 * w, 4.0), m.label, 12, Style.TEXT)
	if pen_path.size() >= 2:
		draw_polyline(pen_path, Color(pen_color, 0.9), 3.0 * pen_weight, true)


## A marker line, solid / dashed / dotted, in the look's ink style, `weight`
## times the usual width (a pen's pressure). Dashes and dots are laid out
## along the whole path (Godot's draw_dashed_line restarts its pattern on
## every segment, which breaks on dense paths).
func _draw_styled(pts: PackedVector2Array, c: Color, line_style: int, weight := 1.0) -> void:
	var neon: bool = style.get("neon", false)
	var bleed: bool = style.get("ink_bleed", false)
	if line_style == 0:
		if neon:
			draw_polyline(pts, Color(c.lightened(0.3), 0.18), 10.0 * weight, true)
			draw_polyline(pts, Color(c.lightened(0.3), 0.35), 5.5 * weight, true)
			draw_polyline(pts, c.lightened(0.6), 2.2 * weight, true)
		elif bleed:
			# Marker ink soaking into the skin: a soft halo under the line.
			draw_polyline(pts, Color(c, 0.22), 7.0 * weight, true)
			draw_polyline(pts, Color(c, 0.75), 2.6 * weight, true)
		else:
			draw_polyline(pts, Color(c, 0.9), 3.0 * weight, true)
		return
	var ink := c.lightened(0.6) if neon else Color(c, 0.85 if bleed else 0.9)
	if line_style == 2:  # dotted
		var r := (2.4 if neon else 1.9) * weight
		for p in _resample(pts, DOT_PX, 0.0):
			if bleed:
				draw_circle(p, r + 1.6, Color(c, 0.2))
			draw_circle(p, r, ink)
		return
	# Dashed: walk the path, drawing DASH_PX on, GAP_PX off.
	var w := (2.2 if neon else (2.6 if bleed else 3.0)) * weight
	var period := DASH_PX + GAP_PX
	var dist := 0.0  # along the path, at pts[k]
	for k in range(pts.size() - 1):
		var a := pts[k]
		var b := pts[k + 1]
		var seg := a.distance_to(b)
		if seg < 1e-6:
			continue
		var s := 0.0
		while s < seg:
			var phase := fmod(dist + s, period)
			if phase < DASH_PX:
				var e := minf(seg, s + DASH_PX - phase)
				var p0 := a.lerp(b, s / seg)
				var p1 := a.lerp(b, e / seg)
				if bleed:
					draw_line(p0, p1, Color(c, 0.2), w + 4.0, true)
				draw_line(p0, p1, ink, w, true)
				s = e
			else:
				s += period - phase
		dist += seg


## Points every `spacing` px along a polyline, starting `offset` px in.
func _resample(pts: PackedVector2Array, spacing: float, offset: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var next := offset
	var dist := 0.0
	for k in range(pts.size() - 1):
		var seg := pts[k].distance_to(pts[k + 1])
		while next <= dist + seg:
			out.append(pts[k].lerp(pts[k + 1], (next - dist) / maxf(seg, 1e-6)))
			next += spacing
		dist += seg
	return out
