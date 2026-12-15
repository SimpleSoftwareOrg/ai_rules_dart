#include "generated_plugin_registrant.h"

extern void alpha_plugin_register_with_registrar(FlPluginRegistrar* registrar);

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) alpha_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "AlphaPlugin");
  alpha_plugin_register_with_registrar(alpha_registrar);
}
