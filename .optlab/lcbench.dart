// link_check's scan over a real closure, as the tool does it (main) and with
// #755's prefilter (skip a source that does not contain 'mirrors'), plus the
// read + decode alone. Usage: lcbench <sources-file>; run in the exec root.
import 'dart:convert';
import 'dart:io';

import 'LINK_CHECK' show findMirrorsUses, hitLine;

List<String> scan(List<String> files, {required bool prefilter}) {
  final lines = <String>{};
  for (final f in files) {
    final text = utf8.decode(File(f).readAsBytesSync(), allowMalformed: true);
    if (prefilter && !text.contains('mirrors')) continue;
    lines.addAll(findMirrorsUses(f, text).map(hitLine));
  }
  return lines.toList()..sort();
}

int readOnly(List<String> files) {
  var n = 0;
  for (final f in files) {
    n += utf8.decode(File(f).readAsBytesSync(), allowMalformed: true).length;
  }
  return n;
}

void main(List<String> args) {
  final files = File(args[0]).readAsLinesSync().where((l) => l.isNotEmpty).toList()..sort();
  final a = scan(files, prefilter: false), b = scan(files, prefilter: true);
  final withWord = files.where((f) => File(f).readAsStringSync().contains('mirrors')).length;
  print('${files.length} sources, ${readOnly(files)} chars, $withWord contain "mirrors"; hits main ${a.length}, prefilter ${b.length}, same: ${a.join() == b.join()}');
  final ta = <int>[], tb = <int>[], tr = <int>[];
  for (var i = 0; i < 12; i++) {
    for (final first in [i.isEven, !i.isEven]) {
      final s = Stopwatch()..start();
      scan(files, prefilter: !first);
      (first ? ta : tb).add(s.elapsedMicroseconds);
    }
    final s = Stopwatch()..start();
    readOnly(files);
    tr.add(s.elapsedMicroseconds);
  }
  int med(List<int> x) => (x.toList()..sort())[x.length ~/ 2];
  var faster = 0;
  for (var i = 0; i < ta.length; i++) {
    if (tb[i] < ta[i]) faster++;
  }
  print('LCBENCH main ${med(ta) / 1000} ms, prefilter ${med(tb) / 1000} ms, read+decode only ${med(tr) / 1000} ms; prefilter faster in $faster/${ta.length} rounds');
}
