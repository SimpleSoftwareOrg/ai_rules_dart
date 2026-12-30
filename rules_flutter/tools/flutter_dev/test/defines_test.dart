import 'dart:io';

import 'package:flutter_dev/flutter_dev.dart' show UsageException;
import 'package:flutter_dev/src/defines.dart';
import 'package:test/test.dart';

void main() {
  test('AppDefines.environment: the file, then the defines', () {
    final Directory tmp = Directory.systemTemp.createTempSync('defines_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = File('${tmp.path}/app.dart_defines')
      ..writeAsStringSync('-DA=1\n-DB=2=3\n\n-DC=x\n');
    expect(
      AppDefines(
        defines: <String>['C=y', 'D='],
        definesFile: file.path,
      ).environment(),
      <String, String>{'A': '1', 'B': '2=3', 'C': 'y', 'D': ''},
    );
    expect(
      AppDefines(defines: <String>['A=1'], definesFile: null).environment(),
      <String, String>{'A': '1'},
    );
  });

  test('appVersionArgs: the values there are, except one that the option would split', () {
    final Directory tmp = Directory.systemTemp.createTempSync('defines_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final err = StringBuffer();
    List<String> args(String json) => appVersionArgs(
      (File('${tmp.path}/app.version.json')..writeAsStringSync(json)).path,
      err,
    );
    expect(args('{"build_name":"7.8.9","build_number":"42"}'), <String>[
      '--extra-front-end-options=-DFLUTTER_BUILD_NAME=7.8.9',
      '--extra-front-end-options=-DFLUTTER_BUILD_NUMBER=42',
    ]);
    expect(err.toString(), isEmpty);
    expect(args('{"build_name":"1,2","build_number":""}'), isEmpty);
    expect(
      err.toString(),
      "flutter_dev: the stock tool does not get the app's build_name, 1,2: it has a comma.\n",
    );
  });

  test(
    "warnPubspecVersion: a line when the target's version is not the pubspec's",
    () {
      final Directory tmp = Directory.systemTemp.createTempSync('defines_test');
      addTearDown(() => tmp.deleteSync(recursive: true));
      String line(String json, String pubspec, {bool attach = false}) {
        final err = StringBuffer();
        warnPubspecVersion(
          (File('${tmp.path}/app.version.json')..writeAsStringSync(json)).path,
          pubspec,
          err,
          attach: attach,
        );
        return err.toString();
      }

      const app = '{"build_name":"7.8.9","build_number":"42"}';
      expect(line(app, 'name: a\nversion: 7.8.9+42 # ours\n'), isEmpty);
      expect(line(app, "version: '7.8.9+42'\n"), isEmpty);
      expect(
        line('{"build_name":"7.8.9","build_number":""}', 'version: 7.8.9\n'),
        isEmpty,
      );
      expect(
        line('{"build_name":"","build_number":""}', 'name: a\n'),
        isEmpty,
      );
      expect(
        line(app, 'version: 1.0.0+1\n'),
        "flutter_dev: the web app shows the pubspec's version, 1.0.0+1, and not the target's, "
        '7.8.9+42: the stock tool has no option for it with --profile, --release or --wasm.\n',
      );
      expect(
        line(app, 'name: a\n', attach: true),
        "flutter_dev: after a hot reload or restart the app can show the pubspec's version, none, "
        "and not the target's, 7.8.9+42: stock `flutter attach` has no option for it.\n",
      );
    },
  );

  test('StockArgs.parse: defines in each spelling, the last one winning', () {
    final args = StockArgs.parse(<String>[
      '-d',
      'emulator-5554',
      '--dart-define=A=1',
      '--dart-define',
      'B=2',
      '-DC=3',
      '-D',
      'D=4',
      '--dart-defines=E=5',
      '--dart-define=A=6',
      '--flavor',
      'dev',
      '--no-track-widget-creation',
    ]);
    expect(args.defines, <String, String>{
      'A': '6',
      'B': '2',
      'C': '3',
      'D': '4',
      'E': '5',
    });
    expect(args.flavor, 'dev');
    expect(args.trackWidgetCreation, isFalse);
    expect(args.definesFromFile, isFalse);
    expect(args.frontEndOption, isNull);
    expect(StockArgs.parse(<String>['--flavor=qa']).flavor, 'qa');
    expect(StockArgs.parse(<String>[]).trackWidgetCreation, isNull);
    expect(
      StockArgs.parse(<String>['--dart-define-from-file=env.json'])
          .definesFromFile,
      isTrue,
    );
    expect(
      StockArgs.parse(<String>['--enable-experiment=x']).frontEndOption,
      '--enable-experiment',
    );
  });

  group('appDefineArgs', () {
    const env = <String, String>{
      'APP_ENV': 'dev',
      'API_URL': 'https://dev.example.com/a=b,c',
      'FLUTTER_APP_FLAVOR': 'dev',
    };
    List<String> argsFor(List<String> given) =>
        appDefineArgs(env, StockArgs.parse(given));

    test(
      'no flags: every app define, sorted, but the ones the stock tool sets',
      () {
        expect(argsFor(<String>[]), <String>[
          '--dart-define=API_URL=https://dev.example.com/a=b,c',
          '--dart-define=APP_ENV=dev',
        ]);
      },
    );

    test("a user's define overrides the app's, and adds to them", () {
      expect(
        argsFor(<String>['-DAPP_ENV=prod', '--dart-define=EXTRA=1']),
        <String>[
          '--dart-define=API_URL=https://dev.example.com/a=b,c',
        ],
      );
    });

    test('a flavor stays with the stock tool: --flavor, never a define', () {
      expect(
        argsFor(<String>['--flavor', 'prod']),
        isNot(contains(startsWith('--dart-define=FLUTTER_APP_FLAVOR'))),
      );
    });

    test('none with a defines file, whose entries a define would override', () {
      expect(argsFor(<String>['--dart-define-from-file=env.json']), isEmpty);
    });
  });

  group('web defines', () {
    test(
      'StockArgs.parse parses --web-define and --web-defines, last winning',
      () {
        final args = StockArgs.parse(<String>[
          '-d',
          'chrome',
          '--web-define=API_URL=https://a',
          '--web-define',
          'MODE=dev',
          '--web-defines=API_URL=https://b',
        ]);
        expect(args.webDefines, <String, String>{
          'API_URL': 'https://b',
          'MODE': 'dev',
        });
      },
    );

    test('appWebDefineArgs emits sorted --web-define flags and respects user overrides', () {
      const webDefines = <String, String>{
        'TITLE': 'My App',
        'API_URL': 'https://web.example.com',
      };
      expect(
        appWebDefineArgs(webDefines, StockArgs.parse(<String>[])),
        <String>[
          '--web-define=API_URL=https://web.example.com',
          '--web-define=TITLE=My App',
        ],
      );
      expect(
        appWebDefineArgs(
          webDefines,
          StockArgs.parse(<String>['--web-define=TITLE=Custom']),
        ),
        <String>['--web-define=API_URL=https://web.example.com'],
      );
    });
  });

  group('flavor helpers', () {
    test('appFlavorOf reads non-empty FLUTTER_APP_FLAVOR', () {
      expect(appFlavorOf(null), isNull);
      expect(appFlavorOf(const <String, String>{}), isNull);
      expect(
        appFlavorOf(const <String, String>{'FLUTTER_APP_FLAVOR': ''}),
        isNull,
      );
      expect(
        appFlavorOf(const <String, String>{'FLUTTER_APP_FLAVOR': 'dev'}),
        'dev',
      );
    });

    test('validateFlavor accepts matching or absent, rejects mismatch or unflavored', () {
      validateFlavor(appFlavor: 'dev', givenFlavor: null, label: '//:app');
      validateFlavor(appFlavor: 'dev', givenFlavor: 'dev', label: '//:app');
      validateFlavor(appFlavor: null, givenFlavor: null, label: '//:app');

      expect(
        () => validateFlavor(
          appFlavor: 'dev',
          givenFlavor: 'prod',
          label: '//:app',
        ),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            allOf(
              contains('--flavor prod'),
              contains('//:app'),
              contains('"dev"'),
            ),
          ),
        ),
      );

      expect(
        () => validateFlavor(
          appFlavor: null,
          givenFlavor: 'dev',
          label: '//:app',
        ),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            allOf(
              contains('--flavor dev'),
              contains('//:app'),
              contains('no flavor'),
            ),
          ),
        ),
      );

      expect(
        () => validateFlavor(
          appFlavor: 'dev',
          givenFlavor: '',
          label: '//:app',
        ),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            contains('needs a value'),
          ),
        ),
      );
    });

    test('stripFlavorArgs removes --flavor in both spellings', () {
      expect(
        stripFlavorArgs(<String>[
          '--machine',
          '--flavor',
          'dev',
          '-d',
          'emulator-5554',
          '--flavor=dev',
        ]),
        <String>['--machine', '-d', 'emulator-5554'],
      );
      expect(
        stripFlavorArgs(<String>['--machine', '--flavor']),
        <String>['--machine'],
      );
    });
  });
}
