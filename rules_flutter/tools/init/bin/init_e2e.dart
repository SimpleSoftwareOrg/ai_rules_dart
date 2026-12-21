import 'dart:io';

import 'package:rules_flutter_init/src/e2e.dart';

Future<void> main(List<String> args) async {
  exit(await runInitE2e(args));
}
