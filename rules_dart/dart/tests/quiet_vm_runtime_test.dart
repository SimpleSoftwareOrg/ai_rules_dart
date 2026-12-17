import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final String kernelBin = runfiles.rlocation(args[0]);
  final String jitBin = runfiles.rlocation(args[1]);

  test(
    'dart_test runs from a real quiet dartvm without runtime service snapshot',
    () async {
      final String exe = Platform.resolvedExecutable;
      final exeFile = File(exe);
      expect(
        p.basename(exe),
        anyOf('dartvm', 'dartvm.exe'),
        reason: 'expected quiet dartvm executable, got $exe',
      );
      expect(
        FileSystemEntity.typeSync(exe, followLinks: false),
        FileSystemEntityType.file,
        reason: 'dartvm must be a real file, not a symlink back to full SDK',
      );
      final String vmRoot = exeFile.parent.parent.path;
      expect(
        File(
          p.join(
            vmRoot,
            'bin',
            'snapshots',
            'dart_runtime_service_vm.dart.snapshot',
          ),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(vmRoot, 'bin', 'snapshots', 'kernel-service.dart.snapshot'))
            .existsSync(),
        isTrue,
      );
      expect(
        File(p.join(vmRoot, 'lib', 'libraries.json')).existsSync(),
        isTrue,
      );
      expect(File(p.join(vmRoot, 'version')).existsSync(), isTrue);
      expect(Platform.version, isNotEmpty);

      // Isolate.spawnUri compiles a raw .dart file using kernel-service + vm_platform.
      final Directory tmp = Directory.systemTemp.createTempSync(
        'quiet_vm_isolate_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final child = File(p.join(tmp.path, 'child.dart'))
        ..writeAsStringSync(
          'import "dart:isolate";\n'
          'void main(List<String> args, SendPort port) => port.send("ok");\n',
        );
      final port = ReceivePort();
      await Isolate.spawnUri(child.uri, const [], port.sendPort);
      expect(await port.first, 'ok');
      port.close();
    },
  );

  for (final (:label, :path) in [
    (label: 'kernel launcher', path: kernelBin),
    (label: 'jit-snapshot launcher', path: jitBin),
  ]) {
    test('$label executes quiet dartvm and forwards CLI args', () {
      final ProcessResult res = Process.runSync(
        path,
        const ['--enable-vm-service', 'alpha'],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
      expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
      final payload =
          jsonDecode('${res.stdout}'.trim()) as Map<String, dynamic>;
      final exe = payload['exe'] as String;
      expect(p.basename(exe), anyOf('dartvm', 'dartvm.exe'));
      expect(payload['hasRuntimeServiceSnapshot'], isFalse);
      expect(payload['hasKernelServiceSnapshot'], isTrue);
      expect(payload['args'], ['--enable-vm-service', 'alpha']);
      expect(payload['version'], isNotEmpty);
    });
  }

  test('quiet dartvm starts legacy VM service with --disable-experimental-vm-service and rejects experimental VM service', () {
    final Directory tmp = Directory.systemTemp.createTempSync('quiet_vm_svc_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final script = File(p.join(tmp.path, 'svc.dart'))
      ..writeAsStringSync('void main() {}\n');
    final info = File(p.join(tmp.path, 'service.json'));

    final ProcessResult ok = Process.runSync(
      Platform.resolvedExecutable,
      [
        '--ignore-unrecognized-flags',
        '--disable-experimental-vm-service',
        '--enable-vm-service=0',
        '--no-dds',
        '--write-service-info=${info.path}',
        script.path,
      ],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    expect(ok.exitCode, 0, reason: '${ok.stdout}\n${ok.stderr}');
    expect(info.existsSync(), isTrue);

    final ProcessResult withoutDisable = Process.runSync(
      Platform.resolvedExecutable,
      ['--enable-vm-service=0', '--no-dds', script.path],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    expect(withoutDisable.exitCode, isNot(0));
    expect(
      '${withoutDisable.stdout}\n${withoutDisable.stderr}',
      contains('dart_runtime_service_vm.dart.snapshot'),
    );
  });
}
