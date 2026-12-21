import 'dart:io';

import 'package:rules_dart_dev/dev.dart';
import 'package:rules_dart_dev/src/repo_name.dart';

Future<void> main(List<String> args) async {
  exit(await runDev(args, rulesDartRepo: rulesDartRepo));
}
