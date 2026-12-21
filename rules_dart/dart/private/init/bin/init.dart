import 'dart:io';

import 'package:rules_dart_init/init.dart';
import 'package:rules_dart_init/src/repo_name.dart';

Future<void> main(List<String> args) async {
  exit(await runDartInit(args, rulesDartRepoName: rulesDartRepo));
}
