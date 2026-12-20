import 'dart:io';

import 'package:rules_flutter_init/init.dart';

Future<void> main(List<String> args) async {
  exit(await runInit(args));
}
