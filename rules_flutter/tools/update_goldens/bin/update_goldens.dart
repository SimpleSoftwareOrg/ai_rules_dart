import 'dart:io';

import 'package:update_goldens/update_goldens.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runUpdateGoldens(arguments);
}
