import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/agent_e2e.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void _write(String path, String content, {bool executable = false}) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
  if (executable) Process.runSync('chmod', <String>['+x', path]);
}

void _populateStockFixture(String wsRoot) {
  _write('$wsRoot/MODULE.bazel', '''
module(name = "stock_fixture")
local_path_override(
    module_name = "ai_rules_flutter",
    path = "../..",
)
local_path_override(
    module_name = "ai_rules_dart",
    path = "../../../rules_dart",
)
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
''');
  _write('$wsRoot/.bazelrc.user', 'build --repo_env=ANDROID_HOME=/sdk\n');
  _write('$wsRoot/pubspec.yaml', 'name: counter\n');
  _write('$wsRoot/lib/marks.dart', "String appMark() => 'app0';\n");
  _write(
    '$wsRoot/packages/counter_lib/lib/counter_lib.dart',
    "String libMark() => 'lib0';\n",
  );
  _write(
    '$wsRoot/lib/l10n/app_en.arb',
    '{\n  "appTitle": "Counter",\n  "genMark": "gen0"\n}\n',
  );
  _write('$wsRoot/flutter/framework.dart', 'abstract class Widget {}\n');
  _write('$wsRoot/lib/main.dart', '''
class MyHomePage {
  int _counter = 0;
  void _incrementCounter() {
    _counter++;
  }
}
''');
}

final class _DefaultOverrides extends IOOverrides;

/// `/proc` with [entries], whose first [failures] listings throw, as when a process ends meanwhile.
class _Proc implements Directory {
  _Proc(this.entries, {required this.failures});

  final List<FileSystemEntity> entries;
  final int failures;
  int listings = 0;

  @override
  bool existsSync() => true;

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) {
    if (++listings > failures) return entries;
    throw const PathNotFoundException(
      '/proc/999999999',
      OSError('No such file or directory', 2),
      'Directory listing failed',
    );
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Where the stock fixture's `lib/main.dart` increments its counter.
const _incrementLine = 4;

/// The start of the fake tool; a hosted machine under load has taken over ten seconds for it.
const _startTimeout = '--start-timeout=60';

const _mainScript = 'package:counter/main.dart';

/// The files of the fake program, by script URI, below the stock fixture.
const _files = <String, String>{
  _mainScript: 'lib/main.dart',
  'package:counter_lib/counter_lib.dart':
      'packages/counter_lib/lib/counter_lib.dart',
  'package:flutter/src/widgets/framework.dart': 'flutter/framework.dart',
};

/// What the fake service does wrong.
enum _Broken {
  noFile,
  noText,
  shifted,
  swapped,
  pause,
  stack,
  evaluate,
  step,
  coverage,
}

Future<({HttpServer server, String wsUri})> _startFakeVmService({
  required String workspace,
  String scriptUri = _mainScript,
  String? mainFile,
  bool resolved = true,
  Set<_Broken> broken = const <_Broken>{},
}) async {
  final files = <String, String>{
    for (final MapEntry<String, String>(:String key, :String value)
        in _files.entries)
      (key == _mainScript ? scriptUri : key): '$workspace/$value',
  };
  String? sourceOf(Object? id) {
    final List<String> ids = files.keys.toList();
    int at = ids.indexOf('$id');
    if (at < 0) return null;
    if (broken.contains(_Broken.swapped) && at < 2) at = 1 - at;
    if (broken.contains(_Broken.noText) && at == 2) return '';
    final String text = File(files[ids[at]]!).readAsStringSync();
    return broken.contains(_Broken.shifted) ? '\n$text' : text;
  }

  String? resolve(String uri) {
    if (uri == scriptUri && mainFile != null) return mainFile;
    if (uri == scriptUri && broken.contains(_Broken.noFile)) {
      return 'file:///gone/main.dart';
    }
    if (!uri.startsWith('package:')) return null;
    final String? path = files[uri];
    return path == null ? null : '${Uri.file(path)}';
  }

  // The launch round leaves the counter at 3, and each stop adds one.
  var count = 3;
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  unawaited(() async {
    await for (final HttpRequest req in server) {
      if (!WebSocketTransformer.isUpgradeRequest(req)) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        continue;
      }
      final WebSocket ws = await WebSocketTransformer.upgrade(req);
      var paused = 'Resume';
      Map<String, Object?> frame(String uri, int line) => <String, Object?>{
        'location': <String, Object?>{
          'line': line,
          'script': <String, Object?>{'uri': uri},
        },
      };
      void pause(String kind, int line) {
        paused = kind;
        ws.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'method': 'streamNotify',
            'params': <String, Object?>{
              'streamId': 'Debug',
              'event': <String, Object?>{
                'kind': kind,
                'isolate': <String, Object?>{'id': 'isolates/1'},
                'topFrame': frame(scriptUri, line),
              },
            },
          }),
        );
      }

      try {
        await for (final Object? raw in ws) {
          if (raw is! String) continue;
          final Map<String, Object?> msg = (jsonDecode(
            raw,
          ) as Map<Object?, Object?>).cast<String, Object?>();
          final Object? id = msg['id'];
          final method = msg['method'] as String?;
          final Map<Object?, Object?> params =
              msg['params'] as Map<Object?, Object?>? ??
              const <Object?, Object?>{};
          final int line = params['line'] as int? ?? _incrementLine;
          final Map<String, Object?> result = switch (method) {
            'getVM' => <String, Object?>{
              'type': 'VM',
              'isolates': <Object?>[
                <String, Object?>{'type': '@Isolate', 'id': 'isolates/1'},
              ],
            },
            'getScripts' => <String, Object?>{
              'type': 'ScriptList',
              'scripts': <Object?>[
                for (final String uri in files.keys)
                  <String, Object?>{'type': '@Script', 'id': uri, 'uri': uri},
              ],
            },
            'getObject' => <String, Object?>{
              'type': 'Script',
              'source': sourceOf(params['objectId']),
            },
            'getStack' => <String, Object?>{
              'frames': <Object?>[
                frame(scriptUri, _incrementLine),
                <String, Object?>{'kind': 'AsyncSuspensionMarker'},
                if (!broken.contains(_Broken.stack))
                  frame('package:flutter/src/widgets/framework.dart', 12),
              ],
            },
            'evaluateInFrame' =>
              broken.contains(_Broken.evaluate)
                  ? <String, Object?>{
                      'type': '@Error',
                      'message': 'no compiler',
                    }
                  : <String, Object?>{'valueAsString': '${1000 + count++}'},
            'getSourceReport' => <String, Object?>{
              'ranges': <Object?>[
                <String, Object?>{
                  'coverage': <String, Object?>{
                    'hits': <int>[
                      if (!broken.contains(_Broken.coverage)) _incrementLine,
                    ],
                  },
                },
              ],
            },
            'getIsolate' => <String, Object?>{
              'pauseEvent': <String, Object?>{'kind': paused},
            },
            'lookupResolvedPackageUris' => <String, Object?>{
              'type': 'UriList',
              'uris': <Object?>[
                for (final Object? u
                    in ((msg['params'] as Map<Object?, Object?>?)?['uris']
                            as List<Object?>? ??
                        const <Object?>[]))
                  resolve('$u'),
              ],
            },
            'streamListen' => <String, Object?>{'type': 'Success'},
            'addBreakpoint' => <String, Object?>{
              'type': 'Breakpoint',
              'id': 'breakpoints/1',
              'resolved': resolved,
            },
            'removeBreakpoint' => <String, Object?>{'type': 'Success'},
            _ => <String, Object?>{},
          };
          ws.add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'result': result,
            }),
          );
          // The fake tool taps by itself, so the breakpoint is hit at once.
          if (method == 'addBreakpoint' &&
              resolved &&
              !broken.contains(_Broken.pause)) {
            pause('PauseBreakpoint', line);
          } else if (method == 'resume' && params['step'] == 'Over') {
            pause(
              'PauseInterrupted',
              broken.contains(_Broken.step) ? line : line + 1,
            );
          } else if (method == 'resume') {
            paused = 'Resume';
          }
        }
      } finally {
        await ws.close();
      }
    }
  }());
  return (server: server, wsUri: 'ws://127.0.0.1:${server.port}/ws');
}

String _writeFakeFlutterDev(String path) {
  const script = r'''
#!/usr/bin/env python3
import json
import os
import re
import signal
import subprocess
import sys

ws_uri = os.environ["FAKE_VM_WS_URI"]
mode = os.environ.get("FAKE_MODE", "pass")
args_out = os.environ.get("FAKE_ARGS_OUT")
if args_out:
    with open(args_out, "w", encoding="utf-8") as fh:
        fh.write("\n".join(sys.argv[1:]))
state_dir = os.getcwd()

device_id = "linux"
for i, a in enumerate(sys.argv[1:]):
    if a == "-d" and i + 2 < len(sys.argv):
        device_id = sys.argv[i + 2]
        break
    if a.startswith("--device="):
        device_id = a.split("=", 1)[1]
        break

child = subprocess.Popen(["sleep", "30"])
child_killed = False

def read_marks():
    lib_txt = open(os.path.join(state_dir, "packages/counter_lib/lib/counter_lib.dart")).read()
    m_lib = re.search(r"'(lib\d+)'", lib_txt)
    lib_mark = m_lib.group(1) if m_lib else "lib0"

    marks_txt = open(os.path.join(state_dir, "lib/marks.dart")).read()
    m_app = re.search(r"'(app\d+)'", marks_txt)
    app_mark = m_app.group(1) if m_app else "app0"

    arb = json.loads(open(os.path.join(state_dir, "lib/l10n/app_en.arb")).read())
    title = arb.get("appTitle", "Counter")
    gen = arb.get("genMark", "gen0")
    return lib_mark, app_mark, title, gen

def emit(obj):
    sys.stdout.write(json.dumps([obj]) + "\n")
    sys.stdout.flush()

def emit_log(line):
    if mode == "stdout_logs":
        sys.stdout.write(line + "\n")
        sys.stdout.flush()
    else:
        emit({"event": "app.log", "params": {"appId": "a1", "log": line}})

sys.stdout.write(f"Launching stock fixture on {device_id}...\n")
sys.stdout.flush()
emit({"event": "app.start", "params": {"appId": "a1", "deviceId": device_id}})
emit({"event": "app.debugPort", "params": {"appId": "a1", "wsUri": ws_uri}})
emit({"event": "app.started", "params": {"appId": "a1"}})

asked = 0
count = 0
greeting = ""
active_lib = "lib0"
active_app = "app0"
active_title = "Counter"
active_gen = "gen0"
emit_log(f"rdf-mark app={active_app} lib={active_lib} gen={active_gen}")
if mode == "stdout_logs":
    emit({"event": "app.log", "params": {"appId": "a1", "log": "rdf-json-event"}})

for raw in sys.stdin:
    raw = raw.strip()
    if not raw:
        continue
    msgs = json.loads(raw)
    for req in msgs:
        rid = req["id"]
        method = req["method"]
        params = req.get("params", {})
        if method == "app.restart":
            full = bool(params.get("fullRestart", False))
            if full:
                if mode != "restart_keeps_state":
                    count = 0
                    greeting = ""
                lib_m, app_m, title, gen = read_marks()
                active_lib, active_app, active_title, active_gen = lib_m, app_m, title, gen
            else:
                lib_path = os.path.join(state_dir, "packages/counter_lib/lib/counter_lib.dart")
                raw_lib = open(lib_path, encoding="utf-8").read()
                if "_agentE2eBrokenSyntax" in raw_lib and mode != "syntax_error_passes":
                    sys.stderr.write("packages/counter_lib/lib/counter_lib.dart:13:34: Error: Expected an identifier, but got ';'.\n")
                    sys.stderr.flush()
                    if mode == "syntax_error_kills_session":
                        if not child_killed:
                            child.terminate()
                            child.wait(timeout=5)
                            child_killed = True
                        sys.exit(1)
                    emit({"id": rid, "result": {"code": 1, "message": "Reload rejected: syntax error in counter_lib.dart"}})
                    continue
                if mode == "reload_rpc_fail":
                    emit({"id": rid, "result": {"code": 1, "message": "reload blocked on purpose"}})
                    continue
                if mode != "broken_reload_ui":
                    lib_m, app_m, title, gen = read_marks()
                    active_lib, active_app, active_title, active_gen = lib_m, app_m, title, gen
            emit_log(f"rdf-mark app={active_app} lib={active_lib} gen={active_gen}")
            emit({"id": rid, "result": {"code": 0, "message": "ok"}})
        elif method == "app.callServiceExtension":
            ext = params.get("methodName", "")
            ep = params.get("params", {})
            if ext == "ext.rules_flutter.renderState":
                asked += 1
                if mode == "never_starts" or (mode == "starts_late" and asked <= 2):
                    emit({"id": rid, "result": {"started": False}})
                else:
                    emit({"id": rid, "result": {"firstFrameBuilt": True, "rendering": True, "lifecycleState": "resumed"}})
            elif ext == "ext.rules_flutter.waitFor":
                want_text = ep.get("text")
                if want_text is not None and want_text != active_title:
                    emit({"id": rid, "error": f"text '{want_text}' not found (have '{active_title}')"})
                else:
                    emit({"id": rid, "result": {}})
            elif ext == "ext.rules_flutter.waitForAbsent":
                emit({"id": rid, "result": {}})
            elif ext == "ext.rules_flutter.getText":
                key = ep.get("key")
                if key == "count":
                    emit({"id": rid, "result": {"text": f"count {count} ({active_lib})"}})
                elif key == "env":
                    lib_env = "dev/1.0.0/1" if mode == "version_lost" and active_lib == "lib1" else "dev/7.8.9/42"
                    emit({"id": rid, "result": {"text": f"main=dev/7.8.9/42 app=dev/7.8.9/42 lib={lib_env}"}})
                elif key == "greeting":
                    emit({"id": rid, "result": {"text": f"hello {greeting}"}})
                else:
                    emit({"id": rid, "result": {"text": ""}})
            elif ext == "ext.rules_flutter.tap":
                if ep.get("tooltip") == "Increment":
                    count += 1
                emit({"id": rid, "result": {"settled": "yes"}})
            elif ext == "ext.rules_flutter.doubleTap":
                count += 2
                emit({"id": rid, "result": {"settled": "yes"}})
            elif ext == "ext.rules_flutter.longPress":
                emit({"id": rid, "result": {"settled": "yes"}})
            elif ext == "ext.rules_flutter.getRect":
                emit({"id": rid, "result": {"left": 0, "top": 0, "width": 100, "height": 40}})
            elif ext == "ext.rules_flutter.enterText":
                greeting = ep.get("text", "")
                emit({"id": rid, "result": {"enteredText": greeting}})
            elif ext == "ext.rules_flutter.pressKey":
                greeting += ep.get("text", "")
                emit({"id": rid, "result": {"handled": True}})
            elif ext == "ext.rules_flutter.setWindowActive":
                st = "resumed" if ep.get("active") == "true" else "inactive"
                emit({"id": rid, "result": {"lifecycleState": st}})
            elif ext == "ext.rules_flutter.settle":
                emit({"id": rid, "result": {"settled": "yes"}})
            elif ext == "ext.rules_flutter.pageBack":
                emit({"id": rid, "result": {"popped": True}})
            elif ext == "ext.flutter.inspector.getRootWidgetTree":
                emit({"id": rid, "result": {"widget": "MyHomePage"}})
            elif ext == "ext.counter_plugin.mark":
                emit({"id": rid, "result": {"mark": "plugin0"}})
            else:
                emit({"id": rid, "result": {}})
        elif method == "device.takeScreenshot":
            emit({"id": rid, "error": "unsupported"})
        elif method == "app.stop":
            if mode != "leave_orphan" and not child_killed:
                child.terminate()
                child.wait(timeout=5)
                child_killed = True
            emit({"id": rid, "result": True})
            sys.exit(0)
        elif method == "daemon.shutdown":
            emit({"id": rid, "result": True})
            sys.exit(0)
''';
  _write(path, script.trimLeft(), executable: true);
  return path;
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('agent_e2e_test_')
          .resolveSymbolicLinksSync(),
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('AgentE2eOptions.parse supports parameterized and -- command forms', () {
    final param = AgentE2eOptions.parse(
      <String>[
        '--cwd=e2e/stock_dev_loop',
        '-d',
        'emulator-5554',
        '--target=//:app_x64',
        '--flutter-dev=tools/fd',
        '--flutter=sdk/bin/flutter',
        '--bazel=bin/bazel',
        '--flutter-version=3.50.3',
        '--start-timeout=900',
        '--screenshot=shot.png',
      ],
      environment: const <String, String>{},
      currentDirectory: '/repo/rf',
    );
    expect(param.cwd, '/repo/rf/e2e/stock_dev_loop');
    expect(param.copyWorkspace, isTrue);
    expect(param.flutterVersion, '3.50.3');
    expect(param.startTimeout, const Duration(seconds: 900));
    expect(param.screenshot, '/repo/rf/shot.png');
    expect(param.command, <String>[
      '/repo/rf/tools/fd',
      'run',
      '--machine',
      '--bazel-target=//:app_x64',
      '--bazel-flutter=/repo/rf/sdk/bin/flutter',
      '--bazel=/repo/rf/bin/bazel',
      '-d',
      'emulator-5554',
    ]);

    final legacy = AgentE2eOptions.parse(
      <String>[
        '--in-place',
        '--cwd=/repo/rf/e2e/stock_dev_loop',
        '--',
        'flutter_dev',
        'run',
        '--machine',
        '-d',
        'linux',
      ],
      environment: const <String, String>{},
      currentDirectory: '/repo/rf',
    );
    expect(legacy.copyWorkspace, isFalse);
    expect(legacy.command, <String>[
      'flutter_dev',
      'run',
      '--machine',
      '-d',
      'linux',
    ]);

    expect(
      () => AgentE2eOptions.parse(
        <String>['--device=linux'],
        environment: const <String, String>{},
        currentDirectory: '/repo',
      ),
      throwsFormatException,
    );
  });

  test('prepareTempWorkspace copies project, rewrites MODULE.bazel paths, skips bazel-*', () async {
    final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
    _populateStockFixture(ws);
    _write('$ws/bazel-bin/stale', 'ignored');
    _write('$ws/.dart_tool/stale', 'ignored');
    _write('$ws/tool.sh', '#!/bin/sh\n', executable: true);

    final Directory copied = prepareTempWorkspace(
      ws,
      flutterVersion: '3.50.3',
      tempParent: tmp.path,
    );
    expect(File('${copied.path}/lib/marks.dart').existsSync(), isTrue);
    expect(File('${copied.path}/.bazelrc.user').existsSync(), isTrue);
    expect(Directory('${copied.path}/bazel-bin').existsSync(), isFalse);
    expect(Directory('${copied.path}/.dart_tool').existsSync(), isFalse);

    final String mod = File('${copied.path}/MODULE.bazel').readAsStringSync();
    expect(mod, contains('path = "${tmp.path}/repo/rules_flutter"'));
    expect(mod, contains('path = "${tmp.path}/repo/rules_dart"'));
    expect(mod, contains('flutter.toolchain(flutter_version = "3.50.3")'));

    expect(
      setModuleFlutterVersion(
        'flutter.toolchain(flutter_version = "3.47.9")\n',
        '3.50.3',
      ),
      'flutter.toolchain(flutter_version = "3.50.3")\n',
    );

    await cleanupTempWorkspace(copied, bazelExecutable: 'true');
    expect(copied.parent.existsSync(), isFalse);
    // Original source stays untouched.
    expect(
      File('$ws/lib/marks.dart').readAsStringSync(),
      contains("'app0'"),
    );
  });

  test(
    'prepareTempWorkspace copies the pub lock of the Flutter line',
    () async {
      final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
      _populateStockFixture(ws);
      const lockA = 'packages:\n  # line 3.47\n';
      const lockB = 'packages:\n  # line 3.50\n';
      _write('$ws/pubspec.lock', lockA);
      _write('$ws/line_3_50/pubspec.lock', lockB);

      final Directory copied350 = prepareTempWorkspace(
        ws,
        flutterVersion: '3.50.3',
        tempParent: tmp.path,
      );
      expect(File('${copied350.path}/pubspec.lock').readAsStringSync(), lockB);
      final String mod350 = File(
        '${copied350.path}/MODULE.bazel',
      ).readAsStringSync();
      expect(mod350, contains('flutter.toolchain(flutter_version = "3.50.3")'));
      expect(mod350, contains('lock = "//:pubspec.lock"'));
      expect(File('$ws/pubspec.lock').readAsStringSync(), lockA);
      await cleanupTempWorkspace(copied350, bazelExecutable: 'true');

      final Directory copied347 = prepareTempWorkspace(
        ws,
        flutterVersion: '3.47.9',
        tempParent: tmp.path,
      );
      expect(File('${copied347.path}/pubspec.lock').readAsStringSync(), lockA);
      await cleanupTempWorkspace(copied347, bazelExecutable: 'true');

      final Directory copiedNoVersion = prepareTempWorkspace(
        ws,
        tempParent: tmp.path,
      );
      expect(
        File('${copiedNoVersion.path}/pubspec.lock').readAsStringSync(),
        lockA,
      );
      await cleanupTempWorkspace(copiedNoVersion, bazelExecutable: 'true');
    },
  );

  test('normalizeVmServiceWsUri and AppLogTail behave cleanly', () {
    expect(
      normalizeVmServiceWsUri(<String, Object?>{
        'wsUri': 'ws://127.0.0.1:1234/abc=/ws',
      }),
      'ws://127.0.0.1:1234/abc=/ws',
    );
    expect(
      normalizeVmServiceWsUri(<String, Object?>{
        'httpUri': 'http://127.0.0.1:1234/abc=/',
      }),
      'ws://127.0.0.1:1234/abc=/ws',
    );

    final tail = AppLogTail(capacity: 3);
    tail.add('a');
    tail.add('b');
    tail.add('c');
    tail.add('d');
    expect(tail.lines, <String>['b', 'c', 'd']);
    expect(tail.formatTail(maxLines: 2), 'c\nd');
  });

  test('runAgentE2e passes full flow, leaves source clean, and checks all invariants', () async {
    final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
    _populateStockFixture(ws);
    final String fakeTool = _writeFakeFlutterDev(
      '${tmp.path}/fake_flutter_dev.py',
    );
    final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
      workspace: ws,
    );
    addTearDown(() => vm.server.close(force: true));

    final out = StringBuffer();
    final err = StringBuffer();
    final AgentE2eReport report = await runAgentE2e(
      AgentE2eOptions.parse(
        <String>[
          '--cwd=$ws',
          '--device=linux',
          '--target=//:app_linux',
          '--flutter-dev=$fakeTool',
          '--bazel=true',
          '--poll-timeout=5',
          '--rpc-timeout=5',
          _startTimeout,
        ],
        environment: const <String, String>{},
        currentDirectory: tmp.path,
      ),
      environment: <String, String>{
        ...Platform.environment,
        'FAKE_VM_WS_URI': vm.wsUri,
        'FAKE_MODE': 'pass',
      },
      out: out,
      err: err,
    );

    expect(report.failed, isFalse, reason: err.toString());
    expect(
      report.checks.map(
        (Map<String, Object?> c) => '${c['phase']}: ${c['command']}',
      ),
      containsAll(<String>[
        'dart reload: edit visible and state preserved',
        'dart reload: text field state preserved',
        'arb reload: l10n edit visible',
        'debugger, as built: every script has the text of its file',
        for (final phase in const ['debugger, as built', 'debugger']) ...[
          '$phase: breakpoint bound to line',
          '$phase: paused at the breakpoint',
          '$phase: the line shown is the one that runs',
          '$phase: stack names files and lines',
          '$phase: expression evaluated in the frame',
          '$phase: stepped over the line',
          '$phase: coverage has the line',
          '$phase: program goes on',
        ],
        'hot restart: state reset',
        'syntax error: reload fails with build error',
        'syntax error: session stays alive',
        'syntax error: recovery reload rpc',
        'syntax error: recovery ui responsive',
        'shutdown: clean exit',
        'shutdown: no orphan child processes',
      ]),
    );
    // Original source files were NOT mutated because workspace was copied.
    expect(
      File('$ws/packages/counter_lib/lib/counter_lib.dart').readAsStringSync(),
      contains("'lib0'"),
    );
    expect(
      File('$ws/lib/l10n/app_en.arb').readAsStringSync(),
      contains('"Counter"'),
    );
  });

  test(
    'verifyBreakpointBinding resolves package: importUri to file: URI',
    () async {
      final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
        workspace: '/workspace',
      );
      addTearDown(() => vm.server.close(force: true));

      final Map<String, Object?> ok = await verifyBreakpointBinding(
        vm.wsUri,
        scriptSuffix: '/lib/main.dart',
        line: 5,
      );
      expect(ok['ok'], isTrue);
      expect(ok['scriptUri'], 'file:///workspace/lib/main.dart');

      final ({HttpServer server, String wsUri}) nonFile =
          await _startFakeVmService(
            workspace: '/workspace',
            mainFile: 'org-dartlang-app:///lib/main.dart',
          );
      addTearDown(() => nonFile.server.close(force: true));

      final Map<String, Object?> bad = await verifyBreakpointBinding(
        nonFile.wsUri,
        scriptSuffix: '/lib/main.dart',
        line: 5,
      );
      expect(bad['ok'], isFalse);
      expect(bad['reason'], contains('expected file: URI'));
    },
  );

  for (final (_Broken broken, Map<String, String> wrong) in const [
    (_Broken.noFile, {_mainScript: 'no file /gone/main.dart'}),
    (
      _Broken.noText,
      {'package:flutter/src/widgets/framework.dart': 'no text'},
    ),
    (
      _Broken.shifted,
      {
        _mainScript: 'another text',
        'package:counter_lib/counter_lib.dart': 'another text',
        'package:flutter/src/widgets/framework.dart': 'another text',
      },
    ),
    (
      _Broken.swapped,
      {
        _mainScript: 'another text',
        'package:counter_lib/counter_lib.dart': 'another text',
      },
    ),
  ]) {
    test(
      'compareSources names the scripts with a wrong text (${broken.name})',
      () async {
        final ws = '${tmp.path}/ws';
        _populateStockFixture(ws);
        final ({HttpServer server, String wsUri}) good =
            await _startFakeVmService(workspace: ws);
        addTearDown(() => good.server.close(force: true));
        final ({HttpServer server, String wsUri}) bad =
            await _startFakeVmService(
              workspace: ws,
              broken: <_Broken>{broken},
            );
        addTearDown(() => bad.server.close(force: true));

        final (:Map<String, int> compared, wrong: List<String> none) =
            await compareSources(good.wsUri);
        expect(compared, <String, int>{
          'counter': 1,
          'counter_lib': 1,
          'flutter': 1,
        });
        expect(none, isEmpty);
        expect((await compareSources(bad.wsUri)).wrong, <String>[
          for (final MapEntry<String, String>(:String key, :String value)
              in wrong.entries)
            '$key: $value',
        ]);
      },
    );
  }

  // One session for all that can go wrong at a stop, one for a stop that never comes: each starts
  // a whole fake session.
  for (final (Set<_Broken> broken, Set<String> expected) in const [
    (
      {
        _Broken.shifted,
        _Broken.stack,
        _Broken.evaluate,
        _Broken.step,
        _Broken.coverage,
      },
      {
        'the line shown is the one that runs',
        'stack names files and lines',
        'expression evaluated in the frame',
        'stepped over the line',
        'coverage has the line',
      },
    ),
    (
      {_Broken.pause},
      {
        'paused at the breakpoint',
        'the line shown is the one that runs',
        'stack names files and lines',
        'expression evaluated in the frame',
        'stepped over the line',
        'coverage has the line',
        'program goes on',
      },
    ),
  ]) {
    test(
      'a broken debugger fails its own checks (${broken.map((b) => b.name).join(', ')})',
      () async {
        final ws = '${tmp.path}/ws';
        _populateStockFixture(ws);
        final ({HttpServer server, String wsUri}) vm =
            await _startFakeVmService(
              workspace: ws,
              broken: broken,
            );
        addTearDown(() => vm.server.close(force: true));
        final AgentE2eReport report = await runAgentE2e(
          AgentE2eOptions.parse(
            <String>[
              '--cwd=$ws',
              '--device=linux',
              '--target=//:app_linux',
              '--flutter-dev=${_writeFakeFlutterDev('${tmp.path}/fake.py')}',
              '--bazel=true',
              '--poll-timeout=5',
              '--rpc-timeout=5',
              _startTimeout,
            ],
            environment: const <String, String>{},
            currentDirectory: tmp.path,
          ),
          environment: <String, String>{
            ...Platform.environment,
            'FAKE_VM_WS_URI': vm.wsUri,
          },
          out: StringBuffer(),
          err: StringBuffer(),
        );
        expect(
          <String>{
            for (final Map<String, Object?> c in report.checks)
              if (c['ok'] != true) '${c['phase']}: ${c['command']}',
          },
          <String>{
            if (broken.contains(_Broken.shifted))
              'debugger, as built: every script has the text of its file',
            for (final phase in const ['debugger, as built', 'debugger'])
              for (final String name in expected) '$phase: $name',
          },
        );
      },
    );
  }

  for (final caseSpec
      in <
        ({
          String mode,
          String scriptUri,
          bool bpResolved,
          String expectedFail,
        })
      >[
        (
          mode: 'broken_reload_ui',
          scriptUri: _mainScript,
          bpResolved: true,
          expectedFail: 'edit visible and state preserved',
        ),
        (
          mode: 'reload_rpc_fail',
          scriptUri: _mainScript,
          bpResolved: true,
          expectedFail: 'hot reload rpc',
        ),
        (
          mode: 'restart_keeps_state',
          scriptUri: _mainScript,
          bpResolved: true,
          expectedFail: 'state reset',
        ),
        (
          mode: 'pass',
          scriptUri: 'org-dartlang-app:///main.dart',
          bpResolved: true,
          expectedFail: 'breakpoint bound to line',
        ),
        (
          mode: 'pass',
          scriptUri: _mainScript,
          bpResolved: false,
          expectedFail: 'breakpoint bound to line',
        ),
        (
          mode: 'leave_orphan',
          scriptUri: _mainScript,
          bpResolved: true,
          expectedFail: 'no orphan child processes',
        ),
        (
          mode: 'never_starts',
          scriptUri: 'file:///workspace/lib/main.dart',
          bpResolved: true,
          expectedFail: 'renderState',
        ),
        (
          mode: 'version_lost',
          scriptUri: 'file:///workspace/lib/main.dart',
          bpResolved: true,
          expectedFail: 'flavor and version',
        ),
        (
          mode: 'syntax_error_passes',
          scriptUri: _mainScript,
          bpResolved: true,
          expectedFail: 'reload fails with build error',
        ),
        (
          mode: 'syntax_error_kills_session',
          scriptUri: _mainScript,
          bpResolved: true,
          expectedFail: 'session stays alive',
        ),
      ]) {
    test(
      'red case (${caseSpec.mode}, bpResolved=${caseSpec.bpResolved}, uri=${caseSpec.scriptUri}) fails and tails log',
      () async {
        final String ws = p.join(
          tmp.path,
          'ws_${caseSpec.mode}_${caseSpec.bpResolved}',
        );
        _populateStockFixture(ws);
        final String fakeTool = _writeFakeFlutterDev(
          '${tmp.path}/fake_flutter_dev.py',
        );
        final ({HttpServer server, String wsUri}) vm =
            await _startFakeVmService(
              workspace: ws,
              scriptUri: caseSpec.scriptUri,
              resolved: caseSpec.bpResolved,
            );
        addTearDown(() => vm.server.close(force: true));

        final err = StringBuffer();
        final AgentE2eReport report = await runAgentE2e(
          AgentE2eOptions.parse(
            <String>[
              '--cwd=$ws',
              '--device=linux',
              '--target=//:app_linux',
              '--flutter-dev=$fakeTool',
              '--bazel=true',
              '--poll-timeout=1',
              '--expect-env=dev/7.8.9/42',
              '--rpc-timeout=5',
              _startTimeout,
            ],
            environment: const <String, String>{},
            currentDirectory: tmp.path,
          ),
          environment: <String, String>{
            ...Platform.environment,
            'FAKE_VM_WS_URI': vm.wsUri,
            'FAKE_MODE': caseSpec.mode,
          },
          out: StringBuffer(),
          err: err,
        );

        expect(report.failed, isTrue);
        expect(
          report.checks
              .where((Map<String, Object?> c) => c['ok'] != true)
              .map((c) => c['command']),
          contains(caseSpec.expectedFail),
        );
        expect(err.toString(), contains('=== app log tail ==='));
        if (caseSpec.mode == 'never_starts') {
          expect(
            err.toString(),
            matches(
              RegExp(
                r'FAIL launch: renderState \{started: false, waited: [1-9]\d{3} ms\}',
              ),
            ),
          );
        }
      },
    );
  }

  test('runAgentE2e waits for an app that starts late, and checks its flavor and version', () async {
    final ws = '${tmp.path}/ws_late';
    _populateStockFixture(ws);
    final String fakeTool = _writeFakeFlutterDev(
      '${tmp.path}/fake_flutter_dev.py',
    );
    final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
      workspace: ws,
    );
    addTearDown(() => vm.server.close(force: true));

    final err = StringBuffer();
    final AgentE2eReport report = await runAgentE2e(
      AgentE2eOptions.parse(
        <String>[
          '--cwd=$ws',
          '--device=linux',
          '--target=//:app_linux',
          '--flutter-dev=$fakeTool',
          '--bazel=true',
          '--poll-timeout=5',
          '--rpc-timeout=5',
          '--start-timeout=10',
          '--expect-env=dev/7.8.9/42',
        ],
        environment: const <String, String>{},
        currentDirectory: tmp.path,
      ),
      environment: <String, String>{
        ...Platform.environment,
        'FAKE_VM_WS_URI': vm.wsUri,
        'FAKE_MODE': 'starts_late',
      },
      out: StringBuffer(),
      err: err,
    );

    expect(report.failed, isFalse, reason: err.toString());
    expect(
      report.checks
          .where(
            (Map<String, Object?> c) => c['command'] == 'flavor and version',
          )
          .map((Map<String, Object?> c) => c['phase']),
      <String>[
        'launch',
        'dart reload',
        'arb reload',
        'hot restart',
        'syntax error',
      ],
    );
  });

  test('AgentE2eOptions.parse adds sim_arm64 and boot flag for --device=ios-simulator', () {
    final iosOpts = AgentE2eOptions.parse(
      <String>[
        '--cwd=e2e/stock_dev_loop',
        '--device=ios-simulator',
        '--target=//:app_ios',
        '--flutter-dev=tools/fd',
        '--flutter=sdk/bin/flutter',
        '--ios-simulator-boot=tools/boot.sh',
      ],
      environment: const <String, String>{},
      currentDirectory: '/repo/rf',
    );
    expect(iosOpts.bootIosSimulator, isTrue);
    expect(iosOpts.iosSimulatorBoot, '/repo/rf/tools/boot.sh');
    expect(iosOpts.command, <String>[
      '/repo/rf/tools/fd',
      'run',
      '--machine',
      '--bazel-target=//:app_ios',
      '--bazel-flutter=/repo/rf/sdk/bin/flutter',
      '--bazel-arg=--ios_multi_cpus=sim_arm64',
      '-d',
      'ios-simulator',
    ]);

    final explicitCpu = AgentE2eOptions.parse(
      <String>[
        '--device=ios-simulator',
        '--target=//:app_ios',
        '--',
        '--bazel-arg=--ios_multi_cpus=x86_64',
      ],
      environment: const <String, String>{},
      currentDirectory: '/repo/rf',
    );
    expect(explicitCpu.bootIosSimulator, isTrue);
    expect(explicitCpu.command, <String>[
      'flutter_dev',
      'run',
      '--machine',
      '--bazel-target=//:app_ios',
      '-d',
      'ios-simulator',
      '--bazel-arg=--ios_multi_cpus=x86_64',
    ]);
  });

  test(
    'runAgentE2e boots iOS simulator via helper and rewrites device UDID',
    () async {
      final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
      _populateStockFixture(ws);
      final String fakeTool = _writeFakeFlutterDev(
        '${tmp.path}/fake_flutter_dev.py',
      );
      final bootScript = '${tmp.path}/fake_ios_boot.sh';
      _write(
        bootScript,
        '#!/bin/sh\necho "booting fake sim"\necho "booted SIM-UDID-42"\n',
        executable: true,
      );
      final argsOut = '${tmp.path}/recorded_args.txt';
      final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
        workspace: ws,
      );
      addTearDown(() => vm.server.close(force: true));

      final err = StringBuffer();
      final AgentE2eReport report = await runAgentE2e(
        AgentE2eOptions.parse(
          <String>[
            '--cwd=$ws',
            '--device=ios-simulator',
            '--target=//:app_ios',
            '--flutter-dev=$fakeTool',
            '--ios-simulator-boot=$bootScript',
            '--bazel=true',
            '--poll-timeout=5',
            '--rpc-timeout=5',
            _startTimeout,
          ],
          environment: const <String, String>{},
          currentDirectory: tmp.path,
        ),
        environment: <String, String>{
          ...Platform.environment,
          'FAKE_VM_WS_URI': vm.wsUri,
          'FAKE_ARGS_OUT': argsOut,
        },
        out: StringBuffer(),
        err: err,
      );

      expect(report.failed, isFalse, reason: err.toString());
      expect(
        report.checks.map(
          (Map<String, Object?> c) => '${c['phase']}: ${c['command']}',
        ),
        contains('launch: boot iOS simulator'),
      );
      final List<String> recorded = File(argsOut).readAsLinesSync();
      expect(recorded, contains('--bazel-arg=--ios_multi_cpus=sim_arm64'));
      expect(recorded, contains('SIM-UDID-42'));
      expect(recorded, isNot(contains('ios-simulator')));
    },
  );

  test(
    'runAgentE2e rewrites --device-id=ios-simulator in legacy -- mode',
    () async {
      final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
      _populateStockFixture(ws);
      final String fakeTool = _writeFakeFlutterDev(
        '${tmp.path}/fake_flutter_dev.py',
      );
      final bootScript = '${tmp.path}/fake_ios_boot.sh';
      _write(
        bootScript,
        '#!/bin/sh\necho "booted SIM-UDID-99"\n',
        executable: true,
      );
      final argsOut = '${tmp.path}/recorded_legacy_args.txt';
      final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
        workspace: ws,
      );
      addTearDown(() => vm.server.close(force: true));

      final err = StringBuffer();
      final AgentE2eReport report = await runAgentE2e(
        AgentE2eOptions.parse(
          <String>[
            '--cwd=$ws',
            '--boot-ios-simulator',
            '--ios-simulator-boot=$bootScript',
            '--bazel=true',
            '--poll-timeout=5',
            '--rpc-timeout=5',
            _startTimeout,
            '--',
            fakeTool,
            'run',
            '--machine',
            '--device-id=ios-simulator',
          ],
          environment: const <String, String>{},
          currentDirectory: tmp.path,
        ),
        environment: <String, String>{
          ...Platform.environment,
          'FAKE_VM_WS_URI': vm.wsUri,
          'FAKE_ARGS_OUT': argsOut,
        },
        out: StringBuffer(),
        err: err,
      );

      expect(report.failed, isFalse, reason: err.toString());
      final List<String> recorded = File(argsOut).readAsLinesSync();
      expect(recorded, contains('--device-id=SIM-UDID-99'));
      expect(recorded, isNot(contains('--device-id=ios-simulator')));
    },
  );

  test('runAgentE2e fails cleanly when iOS simulator boot fails', () async {
    final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
    _populateStockFixture(ws);
    final String fakeTool = _writeFakeFlutterDev(
      '${tmp.path}/fake_flutter_dev.py',
    );
    final bootScript = '${tmp.path}/fail_ios_boot.sh';
    _write(
      bootScript,
      '#!/bin/sh\necho "no available iOS runtime" >&2\nexit 1\n',
      executable: true,
    );

    final AgentE2eReport report = await runAgentE2e(
      AgentE2eOptions.parse(
        <String>[
          '--cwd=$ws',
          '--device=ios-simulator',
          '--target=//:app_ios',
          '--flutter-dev=$fakeTool',
          '--ios-simulator-boot=$bootScript',
          '--bazel=true',
          '--poll-timeout=2',
          '--rpc-timeout=2',
          '--start-timeout=5',
        ],
        environment: const <String, String>{},
        currentDirectory: tmp.path,
      ),
      environment: Platform.environment,
      out: StringBuffer(),
      err: StringBuffer(),
    );

    expect(report.failed, isTrue);
    expect(
      report.checks
          .where((Map<String, Object?> c) => c['ok'] != true)
          .map((c) => '${c['phase']}: ${c['command']}'),
      contains('launch: boot iOS simulator'),
    );
  });

  test('AgentE2eOptions.parse and macOS process detection handle -d macos and spaced app names', () {
    final macOpts = AgentE2eOptions.parse(
      <String>[
        '--cwd=e2e/stock_dev_loop',
        '--device=macos',
        '--target=//:app_macos',
        '--flutter-dev=tools/fd',
        '--flutter=sdk/bin/flutter',
      ],
      environment: const <String, String>{},
      currentDirectory: '/repo/rf',
    );
    expect(macOpts.bootIosSimulator, isFalse);
    expect(commandTargetsMacos(macOpts.command), isTrue);
    expect(
      commandTargetsMacos(<String>['flutter_dev', 'run', '--device-id=macos']),
      isTrue,
    );
    expect(
      commandTargetsMacos(<String>[
        'flutter_dev',
        'run',
        '--device-id',
        'macos',
      ]),
      isTrue,
    );
    expect(
      commandTargetsMacos(<String>['flutter_dev', 'run', '-dmacos']),
      isTrue,
    );
    expect(
      commandTargetsMacos(<String>['flutter_dev', 'run', '-d=macos']),
      isTrue,
    );
    expect(
      commandTargetsMacos(<String>['flutter_dev', 'run', '-d', 'linux']),
      isFalse,
    );
    expect(
      commandTargetsMacos(<String>['flutter_dev', 'run', '--device-id=linux']),
      isFalse,
    );
    expect(
      commandTargetsMacos(<String>['flutter_dev', 'run', '-dmacos-other']),
      isFalse,
    );
    expect(macOpts.command, <String>[
      '/repo/rf/tools/fd',
      'run',
      '--machine',
      '--bazel-target=//:app_macos',
      '--bazel-flutter=/repo/rf/sdk/bin/flutter',
      '-d',
      'macos',
    ]);

    const psSample = '''
  101 /System/Applications/TextEdit.app/Contents/MacOS/TextEdit
  202 /var/folders/xx/T/flutter_tools.ABC/My App.app/Contents/MacOS/My App
  303 /tmp/agent_e2e_123/stock_dev_loop/.dart_tool/flutter_dev/launch/99/My App.app/Contents/MacOS/My App
  404 /Applications/Xcode.app/Contents/MacOS/Xcode
  505 /Users/ci/Library/Caches/My App.app/Contents/MacOS/My App
  606 /tmp/agent_e2e_123/stock_dev_loop_other/Other.app/Contents/MacOS/Other
''';
    expect(
      parseMacosLaunchedAppPids(
        psSample,
        appName: 'My App',
        workspacePath: '/tmp/agent_e2e_123/stock_dev_loop',
      ),
      <int>{202, 303, 505},
    );
    expect(
      parseMacosLaunchedAppPids(psSample),
      <int>{202, 303},
    );
  });

  test('collectDescendantPids finds a child although other processes end meanwhile', () async {
    final Process parent = await Process.start('sh', <String>[
      '-c',
      r'sleep 30 & echo $!; wait',
    ]);
    addTearDown(() => parent.kill(ProcessSignal.sigkill));
    final int child = int.parse(
      await parent.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first,
    );
    addTearDown(() => Process.killPid(child, ProcessSignal.sigkill));
    // The first one ended after the listing, before its `stat` was read.
    final entries = <FileSystemEntity>[
      for (final pid in <int>[999999999, child, parent.pid])
        Directory('/proc/$pid'),
    ];
    Set<int> collect(_Proc proc) => IOOverrides.runZoned(
      () => collectDescendantPids(parent.pid),
      createDirectory: (_) => proc,
    );

    expect(collect(_Proc(entries, failures: 0)), <int>{child});
    final twice = _Proc(entries, failures: 2);
    expect(collect(twice), <int>{child});
    expect(twice.listings, 3);

    final always = _Proc(entries, failures: 1000);
    expect(() => collect(always), throwsA(isA<PathNotFoundException>()));
    expect(always.listings, 10);
  }, testOn: 'linux');

  test(
    'runAgentE2e writes report and fails orphan check when /proc fails',
    () async {
      final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
      _populateStockFixture(ws);
      final String fakeTool = _writeFakeFlutterDev(
        '${tmp.path}/fake_flutter_dev.py',
      );
      final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
        workspace: ws,
      );
      addTearDown(() => vm.server.close(force: true));
      final out = StringBuffer();
      final AgentE2eReport report = await IOOverrides.runZoned(
        () => runAgentE2e(
          AgentE2eOptions.parse(
            <String>[
              '--cwd=$ws',
              '--device=linux',
              '--target=//:app',
              '--flutter-dev=$fakeTool',
              '--bazel=true',
              '--poll-timeout=2',
              '--rpc-timeout=2',
              '--start-timeout=5',
            ],
            environment: const <String, String>{},
            currentDirectory: tmp.path,
          ),
          environment: <String, String>{
            ...Platform.environment,
            'FAKE_VM_WS_URI': vm.wsUri,
          },
          out: out,
          err: StringBuffer(),
        ),
        createDirectory: (String path) => path == '/proc'
            ? _Proc(const [], failures: 1000)
            : IOOverrides.runWithIOOverrides(
                () => Directory(path),
                _DefaultOverrides(),
              ),
      );
      expect(jsonDecode(out.toString()), isA<Map<String, Object?>>());
      final Map<String, Object?> orphanCheck = report.checks.singleWhere(
        (c) => c['command'] == 'no orphan child processes',
      );
      expect(orphanCheck['ok'], isFalse);
      expect('${orphanCheck['detail']}', contains('could not list /proc'));
    },
    testOn: 'linux',
  );

  test(
    'runAgentE2e reads plain stdout log lines without duplicating JSON protocol lines',
    () async {
      final ws = '${tmp.path}/repo/rules_flutter/e2e/stock_dev_loop';
      _populateStockFixture(ws);
      final String fakeTool = _writeFakeFlutterDev(
        '${tmp.path}/fake_flutter_dev.py',
      );
      final ({HttpServer server, String wsUri}) vm = await _startFakeVmService(
        workspace: ws,
      );
      addTearDown(() => vm.server.close(force: true));

      final err = StringBuffer();
      final AgentE2eReport report = await runAgentE2e(
        AgentE2eOptions.parse(
          <String>[
            '--cwd=$ws',
            '--device=linux',
            '--target=//:app_linux',
            '--flutter-dev=$fakeTool',
            '--bazel=true',
            '--poll-timeout=5',
            '--rpc-timeout=5',
            _startTimeout,
          ],
          environment: const <String, String>{},
          currentDirectory: tmp.path,
        ),
        environment: <String, String>{
          ...Platform.environment,
          'FAKE_VM_WS_URI': vm.wsUri,
          'FAKE_MODE': 'stdout_logs',
        },
        out: StringBuffer(),
        err: err,
      );

      expect(report.failed, isFalse, reason: err.toString());

      final Map<String, Object?> dartLogCheck = report.checks.singleWhere(
        (Map<String, Object?> c) =>
            c['phase'] == 'dart reload' && c['command'] == 'log reflects edit',
      );
      expect(dartLogCheck['ok'], isTrue);

      final Map<String, Object?> arbLogCheck = report.checks.singleWhere(
        (Map<String, Object?> c) =>
            c['phase'] == 'arb reload' &&
            c['command'] == 'log reflects genMark',
      );
      expect(arbLogCheck['ok'], isTrue);

      final List<String> jsonMarkerLines = err
          .toString()
          .split('\n')
          .where((String l) => l.contains('rdf-json-event'))
          .toList();
      expect(jsonMarkerLines, <String>['  app: rdf-json-event']);
    },
  );
}
