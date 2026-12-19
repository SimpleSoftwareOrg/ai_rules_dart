import 'dart:io';

import 'package:rules_dart_ide/rules_dart_ide.dart';
import 'package:rules_dart_ide/src/repo_name.dart';

Future<void> main(List<String> args) async {
  final aspect = rulesDartRepo.isEmpty
      ? '//dart:ide.bzl%dart_ide_files'
      : '@@$rulesDartRepo//dart:ide.bzl%dart_ide_files';
  exit(await dartIde(args, aspectLabel: aspect));
}
