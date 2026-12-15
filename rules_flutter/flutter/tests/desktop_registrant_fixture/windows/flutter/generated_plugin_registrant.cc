#include "generated_plugin_registrant.h"

void AlphaPluginRegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar);

void RegisterPlugins(flutter::PluginRegistry* registry) {
  AlphaPluginRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("AlphaPlugin"));
}
