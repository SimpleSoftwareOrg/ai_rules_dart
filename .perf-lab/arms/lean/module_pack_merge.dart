/// Merges packs of prebuilt modules into one (`module_prebuilt.dart` has the
/// format): `module_pack_merge <out> <pack>...`. With no pack it writes one
/// without any module. A release fills one pack per lock and ships the merge.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'module_prebuilt.dart';

void main(List<String> args) {
  final entries = <String, Map<String, Uint8List>>{};
  for (final String path in args.skip(1)) {
    for (final MapEntry(:key, :value) in _read(path).entries) {
      final Map<String, Uint8List>? before = entries[key];
      if (before != null && !_same(before, value)) {
        stderr.writeln('module_pack_merge: $key has other files in $path');
        exit(1);
      }
      entries[key] = value;
      stdout.writeln(
        'module_pack_merge: key $key, ${value.length} files, '
        '${before == null ? 'from $path' : 'again in $path'}',
      );
    }
  }
  writePrebuiltPack(args.first, entries);
}

/// The entries of the pack at [path], which [PrebuiltPack.open] has checked.
Map<String, Map<String, Uint8List>> _read(String path) {
  PrebuiltPack.open(path);
  final Uint8List bytes = File(path).readAsBytesSync();
  const header = 44;
  final int size = ByteData.sublistView(bytes).getUint32(8);
  final index = jsonDecode(
    utf8.decode(bytes.sublist(header, header + size)),
  ) as Map<String, Object?>;
  int at = header + size;
  final files = <Uint8List>[
    for (final Object? file in index['files']! as List<Object?>)
      Uint8List.sublistView(bytes, at, at += (file! as List).first as int),
  ];
  return {
    for (final MapEntry(:key, :value)
        in (index['entries']! as Map<String, Object?>).entries)
      key: {
        for (final MapEntry(key: name, value: i)
            in (value! as Map<String, Object?>).entries)
          name: files[i! as int],
      },
  };
}

bool _same(Map<String, Uint8List> a, Map<String, Uint8List> b) =>
    a.length == b.length &&
    a.entries.every((e) {
      final Uint8List? other = b[e.key];
      return other != null &&
          other.length == e.value.length &&
          Iterable<int>.generate(other.length)
              .every((i) => other[i] == e.value[i]);
    });
