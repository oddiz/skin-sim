// Windows backend of native_pointers.h: the main window's messages are
// watched on their way to Godot's window procedure (the window is
// "subclassed": its procedure pointer is swapped for ours, which passes
// every message on unchanged).
//
// What Windows sends, and what Godot 4.7 makes of it (Windows Ink driver):
//   - Pen: WM_POINTER* (GetPointerType: PT_PEN). Godot turns them into mouse
//     events and returns 0, so Windows makes no compatibility mouse messages
//     from them. Other tablet drivers (wintab) leave the pen to those mouse
//     messages, which carry the pen signature (GetMessageExtraInfo).
//   - Fingers: WM_POINTER* (PT_TOUCH), which Godot passes to DefWindowProc;
//     the window is registered for touch, so they come back as WM_TOUCH,
//     which Godot turns into touch events (index = the touch id). The system
//     also makes mouse messages from the primary finger (touch signature);
//     Godot drops the left-button ones.
//   - Mouse: WM_MOUSEMOVE / WM_*BUTTON* without a signature.
// Godot drops one thing that matters: a pen contact the system takes away
// (WM_POINTERCAPTURECHANGED, or WM_POINTERUP flagged cancelled) ends, if at
// all, as an ordinary release. This file records it.
//
// One more message is answered here: WM_TABLET_QUERYSYSTEMGESTURESTATUS.
// Press-and-hold (a right click after a finger or pen stays still) and
// flicks are turned off over the window: a finger holding the skin still
// must stay a hold, and the press-and-hold ring would sit under it.

#if defined(_WIN32)

#include "../native_pointers.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <windowsx.h>  // GET_X_LPARAM / GET_Y_LPARAM

#include <cstdarg>
#include <cstdio>
#include <unordered_map>
#include <unordered_set>

namespace skinsim_native {
namespace {

// tpcshrd.h, without the header.
constexpr UINT kQuerySystemGestureStatus = 0x02CC;  // WM_TABLET_QUERYSYSTEMGESTURESTATUS
constexpr LRESULT kDisablePressAndHold = 0x00000001;
constexpr LRESULT kDisableFlicks = 0x00010000;

// GetMessageExtraInfo() of a mouse message the system made from pen or touch
// input: this signature, and bit 0x80 set for touch.
constexpr DWORD kSignatureMask = 0xFFFFFF00;
constexpr DWORD kPenSignature = 0xFF515700;
constexpr DWORD kTouchBit = 0x80;

HWND g_window = nullptr;
WNDPROC g_previous = nullptr;
void (*g_logger)(const char *) = nullptr;

// The message being handled now (nested messages save and restore it).
int g_current_device = DEVICE_UNKNOWN;
bool g_current_cancelled = false;
// The last message that drove the mouse-class pointer.
int g_mouse_device = DEVICE_MOUSE;
bool g_mouse_cancelled = false;

std::unordered_map<int64_t, int> g_touch_device;
std::unordered_set<int64_t> g_touch_cancelled;
std::unordered_set<int64_t> g_pen_contacts;    // pen pointers down
std::unordered_set<int64_t> g_touch_contacts;  // touch pointers down
std::unordered_map<int64_t, int> g_capture_changed;  // id -> device, settled by take_lost()
float g_pen_pressure = -1.0f;
bool g_pen_eraser = false;
Stats g_stats;

// Log throttling: moves are logged when their flags change or every 100 ms.
struct MoveLog {
    DWORD flags = 0xFFFFFFFF;
    DWORD time = 0;
    int skipped = 0;
};
std::unordered_map<int64_t, MoveLog> g_move_log;  // by pointer id; mouse moves: -1

void log_line(const char *fmt, ...) {
    if (!g_logger) {
        return;
    }
    char buf[512];
    va_list args;
    va_start(args, fmt);
    vsnprintf(buf, sizeof(buf), fmt, args);
    va_end(args);
    g_logger(buf);
}

// True if this move should be logged (and how many were skipped before it).
bool log_move(int64_t key, DWORD flags, int *skipped) {
    MoveLog &m = g_move_log[key];
    const DWORD now = GetTickCount();
    if (m.flags == flags && now - m.time < 100) {
        m.skipped++;
        return false;
    }
    *skipped = m.skipped;
    m = {flags, now, 0};
    return true;
}

const char *device_name(int device) {
    switch (device) {
        case DEVICE_MOUSE: return "MOUSE";
        case DEVICE_PEN: return "PEN";
        case DEVICE_TOUCH: return "TOUCH";
        default: return "?";
    }
}

int device_of_pointer(UINT32 id, const char **type_name) {
    POINTER_INPUT_TYPE type = PT_POINTER;
    if (!GetPointerType(id, &type)) {
        *type_name = "unknown";
        return DEVICE_UNKNOWN;
    }
    switch (type) {
        case PT_PEN: *type_name = "PT_PEN"; return DEVICE_PEN;
        case PT_TOUCH: *type_name = "PT_TOUCH"; return DEVICE_TOUCH;
        case PT_MOUSE: *type_name = "PT_MOUSE"; return DEVICE_MOUSE;
        case PT_TOUCHPAD: *type_name = "PT_TOUCHPAD"; return DEVICE_MOUSE;
        default: *type_name = "PT_POINTER"; return DEVICE_UNKNOWN;
    }
}

int device_of_mouse_message() {
    const DWORD extra = static_cast<DWORD>(GetMessageExtraInfo());
    if ((extra & kSignatureMask) != kPenSignature) {
        return DEVICE_MOUSE;
    }
    return (extra & kTouchBit) ? DEVICE_TOUCH : DEVICE_PEN;
}

const char *pointer_message_name(UINT msg) {
    switch (msg) {
        case WM_POINTERDOWN: return "POINTERDOWN";
        case WM_POINTERUP: return "POINTERUP";
        case WM_POINTERUPDATE: return "POINTERUPDATE";
        case WM_POINTERENTER: return "POINTERENTER";
        case WM_POINTERLEAVE: return "POINTERLEAVE";
        case WM_POINTERCAPTURECHANGED: return "POINTERCAPTURECHANGED";
        default: return "POINTER?";
    }
}

const char *mouse_message_name(UINT msg) {
    switch (msg) {
        case WM_MOUSEMOVE: return "MOUSEMOVE";
        case WM_LBUTTONDOWN: return "LBUTTONDOWN";
        case WM_LBUTTONUP: return "LBUTTONUP";
        case WM_LBUTTONDBLCLK: return "LBUTTONDBLCLK";
        case WM_RBUTTONDOWN: return "RBUTTONDOWN";
        case WM_RBUTTONUP: return "RBUTTONUP";
        case WM_RBUTTONDBLCLK: return "RBUTTONDBLCLK";
        case WM_MBUTTONDOWN: return "MBUTTONDOWN";
        case WM_MBUTTONUP: return "MBUTTONUP";
        case WM_MOUSEWHEEL: return "MOUSEWHEEL";
        case WM_MOUSEHWHEEL: return "MOUSEHWHEEL";
        default: return "MOUSE?";
    }
}

// The POINTER_MESSAGE_FLAG_* of a WM_POINTER message, as text.
void flags_text(DWORD f, char *out, size_t n) {
    snprintf(out, n, "%s%s%s%s%s%s%s%s",
             (f & POINTER_MESSAGE_FLAG_NEW) ? "new " : "",
             (f & POINTER_MESSAGE_FLAG_INRANGE) ? "inrange " : "",
             (f & POINTER_MESSAGE_FLAG_INCONTACT) ? "incontact " : "",
             (f & POINTER_MESSAGE_FLAG_FIRSTBUTTON) ? "button1 " : "",
             (f & POINTER_MESSAGE_FLAG_SECONDBUTTON) ? "button2 " : "",
             (f & POINTER_MESSAGE_FLAG_PRIMARY) ? "primary " : "",
             (f & POINTER_MESSAGE_FLAG_CONFIDENCE) ? "confident " : "",
             (f & POINTER_MESSAGE_FLAG_CANCELED) ? "CANCELLED " : "");
}

struct Seen {
    int device = DEVICE_UNKNOWN;
    bool cancelled = false;
    bool mouse_class = false;  // Godot makes mouse events from it
};

Seen observe_pointer(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    Seen s;
    const UINT32 id = GET_POINTERID_WPARAM(wp);
    const char *type_name = "";
    s.device = device_of_pointer(id, &type_name);
    s.mouse_class = s.device == DEVICE_PEN;
    if (msg == WM_POINTERCAPTURECHANGED) {
        g_stats.capture_lost++;
        if (g_pen_contacts.count(id) || g_touch_contacts.count(id)) {
            g_capture_changed[id] = s.device;
        }
        log_line("WIN %s id=%u %s (contact %s)", pointer_message_name(msg), id, type_name,
                 g_capture_changed.count(id) ? "still down: lost unless an up follows" : "not down");
        return s;
    }
    const DWORD flags = HIWORD(wp);
    s.cancelled = msg == WM_POINTERUP && (flags & POINTER_MESSAGE_FLAG_CANCELED);

    char pen_text[96] = "";
    if (s.device == DEVICE_PEN) {
        POINTER_PEN_INFO pen = {};
        if (GetPointerPenInfo(id, &pen)) {
            g_pen_pressure = (pen.penMask & PEN_MASK_PRESSURE) ? pen.pressure / 1024.0f : -1.0f;
            g_pen_eraser = (pen.penFlags & (PEN_FLAG_INVERTED | PEN_FLAG_ERASER)) != 0;
            snprintf(pen_text, sizeof(pen_text), " pressure=%.3f tilt=(%d,%d)%s%s", g_pen_pressure,
                     (pen.penMask & PEN_MASK_TILT_X) ? pen.tiltX : 0, (pen.penMask & PEN_MASK_TILT_Y) ? pen.tiltY : 0,
                     g_pen_eraser ? " eraser" : "", (pen.penFlags & PEN_FLAG_BARREL) ? " barrel" : "");
        } else {
            snprintf(pen_text, sizeof(pen_text), " (GetPointerPenInfo failed: %lu)", GetLastError());
        }
    }

    switch (msg) {
        case WM_POINTERDOWN:
            if (s.device == DEVICE_PEN) {
                g_pen_contacts.insert(id);
                g_stats.pen_down++;
            } else if (s.device == DEVICE_TOUCH) {
                g_touch_contacts.insert(id);
                g_touch_device[id] = DEVICE_TOUCH;
                g_touch_cancelled.erase(id);
                g_stats.touch_down++;
            }
            g_capture_changed.erase(id);
            break;
        case WM_POINTERUP:
            if (s.device == DEVICE_PEN) {
                g_pen_contacts.erase(id);
                g_stats.pen_up++;
                g_stats.pen_cancelled += s.cancelled ? 1 : 0;
            } else if (s.device == DEVICE_TOUCH) {
                g_touch_contacts.erase(id);
                g_stats.touch_up++;
                if (s.cancelled) {
                    g_touch_cancelled.insert(id);
                    g_stats.touch_cancelled++;
                }
            }
            g_capture_changed.erase(id);
            break;
        default:
            break;
    }

    if (g_logger) {
        int skipped = 0;
        if (msg != WM_POINTERUPDATE || log_move(id, flags, &skipped)) {
            POINT p = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            ScreenToClient(hwnd, &p);
            char ft[160];
            flags_text(flags, ft, sizeof(ft));
            char more[32] = "";
            if (skipped > 0) {
                snprintf(more, sizeof(more), " (+%d updates)", skipped);
            }
            log_line("WIN %s id=%u %s client=(%ld,%ld) %s%s%s", pointer_message_name(msg), id, type_name, p.x, p.y, ft,
                     pen_text, more);
        }
    }
    return s;
}

Seen observe_touch(HWND hwnd, WPARAM wp, LPARAM lp) {
    Seen s;
    s.device = DEVICE_TOUCH;
    g_stats.touch_messages++;
    const UINT n = LOWORD(wp);
    if (n == 0 || n > 64) {
        return s;
    }
    TOUCHINPUT inputs[64];
    // Read only: Godot's handler reads them again and closes the handle.
    if (!GetTouchInputInfo(reinterpret_cast<HTOUCHINPUT>(lp), n, inputs, sizeof(TOUCHINPUT))) {
        log_line("WIN TOUCH n=%u (GetTouchInputInfo failed: %lu)", n, GetLastError());
        return s;
    }
    for (UINT i = 0; i < n; i++) {
        const TOUCHINPUT &t = inputs[i];
        const int device = (t.dwFlags & TOUCHEVENTF_PEN) ? DEVICE_PEN : DEVICE_TOUCH;
        g_touch_device[t.dwID] = device;
        if (t.dwFlags & TOUCHEVENTF_DOWN) {
            g_touch_cancelled.erase(t.dwID);
        }
        if (t.dwFlags & TOUCHEVENTF_PALM) {
            g_stats.touch_palm++;
        }
        if (!g_logger) {
            continue;
        }
        int skipped = 0;
        const bool move = (t.dwFlags & TOUCHEVENTF_MOVE) != 0;
        if (move && !log_move(0x100000000LL + t.dwID, t.dwFlags, &skipped)) {
            continue;
        }
        POINT p = {TOUCH_COORD_TO_PIXEL(t.x), TOUCH_COORD_TO_PIXEL(t.y)};
        ScreenToClient(hwnd, &p);
        log_line("WIN TOUCH id=%lu %s%s%s%s%s%s client=(%ld,%ld)%s", t.dwID,
                 (t.dwFlags & TOUCHEVENTF_DOWN) ? "DOWN " : "", (t.dwFlags & TOUCHEVENTF_UP) ? "UP " : "",
                 move ? "MOVE " : "", (t.dwFlags & TOUCHEVENTF_PRIMARY) ? "primary " : "",
                 (t.dwFlags & TOUCHEVENTF_PEN) ? "PEN " : "", (t.dwFlags & TOUCHEVENTF_PALM) ? "PALM " : "", p.x, p.y,
                 skipped > 0 ? " (+moves)" : "");
    }
    return s;
}

Seen observe_mouse(UINT msg, LPARAM lp) {
    Seen s;
    s.device = device_of_mouse_message();
    s.mouse_class = true;
    const bool press = msg == WM_LBUTTONDOWN || msg == WM_RBUTTONDOWN || msg == WM_MBUTTONDOWN ||
                       msg == WM_LBUTTONDBLCLK || msg == WM_RBUTTONDBLCLK;
    if (press) {
        if (s.device == DEVICE_PEN) {
            g_stats.mouse_from_pen++;
        } else if (s.device == DEVICE_TOUCH) {
            g_stats.mouse_from_touch++;
        } else {
            g_stats.mouse_down++;
        }
    }
    if (g_logger) {
        int skipped = 0;
        if (msg != WM_MOUSEMOVE || log_move(-1 - s.device, 0, &skipped)) {
            log_line("WIN %s from=%s client=(%d,%d)%s", mouse_message_name(msg), device_name(s.device),
                     GET_X_LPARAM(lp), GET_Y_LPARAM(lp), skipped > 0 ? " (+moves)" : "");
        }
    }
    return s;
}

LRESULT CALLBACK watch_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    WNDPROC previous = g_previous;
    if (msg == WM_NCDESTROY) {
        // The window is going: give it back its procedure first.
        detach();
        return CallWindowProcW(previous, hwnd, msg, wp, lp);
    }
    if (msg == kQuerySystemGestureStatus) {
        g_stats.gestures_declined++;
        return kDisablePressAndHold | kDisableFlicks;
    }
    Seen s;
    bool seen = true;
    if (msg == WM_POINTERDOWN || msg == WM_POINTERUP || msg == WM_POINTERUPDATE || msg == WM_POINTERENTER ||
        msg == WM_POINTERLEAVE || msg == WM_POINTERCAPTURECHANGED) {
        s = observe_pointer(hwnd, msg, wp, lp);
    } else if (msg == WM_TOUCH) {
        s = observe_touch(hwnd, wp, lp);
    } else if (msg >= WM_MOUSEFIRST && msg <= WM_MOUSELAST) {
        s = observe_mouse(msg, lp);
    } else {
        seen = false;
    }
    if (!seen) {
        return CallWindowProcW(previous, hwnd, msg, wp, lp);
    }
    // Remembered for events delivered outside a message: pen or mouse only (a
    // finger's mouse copy names a finger only while it is the message in hand).
    if (s.mouse_class && s.device != DEVICE_TOUCH) {
        g_mouse_device = s.device;
        g_mouse_cancelled = s.cancelled;
    }
    const int outer_device = g_current_device;
    const bool outer_cancelled = g_current_cancelled;
    g_current_device = s.device;
    g_current_cancelled = s.cancelled;
    const LRESULT result = CallWindowProcW(previous, hwnd, msg, wp, lp);
    g_current_device = outer_device;
    g_current_cancelled = outer_cancelled;
    return result;
}

}  // namespace

bool attach(void *window) {
    HWND hwnd = static_cast<HWND>(window);
    if (g_window || !hwnd || !IsWindow(hwnd)) {
        return g_window != nullptr && g_window == hwnd;
    }
    g_previous = reinterpret_cast<WNDPROC>(
        SetWindowLongPtrW(hwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(&watch_proc)));
    if (!g_previous) {
        return false;
    }
    g_window = hwnd;
    g_stats = {};
    log_line("WIN attached to the main window (pen, touch and mouse messages are logged)");
    return true;
}

void detach() {
    if (!g_window) {
        return;
    }
    if (IsWindow(g_window) &&
        GetWindowLongPtrW(g_window, GWLP_WNDPROC) == reinterpret_cast<LONG_PTR>(&watch_proc)) {
        SetWindowLongPtrW(g_window, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(g_previous));
    }
    // (If someone subclassed the window after us, their procedure still
    // calls ours; it keeps passing messages on, as g_previous stays set.)
    g_window = nullptr;
    g_pen_contacts.clear();
    g_touch_contacts.clear();
    g_capture_changed.clear();
    g_touch_device.clear();
    g_touch_cancelled.clear();
    g_move_log.clear();
}

bool attached() { return g_window != nullptr; }

void set_logger(void (*logger)(const char *)) { g_logger = logger; }

int mouse_device() { return g_current_device != DEVICE_UNKNOWN ? g_current_device : g_mouse_device; }

bool mouse_cancelled() { return g_current_device != DEVICE_UNKNOWN ? g_current_cancelled : g_mouse_cancelled; }

int touch_device(int64_t id) {
    auto it = g_touch_device.find(id);
    return it == g_touch_device.end() ? DEVICE_UNKNOWN : it->second;
}

bool touch_cancelled(int64_t id) { return g_touch_cancelled.count(id) != 0; }

float pen_pressure() { return g_pen_pressure; }

bool pen_eraser() { return g_pen_eraser; }

std::vector<LostContact> take_lost() {
    // A capture change with no up after it (by the time the frame's messages
    // are all handled): the contact was taken away.
    std::vector<LostContact> lost;
    for (const auto &e : g_capture_changed) {
        const int64_t id = e.first;
        if (g_pen_contacts.erase(id)) {
            lost.push_back({DEVICE_PEN, id});
        } else if (g_touch_contacts.erase(id)) {
            g_touch_cancelled.insert(id);
            lost.push_back({DEVICE_TOUCH, id});
        }
    }
    g_capture_changed.clear();
    for (const LostContact &l : lost) {
        log_line("WIN lost %s id=%lld: capture changed and no up followed", device_name(l.device),
                 static_cast<long long>(l.id));
    }
    return lost;
}

Stats stats() { return g_stats; }

}  // namespace skinsim_native

#endif
