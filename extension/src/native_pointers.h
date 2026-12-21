#pragma once

// What the operating system says about the device behind each input event.
//
// Godot's input events carry no device type: on Windows a pen arrives as the
// mouse, and nothing tells it from a real mouse. The window's own messages
// do say (WM_POINTER* name the pointer type; mouse messages the system makes
// from pen or touch input carry a signature). The Windows backend
// (windows/native_pointers_windows.cpp) watches the main window's messages
// on their way to Godot's window procedure and records what each one says.
// Godot turns a message into input events synchronously, inside that window
// procedure, so a script handling such an event can ask which device sent
// the message being handled right now.
//
// No Godot types here: the backends are plain C++, and Win32 stays in the
// Windows file. Elsewhere (native_pointers_none.cpp) nothing is known.

#include <cstdint>
#include <vector>

namespace skinsim_native {

enum Device : int {
    DEVICE_UNKNOWN = 0,
    DEVICE_MOUSE = 1,
    DEVICE_PEN = 2,
    DEVICE_TOUCH = 3,
};

// A contact the system took away without an up message (capture lost).
struct LostContact {
    int device;
    int64_t id;  // the pointer id (for touch: the touch's index in Godot)
};

// Counts since attach, for the diagnostic and checks.
struct Stats {
    int64_t pen_down = 0, pen_up = 0, pen_cancelled = 0;
    int64_t touch_down = 0, touch_up = 0, touch_cancelled = 0, touch_palm = 0;
    int64_t touch_messages = 0;        // WM_TOUCH
    int64_t mouse_down = 0;            // button presses with no pen / touch signature
    int64_t mouse_from_pen = 0;        // button presses the system made from the pen
    int64_t mouse_from_touch = 0;      // button presses the system made from touch
    int64_t capture_lost = 0;
    int64_t gestures_declined = 0;     // press-and-hold and flicks turned off
};

// Starts watching the window (an HWND on Windows). False where unsupported,
// or when there is no window (headless).
bool attach(void *window);
// Stops watching: the window gets its previous procedure back.
void detach();
bool attached();

// One line per message of interest, through this function (nullptr: off).
void set_logger(void (*logger)(const char *line));

// The device behind the mouse-class event being delivered now: the message
// in hand, else the last one that moved or pressed the mouse-class pointer.
int mouse_device();
// That message ends a pen contact the system cancelled.
bool mouse_cancelled();
// A touch's device (its index in Godot is the system's touch id).
int touch_device(int64_t id);
bool touch_cancelled(int64_t id);
// The pen's latest pressure (0..1), -1 if unknown; its eraser end is in use.
float pen_pressure();
bool pen_eraser();
// Contacts lost since the last call (each reported once).
std::vector<LostContact> take_lost();
Stats stats();

}  // namespace skinsim_native
