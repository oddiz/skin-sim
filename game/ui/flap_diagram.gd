class_name FlapDiagram
extends Control
## A technical drawing of the flap picked in the Flap tool: the defect, the
## incisions and the uncut base, with their measurements (as proportions of
## the defect's width W and in mm), the angles, and numbered marks that match the steps written under it (FlapCatalog "steps").
##
## The outline is the solver's own design (SkinSheet.get_flap_diagram), so the
## drawing is what the tool cuts, and it follows the strip's settings live.
## Points are in mm around the defect's centre, the flap towards +x, y up;
## tall designs are turned a quarter so that they fill the card.

const HEIGHT := 290.0
const CUT := Color("#ff6b6b")
const REMOVED := Color("#b98cff")
const FLAP := Color("#5aa9ff")
const BASE := Color("#46c46b")
const GUIDE := Color("#6b7480")
const DIM := Color("#e8eaed")
## The SkinSheet settings the drawing depends on.
const PROPS := ["flap_type", "flap_length_ratio", "flap_arc_deg", "flap_rhombus_deg", "flap_z_angle_deg",
	"flap_burow", "flap_mirror", "flap_margin", "lesion_diameter"]

var sheet: SkinSheet
var _shown: Array = []
var _d: Dictionary = {}
var _turned := false
var _scale := 1.0
var _mid := Vector2.ZERO
var _texts: Array[Rect2] = []   # labels already placed: later ones keep clear


func setup(p_sheet: SkinSheet) -> void:
	sheet = p_sheet
	custom_minimum_size.y = HEIGHT
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	clip_contents = true
	resized.connect(queue_redraw)


func _process(_delta: float) -> void:
	if not is_visible_in_tree():
		return
	var now := PROPS.map(func(p): return sheet.get(p))
	if now != _shown:
		_shown = now
		_d = sheet.get_flap_diagram()
		queue_redraw()


# --- drawing board ----------------------------------------------------------

func _turn(p: Vector2) -> Vector2:
	return Vector2(p.y, -p.x) if _turned else p


## Design (mm, y up) -> this control (pixels, y down).
func _px(p: Vector2) -> Vector2:
	var q := _turn(p) - _mid
	return size * 0.5 + Vector2(q.x, -q.y) * _scale


func _line(points: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in points:
		out.append(_px(p))
	return out


func _fit() -> void:
	var points := PackedVector2Array()
	for key in ["flaps", "burow", "incisions"]:
		for poly in _d[key]:
			points.append_array(poly)
	points.append_array(_d.defect)
	var box := Rect2(points[0], Vector2.ZERO)
	for p in points:
		box = box.expand(p)
	_turned = box.size.y > box.size.x * 1.1
	box = Rect2(_turn(points[0]), Vector2.ZERO)
	for p in points:
		box = box.expand(_turn(p))
	_mid = box.get_center()
	# Room all round for the dimension lines and their labels.
	var room := size - Vector2(120.0, 92.0)
	_scale = minf(room.x / box.size.x, room.y / box.size.y)


func _text(at: Vector2, text: String, color := DIM) -> void:
	var font := Style.FONT_SEMIBOLD
	var s := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	var r := Rect2(at - s * 0.5 - Vector2(3, 1), s + Vector2(6, 2))
	r.position = r.position.clamp(Vector2.ONE, (size - r.size - Vector2.ONE).max(Vector2.ONE))
	# Clear of the labels already there: the nearest free place up or down.
	for dy in [0.0, -14.0, 14.0, -28.0, 28.0, -42.0, 42.0]:
		var moved := Rect2(r.position + Vector2(0, dy), r.size)
		if moved.position.y < 0.0 or moved.end.y > size.y:
			continue
		if not _texts.any(func(t): return t.intersects(moved)):
			r = moved
			break
	_texts.append(r)
	draw_rect(r, Color(Style.RAISED, 0.88))
	draw_string(font, r.position + Vector2(3, 1 + font.get_ascent(11)), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, color)


func _arrow_head(tip: Vector2, dir: Vector2, color: Color, length := 6.0) -> void:
	var n := dir.orthogonal() * length * 0.4
	draw_colored_polygon(PackedVector2Array([tip, tip - dir * length + n, tip - dir * length - n]), color)


## A dimension line for the length a-b, `off` pixels to the side away from
## `from`, with extension lines back to the points.
func _dim(a: Vector2, b: Vector2, from: Vector2, text: String, off := 18.0) -> void:
	var p := _px(a)
	var q := _px(b)
	var dir := (q - p).normalized()
	var n := dir.orthogonal()
	if n.dot((p + q) * 0.5 - _px(from)) < 0.0:
		n = -n
	draw_line(p + n * 3.0, p + n * (off + 4.0), Color(DIM, 0.45), 1.0, true)
	draw_line(q + n * 3.0, q + n * (off + 4.0), Color(DIM, 0.45), 1.0, true)
	p += n * off
	q += n * off
	draw_line(p, q, DIM, 1.0, true)
	_arrow_head(p, -dir, DIM)
	_arrow_head(q, dir, DIM)
	# Beside the line where there is room for it, away from the design.
	var w := Style.FONT_SEMIBOLD.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	_text((p + q) * 0.5 + n * (12.0 + absf(n.x) * w * 0.5), text)


## The angle at `v` between the directions to a and b, with its value.
func _angle(v: Vector2, a: Vector2, b: Vector2, r := 22.0, text := "") -> void:
	var c := _px(v)
	var from := (_px(a) - c).angle()
	var by := wrapf((_px(b) - c).angle() - from, -PI, PI)
	draw_arc(c, r, from, from + by, 24, DIM, 1.0, true)
	var label := text if text != "" else _deg(by)
	_text(c + Vector2.from_angle(from + 0.5 * by) * (r + 13.0), label)


func _guide(a: Vector2, b: Vector2) -> void:
	draw_dashed_line(_px(a), _px(b), GUIDE, 1.0, 4.0, true, true)


## How the flap moves: a straight arrow, or an arc about a pivot.
func _move(a: Vector2, b: Vector2) -> void:
	var p := _px(a)
	var q := _px(b)
	draw_line(p, q, FLAP, 2.5, true)
	_arrow_head(q + (q - p).normalized() * 4.0, (q - p).normalized(), FLAP, 11.0)


func _swing(pivot: Vector2, a: Vector2, b: Vector2) -> void:
	var c := _px(pivot)
	var r := (_px(a) - c).length()
	var from := (_px(a) - c).angle()
	var by := wrapf((_px(b) - c).angle() - from, -PI, PI)
	draw_arc(c, r, from, from + by, 32, FLAP, 2.5, true)
	var end := Vector2.from_angle(from + by)
	_arrow_head(c + end * r + end.orthogonal() * -signf(by) * 4.0, end.orthogonal() * -signf(by), FLAP, 11.0)


func _pivot(p: Vector2) -> void:
	draw_circle(_px(p), 4.0, DIM)
	draw_circle(_px(p), 2.0, Style.RAISED)


## The number of a step, where it happens on the design.
func _step(n: int, at: Vector2, shift := Vector2.ZERO) -> void:
	var c := _px(at) + shift
	draw_circle(c, 8.5, Style.ACCENT)
	var s := Style.FONT_SEMIBOLD.get_string_size(str(n), HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(Style.FONT_SEMIBOLD, c + Vector2(-s.x * 0.5, 4.0), str(n), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color("#0b1f1c"))
	_texts.append(Rect2(c - Vector2(9, 9), Vector2(18, 18)))


func _deg(radians: float) -> String:
	var v := snappedf(rad_to_deg(absf(radians)), 0.5)
	return ("%.0f°" if is_equal_approx(v, roundf(v)) else "%.1f°") % v


func _mm(v: float) -> String:
	return "%.0f mm" % v if absf(v - roundf(v)) < 0.05 else "%.1f mm" % v


# --- the design ---------------------------------------------------------------

func _draw() -> void:
	if _d.is_empty() or size.x < 160.0:
		return
	_texts.clear()
	_fit()
	for poly in _d.flaps:
		_shade(poly, Color(FLAP, 0.16))
	for poly in [_d.defect] + _d.burow:
		if poly.size() > 2:
			_shade(poly, Color(REMOVED, 0.25))
			draw_polyline(_line(poly), REMOVED, 1.5, true)
	for base in _d.bases:
		for k in base.size() - 1:
			draw_dashed_line(_px(base[k]), _px(base[k + 1]), BASE, 2.0, 6.0, true, true)
	for cut in _d.incisions:
		draw_polyline(_line(cut), CUT, 2.0, true)
	var w: float = _d.diameter_mm
	match int(_d.type):
		0: _advancement(w)
		1: _rotation(w)
		2: _rhomboid(false)
		3: _h_plasty(w)
		4: _a_t(w)
		5: _v_y(w)
		6: _keystone(w)
		7: _o_z(w)
		8: _rhomboid(true)
		9: _bilobed(w)
		10: _z_plasty()


func _shade(poly: PackedVector2Array, color: Color) -> void:
	var p := _line(poly)
	p.resize(p.size() - 1)  # (closed: the last point repeats the first)
	if Geometry2D.triangulate_polygon(p).size() > 0:
		draw_colored_polygon(p, color)


func _advancement(w: float) -> void:
	var far_l: Vector2 = _d.defect[1]
	var far_r: Vector2 = _d.defect[2]
	var flap: PackedVector2Array = _d.flaps[0]
	_dim(far_l, far_r, flap[1], "W")
	_dim(flap[3], flap[2], Vector2.ZERO, "L = %.1f × W = %s" % [_d.ratio, _mm(_d.ratio * w)],
		34.0 if _d.burow.is_empty() else _burow_px() + 14.0)
	_move(Vector2(1.5 * w, 0), Vector2(0.15 * w, 0))
	_step(1, Vector2(-0.25 * w, 0))
	_step(2, flap[0].lerp(flap[1], 0.4), Vector2(0, -13.0 * signf(flap[0].y)))
	_burow(3)


## Height of a Burow's triangle on the drawing, px.
func _burow_px() -> float:
	var t: PackedVector2Array = _d.burow[0]
	return absf(t[2].y - t[0].y) * _scale


func _burow(step: int) -> void:
	if _d.burow.is_empty():
		return
	var t: PackedVector2Array = _d.burow[0]
	_step(step, (t[0] + t[1] + t[2]) / 3.0)


func _h_plasty(w: float) -> void:
	var a: PackedVector2Array = _d.flaps[0]
	var b: PackedVector2Array = _d.flaps[1]
	_dim(a[3], a[2], Vector2.ZERO, "L = %.1f × W = %s" % [_d.ratio, _mm(_d.ratio * w)],
		24.0 if _d.burow.is_empty() else _burow_px() + 14.0)
	_dim(b[1], b[2], Vector2.ZERO, "W")
	_move(Vector2(1.1 * w, 0), Vector2(0.2 * w, 0))
	_move(Vector2(-1.1 * w, 0), Vector2(-0.2 * w, 0))
	_step(1, Vector2(0, 0.3 * w))
	_step(2, a[0].lerp(a[1], 0.35), Vector2(0, -13.0 * signf(a[0].y)))
	_burow(3)


func _a_t(w: float) -> void:
	var apex: Vector2 = _d.defect[0]
	var l: Vector2 = _d.defect[1]
	var r: Vector2 = _d.defect[2]
	var end: Vector2 = _d.incisions[0][1]
	_dim(l, r, apex, "1.7 × W = %s" % _mm(l.distance_to(r)))
	_dim(l, end, apex, "1.5 × W = %s" % _mm(l.distance_to(end)), 44.0)
	_angle(apex, l, r)
	_move(l.lerp(apex, 0.45) + Vector2(0, 1.1 * w) * signf(l.y), l.lerp(apex, 0.45) + Vector2(0, 0.15 * w) * signf(l.y))
	_move(r.lerp(apex, 0.45) + Vector2(0, 1.1 * w) * signf(r.y), r.lerp(apex, 0.45) + Vector2(0, 0.15 * w) * signf(r.y))
	_step(1, Vector2.ZERO)
	_step(2, r.lerp(_d.incisions[1][1], 0.6))
	_step(3, l, (_px(apex) - _px(l)).normalized() * 16.0 + (_px(l) - _px(r)).normalized() * 12.0)


func _v_y(w: float) -> void:
	var l: Vector2 = _d.incisions[0][0]
	var tip: Vector2 = _d.incisions[0][1]
	var r: Vector2 = _d.incisions[0][2]
	_guide(Vector2.ZERO, tip)
	_dim(Vector2(0, -0.5 * w), Vector2(tip.x, -0.5 * w), Vector2.ZERO, "%.1f × W = %s" % [_d.ratio, _mm(tip.x)])
	_dim(Vector2(-0.5 * w, 0.5 * w), Vector2(-0.5 * w, -0.5 * w), tip, "W")
	_angle(tip, l, r, 26.0)
	_move(Vector2(1.15 * w, 0), Vector2(0.1 * w, 0))
	_step(1, Vector2(-0.28 * w, 0))
	_step(2, l.lerp(tip, 0.35))
	_step(3, tip)


func _keystone(w: float) -> void:
	var cut: PackedVector2Array = _d.incisions[0]
	var l: Vector2 = cut[0]
	var r: Vector2 = cut[cut.size() - 1]
	var ol: Vector2 = cut[1]
	_dim(l, r, Vector2(w, 0), "3 × W = %s" % _mm(l.distance_to(r)), 0.5 * w * _scale + 16.0)
	_dim(l, ol, Vector2.ZERO, "W")
	_angle(l, ol, _d.flaps[0][_near(_d.flaps[0], l) - 3], 15.0, "90°")
	_move(Vector2(1.3 * w, 0), Vector2(0.35 * w, 0))
	_step(1, Vector2.ZERO)
	_step(2, r.lerp(cut[cut.size() - 2], 0.5))
	_step(3, cut[int(cut.size() * 0.35)])


func _near(poly: PackedVector2Array, p: Vector2) -> int:
	var best := 0
	for i in poly.size():
		if poly[i].distance_to(p) < poly[best].distance_to(p):
			best = i
	return best


func _rotation(w: float) -> void:
	var a: Vector2 = _d.defect[0]
	var b: Vector2 = _d.defect[1]
	var c: Vector2 = _d.defect[2]
	var arc: PackedVector2Array = _d.incisions[0]
	var foot := (b + c) * 0.5
	_guide(a, foot)
	_dim(a, foot, Vector2(w, 0), "2 × W = %s" % _mm(a.distance_to(foot)), b.distance_to(c) * 0.5 * _scale + 14.0)
	_dim(b, c, a, _mm(b.distance_to(c)))
	_arc_angle(a, arc, 30.0)
	_text(_px(arc[int(arc.size() * 0.62)]), "arc %.1f × W" % (_d.ratio * b.distance_to(c) / w), CUT)
	var mid := b.lerp(a, 0.35)
	_swing(a, a + (mid - a).rotated(1.0 * signf((arc[3] - a).angle_to(b - a)) * -1.0), a + (foot - a) * 0.65)
	_pivot(a)
	_step(1, Vector2(0, -0.15 * w) if a.y > 0 else Vector2(0, 0.15 * w))
	_step(2, arc[int(arc.size() * 0.3)])
	_step(3, a, Vector2(-13, 0))


## The angle an arc sweeps about its centre (more than a half turn too).
func _arc_angle(centre: Vector2, arc: PackedVector2Array, r: float) -> void:
	var c := _px(centre)
	var from := (_px(arc[0]) - c).angle()
	var by := 0.0
	for k in arc.size() - 1:
		by += (_px(arc[k]) - c).angle_to(_px(arc[k + 1]) - c)
	_guide(centre, arc[0])
	_guide(centre, arc[arc.size() - 1])
	draw_arc(c, r, from, from + by, 40, DIM, 1.0, true)
	_text(c + Vector2.from_angle(from + 0.5 * by) * (r + 14.0), _deg(by))


func _o_z(w: float) -> void:
	var arc: PackedVector2Array = _d.incisions[0]
	var other: PackedVector2Array = _d.incisions[1]
	# The arc's centre: on the axis across the poles (solver: two radii out).
	var centre := Vector2(0, 2.0 * absf(arc[0].x) * signf(arc[3].y))
	_guide(arc[0], other[0])
	_arc_angle(centre, arc, 20.0)
	_text(_px(other[int(other.size() * 0.6)]), "arc %.1f × W" % _d.ratio, CUT)
	_text(_px(other[0]) + (_px(other[0]) - _px(arc[0])).normalized() * 14.0, "W = %s" % _mm(w))
	var up := signf(centre.y)
	_move(Vector2(0.1 * w, 0.95 * w * up), Vector2(0.1 * w, 0.2 * w * up))
	_move(Vector2(-0.1 * w, -0.95 * w * up), Vector2(-0.1 * w, -0.2 * w * up))
	_pivot(centre)
	_step(1, Vector2(-0.3 * w, 0.0))
	_step(2, arc[int(arc.size() * 0.35)])
	_step(3, other[int(other.size() * 0.25)])


func _rhomboid(dufourmentel: bool) -> void:
	var a: Vector2 = _d.defect[0]
	var b: Vector2 = _d.defect[1]
	var c: Vector2 = _d.defect[2]
	var d: Vector2 = _d.defect[3]
	var e: Vector2 = _d.incisions[0][1]
	var f: Vector2 = _d.incisions[0][2]
	var s := a.distance_to(b)
	_guide(d, b)
	if dufourmentel:
		# The extended diagonal and the extended side: the limb halves them.
		var along := b + Vector2(s, 0)
		var side := b + (b - a).normalized() * s
		_guide(b, along)
		_guide(b, side)
		_guide(a, c)
		_angle(b, along, e, 40.0)
		_angle(b, e, side, 40.0)
	else:
		_angle(b, c, a, 14.0)
	_dim(c, d, b, "s = %s" % _mm(s))
	if dufourmentel:  # (no room for a dimension line beside the angles)
		_text(_px(b.lerp(e, 0.92)) + Vector2(0, 14.0 * signf(_px(e).y - _px(b).y)), "s")
	else:
		_dim(b, e, a, "s", 14.0)
	_dim(e, f, b, "s", 14.0)
	_angle(a, d, b, 20.0)
	var reach := 0.42 if dufourmentel else 0.62
	_swing(a, a + (e - a) * reach, a + (c - a) * reach)
	_pivot(a)
	_step(1, Vector2.ZERO, Vector2(-14, 0))
	_step(2, b.lerp(e, 0.72))
	_step(3, e.lerp(f, 0.6))


func _bilobed(w: float) -> void:
	var p: Vector2 = _d.pivot
	var up := signf(-p.y)  # pivot -> defect
	var ray := func(deg: float, r: float) -> Vector2:
		return p + r * Vector2(sin(deg_to_rad(deg)), cos(deg_to_rad(deg)) * up)
	_guide(p, ray.call(0.0, 1.5 * w))
	_guide(p, ray.call(45.0, 1.7 * w))
	_guide(p, ray.call(90.0, 1.8 * w))
	_angle(p, ray.call(0.0, w), ray.call(45.0, w), 30.0)
	_angle(p, ray.call(45.0, w), ray.call(90.0, w), 30.0)
	_dim(p, Vector2(0, -0.5 * w * up), Vector2(w, 0), "½ W", 0.5 * w * _scale + 14.0)
	_dim(Vector2(0, -0.5 * w * up), Vector2(0, 0.5 * w * up), Vector2(w, 0), "W = %s" % _mm(w),
		0.5 * w * _scale + 14.0)
	_text(_px(ray.call(45.0, 1.12 * w)), "W wide")
	_text(_px(ray.call(90.0, 1.12 * w)), "0.8 W wide")
	_swing(p, ray.call(40.0, 0.78 * w), ray.call(6.0, 0.78 * w))
	_pivot(p)
	_step(1, p, Vector2(-14, 0))
	_step(2, ray.call(45.0, 1.5 * w))
	_step(3, ray.call(90.0, 1.7 * w))


func _z_plasty() -> void:
	var t1: Vector2 = _d.incisions[0][0]
	var c1: Vector2 = _d.incisions[0][1]
	var c2: Vector2 = _d.incisions[0][2]
	var t2: Vector2 = _d.incisions[0][3]
	_angle(c1, c2, t1, 26.0)
	_angle(c2, c1, t2, 26.0)
	_dim(c1, t1, c2, "L", 14.0)
	_dim(c2, t2, c1, "L", 14.0)
	_text(_px(c1.lerp(c2, 0.68)), "L")
	_guide(t1, t2)
	_text(_px(t1.lerp(t2, 0.14)), "after: +%.0f %%" % (_d.lengthening * 100.0), FLAP)
	_step(1, c1.lerp(c2, 0.35))
	_step(2, c1.lerp(t1, 0.55))
	_step(3, c2.lerp(t2, 0.55))
