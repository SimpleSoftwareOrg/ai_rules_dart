#ifndef FLUTTER_PLUGIN_PKG_CONFIG_PROBE_PLUGIN_H_
#define FLUTTER_PLUGIN_PKG_CONFIG_PROBE_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

void pkg_config_probe_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif
