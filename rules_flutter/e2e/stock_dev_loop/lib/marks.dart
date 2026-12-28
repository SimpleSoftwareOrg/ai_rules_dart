import 'package:flutter/services.dart';

/// The marker a hot reload of the app's own code changes.
String appMark() => 'app0';

/// The flavor and the version, as the app's own library reads them.
String appEnv() => '$appFlavor/$appBuildName/$appBuildNumber';
