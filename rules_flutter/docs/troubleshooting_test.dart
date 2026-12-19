/// Verifies every error entry in `docs/troubleshooting.md` against actual
/// repository sources (or an explicit allowlist for external tool messages) and
/// ensures `README.md` links `docs/troubleshooting.md` prominently.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

/// External error keys permitted when a message comes from JVM / javac or the
/// Flutter golden framework rather than a `.bzl` / `.dart` / `.java` literal in
/// this repository.
const Map<String, String> _allowedExternalErrors = <String, String>{
  'flutter-golden-missing':
      'flutter_test GoldenFileComparator emits non-existent file errors',
  'jdk-tool-version': 'JVM / javac emits UnsupportedClassVersionError and java.lang.Record errors',
};

final RegExp _sectionHeadingPattern = RegExp(r'^## (.+)$');
final RegExp _sourceTagPattern = RegExp(
  r'^<!--\s*source:\s*([^|]+?)\s*\|\s*(.+?)\s*-->$',
);
final RegExp _externalTagPattern = RegExp(
  r'^<!--\s*external:\s*([^|]+?)\s*\|\s*(.+?)\s*-->$',
);
final RegExp _malformedTagPattern = RegExp(r'^<!--\s*(source|external):');

String _requireEnv(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    fail('$key must be set by //docs:troubleshooting_test');
  }
  return value;
}

Map<String, String> _loadSourceMap(Runfiles runfiles, String rlocations) {
  final files = <String, String>{};
  for (final String rloc in rlocations.split(RegExp(r'\s+'))) {
    if (rloc.isEmpty) continue;
    final int slash = rloc.indexOf('/');
    if (slash < 0 || slash + 1 >= rloc.length) {
      fail('unexpected rlocationpath format: $rloc');
    }
    final String repoRelativePath = rloc.substring(slash + 1);
    files[repoRelativePath] = File(runfiles.rlocation(rloc)).readAsStringSync();
  }
  return files;
}

List<_TroubleshootingSection> _parseSections(String markdown) {
  final sections = <_TroubleshootingSection>[];
  _TroubleshootingSection? current;
  var inTextFence = false;
  StringBuffer? currentTextBlock;
  var inAnyFence = false;

  for (final String line in markdown.split('\n')) {
    if (!inAnyFence) {
      final Match? heading = _sectionHeadingPattern.firstMatch(line);
      if (heading != null) {
        current = _TroubleshootingSection(heading.group(1)!);
        sections.add(current);
        continue;
      }
    }

    if (line.startsWith('```')) {
      if (!inAnyFence) {
        inAnyFence = true;
        if (line.trim() == '```text') {
          if (current == null) {
            fail('found ```text block outside any ## section');
          }
          inTextFence = true;
          currentTextBlock = StringBuffer();
        }
      } else {
        if (inTextFence && current != null && currentTextBlock != null) {
          current.textBlocks.add(currentTextBlock.toString());
        }
        inTextFence = false;
        currentTextBlock = null;
        inAnyFence = false;
      }
      continue;
    }

    if (inTextFence) {
      currentTextBlock!.writeln(line);
      continue;
    }
    if (inAnyFence || current == null) continue;

    final String trimmed = line.trim();
    if (trimmed.startsWith('**Cause:**')) current.hasCause = true;
    if (trimmed.startsWith('**Fix:**')) current.hasFix = true;

    final Match? sourceMatch = _sourceTagPattern.firstMatch(trimmed);
    if (sourceMatch != null) {
      current.sourceAssertions.add(
        _SourceAssertion(sourceMatch.group(1)!.trim(), sourceMatch.group(2)!),
      );
      continue;
    }

    final Match? externalMatch = _externalTagPattern.firstMatch(trimmed);
    if (externalMatch != null) {
      current.externalTags.add(
        _ExternalTag(
          externalMatch.group(1)!.trim(),
          externalMatch.group(2)!.trim(),
        ),
      );
      continue;
    }

    if (_malformedTagPattern.hasMatch(trimmed)) {
      fail('malformed source/external tag in "${current.title}": $trimmed');
    }
  }

  return sections;
}

class _SourceAssertion {
  const _SourceAssertion(this.path, this.literal);

  final String path;
  final String literal;
}

class _ExternalTag {
  const _ExternalTag(this.key, this.reason);

  final String key;
  final String reason;
}

class _TroubleshootingSection {
  _TroubleshootingSection(this.title);

  final String title;
  final List<String> textBlocks = <String>[];
  final List<_SourceAssertion> sourceAssertions = <_SourceAssertion>[];
  final List<_ExternalTag> externalTags = <_ExternalTag>[];
  bool hasCause = false;
  bool hasFix = false;
}

void main() {
  final runfiles = Runfiles.create();
  final String doc = File(
    runfiles.rlocation(_requireEnv('TROUBLESHOOTING_RLOCATION')),
  ).readAsStringSync();
  final String readme = File(
    runfiles.rlocation(_requireEnv('README_RLOCATION')),
  ).readAsStringSync();
  final Map<String, String> sources = _loadSourceMap(
    runfiles,
    _requireEnv('SOURCE_RLOCATIONS'),
  );
  final List<_TroubleshootingSection> sections = _parseSections(doc);

  test('README links docs/troubleshooting.md in the first screen', () {
    final String firstScreen = readme.split('\n').take(35).join('\n');
    expect(firstScreen, contains('(docs/troubleshooting.md)'));
    expect(readme, contains('| Troubleshooting |'));
  });

  test('troubleshooting doc has expected sections with cause and fix', () {
    expect(sections.length, greaterThanOrEqualTo(10));
    for (final section in sections) {
      expect(
        section.textBlocks,
        isNotEmpty,
        reason: '${section.title}: missing ```text literal error block',
      );
      expect(
        section.hasCause,
        isTrue,
        reason: '${section.title}: missing **Cause:**',
      );
      expect(
        section.hasFix,
        isTrue,
        reason: '${section.title}: missing **Fix:**',
      );
      expect(
        section.sourceAssertions.isNotEmpty || section.externalTags.isNotEmpty,
        isTrue,
        reason:
            '${section.title}: requires at least one source or external tag',
      );
    }
  });

  test('every quoted repo error matches source files verbatim', () {
    for (final section in sections) {
      final String combinedErrors = section.textBlocks.join('\n');
      for (final _SourceAssertion assertion in section.sourceAssertions) {
        expect(
          assertion.literal,
          isNotEmpty,
          reason: '${section.title}: empty source literal',
        );
        expect(
          combinedErrors,
          contains(assertion.literal),
          reason:
              '${section.title}: documented ```text block does not contain '
              '"${assertion.literal}"',
        );
        final String? sourceContent = sources[assertion.path];
        if (sourceContent == null) {
          fail(
            '${section.title}: ${assertion.path} missing from '
            'troubleshooting_sources filegroup',
          );
        }
        expect(
          sourceContent,
          contains(assertion.literal),
          reason:
              '${section.title}: ${assertion.path} no longer contains '
              '"${assertion.literal}"',
        );
      }
      for (final _ExternalTag tag in section.externalTags) {
        expect(
          _allowedExternalErrors.containsKey(tag.key),
          isTrue,
          reason: '${section.title}: unallowlisted external key "${tag.key}"',
        );
        expect(
          tag.reason,
          isNotEmpty,
          reason: '${section.title}: external tag "${tag.key}" needs a reason',
        );
      }
    }
  });
}
