
import 'lab_plugin_platform_interface.dart';

class LabPlugin {
  Future<String?> getPlatformVersion() {
    return LabPluginPlatform.instance.getPlatformVersion();
  }
}
