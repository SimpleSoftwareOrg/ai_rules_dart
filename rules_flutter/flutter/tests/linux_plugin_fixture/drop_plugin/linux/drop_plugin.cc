#include "drop_plugin/drop_plugin.h"

#include "cmake_only_ffi.h"
#include "desktop_drop_ffi.h"

void drop_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  (void)registrar;
  volatile int ping = desktop_drop_ffi_ping();
  volatile int extra = cmake_only_ffi_value();
  (void)ping;
  (void)extra;
}
