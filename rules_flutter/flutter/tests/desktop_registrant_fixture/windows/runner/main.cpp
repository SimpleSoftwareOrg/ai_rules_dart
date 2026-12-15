#include <windows.h>
#include "flutter/generated_plugin_registrant.h"

int WINAPI WinMain(HINSTANCE, HINSTANCE, LPSTR, int) {
  RegisterPlugins(nullptr);
  return 0;
}
