import 'dart:convert';
import 'dart:io';

/// Checks generated `.dart_tool` configs and generated links in `e2e/ide`.
void main(List<String> args) {
  String? workspace = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  String mode = 'initial';
  for (final arg in args) {
    if (arg.startsWith('--workspace=')) {
      workspace = arg.substring('--workspace='.length);
    } else if (arg.startsWith('--mode=')) {
      mode = arg.substring('--mode='.length);
    }
  }
  workspace = (workspace == null || workspace.isEmpty)
      ? Directory.current.path
      : workspace;

  for (final pkg in const <String>[
    'pkgs/core',
    'pkgs/models',
    'pkgs/app',
    'ws',
  ]) {
    final config = File('$workspace/$pkg/.dart_tool/package_config.json');
    final graph = File('$workspace/$pkg/.dart_tool/package_graph.json');
    if (!config.existsSync()) {
      stderr.writeln('Missing ${config.path}');
      exit(1);
    }
    if (!graph.existsSync()) {
      stderr.writeln('Missing ${graph.path}');
      exit(1);
    }
  }

  // Pub workspace members must NOT receive their own .dart_tool configs.
  for (final member in const <String>['ws/a', 'ws/b']) {
    if (File('$workspace/$member/.dart_tool/package_config.json')
            .existsSync() ||
        File('$workspace/$member/.dart_tool/package_graph.json').existsSync()) {
      stderr.writeln(
        'Pub workspace member $member must not have its own .dart_tool config.',
      );
      exit(1);
    }
  }

  final wsConfig = jsonDecode(
    File('$workspace/ws/.dart_tool/package_config.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final wsGraph = jsonDecode(
    File('$workspace/ws/.dart_tool/package_graph.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final pkgNames = <String>{
    for (final Object? entry in (wsConfig['packages'] as List<Object?>))
      (entry! as Map<String, Object?>)['name']! as String,
  };
  if (!pkgNames.contains('ws_a') || !pkgNames.contains('ws_b')) {
    stderr.writeln(
      'Expected ws_a and ws_b in ws/.dart_tool/package_config.json: $pkgNames',
    );
    exit(1);
  }
  final roots = (wsGraph['roots'] as List<Object?>).cast<String>().toSet();
  if (!roots.contains('ws_a') || !roots.contains('ws_b')) {
    stderr.writeln('Expected ws_a and ws_b in ws package_graph roots: $roots');
    exit(1);
  }

  final userGen = File('$workspace/pkgs/models/lib/user.g.dart');
  final extraGen = File('$workspace/pkgs/models/lib/extra.g.dart');
  final userLink = Link('$workspace/pkgs/models/lib/user.g.dart');
  final extraLink = Link('$workspace/pkgs/models/lib/extra.g.dart');

  if (!userGen.existsSync() && !userLink.existsSync()) {
    stderr.writeln('Missing generated link/file ${userGen.path}');
    exit(1);
  }

  if (mode == 'initial') {
    if (!extraGen.existsSync() && !extraLink.existsSync()) {
      stderr.writeln('Missing generated link/file ${extraGen.path}');
      exit(1);
    }
  } else if (mode == 'after-removal') {
    if (extraGen.existsSync() || extraLink.existsSync()) {
      stderr.writeln('Stale generated link ${extraGen.path} was not removed.');
      exit(1);
    }
  } else {
    stderr.writeln('Unknown --mode=$mode');
    exit(64);
  }

  stdout.writeln('check_ide_files ($mode): ok');
}
