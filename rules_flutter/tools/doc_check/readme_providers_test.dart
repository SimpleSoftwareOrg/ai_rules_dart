/// Compares the README's table of `FlutterApplicationInfo` with the provider:
/// every field the provider declares has a row, and every row names a field.
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'stardoc.dart';

/// The providers whose README table must list exactly their fields.
const _providers = ['FlutterApplicationInfo', 'FlutterBundleInfo'];

/// The environment variable [key], failing the test when it is unset.
String _env(String key) {
  final String? value = Platform.environment[key];
  if (value == null || value.isEmpty) {
    fail('$key is not set; //docs:readme_providers_test must pass it');
  }
  return value;
}

/// The field names of the table that follows the paragraph starting with
/// `**`[provider]`**` in [readme]: the first cell of each row, one field or
/// several separated by commas (`` `build_name`, `build_number` ``).
Set<String> readmeFields(String readme, String provider) {
  final List<String> lines = readme.split('\n');
  final int start = lines.indexWhere((l) => l.startsWith('**`$provider`**'));
  if (start < 0) {
    fail('README.md has no paragraph starting with **`$provider`**');
  }
  final fields = <String>{};
  var inTable = false;
  for (final String line in lines.skip(start + 1)) {
    if (!line.startsWith('|')) {
      if (inTable) break;
      continue;
    }
    inTable = true;
    final String cell = line.split('|')[1].trim();
    if (cell == 'Field' || cell.startsWith('---')) continue;
    for (final Match m in RegExp('`([a-z_]+)`').allMatches(cell)) {
      fields.add(m.group(1)!);
    }
  }
  return fields;
}

void main() {
  final runfiles = Runfiles.create();
  final module = ModuleDoc.parse(
    File(
      runfiles.rlocation(_env('PROVIDERS_EXTRACT_RLOCATION')),
    ).readAsBytesSync(),
  );
  final String readme = File(
    runfiles.rlocation(_env('README_RLOCATION')),
  ).readAsStringSync();

  for (final String name in _providers) {
    test('the README lists exactly the fields of $name', () {
      final ProviderDoc provider = module.providers.firstWhere(
        (p) => p.name == name,
        orElse: () => fail('the extract has no provider $name'),
      );
      final declared = <String>{for (final f in provider.fields) f.name};
      final Set<String> listed = readmeFields(readme, name);
      expect(
        declared.difference(listed),
        isEmpty,
        reason: 'fields of $name the README table does not list',
      );
      expect(
        listed.difference(declared),
        isEmpty,
        reason: 'rows of the README table of $name that name no field',
      );
    });
  }
}
