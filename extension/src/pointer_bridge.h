// PointerBridge: Godot's view of native_pointers.h. Scripts ask it which
// device (mouse, pen, touch) is behind the input event they are handling,
// where Godot's events do not say (on Windows a pen arrives as the mouse).
// game/pointer_input.gd uses it on Windows, and the web page on the web.
#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>

namespace godot {

class PointerBridge : public RefCounted {
    GDCLASS(PointerBridge, RefCounted)

public:
    enum Device {
        DEVICE_UNKNOWN = 0,
        DEVICE_MOUSE = 1,
        DEVICE_PEN = 2,
        DEVICE_TOUCH = 3,
    };

    ~PointerBridge() override;

    // Starts watching the main window's messages. False where the platform
    // has no backend (only Windows has one) or there is no window (headless).
    bool attach();
    void detach();
    bool is_attached() const;
    // Diagnostic: print each native message of interest ("WIN ..." lines).
    void set_logging(bool p_on);

    int mouse_device() const;
    bool mouse_cancelled() const;
    int touch_device(int64_t p_id) const;
    bool touch_cancelled(int64_t p_id) const;
    double pen_pressure() const;
    bool pen_eraser() const;
    // [{"device": Device, "id": int}]: contacts taken away since the last call.
    Array take_lost();
    Dictionary get_stats() const;

    // Detaches whatever is attached (the extension is being unloaded).
    static void shutdown();

protected:
    static void _bind_methods();

private:
    bool attached_ = false;
    static int attached_count_;
};

}  // namespace godot

VARIANT_ENUM_CAST(PointerBridge::Device);
