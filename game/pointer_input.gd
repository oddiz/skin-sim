class_name PointerInput
extends RefCounted
## Which device a contact on the skin comes from, as far as the platform
## says, and whether the platform cancelled it. One interface, two sources:
## the web page in a browser, the window's own messages on Windows.
##
## Godot 4.7 has no pointer type on its input events. What each platform
## delivers (checked against the 4.7.2 sources):
##   - Windows (Windows Ink, the default tablet driver): a pen arrives as the
##     mouse (InputEventMouseButton / InputEventMouseMotion, with pressure,
##     tilt, pen_inverted for the eraser end, and the barrel button as the
##     right button); hovering is mouse motion without a button. Fingers
##     arrive as touches (InputEventScreenTouch / Drag). A contact the system
##     takes away ends as an ordinary release, or not at all.
##     The extension's PointerBridge watches the window's messages, which do
##     name the device (extension/src/native_pointers.h), and answers here:
##     Godot handles each message synchronously, so the answer is about the
##     event being handled. It needs accumulated input off (main.gd), which
##     also keeps every pen sample.
##   - Web: a pen is the mouse in Chrome, Edge and Firefox, and a touch in
##     Safari on iPad; a cancelled touch arrives as an ordinary release. The
##     page (web/shell.html) watches the browser's pointer events, which do
##     name the device, and answers here through JavaScriptBridge.
## So the reliable split is mouse-class contacts (a mouse, or a pen reported
## as one) against touches, and both sources also name a pen among them. The
## device is never guessed from pressure or contact size.

enum Kind { FINGER, PEN, MOUSE }

## The page's pointer bookkeeping (shell.html: window.skinsimInput), or null
## (not on the web, or an older page).
var _js: JavaScriptObject = null
## The extension's window-message watcher (Windows), or null, and its
## PointerBridge.Device values (the class exists only with the extension).
var _native: Object = null
var _pen_device := -1
var _touch_device := -1


func _init() -> void:
	if OS.has_feature("web"):
		_js = JavaScriptBridge.get_interface("skinsimInput")
	elif OS.get_name() == "Windows" and ClassDB.class_exists("PointerBridge"):
		var bridge: Object = ClassDB.instantiate("PointerBridge")
		if bridge.attach():
			_native = bridge
			_pen_device = ClassDB.class_get_integer_constant("PointerBridge", "DEVICE_PEN")
			_touch_device = ClassDB.class_get_integer_constant("PointerBridge", "DEVICE_TOUCH")


## True where the platform names the device (the web page, the Windows
## bridge); elsewhere a pen and a mouse cannot be told apart.
func names_devices() -> bool:
	return _js != null or _native != null


## Where the answers come from, for the diagnostic.
func source() -> String:
	if _js != null:
		return "web page (pointer events)"
	if _native != null:
		return "Windows window messages (PointerBridge)"
	return "none: a pen is taken for the mouse"


## A touch: a finger, or a pen the platform reports as a touch (iPad).
func touch_kind(index: int) -> Kind:
	if _js != null and str(_js.touchKind(index)) == "pen":
		return Kind.PEN
	if _native != null and _native.touch_device(index) == _pen_device:
		return Kind.PEN
	return Kind.FINGER


## Whether the platform cancelled this touch (a palm, a system gesture),
## which Godot reports as an ordinary release.
func touch_cancelled(index: int) -> bool:
	if _js != null:
		return bool(_js.wasCancelled(index))
	return _native != null and _native.touch_cancelled(index)


## The device behind the mouse event being handled: PEN where the platform
## says so; FINGER for a mouse event the system made from a finger (the
## touch itself is handled as one); MOUSE otherwise.
func mouse_kind() -> Kind:
	if _js != null:
		return Kind.PEN if str(_js.mouseKind()) == "pen" else Kind.MOUSE
	if _native != null:
		var d: int = _native.mouse_device()
		if d == _pen_device:
			return Kind.PEN
		if d == _touch_device:
			return Kind.FINGER
	return Kind.MOUSE


## The mouse release being handled ends a pen contact the system cancelled.
func mouse_cancelled() -> bool:
	return _native != null and _native.mouse_cancelled()


## Contacts the system took away without a release, since the last call:
## [{"mouse": the mouse-class contact (the pen), "id": touch index}].
func take_lost() -> Array:
	var out: Array = []
	if _native == null:
		return out
	for l in _native.take_lost():
		out.append({"mouse": l.device == _pen_device, "id": l.id})
	return out


## Pressure of the pen's latest sample (0..1), for a pen the platform
## reports as a touch (Godot passes no pressure for touches); -1 if unknown.
func pen_pressure() -> float:
	if _js != null:
		return float(_js.penPressure())
	if _native != null:
		return _native.pen_pressure()
	return -1.0


## The pen's eraser end is in use (also arrives as pen_inverted on Windows'
## mouse motion; this one is known at the press).
func eraser() -> bool:
	if _js != null:
		return bool(_js.eraser())
	return _native != null and _native.mouse_device() == _pen_device and _native.pen_eraser()


## Diagnostic: the Windows bridge prints each native message ("WIN" lines).
func set_logging(on: bool) -> void:
	if _native != null:
		_native.set_logging(on)


## Diagnostic counts (Windows bridge), or {}.
func stats() -> Dictionary:
	return _native.get_stats() if _native != null else {}
