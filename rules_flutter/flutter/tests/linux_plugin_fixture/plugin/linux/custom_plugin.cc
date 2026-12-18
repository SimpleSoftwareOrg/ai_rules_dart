#include "full_linux_plugin/full_linux_plugin.h"

#include "custom_dep.h"

#if !defined(CUSTOM_LINUX_PLUGIN_DEP) || CUSTOM_LINUX_PLUGIN_DEP != 42
#error "Expected CUSTOM_LINUX_PLUGIN_DEP=42 from flutter_linux_plugin_library(deps)"
#endif

extern const char* pulse_probe_version();
extern unsigned long unix_print_probe_type();
extern int epoxy_probe_gl_version();

void full_linux_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  (void)registrar;
  volatile int custom = custom_linux_dep_value();
  volatile const char* pulse = pulse_probe_version();
  volatile unsigned long unix_print = unix_print_probe_type();
  volatile int epoxy = epoxy_probe_gl_version();
  (void)custom;
  (void)pulse;
  (void)unix_print;
  (void)epoxy;
}
