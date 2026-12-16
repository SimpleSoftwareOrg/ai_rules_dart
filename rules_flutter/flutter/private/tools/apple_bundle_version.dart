/// The app version of an iOS or macOS bundle, as `flutter build` sets it.
///
/// `version` turns an app's version file (`FlutterApplicationInfo.version_file`,
/// `{"build_name": ..., "build_number": ...}` as the pubspec, the
/// `build_name`/`build_number` attributes and flags give them) into the JSON
/// rules_apple reads from `AppleBundleVersionInfo.version_file`:
/// `{"build_version": ..., "short_version_string": ...}`. Like the Flutter
/// tool's `validatedBuildNameForPlatform` and
/// `validatedBuildNumberForPlatform` for iOS and macOS, it keeps only digits
/// and dots, pads the name to three parts (`1.2` gives `1.2.0`) and prints
/// one line when it changed a value. Without a number the number is the name
/// as a number (`5` stays `5`); without either both are `1.0`, the rules' old
/// default. A value with more than three parts fails: the
/// App Store refuses it.
///
/// `plist` writes an Info.plist with `$(FLUTTER_BUILD_NAME)` and
/// `$(FLUTTER_BUILD_NUMBER)` (also `${...}`) replaced by the values of a
/// rules_apple version file, as Xcode does with Flutter's generated settings.
///
/// Usage:
///
/// ```sh
/// apple_bundle_version version <in.json> <out.json> <what, for messages>
/// apple_bundle_version plist <version.json> <in.plist> <out.plist>
/// ```
library;

import 'dart:convert';
import 'dart:io';

/// Both keys when nothing gives a version: rules_apple's default, which apps
/// without a pubspec `version:` had before these rules set it.
const String defaultVersion = '1.0';

final RegExp _disallowed = RegExp(r'[^\d.]');

/// What the App Store takes for both keys: one to three integers.
final RegExp _appStoreVersion = RegExp(r'^\d+(\.\d+){0,2}$');

/// The digits and dots of [value], split into non-empty parts.
List<String> _parts(String value) => value
    .replaceAll(_disallowed, '')
    .split('.')
    .where((String part) => part.isNotEmpty)
    .toList();

/// `validatedBuildNameForPlatform` of flutter_tools for iOS and macOS.
String? validatedBuildName(String? name) {
  if (name == null || name.replaceAll(_disallowed, '').isEmpty) return null;
  final List<String> parts = _parts(name);
  while (parts.length < 3) {
    parts.add('0');
  }
  return parts.join('.');
}

/// `validatedBuildNumberForPlatform` of flutter_tools for iOS and macOS.
String? validatedBuildNumber(String? number) {
  if (number == null || number.replaceAll(_disallowed, '').isEmpty) {
    return null;
  }
  final List<String> parts = _parts(number);
  if (parts.isEmpty) parts.add('0');
  return parts.join('.');
}

/// The two Info.plist values, what was changed, and what the App Store
/// refuses.
typedef AppleVersion = ({
  String shortVersion,
  String buildVersion,
  List<String> notes,
  List<String> errors,
});

/// The rules_apple version of [buildName] and [buildNumber] (raw values,
/// `''` when unknown), as flutter_tools' `parsedBuildName` and
/// `parsedBuildNumber` make `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER`:
/// a missing number is the name validated as a number (`5` stays `5`).
/// Nothing at all gives [defaultVersion] for both. `notes` says what changed, and
/// `errors` what the App Store would refuse.
AppleVersion appleVersion(String buildName, String buildNumber) {
  final notes = <String>[];
  final String? rawName = buildName.isEmpty ? null : buildName;
  final String? rawNumber = buildNumber.isEmpty ? null : buildNumber;
  final String? name = validatedBuildName(rawName);
  if (rawName != null && name != rawName) {
    notes.add(
      name == null
          ? 'build name "$rawName" has no digits; using $defaultVersion'
          : 'build name "$rawName" is "$name" for iOS and macOS',
    );
  }
  String? number = validatedBuildNumber(rawNumber);
  if (rawNumber != null && number != rawNumber) {
    notes.add(
      number == null
          ? 'build number "$rawNumber" has no digits; using the build name'
          : 'build number "$rawNumber" is "$number" for iOS and macOS',
    );
  }
  number ??= validatedBuildNumber(rawName);
  final String shortVersion = name ?? defaultVersion;
  final String buildVersion = number ?? defaultVersion;
  const rule =
      'is not one to three period-separated integers, which the App Store '
      'requires';
  final fromName = '(build name "${rawName ?? ''}")';
  final fromNumber = '(build number "${rawNumber ?? rawName ?? ''}")';
  final errors = <String>[
    if (!_appStoreVersion.hasMatch(shortVersion))
      'CFBundleShortVersionString "$shortVersion" $fromName $rule',
    if (!_appStoreVersion.hasMatch(buildVersion))
      'CFBundleVersion "$buildVersion" $fromNumber $rule',
  ];
  return (
    shortVersion: shortVersion,
    buildVersion: buildVersion,
    notes: notes,
    errors: errors,
  );
}

/// [plist] with the Flutter build variables replaced.
String substitute(String plist, String shortVersion, String buildVersion) {
  var out = plist;
  for (final open in <String>[r'$(', r'${']) {
    final close = open.endsWith('(') ? ')' : '}';
    out = out
        .replaceAll('${open}FLUTTER_BUILD_NAME$close', shortVersion)
        .replaceAll('${open}FLUTTER_BUILD_NUMBER$close', buildVersion);
  }
  return out;
}

/// Runs the tool for [args]; returns the exit code.
int run(List<String> args) {
  if (args.length == 4 && args.first == 'version') {
    final Object? decoded = json.decode(File(args[1]).readAsStringSync());
    if (decoded is! Map<String, Object?>) {
      stderr.writeln('apple_bundle_version: ${args[1]} is not a JSON object');
      return 1;
    }
    final AppleVersion version = appleVersion(
      '${decoded['build_name'] ?? ''}',
      '${decoded['build_number'] ?? ''}',
    );
    for (final String note in version.notes) {
      // One line, as the Flutter tool prints: the build goes on.
      stdout.writeln('${args[3]}: $note (pubspec `version:` or flags)');
    }
    if (version.errors.isNotEmpty) {
      for (final String error in version.errors) {
        stderr.writeln('${args[3]}: $error.');
      }
      stderr.writeln(
        'Set `version:` in pubspec.yaml, or the '
        '--@rules_flutter//flutter:build_name and build_number flags, to at '
        'most three parts each, such as 1.2.3+4.',
      );
      return 1;
    }
    File(args[2]).writeAsStringSync(
      json.encode(<String, String>{
        'build_version': version.buildVersion,
        'short_version_string': version.shortVersion,
      }),
    );
    return 0;
  }
  if (args.length == 4 && args.first == 'plist') {
    final Object? decoded = json.decode(File(args[1]).readAsStringSync());
    final Map<String, Object?> version = decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
    final shortVersion = '${version['short_version_string'] ?? defaultVersion}';
    final buildVersion = '${version['build_version'] ?? shortVersion}';
    File(args[3]).writeAsStringSync(
      substitute(File(args[2]).readAsStringSync(), shortVersion, buildVersion),
    );
    return 0;
  }
  stderr.writeln(
    'usage: apple_bundle_version version <in.json> <out.json> <what>\n'
    '       apple_bundle_version plist <version.json> <in.plist> <out.plist>',
  );
  return 2;
}

void main(List<String> args) {
  exitCode = run(args);
}
