import 'dart:io';

import 'package:test/test.dart';

import 'quiet_vm.dart' as quiet_vm;

void main() {
  test('lays out an SDK whose files and directories are links', () {
    final Directory tmp = Directory.systemTemp.createTempSync('quiet_vm_test.');
    addTearDown(() => tmp.deleteSync(recursive: true));
    String file(String path) {
      final file = File('${tmp.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(path);
      return file.path;
    }

    final String real = file('real/dartvm.exe');
    file('real/lib/core/core.dart');
    file('sdk/bin/dart.exe');
    file('sdk/bin/snapshots/kernel.snapshot');
    file('sdk/bin/snapshots/dart_runtime_service_vm.dart.snapshot');
    Link('${tmp.path}/sdk/bin/dartvm.exe').createSync(real);
    Link('${tmp.path}/sdk/lib').createSync('${tmp.path}/real/lib');

    quiet_vm.main(['${tmp.path}/sdk', '${tmp.path}/out', 'bin/dartvm.exe']);

    final Map<String, String> copied = {
      for (final entry in Directory(
        '${tmp.path}/out',
      ).listSync(recursive: true, followLinks: false))
        if (entry is! Directory)
          entry.path.substring('${tmp.path}/out/'.length).replaceAll(r'\', '/'):
              entry is File ? entry.readAsStringSync() : 'a link',
    };
    expect(copied, {
      'bin/dart.exe': 'sdk/bin/dart.exe',
      'bin/dartvm.exe': 'real/dartvm.exe',
      'bin/snapshots/kernel.snapshot': 'sdk/bin/snapshots/kernel.snapshot',
      'lib/core/core.dart': 'real/lib/core/core.dart',
    });
  });
}
