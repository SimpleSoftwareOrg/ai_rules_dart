// What `flutter_dev run` does between the build and the stock tool: reads the build events and writes the seed.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/build_events.dart';
import 'package:flutter_dev/src/project_files.dart';
import 'package:flutter_dev/src/seed.dart';

void main(List<String> a) {
  final [String events, String target, String workspace, String dir, ...] = a;
  final w = Stopwatch()..start();
  final out = BuildOutputs.read(File(events));
  final app = AppInfo.from(out, target);
  final config = jsonDecode(File(app.packageConfig).readAsStringSync()) as Map<String, Object?>;
  final stock = idePackageConfig(config, workspace: workspace, outputBase: out.outputBase, flutterRoot: '/opt/flutter');
  final int read = w.elapsedMicroseconds;
  final stamp = File('$dir/seed.json');
  if (stamp.existsSync()) stamp.deleteSync();
  final seed = writeSeed(kernel: app.kernel!, dir: dir, bazelConfig: config, stockConfig: stock, buildStart: DateTime.now());
  print('events and config ${read / 1000} ms, seed ${(w.elapsedMicroseconds - read) / 1000} ms, ${seed.stats}');
}
