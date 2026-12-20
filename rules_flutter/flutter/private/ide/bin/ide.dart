import 'dart:io';

import 'package:flutter_ide/flutter_ide.dart';

Future<void> main(List<String> args) async {
  exit(await flutterIde(args));
}
