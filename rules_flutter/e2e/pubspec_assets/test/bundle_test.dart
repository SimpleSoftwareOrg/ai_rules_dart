/// Reads the app's `flutter_assets/` tree (a data dependency) for what the
/// Flutter tool's asset code put there.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  late Directory bundle;

  setUpAll(() {
    bundle = Directory(Runfiles.create().rlocation('_main/app_flutter_assets'));
  });

  test('a packages/<name>/ directory is read from that package\'s lib/', () {
    expect(
      File(
        '${bundle.path}/packages/licensed/images/note.txt',
      ).readAsStringSync(),
      'An image the app names through packages/licensed/images/.\n',
    );
  });

  test("a dependency's additional licence is in NOTICES", () {
    final String notices = utf8.decode(
      gzip.decode(File('${bundle.path}/NOTICES.Z').readAsBytesSync()),
    );
    expect(notices, contains('The additional licence of package licensed.'));
  });

  // The pubspec says `version: 1.2.3+4`; the build number flag, when the
  // e2e spec sets it, wins over its number.
  final String buildNumber =
      Platform.environment['EXPECTED_BUILD_NUMBER'] ?? '4';

  test("the version file has the pubspec's version, or the flag's", () {
    final Object? version = jsonDecode(
      File(
        Runfiles.create().rlocation('_main/app.version.json'),
      ).readAsStringSync(),
    );
    expect(version, {'build_name': '1.2.3', 'build_number': buildNumber});
  });

  test('version.json of a Linux bundle has the same version', () {
    final versionJson = File('${bundle.path}/version.json');
    if (!Platform.isLinux) {
      // Only the Linux bundle target writes it (targets/linux.dart).
      expect(versionJson.existsSync(), isFalse);
      return;
    }
    final Object? version = jsonDecode(versionJson.readAsStringSync());
    expect(version, containsPair('version', '1.2.3'));
    expect(version, containsPair('build_number', buildNumber));
  });
}
