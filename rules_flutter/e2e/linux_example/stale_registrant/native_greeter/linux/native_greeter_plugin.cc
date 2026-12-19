#include "include/native_greeter/native_greeter_plugin.h"

// A native plugin that registers nothing: the fixture only needs the
// registration function to exist, so an up-to-date registrant links.
void native_greeter_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  (void)registrar;
}
