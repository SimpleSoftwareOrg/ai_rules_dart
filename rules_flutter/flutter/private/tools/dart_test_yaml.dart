/// Reads the JSON of a project's `dart_test.yaml`, converts its supported
/// keys into `package:test` metadata and reports what it would change.
///
/// The rule converts the YAML in a build action with the pinned `yaml2json`
/// binary; the runner decodes that JSON and never parses YAML itself.
library;

import 'dart:convert';
import 'dart:io';

/// How one run uses the project's `dart_test.yaml`.
enum DartTestYamlMode {
  /// Leave results unchanged and report what `skip` and `retry` would change.
  report,

  /// Send the supported settings in the suite metadata.
  apply,
}

/// A timeout value as `package:test` serializes it.
sealed class DartTestTimeout {
  const DartTestTimeout();

  /// The JSON-safe value of `Metadata`'s `timeout` field.
  Object serialize();
}

/// The `none` timeout: no test time limit.
final class DartTestTimeoutNone extends DartTestTimeout {
  const DartTestTimeoutNone();

  @override
  Object serialize() => 'none';
}

/// A timeout multiplier applied to the test's default limit.
final class DartTestTimeoutFactor extends DartTestTimeout {
  const DartTestTimeoutFactor(this.factor);

  /// The multiplier.
  final num factor;

  @override
  Object serialize() => {'duration': null, 'scaleFactor': factor};
}

/// An absolute timeout duration.
final class DartTestTimeoutDuration extends DartTestTimeout {
  const DartTestTimeoutDuration(this.duration);

  /// The duration.
  final Duration duration;

  @override
  Object serialize() => {
    'duration': duration.inMicroseconds,
    'scaleFactor': null,
  };
}

/// The supported keys of one `dart_test.yaml` mapping.
class DartTestConfig {
  const DartTestConfig({
    this.skip,
    this.skipReason,
    this.retry,
    this.timeout,
    this.addTags = const [],
  });

  /// Whether matching tests are skipped, or null when the key is unset.
  final bool? skip;

  /// Why matching tests are skipped, when the file gives a reason.
  final String? skipReason;

  /// How many times matching failures are retried, or null when unset.
  final int? retry;

  /// The timeout override, or null when unset.
  final DartTestTimeout? timeout;

  /// Tags added to matching tests or to the suite.
  final List<String> addTags;

  /// Whether any supported key is set here.
  bool get hasEffect =>
      skip == true || retry != null || timeout != null || addTags.isNotEmpty;
}

/// The parsed `dart_test.yaml` keys the runner understands.
class DartTestYaml {
  const DartTestYaml({
    required this.top,
    required this.tags,
    required this.warnings,
    this.mode = DartTestYamlMode.report,
  });

  /// Parses the JSON `yaml2json` wrote.
  ///
  /// Throws [FormatException] when the document is not an object or a
  /// supported key has a value of the wrong shape.
  factory DartTestYaml.parse(
    Object? decoded, {
    DartTestYamlMode mode = DartTestYamlMode.report,
  }) {
    if (decoded is! Map) {
      throw const FormatException('dart_test.yaml is not a JSON object');
    }
    final parser = _ConfigParser();
    final DartTestConfig top = parser.parseMap(decoded, topLevel: true);
    final tags = <String, DartTestConfig>{};
    final Object? rawTags = decoded['tags'];
    if (rawTags != null) {
      if (rawTags is! Map) {
        throw const FormatException('dart_test.yaml: tags must be a map');
      }
      for (final MapEntry<Object?, Object?> entry in rawTags.entries) {
        final Object? key = entry.key;
        if (key is! String) {
          throw const FormatException(
            'dart_test.yaml: tags keys must be strings',
          );
        }
        final Object? value = entry.value;
        if (!_tagName.hasMatch(key)) {
          parser.noteUnsupportedSelector(key);
          if (value is Map) parser.parseMap(value, topLevel: false);
          continue;
        }
        if (value == null) {
          continue;
        }
        if (value is! Map) {
          throw FormatException(
            'dart_test.yaml: tags "$key" must be a map',
          );
        }
        tags[key] = parser.parseMap(value, topLevel: false);
      }
    }
    return DartTestYaml(
      top: top,
      tags: tags,
      warnings: parser.warnings,
      mode: mode,
    );
  }

  /// Settings at the top level of the file.
  final DartTestConfig top;

  /// Settings below `tags:`, keyed by a simple tag name. Boolean selector keys
  /// are warned about and left out for now.
  final Map<String, DartTestConfig> tags;

  /// Complete warning lines, one per unsupported key.
  final List<String> warnings;

  /// Whether this run applies the settings or only reports them.
  final DartTestYamlMode mode;
}

final _tagName = RegExp(r'^[a-zA-Z_-][a-zA-Z0-9_-]*$');

/// Reads the converted `dart_test.yaml` named by [env], or null without one.
///
/// Throws [FormatException] naming the variable or file when the mode is not
/// `report` or `apply`, or the JSON cannot be read or decoded.
DartTestYaml? readDartTestYaml(
  Map<String, String> env,
  String Function(String) rlocation,
) {
  final String? key = env['FLUTTER_TEST_DART_TEST_YAML'];
  if (key == null || key.isEmpty) return null;
  final String modeName = env['FLUTTER_TEST_DART_TEST_YAML_MODE'] ?? 'report';
  final DartTestYamlMode mode;
  switch (modeName) {
    case 'report':
      mode = DartTestYamlMode.report;
    case 'apply':
      mode = DartTestYamlMode.apply;
    default:
      throw FormatException(
        'FLUTTER_TEST_DART_TEST_YAML_MODE "$modeName" must be "report" or '
        '"apply"',
      );
  }
  final String path = rlocation(key);
  final String text;
  try {
    text = File(path).readAsStringSync();
  } on FileSystemException catch (e) {
    throw FormatException(
      'FLUTTER_TEST_DART_TEST_YAML $path cannot be read: ${e.message}',
    );
  }
  final List<String> lines = const LineSplitter()
      .convert(text)
      .where((line) => line.trim().isNotEmpty)
      .toList();
  final Object? decoded;
  if (lines.isEmpty) {
    decoded = const <String, Object?>{};
  } else if (lines.length > 1) {
    throw FormatException(
      'FLUTTER_TEST_DART_TEST_YAML $path: holds ${lines.length} YAML '
      'documents; it must hold one',
    );
  } else {
    final Object? record;
    try {
      record = json.decode(lines.single);
    } on FormatException catch (e) {
      throw FormatException(
        'FLUTTER_TEST_DART_TEST_YAML $path is not JSON: ${e.message}',
      );
    }
    if (record is! Map ||
        !record.containsKey('data') ||
        !record.containsKey('duplicate_keys')) {
      throw FormatException(
        'FLUTTER_TEST_DART_TEST_YAML $path: unexpected yaml2json output',
      );
    }
    if (record['duplicate_keys'] == true) {
      throw FormatException(
        'FLUTTER_TEST_DART_TEST_YAML $path: a mapping repeats a key; YAML '
        'forbids duplicate keys',
      );
    }
    final Object? data = record['data'];
    if (data != null && data is! Map) {
      throw FormatException(
        'FLUTTER_TEST_DART_TEST_YAML $path: expected a mapping at the top '
        'level',
      );
    }
    decoded = data ?? const <String, Object?>{};
  }
  try {
    return DartTestYaml.parse(decoded, mode: mode);
  } on FormatException catch (e) {
    throw FormatException('FLUTTER_TEST_DART_TEST_YAML $path: ${e.message}');
  }
}

class _ConfigParser {
  final List<String> warnings = [];
  final Set<String> _warnedKeys = {};
  final Set<String> _warnedSelectors = {};

  void noteUnsupportedKey(String key) {
    if (!_warnedKeys.add(key)) return;
    warnings.add('flutter_test: dart_test.yaml key "$key" has no effect');
  }

  void noteUnsupportedSelector(String selector) {
    if (!_warnedSelectors.add(selector)) return;
    warnings.add(
      'flutter_test: dart_test.yaml tag selector "$selector" has no effect',
    );
  }

  DartTestConfig parseMap(Map<Object?, Object?> map, {required bool topLevel}) {
    bool? skip;
    String? skipReason;
    int? retry;
    DartTestTimeout? timeout;
    var addTags = const <String>[];

    for (final MapEntry<Object?, Object?> entry in map.entries) {
      final Object? rawKey = entry.key;
      if (rawKey is! String) {
        throw const FormatException('dart_test.yaml keys must be strings');
      }
      final Object? value = entry.value;
      switch (rawKey) {
        case 'skip':
          if (value == null) continue;
          if (value is bool) {
            if (value) skip = true;
          } else if (value is String) {
            skip = true;
            skipReason = value;
          } else {
            throw const FormatException(
              'dart_test.yaml: skip must be a boolean or a string',
            );
          }
        case 'retry':
          if (value == null) continue;
          final int? parsed = value is int
              ? value
              : value is String
              ? int.tryParse(value.trim())
              : null;
          if (parsed == null || parsed < 0) {
            throw FormatException(
              'dart_test.yaml: retry must be a non-negative integer, '
              'got $value',
            );
          }
          retry = parsed;
        case 'timeout':
          if (value == null) continue;
          if (value is! String) {
            throw FormatException(
              'dart_test.yaml: timeout must be a string, got $value',
            );
          }
          timeout = parseDartTestTimeout(value);
        case 'add_tags':
          if (value == null) continue;
          if (value is! List) {
            throw const FormatException(
              'dart_test.yaml: add_tags must be a list',
            );
          }
          final parsed = <String>[];
          for (final Object? tag in value) {
            if (tag is! String || !_tagName.hasMatch(tag)) {
              throw FormatException(
                'dart_test.yaml: add_tags entries must be tag names, got $tag',
              );
            }
            parsed.add(tag);
          }
          addTags = parsed;
        case 'tags' when topLevel:
          break;
        default:
          noteUnsupportedKey(rawKey);
      }
    }
    return DartTestConfig(
      skip: skip,
      skipReason: skipReason,
      retry: retry,
      timeout: timeout,
      addTags: addTags,
    );
  }
}

final _timeoutWhitespace = RegExp(r'\s+');
final _timeoutUnit = RegExp('^(?:[uU][sS]|[mM][sS]|[dDhHmMsS])');
final _timeoutNumber = RegExp(r'^[^a-df-zA-DF-Z\s]+');

/// Parses a timeout as `package:test` parses a configuration value.
///
/// Accepts `none`, a multiplier like `2x`, or durations such as `30s` and
/// `1m 30s`. Throws [FormatException] for anything else.
DartTestTimeout parseDartTestTimeout(String text) {
  final String value = text.trim();
  if (value == 'none') return const DartTestTimeoutNone();

  var index = 0;
  double numberAt() {
    final RegExpMatch? match = _timeoutNumber.firstMatch(
      value.substring(index),
    );
    if (match == null) {
      throw FormatException('dart_test.yaml: invalid timeout "$text"');
    }
    final String number = match.group(0)!;
    index += number.length;
    final double? parsed = double.tryParse(number);
    if (parsed == null) {
      throw FormatException('dart_test.yaml: invalid timeout "$text"');
    }
    return parsed;
  }

  double number = numberAt();
  if (index < value.length && (value[index] == 'x' || value[index] == 'X')) {
    index++;
    if (index != value.length) {
      throw FormatException('dart_test.yaml: invalid timeout "$text"');
    }
    return DartTestTimeoutFactor(number);
  }

  var microseconds = 0.0;
  while (true) {
    final RegExpMatch? unit = _timeoutUnit.firstMatch(value.substring(index));
    if (unit == null) {
      throw FormatException('dart_test.yaml: invalid timeout "$text"');
    }
    final String name = unit.group(0)!.toLowerCase();
    index += unit.group(0)!.length;
    microseconds += _microsecondsFor(number, name, text);
    final Match? space = _timeoutWhitespace.matchAsPrefix(
      value.substring(index),
    );
    if (space != null) index += space.group(0)!.length;
    if (index == value.length) break;
    number = numberAt();
  }
  return DartTestTimeoutDuration(
    Duration(microseconds: microseconds.round()),
  );
}

double _microsecondsFor(double number, String unit, String text) {
  switch (unit) {
    case 'd':
      return number * 24 * 60 * 60 * 1000000;
    case 'h':
      return number * 60 * 60 * 1000000;
    case 'm':
      return number * 60 * 1000000;
    case 's':
      return number * 1000000;
    case 'ms':
      return number * 1000;
    case 'us':
      return number;
    default:
      throw FormatException('dart_test.yaml: invalid timeout "$text"');
  }
}

double? _baseFactorOf(Object? timeout) {
  if (timeout is! Map) return null;
  final Object? duration = timeout['duration'];
  if (duration is! num) return null;
  return duration / Duration.microsecondsPerSecond / 30;
}

/// Returns [metadata] with [yaml]'s supported `apply` settings folded in.
///
/// [metadata] is the suite metadata from `defaultSuiteMetadata`: its `timeout`
/// is the Bazel limit for the target. A YAML timeout factor multiplies that
/// limit while the target's own timeout remains the outer bound in the runner.
Map<String, Object?> applyDartTestYaml(
  Map<String, Object?> metadata,
  DartTestYaml yaml,
) {
  final Map<String, Object?> result = {...metadata};
  final bool hasTimeout =
      yaml.top.timeout != null ||
      yaml.tags.values.any((config) => config.timeout != null);
  final double? baseFactor = _baseFactorOf(metadata['timeout']);
  var tagAbsoluteScale = 1.0;

  if (hasTimeout) {
    final DartTestTimeout? topTimeout = yaml.top.timeout;
    if (topTimeout == null) {
      if (baseFactor != null) {
        result['timeout'] = {
          'duration': null,
          'scaleFactor': baseFactor,
        };
        tagAbsoluteScale = baseFactor;
      } else if (metadata['timeout'] != 'none') {
        result['timeout'] = {
          'duration': null,
          'scaleFactor': 1.0,
        };
      }
    } else if (topTimeout is DartTestTimeoutNone) {
      result['timeout'] = 'none';
    } else if (topTimeout is DartTestTimeoutDuration) {
      result['timeout'] = topTimeout.serialize();
    } else if (topTimeout is DartTestTimeoutFactor) {
      if (baseFactor != null) {
        result['timeout'] = {
          'duration': null,
          'scaleFactor': baseFactor * topTimeout.factor,
        };
        tagAbsoluteScale = baseFactor;
      } else if (metadata['timeout'] != 'none') {
        result['timeout'] = {
          'duration': null,
          'scaleFactor': topTimeout.factor,
        };
      }
    }
  }

  if (yaml.top.skip == true) {
    result['skip'] = true;
    result['skipReason'] = yaml.top.skipReason;
  }
  if (yaml.top.retry != null) {
    result['retry'] = yaml.top.retry;
  }
  if (yaml.top.addTags.isNotEmpty) {
    final Set<String> tags = {
      for (final Object? tag in (metadata['tags'] as Iterable? ?? const []))
        if (tag is String) tag,
      ...yaml.top.addTags,
    };
    result['tags'] = tags.toList();
  }

  final forTag = <String, Object?>{};
  final Object? existingForTag = metadata['forTag'];
  if (existingForTag is Map) {
    for (final MapEntry<Object?, Object?> entry in existingForTag.entries) {
      final Object? existingKey = entry.key;
      if (existingKey is String) forTag[existingKey] = entry.value;
    }
  }
  for (final MapEntry<String, DartTestConfig> entry in yaml.tags.entries) {
    final DartTestConfig config = entry.value;
    if (!config.hasEffect) continue;
    final Object? timeout;
    final DartTestTimeout? tagTimeout = config.timeout;
    if (tagTimeout == null) {
      timeout = const {'duration': null, 'scaleFactor': 1};
    } else if (tagTimeout is DartTestTimeoutDuration &&
        tagAbsoluteScale != 1.0) {
      timeout = {
        'duration': (tagTimeout.duration.inMicroseconds / tagAbsoluteScale)
            .round(),
        'scaleFactor': null,
      };
    } else {
      timeout = tagTimeout.serialize();
    }
    forTag[entry.key] = _tagMetadata(config, timeout);
  }
  result['forTag'] = forTag;
  return result;
}

Map<String, Object?> _tagMetadata(DartTestConfig config, Object? timeout) => {
  'testOn': null,
  'timeout': timeout ?? const {'duration': null, 'scaleFactor': 1},
  'skip': config.skip,
  'skipReason': config.skipReason,
  'verboseTrace': null,
  'chainStackTraces': null,
  'retry': config.retry,
  'tags': config.addTags,
  'onPlatform': const <Object?>[],
  'forTag': const <String, Object?>{},
  'languageVersionComment': null,
};

/// Warning-free report lines for what [yaml]'s `skip` and `retry` would change
/// in [root], a `RemoteListener` group tree.
List<String> dartTestYamlReportLines(
  DartTestYaml yaml,
  Map<String, dynamic> root,
) {
  final lines = <String>[];
  _forEachTest(root, (name, tags, metadata) {
    final String? skipReason = _wouldSkipReason(yaml, tags);
    if (skipReason != null && metadata?['skip'] != true) {
      final detail = skipReason.isEmpty ? '' : ' ($skipReason)';
      lines.add(
        'flutter_test: dart_test.yaml would skip "$name"$detail; '
        'set dart_test_yaml = "apply" to apply',
      );
    }
    final int? retry = _wouldRetry(yaml, tags);
    if (retry != null &&
        retry > 0 &&
        metadata?['retry'] == null &&
        metadata?['skip'] != true) {
      lines.add(
        'flutter_test: dart_test.yaml would retry "$name" (retry: $retry); '
        'set dart_test_yaml = "apply" to apply',
      );
    }
  });
  return lines;
}

/// Lines naming each test [yaml]'s `skip` leaves out when applied to [root].
List<String> dartTestYamlSkippedLines(
  DartTestYaml yaml,
  Map<String, dynamic> root,
) {
  final lines = <String>[];
  _forEachTest(root, (name, tags, metadata) {
    final String? skipReason = _wouldSkipReason(yaml, tags);
    if (skipReason == null) return;
    final detail = skipReason.isEmpty ? '' : ' ($skipReason)';
    lines.add('flutter_test: dart_test.yaml skipped "$name"$detail');
  });
  return lines;
}

void _forEachTest(
  Map<String, dynamic> root,
  void Function(
    String name,
    Set<String> tags,
    Map<String, dynamic>? metadata,
  )
  visit,
) {
  void walk(Map<String, dynamic> group, Set<String> inherited) {
    final Set<String> groupTags = {...inherited, ..._tagsOf(group)};
    final Object? rawEntries = group['entries'];
    final Iterable<Object?> entries = rawEntries is List
        ? rawEntries
        : const <Object?>[];
    for (final rawEntry in entries) {
      if (rawEntry is! Map) continue;
      final Map<String, dynamic> entry = rawEntry.cast<String, dynamic>();
      if (entry['type'] == 'group') {
        walk(entry, groupTags);
        continue;
      }
      final Set<String> tags = {...groupTags, ..._tagsOf(entry)};
      final Map<String, dynamic>? metadata = (entry['metadata'] as Map?)
          ?.cast<String, dynamic>();
      visit(entry['name'] as String? ?? '', tags, metadata);
    }
  }

  walk(root, const {});
}

String? _wouldSkipReason(DartTestYaml yaml, Set<String> tags) {
  var skip = yaml.top.skip == true;
  String? tagReason;
  for (final MapEntry<String, DartTestConfig> entry in yaml.tags.entries) {
    if (!tags.contains(entry.key)) continue;
    if (entry.value.skip == true) {
      skip = true;
      if (entry.value.skipReason != null) tagReason = entry.value.skipReason;
    }
  }
  if (!skip) return null;
  return yaml.top.skipReason ?? tagReason ?? '';
}

int? _wouldRetry(DartTestYaml yaml, Set<String> tags) {
  if (yaml.top.retry != null) return yaml.top.retry;
  int? retry;
  for (final MapEntry<String, DartTestConfig> entry in yaml.tags.entries) {
    if (!tags.contains(entry.key)) continue;
    if (entry.value.retry != null) retry = entry.value.retry;
  }
  return retry;
}

Set<String> _tagsOf(Map<String, dynamic> entry) {
  final Object? metadata = entry['metadata'];
  if (metadata is! Map) return const {};
  final Object? tags = metadata['tags'];
  if (tags is! List) return const {};
  return {
    for (final Object? tag in tags)
      if (tag is String) tag,
  };
}
