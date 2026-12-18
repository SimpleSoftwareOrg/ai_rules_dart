#include <pulse/pulseaudio.h>

const char* pulse_probe_version() {
  return pa_get_library_version();
}
