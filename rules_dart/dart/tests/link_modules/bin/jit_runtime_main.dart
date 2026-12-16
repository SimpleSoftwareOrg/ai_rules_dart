import 'dart:io';

import 'package:jit_runtime_lib/jit_runtime_lib.dart';
import 'package:mirrors_dep/mirrors_dep.dart';

void main() {
  // Reads the compile-time environment constants baked into the entry module.
  // ignore: do_not_use_environment
  const entryProduct = bool.fromEnvironment('dart.vm.product');
  // Reads the mirrors platform constant baked into the entry module.
  // ignore: do_not_use_environment
  const entryMirrors = bool.fromEnvironment('dart.library.mirrors');
  // Reads the binary define passed to the entry module.
  // ignore: do_not_use_environment
  const entryTag = String.fromEnvironment('RUNTIME_TAG');
  stdout.writeln('entry_product=$entryProduct');
  stdout.writeln('lib_product=${jitRuntimeLibProduct()}');
  stdout.writeln('entry_mirrors=$entryMirrors');
  stdout.writeln('mirrors_flavor=$flavor');
  stdout.writeln('entry_tag=$entryTag');
  stdout.writeln('lib_tag=${jitRuntimeLibTag()}');
}
