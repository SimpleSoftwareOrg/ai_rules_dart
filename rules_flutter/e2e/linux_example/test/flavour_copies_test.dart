/// A debug app compiles again only the modules its environment changes.
///
/// The app's debug modules compile once without its flavor, version and
/// defines, and it fixes each up: the marker of a fix-up says whether it
/// copied the module or compiled it again. A module that uses
/// `package:flutter`, but nothing of it that reads the environment, must be
/// copied, and one that does read it, itself or through another module, must
/// not, also when it leaves its web library out: each app's kernel must be the
/// one it links without shared modules.
library;

import 'dart:io';

/// The modules each app compiles again; it copies every other.
const _compiled = {
  'DEFINES': {'defined'},
  'FLAVOR': {
    'direct',
    'direct_import',
    'flutter_app_env',
    'left_out_stub',
    'locked',
    'locked_reader',
    'through_barrel',
  },
  'VERSION': {'flutter_app_env', 'version'},
};

/// Modules each app must copy, so that an empty list of markers is no pass.
const _uses = {'barrel', 'flutter', 'left_out', 'locked_user', 'plain'};

File _file(String variable) {
  final env = Platform.environment;
  return File('${env['TEST_SRCDIR']}/${env[variable]}');
}

void main() {
  final failures = <String>[];
  for (final MapEntry(key: app, value: expected) in _compiled.entries) {
    final markers = <String, String>{};
    for (final line in _file('${app}_MARKERS').readAsLinesSync()) {
      final [String module, String marker] = line.split(' ');
      markers[module] = marker;
    }
    stdout.writeln('$app: $markers');
    final compiled = {
      for (final MapEntry(key: module, value: marker) in markers.entries)
        if (marker != 'copied') module,
    };
    final more = compiled.difference(expected);
    final fewer = expected.difference(compiled);
    if (more.isNotEmpty) failures.add('$app compiles $more again');
    if (fewer.isNotEmpty) failures.add('$app does not compile $fewer again');
    if (!markers.keys.toSet().containsAll(_uses)) {
      failures.add('$app fixes up only ${markers.keys}');
    }
    final shared = _file('${app}_SHARED_KERNEL').readAsBytesSync();
    final direct = _file('${app}_UNSHARED_KERNEL').readAsBytesSync();
    var same = shared.length == direct.length;
    for (var i = 0; same && i < shared.length; i++) {
      same = shared[i] == direct[i];
    }
    if (!same) failures.add("$app: the shared modules' kernel differs");
  }
  if (failures.isNotEmpty) {
    stderr.writeln('FAIL: ${failures.join('\nFAIL: ')}');
    exit(1);
  }
  stdout.writeln('PASS');
}
