import 'package:flutter_dev/src/options.dart';
import 'package:test/test.dart';

void main() {
  test('own flags are taken wherever they stand, the rest goes to the stock tool in order', () {
    final o = Options.parse(<String>[
      'run',
      '--machine',
      '--bazel-target=//:app',
      '-d',
      'emulator-5584',
      '--bazel-arg=--config=x',
      '--bazel-arg=--jobs=2',
      '--bazel=/opt/bazel',
      '--target',
      'lib/main.dart',
    ]);
    expect(o.command, 'run');
    expect(o.commandArgs, <String>[
      '--machine',
      '-d',
      'emulator-5584',
      '--target',
      'lib/main.dart',
    ]);
    expect(o.target, '//:app');
    expect(o.bazel, '/opt/bazel');
    expect(o.bazelArgs, <String>['--config=x', '--jobs=2']);
    expect(o.machine, isTrue);
    expect(o.deviceId, 'emulator-5584');
    expect(o.ownFlags, <String>[
      '--bazel=/opt/bazel',
      '--bazel-target=//:app',
      '--bazel-arg=--config=x',
      '--bazel-arg=--jobs=2',
    ]);
  });

  test('global flags before the command stay before it', () {
    final o = Options.parse(<String>[
      '-v',
      '--suppress-analytics',
      'attach',
      '--debug-url=http://x',
    ]);
    expect(o.command, 'attach');
    expect(o.globalArgs, <String>['-v', '--suppress-analytics']);
    expect(o.commandArgs, <String>['--debug-url=http://x']);
    expect(
      Options.parse(<String>['--local-engine=x', 'run'])
          .hasOption('--local-engine'),
      isTrue,
    );
  });

  test('device ids in each spelling, and the web devices', () {
    for (final args in <List<String>>[
      <String>['run', '-d', 'chrome'],
      <String>['run', '-dchrome'],
      <String>['run', '--device-id=chrome'],
      <String>['run', '--device-id', 'chrome'],
    ]) {
      final o = Options.parse(args);
      expect(o.deviceId, 'chrome', reason: '$args');
      expect(o.web, isTrue, reason: '$args');
    }
    expect(Options.parse(<String>['run', '-d', 'linux']).web, isFalse);
    expect(Options.parse(<String>['run']).deviceId, isNull);
    // As the stock tool's parser (package:args), whatever the spelling.
    expect(
      Options.parse(<String>['run', '-dA', '-d', 'B', '--device-id=C'])
          .deviceId,
      'C',
    );
  });

  test('build mode and switches', () {
    expect(Options.parse(<String>['run']).mode, Mode.debug);
    expect(Options.parse(<String>['run', '--profile']).mode, Mode.profile);
    expect(Options.parse(<String>['run', '--release']).mode, Mode.release);
    final o = Options.parse(<String>[
      'run',
      '--no-hot',
      '--bazel-no-restart',
      '--bazel-allow-version-mismatch',
      '--pid-file=/p',
    ]);
    expect(o.noHot, isTrue);
    expect(o.autoRestart, isFalse);
    expect(o.allowVersionMismatch, isTrue);
    expect(o.hasOption('--pid-file'), isTrue);
    expect(o.hasOption('--pub'), isFalse);
  });

  test('--bazel-reload-compiler: two values, kept for the launch configurations when given', () {
    final none = Options.parse(<String>['run', '--bazel-target=//:app']);
    expect(none.reloadCompiler, ReloadCompiler.rules);
    expect(none.givenReloadCompiler, isNull);
    expect(none.ownFlags, <String>['--bazel-target=//:app']);
    for (final ReloadCompiler c in ReloadCompiler.values) {
      final flag = '--bazel-reload-compiler=${c.name}';
      final o = Options.parse(<String>['run', '--bazel-target=//:app', flag]);
      expect(o.reloadCompiler, c);
      expect(o.commandArgs, isEmpty);
      expect(o.ownFlags, <String>['--bazel-target=//:app', flag]);
      expect(o.sharedFlags, <String>[flag]);
    }
    expect(
      () => Options.parse(<String>['run', '--bazel-reload-compiler=fast']),
      throwsA(
        isA<UsageException>().having(
          (UsageException e) => e.message,
          'message',
          allOf(contains('`rules` or `stock`'), contains('fast')),
        ),
      ),
    );
  });

  test(
    '--flavor in both spellings stays in commandArgs for run and attach',
    () {
      for (final args in <List<String>>[
        <String>['run', '--flavor', 'dev', '-d', 'linux'],
        <String>['run', '--flavor=dev', '-d', 'linux'],
        <String>['attach', '--flavor', 'dev'],
        <String>['attach', '--flavor=dev'],
      ]) {
        final o = Options.parse(args);
        expect(o.hasOption('--flavor'), isTrue, reason: '$args');
        expect(o.commandArgs, args.sublist(1), reason: '$args');
      }
    },
  );

  test(
    'an unknown own flag, or one without its value, is an error that says so',
    () {
      expect(
        () => Options.parse(<String>['run', '--bazel-frobnicate']),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            contains('--bazel-frobnicate'),
          ),
        ),
      );
      expect(
        () => Options.parse(<String>['run', '--bazel-target']),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            contains('needs a value'),
          ),
        ),
      );
    },
  );

  test('ide accepts repeatable --bazel-target and --all without leaking into sharedFlags', () {
    final multi = Options.parse(<String>[
      'ide',
      '--bazel=/opt/bazel',
      '--bazel-target=//a:app',
      '--bazel-target=//b:app',
      '--bazel-target=//a:app',
      '--bazel-arg=--config=dev',
    ]);
    expect(multi.targets, <String>['//a:app', '//b:app']);
    expect(multi.allTargets, isFalse);
    expect(multi.sharedFlags, <String>[
      '--bazel=/opt/bazel',
      '--bazel-arg=--config=dev',
    ]);
    expect(multi.ownFlagsFor('//b:app'), <String>[
      '--bazel=/opt/bazel',
      '--bazel-target=//b:app',
      '--bazel-arg=--config=dev',
    ]);

    final all = Options.parse(<String>['ide', '--all']);
    expect(all.allTargets, isTrue);
    expect(all.commandArgs, isEmpty);

    // `--all` on stock passthrough commands is left untouched in commandArgs.
    final stockAll = Options.parse(<String>['pub', '--all']);
    expect(stockAll.allTargets, isFalse);
    expect(stockAll.commandArgs, <String>['--all']);
  });
}
