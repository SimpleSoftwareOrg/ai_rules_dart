import 'dart:io';

import 'package:perf/src/host.dart';
import 'package:test/test.dart';

/// A process table with a Bazel server (10) with a worker (11) under a
/// sandbox (12), another server (20), and a shell (30).
Directory _proc() {
  final dir = Directory.systemTemp.createTempSync('proc');
  void proc(int pid, int ppid, List<String> argv, {int rssPages = 1}) {
    final d = Directory('${dir.path}/$pid')..createSync();
    File('${d.path}/cmdline').writeAsStringSync('${argv.join('\u0000')}\u0000');
    File('${d.path}/stat').writeAsStringSync('$pid (some name) S $ppid 1 1 0');
    File('${d.path}/statm').writeAsStringSync('100 $rssPages 0 0 0 0 0');
  }

  proc(10, 1, [
    'bazel(ws)',
    '-jar',
    '/ob/install/x/A-server.jar',
    '--output_base=/ob/a',
  ]);
  proc(12, 10, ['linux-sandbox'], rssPages: 2);
  proc(11, 12, ['java', 'Worker', '--persistent_worker'], rssPages: 3);
  proc(20, 1, [
    'bazel(ws2)',
    '-jar',
    '/ob/install/x/A-server.jar',
    '--output_base=/ob/b',
  ]);
  proc(30, 1, ['bash']);
  File('${dir.path}/loadavg').writeAsStringSync('7.25 6.00 5.00 2/300 1234\n');
  return dir;
}

void main() {
  late Directory dir;
  late Host host;
  setUp(() {
    dir = _proc();
    host = Host(procRoot: dir.path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('the load average', () => expect(host.load1(), 7.25));

  test('Bazel servers by output base, others than the measured one', () {
    expect(host.bazelServers(), {10: '/ob/a', 20: '/ob/b'});
    expect(host.otherBazelServers('/ob/a'), 1);
    expect(host.otherBazelServers(null), 2);
  });

  test('the persistent workers below a server', () {
    expect(host.tree(10), {10, 11, 12});
    expect(host.workers(10), {11});
    expect(host.workers(20), isEmpty);
  });

  test('the resident set of a tree, sampled', () async {
    final s = RssSampler(
      () => 10,
      host: host,
      every: const Duration(milliseconds: 5),
    )..start();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(s.stop(), (1 + 2 + 3) * 4096 / (1 << 20));
  });

  test('KILLED_UNKNOWN lines across the rotated server logs', () {
    final ob = Directory('${dir.path}/ob')..createSync();
    File('${ob.path}/java.log.host.user.log.java.1')
        .writeAsStringSync('a\nDestroying worker KILLED_UNKNOWN\n');
    File('${ob.path}/java.log.host.user.log.java.2')
        .writeAsStringSync('KILLED_UNKNOWN\nKILLED_UNKNOWN x\n');
    File('${ob.path}/other.log').writeAsStringSync('KILLED_UNKNOWN\n');
    expect(killedUnknown(ob.path), 3);
    expect(killedUnknown('${dir.path}/none'), 0);
  });

  test('parses /proc/<pid>/smaps_rollup and /proc/<pid>/status', () {
    const smaps = '''
58290ebfb000-7ffe86568000 ---p 00000000 00:00 0                          [rollup]
Rss:                7756 kB
Pss:                1800 kB
Pss_Dirty:          1380 kB
''';
    expect(parseSmapsRollup(smaps), (
      rssBytes: 7756 * 1024,
      pssBytes: 1800 * 1024,
    ));
    expect(parseSmapsRollup('Rss: 100 kB\n'), isNull);
    expect(parseSmapsRollup(''), isNull);

    const status = '''
Name:\tdartaotruntime
State:\tS (sleeping)
VmPeak:\t  204800 kB
VmSize:\t  204800 kB
VmHWM:\t   65536 kB
VmRSS:\t   40960 kB
''';
    expect(parseStatusVmHwm(status), 65536 * 1024);
    expect(parseStatusVmHwm('Name:\tfoo\n'), isNull);
  });

  test('classifies a worker by the mnemonic of its log', () {
    const kernel = [
      '/sdk/dartaotruntime',
      '/tools/module_compiler.aot',
      '--keep-module-min-sources=0',
      '--max-rss-mb=1536',
      '--persistent_worker',
    ];
    expect(classifyProcess(kernel), 'DartKernel');
    expect(
      classifyProcess(
        kernel,
        stderrPath: '/ob/bazel-workers/worker-12-DartKernelBig.log',
      ),
      'DartKernelBig',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/kernel_link.aot',
      ], stderrPath: '/ob/bazel-workers/multiplex-worker-3-DartKernelLink.log'),
      'DartKernelLink',
    );
    expect(classifyProcess(kernel, stderrPath: '/dev/pts/3'), 'DartKernel');
  });

  test('classifies process cmdlines by role/mnemonic', () {
    expect(
      classifyProcess([
        'bazel(ws)',
        '-jar',
        '/ob/install/A-server.jar',
        '--output_base=/ob/a',
      ]),
      'bazel_server',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/analyzer_summary.aot',
        '--analysis-cache-mb=3072',
        '--analysis-session-files=60000',
        '--experimental-analysis-fine-dependencies',
        '--analysis-cache-dir=rules_dart_analysis_cache',
        '--persistent_worker',
      ]),
      'DartAnalyzeBig',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/analyzer_summary.aot',
        '--analysis-cache-mb=3072',
        '--analysis-session-files=60000',
        '--experimental-analysis-fine-dependencies',
        '--persistent_worker',
      ]),
      'DartAnalyzerSummaryBig',
    );
    expect(
      classifyProcess(['/sdk/dart', '/tools/analyze_runner.dill']),
      'DartAnalyze',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/analyzer_summary.aot',
        '--persistent_worker',
      ]),
      'DartAnalyzerSummary',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/module_compiler.aot',
        '--evict-others-above-mb=768',
        '--keep-module-min-sources=256',
        '--persistent_worker',
      ]),
      'DartKernelBig',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/module_compiler.aot',
        '--evict-others-above-mb=768',
        '--persistent_worker',
      ]),
      'DartKernel',
    );
    expect(
      classifyProcess([
        '/sdk/dartaotruntime',
        '/tools/kernel_link.aot',
        '--persistent_worker',
      ]),
      'DartKernelLink',
    );
    expect(
      classifyProcess([
        '/sdk/dart',
        '/tools/format_runner.dill',
        '--persistent_worker',
      ]),
      'DartFormat',
    );
    expect(
      classifyProcess(['/ext/build_runner', '--persistent_worker']),
      'DartBuildRunner',
    );
    expect(
      classifyProcess([
        '/jdk/java',
        '-cp',
        'android_tool.jar',
        'rules_flutter.android.AndroidTool',
        '--persistent_worker',
      ]),
      'AndroidTool',
    );
    expect(classifyProcess(['/sdk/dart', 'test/my_test.dart']), 'dart_child');
    expect(classifyProcess(['linux-sandbox']), 'other');
    expect(classifyProcess(null), 'other');
  });

  test('aggregates per-process and per-role RSS/PSS/VmHWM and steady memory', () async {
    final proc = Directory.systemTemp.createTempSync('procmem');
    addTearDown(() => proc.deleteSync(recursive: true));
    void addProc(
      int pid,
      int ppid,
      List<String> argv, {
      required int rssKb,
      required int pssKb,
      required int hwmKb,
    }) {
      final d = Directory('${proc.path}/$pid')..createSync();
      File('${d.path}/cmdline')
          .writeAsStringSync('${argv.join('\u0000')}\u0000');
      File('${d.path}/stat').writeAsStringSync('$pid (p) S $ppid 1 1 0');
      File('${d.path}/statm').writeAsStringSync('100 ${rssKb ~/ 4} 0 0 0 0 0');
      File('${d.path}/smaps_rollup')
          .writeAsStringSync('Rss: $rssKb kB\nPss: $pssKb kB\n');
      File('${d.path}/status').writeAsStringSync('VmHWM: $hwmKb kB\n');
    }

    // Server (100 MB RSS / 90 MB PSS / 120 MB HWM) + DartKernelBig worker (500/480/600 MB).
    addProc(
      100,
      1,
      ['bazel(app)', '-jar', '/ob/A-server.jar', '--output_base=/ob'],
      rssKb: 100 * 1024,
      pssKb: 90 * 1024,
      hwmKb: 120 * 1024,
    );
    addProc(
      101,
      100,
      [
        '/sdk/dartaotruntime',
        '/t/module_compiler.aot',
        '--keep-module-min-sources=256',
        '--persistent_worker',
      ],
      rssKb: 500 * 1024,
      pssKb: 480 * 1024,
      hwmKb: 600 * 1024,
    );

    final testHost = Host(procRoot: proc.path);
    final sampler = RssSampler(
      () => 100,
      host: testHost,
      every: const Duration(milliseconds: 5),
    )..start();

    // Spawn a transient dart_child that spikes then exits before stopSummary().
    addProc(
      102,
      100,
      ['/sdk/dart', 'some_script.dart'],
      rssKb: 200 * 1024,
      pssKb: 180 * 1024,
      hwmKb: 250 * 1024,
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    // Worker shrinks to steady 300/280 MB; transient child exits.
    File('${proc.path}/101/smaps_rollup')
        .writeAsStringSync('Rss: ${300 * 1024} kB\nPss: ${280 * 1024} kB\n');
    Directory('${proc.path}/102').deleteSync(recursive: true);

    final summary = sampler.stopSummary();
    expect(summary.peakRssMb, closeTo(800.0, 0.1));
    expect(summary.peakPssMb, closeTo(750.0, 0.1));
    expect(summary.peakVmHwmMb, closeTo(970.0, 0.1));
    expect(summary.steadyRssMb, closeTo(400.0, 0.1));
    expect(summary.steadyPssMb, closeTo(370.0, 0.1));

    expect(summary.byRole.keys, [
      'DartKernelBig',
      'dart_child',
      'bazel_server',
    ]);
    expect(summary.byRole['DartKernelBig']!.peakRssBytes, 500 * 1024 * 1024);
    expect(summary.byRole['DartKernelBig']!.steadyRssBytes, 300 * 1024 * 1024);
    expect(summary.byRole['dart_child']!.peakRssBytes, 200 * 1024 * 1024);
    expect(summary.byRole['dart_child']!.steadyRssBytes, 0);

    expect(summary.processes.map((p) => p.pid), [101, 102, 100]);
    final extra = summary.toExtra();
    expect(extra['peak_rss_mb'], 800.0);
    expect(extra['peak_pss_mb'], 750.0);
    expect(extra['peak_vm_hwm_mb'], 970.0);
    expect(extra['steady_rss_mb'], 400.0);
    expect(extra['steady_pss_mb'], 370.0);
    expect((extra['memory_by_role'] as Map).keys, [
      'DartKernelBig',
      'dart_child',
      'bazel_server',
    ]);
    expect((extra['memory_top_pids'] as List).length, 3);
  });
}
