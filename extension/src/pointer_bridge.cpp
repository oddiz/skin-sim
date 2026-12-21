#include "pointer_bridge.h"

#include <godot_cpp/classes/display_server.hpp>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "native_pointers.h"

namespace godot {

int PointerBridge::attached_count_ = 0;

namespace {

// Native lines carry the same clock as the game's own log lines
// (Time.get_ticks_usec), so the two interleave in order.
void log_native(const char *line) {
    UtilityFunctions::print(String("[") + String::num_int64(Time::get_singleton()->get_ticks_usec()) + "] " +
                            String::utf8(line));
}

}  // namespace

PointerBridge::~PointerBridge() { detach(); }

bool PointerBridge::attach() {
    if (attached_) {
        return true;
    }
    DisplayServer *ds = DisplayServer::get_singleton();
    if (!ds) {
        return false;
    }
    const int64_t handle = ds->window_get_native_handle(DisplayServer::WINDOW_HANDLE, DisplayServer::MAIN_WINDOW_ID);
    if (handle == 0 || !skinsim_native::attach(reinterpret_cast<void *>(handle))) {
        return false;
    }
    attached_ = true;
    attached_count_++;
    return true;
}

void PointerBridge::detach() {
    if (!attached_) {
        return;
    }
    attached_ = false;
    if (--attached_count_ == 0) {
        skinsim_native::detach();
        skinsim_native::set_logger(nullptr);
    }
}

void PointerBridge::shutdown() {
    attached_count_ = 0;
    skinsim_native::detach();
    skinsim_native::set_logger(nullptr);
}

bool PointerBridge::is_attached() const { return attached_ && skinsim_native::attached(); }

void PointerBridge::set_logging(bool p_on) { skinsim_native::set_logger(p_on ? &log_native : nullptr); }

int PointerBridge::mouse_device() const { return skinsim_native::mouse_device(); }

bool PointerBridge::mouse_cancelled() const { return skinsim_native::mouse_cancelled(); }

int PointerBridge::touch_device(int64_t p_id) const { return skinsim_native::touch_device(p_id); }

bool PointerBridge::touch_cancelled(int64_t p_id) const { return skinsim_native::touch_cancelled(p_id); }

double PointerBridge::pen_pressure() const { return skinsim_native::pen_pressure(); }

bool PointerBridge::pen_eraser() const { return skinsim_native::pen_eraser(); }

Array PointerBridge::take_lost() {
    Array out;
    for (const skinsim_native::LostContact &l : skinsim_native::take_lost()) {
        Dictionary d;
        d["device"] = l.device;
        d["id"] = l.id;
        out.push_back(d);
    }
    return out;
}

Dictionary PointerBridge::get_stats() const {
    const skinsim_native::Stats s = skinsim_native::stats();
    Dictionary d;
    d["pen_down"] = s.pen_down;
    d["pen_up"] = s.pen_up;
    d["pen_cancelled"] = s.pen_cancelled;
    d["touch_down"] = s.touch_down;
    d["touch_up"] = s.touch_up;
    d["touch_cancelled"] = s.touch_cancelled;
    d["touch_palm"] = s.touch_palm;
    d["touch_messages"] = s.touch_messages;
    d["mouse_down"] = s.mouse_down;
    d["mouse_from_pen"] = s.mouse_from_pen;
    d["mouse_from_touch"] = s.mouse_from_touch;
    d["capture_lost"] = s.capture_lost;
    d["gestures_declined"] = s.gestures_declined;
    return d;
}

void PointerBridge::_bind_methods() {
    ClassDB::bind_method(D_METHOD("attach"), &PointerBridge::attach);
    ClassDB::bind_method(D_METHOD("detach"), &PointerBridge::detach);
    ClassDB::bind_method(D_METHOD("is_attached"), &PointerBridge::is_attached);
    ClassDB::bind_method(D_METHOD("set_logging", "on"), &PointerBridge::set_logging);
    ClassDB::bind_method(D_METHOD("mouse_device"), &PointerBridge::mouse_device);
    ClassDB::bind_method(D_METHOD("mouse_cancelled"), &PointerBridge::mouse_cancelled);
    ClassDB::bind_method(D_METHOD("touch_device", "id"), &PointerBridge::touch_device);
    ClassDB::bind_method(D_METHOD("touch_cancelled", "id"), &PointerBridge::touch_cancelled);
    ClassDB::bind_method(D_METHOD("pen_pressure"), &PointerBridge::pen_pressure);
    ClassDB::bind_method(D_METHOD("pen_eraser"), &PointerBridge::pen_eraser);
    ClassDB::bind_method(D_METHOD("take_lost"), &PointerBridge::take_lost);
    ClassDB::bind_method(D_METHOD("get_stats"), &PointerBridge::get_stats);

    BIND_ENUM_CONSTANT(DEVICE_UNKNOWN);
    BIND_ENUM_CONSTANT(DEVICE_MOUSE);
    BIND_ENUM_CONSTANT(DEVICE_PEN);
    BIND_ENUM_CONSTANT(DEVICE_TOUCH);
}

}  // namespace godot
