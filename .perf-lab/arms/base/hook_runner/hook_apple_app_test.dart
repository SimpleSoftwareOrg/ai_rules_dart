import 'package:code_assets/code_assets.dart';
import 'package:test/test.dart';

import 'hook_apple_app.dart';

CodeAsset _bundled(String package, String file) => CodeAsset(
  package: package,
  name: '$package.dart',
  linkMode: DynamicLoadingBundled(),
  file: Uri.file('/out/$package.hook/0/$file'),
);

void main() {
  final List<CodeAsset> hookAssets = [
    _bundled('native_add', 'libnative_add.dylib'),
  ];

  test('a macOS app of an older rules_flutter refuses a library a hook built, naming the package', () {
    final String? message = appleAppHookRefusal(
      targetOS: OS.macOS,
      bundles: false,
      hookAssets: hookAssets,
    );
    expect(message, contains('package:native_add'));
    expect(message, contains('libnative_add.dylib'));
    expect(message, contains('Flutter macOS app'));
    expect(message, contains('A newer rules_flutter embeds hook libraries'));
  });

  test('so does an iOS app', () {
    expect(
      appleAppHookRefusal(
        targetOS: OS.iOS,
        bundles: false,
        hookAssets: hookAssets,
      ),
      contains('Flutter iOS app'),
    );
  });

  test('a test or executable bundles the library', () {
    expect(
      appleAppHookRefusal(
        targetOS: OS.macOS,
        bundles: true,
        hookAssets: hookAssets,
      ),
      isNull,
    );
  });

  test('a hook with an empty result passes', () {
    expect(
      appleAppHookRefusal(
        targetOS: OS.macOS,
        bundles: false,
        hookAssets: const [],
      ),
      isNull,
    );
  });

  test('a library the system or the executable provides passes', () {
    expect(
      appleAppHookRefusal(
        targetOS: OS.macOS,
        bundles: false,
        hookAssets: [
          CodeAsset(
            package: 'system',
            name: 'system.dart',
            linkMode: DynamicLoadingSystem(Uri.file('libsqlite3.dylib')),
          ),
          CodeAsset(
            package: 'system',
            name: 'process.dart',
            linkMode: LookupInProcess(),
          ),
        ],
      ),
      isNull,
    );
  });

  test('other OSes take the hook output directory', () {
    for (final OS os in [OS.linux, OS.windows, OS.android]) {
      expect(
        appleAppHookRefusal(
          targetOS: os,
          bundles: false,
          hookAssets: hookAssets,
        ),
        isNull,
      );
    }
  });
}
