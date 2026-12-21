// Platforms whose events need no help, or that have no backend yet: nothing
// is known about the device (the web page answers for the browser; see
// game/pointer_input.gd).

#if !defined(_WIN32)

#include "native_pointers.h"

namespace skinsim_native {

bool attach(void *) { return false; }
void detach() {}
bool attached() { return false; }
void set_logger(void (*)(const char *)) {}
int mouse_device() { return DEVICE_UNKNOWN; }
bool mouse_cancelled() { return false; }
int touch_device(int64_t) { return DEVICE_UNKNOWN; }
bool touch_cancelled(int64_t) { return false; }
float pen_pressure() { return -1.0f; }
bool pen_eraser() { return false; }
std::vector<LostContact> take_lost() { return {}; }
Stats stats() { return {}; }

}  // namespace skinsim_native

#endif
