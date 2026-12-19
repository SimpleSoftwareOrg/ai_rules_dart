// Extracts the formatter-relevant keys from `analysis_options.yaml` files.
//
// `dart format` reads only `include`, `formatter`, and
// `analyzer.enable-experiment` from `analysis_options.yaml`. Writing a JSON
// stand-in with just those keys lets Bazel skip `DartFormat` actions whenever
// only lint rules, analyzer diagnostics, excludes, or comments change.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:yaml/yaml.dart';

const Object _unencodable = Object();

/// Runs `--format-options IN OUT...`, writing a JSON stand-in for each pair.
int runFormatOptions(List<String> pairs, {required StringSink errSink}) {
  if (pairs.isEmpty || pairs.length.isOdd) {
    errSink.writeln(
      'format_runner: --format-options requires one or more IN OUT pairs',
    );
    return 64;
  }
  for (var i = 0; i < pairs.length; i += 2) {
    final String inputPath = pairs[i];
    final String outputPath = pairs[i + 1];
    final Uint8List raw;
    try {
      raw = File(inputPath).readAsBytesSync();
    } on FileSystemException catch (e) {
      errSink.writeln(
        'format_runner: failed to read "$inputPath": ${e.message}',
      );
      return 1;
    }
    final Uint8List extracted = extractFormatOptionsBytes(raw);
    final outFile = File(outputPath);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsBytesSync(extracted);
  }
  return 0;
}

/// Extracts the formatter-relevant keys of [rawBytes] as JSON.
///
/// Keeps only `include`, `formatter`, and `analyzer.enable-experiment`. Empty or
/// comment-only files normalize to `{}\n`. Files that fail UTF-8 decoding or
/// YAML parsing, parse to a non-map root value, or contain values JSON cannot
/// represent (such as `.inf`, `NaN`, or non-string map keys) inside the kept
/// sections are returned verbatim so `dart format` reports the exact original
/// error.
Uint8List extractFormatOptionsBytes(Uint8List rawBytes) {
  final String text;
  try {
    text = utf8.decode(rawBytes);
  } on FormatException {
    return rawBytes;
  }
  final Object? doc;
  try {
    doc = loadYaml(text);
  } on YamlException {
    return rawBytes;
  }
  if (doc == null) {
    return Uint8List.fromList(utf8.encode('{}\n'));
  }
  if (doc is! YamlMap) {
    return rawBytes;
  }
  final Map<String, Object?>? extracted = _extractFormatKeys(doc);
  if (extracted == null) {
    return rawBytes;
  }
  return Uint8List.fromList(utf8.encode('${jsonEncode(extracted)}\n'));
}

Map<String, Object?>? _extractFormatKeys(YamlMap doc) {
  final out = <String, Object?>{};
  if (doc.containsKey('include')) {
    final Object? include = doc['include'];
    if (include != null) {
      final Object? encoded = _toJsonValue(include, Set<Object>.identity());
      if (identical(encoded, _unencodable)) return null;
      out['include'] = encoded;
    }
  }
  if (doc.containsKey('formatter')) {
    final Object? formatter = doc['formatter'];
    if (formatter != null) {
      final Object? encoded = _toJsonValue(formatter, Set<Object>.identity());
      if (identical(encoded, _unencodable)) return null;
      out['formatter'] = encoded;
    }
  }
  if (doc.containsKey('analyzer')) {
    final Object? analyzer = doc['analyzer'];
    if (analyzer is YamlMap && analyzer.containsKey('enable-experiment')) {
      final Object? experiment = analyzer['enable-experiment'];
      if (experiment != null) {
        final Object? encoded = _toJsonValue(
          experiment,
          Set<Object>.identity(),
        );
        if (identical(encoded, _unencodable)) return null;
        out['analyzer'] = <String, Object?>{'enable-experiment': encoded};
      }
    }
  }
  return out;
}

Object? _toJsonValue(Object? value, Set<Object> visited) {
  switch (value) {
    case null || bool _ || String _ || int _:
      return value;
    case final double d:
      return d.isFinite ? d : _unencodable;
    case final List<Object?> list:
      if (!visited.add(list)) return _unencodable;
      final out = <Object?>[];
      for (final item in list) {
        final Object? converted = _toJsonValue(item, visited);
        if (identical(converted, _unencodable)) {
          visited.remove(list);
          return _unencodable;
        }
        out.add(converted);
      }
      visited.remove(list);
      return out;
    case final Map<Object?, Object?> map:
      if (!visited.add(map)) return _unencodable;
      final keys = <String>[];
      for (final Object? key in map.keys) {
        if (key is! String) {
          visited.remove(map);
          return _unencodable;
        }
        keys.add(key);
      }
      keys.sort();
      final out = <String, Object?>{};
      for (final key in keys) {
        final Object? converted = _toJsonValue(map[key], visited);
        if (identical(converted, _unencodable)) {
          visited.remove(map);
          return _unencodable;
        }
        out[key] = converted;
      }
      visited.remove(map);
      return out;
    default:
      return _unencodable;
  }
}
