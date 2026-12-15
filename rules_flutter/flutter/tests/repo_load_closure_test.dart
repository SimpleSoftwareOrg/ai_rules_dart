// Copyright 2026 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Verifies the transitive `load(...)` closures of the split host-SDK and
/// pub-package repository rules stay isolated from unrelated tables and planners.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// Canonical identifier of a Starlark file in either `rules_flutter` or
/// `rules_dart`.
typedef _BzlFile = ({String repo, String pkg, String file});

/// Transitive closure result with sorted file paths and any missing loads.
typedef _ClosureResult = ({List<String> files, List<String> missing});

/// Direct `load(...)` targets parsed from [source], ignoring comments and
/// string literals (such as `load(...)` lines inside generated BUILD templates).
List<String> _directLoads(String source) {
  final loads = <String>[];
  var i = 0;
  var depth = 0;

  while (i < source.length) {
    final String ch = source[i];
    if (ch == '#') {
      final int nl = source.indexOf('\n', i);
      i = nl < 0 ? source.length : nl + 1;
      continue;
    }
    if (_startsString(source, i)) {
      i = _skipString(source, i);
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{') {
      depth++;
      i++;
      continue;
    }
    if (ch == ')' || ch == ']' || ch == '}') {
      if (depth > 0) depth--;
      i++;
      continue;
    }
    if (depth == 0 && _isIdentStart(ch)) {
      final start = i;
      while (i < source.length && _isIdentChar(source[i])) {
        i++;
      }
      if (source.substring(start, i) == 'load') {
        final int openParen = _skipWsAndComments(source, i);
        if (openParen < source.length && source[openParen] == '(') {
          final int firstArg = _skipWsAndComments(source, openParen + 1);
          final String? label = _readStringLiteral(source, firstArg);
          if (label != null) {
            loads.add(label);
          }
          i = openParen + 1;
          depth++;
        }
      }
      continue;
    }
    i++;
  }
  return loads;
}

bool _isIdentStart(String ch) {
  final int c = ch.codeUnitAt(0);
  return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
}

bool _isIdentChar(String ch) {
  final int c = ch.codeUnitAt(0);
  return _isIdentStart(ch) || (c >= 48 && c <= 57);
}

bool _startsString(String s, int i) {
  final String ch = s[i];
  if (ch == '"' || ch == "'") return true;
  if ((ch == 'r' || ch == 'R') &&
      i + 1 < s.length &&
      (s[i + 1] == '"' || s[i + 1] == "'")) {
    return true;
  }
  return false;
}

int _skipWsAndComments(String s, int start) {
  var i = start;
  while (i < s.length) {
    final String ch = s[i];
    if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
      i++;
    } else if (ch == '#') {
      final int nl = s.indexOf('\n', i);
      i = nl < 0 ? s.length : nl + 1;
    } else {
      break;
    }
  }
  return i;
}

int _skipString(String s, int start) {
  var i = start;
  final bool raw = s[i] == 'r' || s[i] == 'R';
  if (raw) i++;
  final String quote = s[i];
  final String close = s.startsWith(quote * 3, i) ? quote * 3 : quote;
  i += close.length;
  while (i < s.length) {
    if (!raw && s[i] == r'\') {
      i += 2;
    } else if (s.startsWith(close, i)) {
      return i + close.length;
    } else {
      i++;
    }
  }
  return s.length;
}

String? _readStringLiteral(String s, int start) {
  if (start >= s.length || !_startsString(s, start)) return null;
  var i = start;
  if (s[i] == 'r' || s[i] == 'R') i++;
  final String quote = s[i];
  if (s.startsWith(quote * 3, i)) return null;
  final int contentStart = i + 1;
  final int end = _skipString(s, start);
  if (end <= contentStart) return null;
  return s.substring(contentStart, end - 1);
}

_BzlFile? _resolveLoad(_BzlFile from, String label) {
  String repo;
  String rest;
  if (label.startsWith('@rules_dart//')) {
    repo = 'rules_dart';
    rest = label.substring('@rules_dart//'.length);
  } else if (label.startsWith('@rules_flutter//')) {
    repo = 'rules_flutter';
    rest = label.substring('@rules_flutter//'.length);
  } else if (label.startsWith('@')) {
    return null;
  } else if (label.startsWith('//')) {
    repo = from.repo;
    rest = label.substring('//'.length);
  } else if (label.startsWith(':')) {
    return (repo: from.repo, pkg: from.pkg, file: label.substring(1));
  } else {
    throw FormatException('Unsupported load label "$label" from $from');
  }

  final int colon = rest.indexOf(':');
  if (colon < 0) {
    throw FormatException('Load label "$label" from $from has no ":"');
  }
  return (
    repo: repo,
    pkg: rest.substring(0, colon),
    file: rest.substring(colon + 1),
  );
}

String _display(_BzlFile f) {
  final String pkgPath = f.pkg.isEmpty ? f.file : '${f.pkg}/${f.file}';
  return '${f.repo}/$pkgPath';
}

File _locateFile(Map<String, String> roots, _BzlFile f) {
  final String root = roots[f.repo]!;
  final String rel = f.pkg.isEmpty ? f.file : '${f.pkg}/${f.file}';
  return File('$root/$rel');
}

/// Traverses transitive `load(...)` edges starting at [entry] within
/// `rules_flutter` and `rules_dart`.
_ClosureResult _transitiveClosure(
  Map<String, String> roots,
  _BzlFile entry,
) {
  final visited = <String>{};
  final missing = <String>[];
  final queue = <_BzlFile>[entry];

  while (queue.isNotEmpty) {
    final _BzlFile current = queue.removeLast();
    final String key = _display(current);
    if (!visited.add(key)) continue;

    final File file = _locateFile(roots, current);
    if (!file.existsSync()) {
      missing.add('$key (${file.path})');
      continue;
    }
    for (final String label in _directLoads(file.readAsStringSync())) {
      final _BzlFile? next = _resolveLoad(current, label);
      if (next != null) {
        queue.add(next);
      }
    }
  }
  final List<String> sorted = visited.toList()..sort();
  return (files: sorted, missing: missing);
}

Map<String, String> _rootsFromEnv() {
  final runfiles = Runfiles.create();
  final String flutterAnchor = Platform.environment['FLUTTER_ANCHOR']!;
  final String dartAnchor = Platform.environment['DART_ANCHOR']!;
  return {
    'rules_flutter': runfiles
        .rlocation(flutterAnchor)
        .replaceFirst(RegExp(r'/flutter/providers\.bzl$'), ''),
    'rules_dart': runfiles
        .rlocation(dartAnchor)
        .replaceFirst(RegExp(r'/dart/pub/yaml\.bzl$'), ''),
  };
}

void main() {
  final Map<String, String> roots = _rootsFromEnv();

  test('flutter_pub_hub_read.bzl has zero load statements', () {
    const _BzlFile entry = (
      repo: 'rules_flutter',
      pkg: 'flutter/private',
      file: 'flutter_pub_hub_read.bzl',
    );
    final File file = _locateFile(roots, entry);
    expect(
      file.existsSync(),
      isTrue,
      reason:
          'Missing ${file.path}; expected leaf file flutter_pub_hub_read.bzl',
    );
    expect(_directLoads(file.readAsStringSync()), isEmpty);
  });

  test('engine_artifacts_repo.bzl closure excludes versions.bzl and unrelated *_repo.bzl', () {
    const _BzlFile entry = (
      repo: 'rules_flutter',
      pkg: 'flutter/private',
      file: 'engine_artifacts_repo.bzl',
    );
    final _ClosureResult result = _transitiveClosure(roots, entry);
    expect(
      result.missing,
      isEmpty,
      reason:
          'Missing files in engine_artifacts_repo.bzl closure: ${result.missing}',
    );

    final List<String> forbidden = result.files.where((path) {
      if (path.endsWith('/versions.bzl')) return true;
      if (path.endsWith('/chrome_headless_shell_repo.bzl')) return true;
      if (path.endsWith('_repo.bzl') &&
          path != 'rules_flutter/flutter/private/engine_artifacts_repo.bzl' &&
          path != 'rules_flutter/flutter/private/toolchains_repo.bzl') {
        return true;
      }
      return false;
    }).toList();

    expect(
      forbidden,
      isEmpty,
      reason:
          'engine_artifacts_repo.bzl closure must not reach versions.bzl or unrelated *_repo.bzl; '
          'found $forbidden (full closure: ${result.files})',
    );
  });

  test('flutter_pub_package.bzl closure excludes hub planner and versions.bzl', () {
    const _BzlFile entry = (
      repo: 'rules_flutter',
      pkg: 'flutter/private',
      file: 'flutter_pub_package.bzl',
    );
    final _ClosureResult result = _transitiveClosure(roots, entry);
    expect(
      result.missing,
      isEmpty,
      reason:
          'Missing files in flutter_pub_package.bzl closure: ${result.missing}',
    );

    final List<String> forbidden = result.files.where((path) {
      if (path == 'rules_flutter/flutter/private/versions.bzl' ||
          path == 'rules_dart/dart/build_runner/private/versions.bzl') {
        return true;
      }
      return const {
        'flutter_pub_lock_hub.bzl',
        'package_graph.bzl',
        'pub_emit.bzl',
        'pub_lock_hub.bzl',
        'pub_plan.bzl',
        'pub_repository.bzl',
        'pub_scc_entries.bzl',
      }.contains(path.split('/').last);
    }).toList();

    expect(
      forbidden,
      isEmpty,
      reason:
          'flutter_pub_package.bzl closure must exclude hub planner and build_runner/flutter versions.bzl; '
          'found $forbidden (full closure: ${result.files})',
    );
  });

  test('flutter_pub_scc_spoke.bzl closure excludes hub planner and versions.bzl', () {
    const _BzlFile entry = (
      repo: 'rules_flutter',
      pkg: 'flutter/private',
      file: 'flutter_pub_scc_spoke.bzl',
    );
    final _ClosureResult result = _transitiveClosure(roots, entry);
    expect(
      result.missing,
      isEmpty,
      reason:
          'Missing files in flutter_pub_scc_spoke.bzl closure: ${result.missing}',
    );

    final List<String> forbidden = result.files.where((path) {
      if (path == 'rules_flutter/flutter/private/versions.bzl' ||
          path == 'rules_dart/dart/build_runner/private/versions.bzl') {
        return true;
      }
      return const {
        'flutter_pub_lock_hub.bzl',
        'package_graph.bzl',
        'pub_emit.bzl',
        'pub_lock_hub.bzl',
        'pub_plan.bzl',
        'pub_repository.bzl',
        'pub_scc_entries.bzl',
      }.contains(path.split('/').last);
    }).toList();

    expect(
      forbidden,
      isEmpty,
      reason:
          'flutter_pub_scc_spoke.bzl closure must exclude hub planner and build_runner/flutter versions.bzl; '
          'found $forbidden (full closure: ${result.files})',
    );
  });

  test('maven_artifact.bzl closure excludes extension.bzl, names.bzl, sdk_lines.bzl, and yaml.bzl', () {
    const _BzlFile entry = (
      repo: 'rules_flutter',
      pkg: 'flutter/private/android_model',
      file: 'maven_artifact.bzl',
    );
    final _ClosureResult result = _transitiveClosure(roots, entry);
    expect(
      result.missing,
      isEmpty,
      reason: 'Missing files in maven_artifact.bzl closure: ${result.missing}',
    );

    final List<String> forbidden = result.files.where((path) {
      return const {
        'extension.bzl',
        'names.bzl',
        'sdk_lines.bzl',
        'yaml.bzl',
      }.contains(path.split('/').last);
    }).toList();

    expect(
      forbidden,
      isEmpty,
      reason:
          'maven_artifact.bzl closure must exclude extension.bzl, names.bzl, sdk_lines.bzl, and yaml.bzl; '
          'found $forbidden (full closure: ${result.files})',
    );
  });
}
