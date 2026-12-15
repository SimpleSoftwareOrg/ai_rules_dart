// bp.dart WS_URI FILE_URI LINE: what a debugger meets. For each isolate: the root library's URI, the URIs of the
// libraries named main.dart, the VM's package URI of FILE_URI (lookupPackageUris, as the Dart debug adapter maps a file
// path), and whether a breakpoint at LINE of that script resolves (addBreakpointWithScriptUri; removed again).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> a) async {
  final WebSocket ws = await WebSocket.connect(a[0]);
  final String dump = a[1];
  final List<(String, int)> spots = [
    for (final String x in a.skip(2)) (x.substring(0, x.lastIndexOf(':')), int.parse(x.substring(x.lastIndexOf(':') + 1))),
  ];
  var id = 0;
  final pending = <String, Completer<Map<String, Object?>>>{};
  ws.listen((Object? m) {
    final j = jsonDecode(m! as String) as Map<String, Object?>;
    final Object? i = j['id'];
    if (i != null) pending.remove('$i')?.complete(j);
  });
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> p = const {}]) {
    final String i = '${++id}';
    final c = Completer<Map<String, Object?>>();
    pending[i] = c;
    ws.add(jsonEncode({'jsonrpc': '2.0', 'id': i, 'method': method, 'params': p}));
    return c.future.timeout(const Duration(seconds: 30));
  }

  final Map<String, Object?> vm = await call('getVM');
  for (final Object? i in ((vm['result']! as Map)['isolates']! as List)) {
    final iso = i! as Map;
    final String isoId = iso['id']! as String;
    final Map<String, Object?> info = await call('getIsolate', {'isolateId': isoId});
    final result = info['result'] as Map?;
    if (result == null) {
      print(jsonEncode({'isolate': iso['name'], 'error': info['error']}));
      continue;
    }
    final Object? root = (result['rootLib'] as Map?)?['uri'];
    final List<Object?> libs = [
      for (final Object? l in (result['libraries'] as List? ?? const [])) (l! as Map)['uri'],
    ];
    if (iso['name'] == 'main') File(dump).writeAsStringSync(libs.join('\n'));
    final out = <String, Object?>{'isolate': iso['name'], 'root': root, 'libraries': libs.length};
    for (final (String file, int line) in spots) {
      final Map<String, Object?> look = await call('lookupPackageUris', {'isolateId': isoId, 'uris': [file]});
      final Object? mapped = ((look['result'] as Map?)?['uris'] as List?)?.first;
      final Map<String, Object?> bp = await call('addBreakpointWithScriptUri', {'isolateId': isoId, 'scriptUri': mapped ?? file, 'line': line});
      final bpr = bp['result'] as Map?;
      out['${mapped ?? file}:$line'] = bpr == null ? 'ERROR ${(bp['error'] as Map?)?['message']}' : (bpr['resolved'] == true ? 'resolved' : 'NOT resolved');
      if (bpr?['id'] != null) await call('removeBreakpoint', {'isolateId': isoId, 'breakpointId': bpr!['id']});
    }
    print(jsonEncode(out));
  }
  await ws.close();
  exit(0);
}
