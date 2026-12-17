#include "pkg_config_probe_plugin/pkg_config_probe_plugin.h"

#include <epoxy/gl.h>
#include <gtk/gtkunixprint.h>
#include <pulse/pulseaudio.h>
#include "custom_probe.h"

#if !defined(E2E_PKG_CONFIG_DEFINE) || E2E_PKG_CONFIG_DEFINE != 99
#error "Expected E2E_PKG_CONFIG_DEFINE=99 from flutter.linux_pkg_config"
#endif

void pkg_config_probe_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  (void)registrar;
  volatile int custom = custom_probe_value();
  volatile const char* pulse = pa_get_library_version();
  volatile GType printer = gtk_printer_get_type();
  volatile int epoxy = epoxy_gl_version();
  (void)custom;
  (void)pulse;
  (void)printer;
  (void)epoxy;
}
