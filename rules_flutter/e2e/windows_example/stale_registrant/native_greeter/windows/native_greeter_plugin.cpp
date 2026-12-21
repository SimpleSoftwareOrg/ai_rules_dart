#include <native_greeter/native_greeter_plugin_c_api.h>

// A native plugin that registers nothing: the fixture only needs the
// registration function to exist, so an up-to-date registrant links.
extern "C" void NativeGreeterPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  (void)registrar;
}
