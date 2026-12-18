/// Verifies the checked-in `android_model.json` pin is machine-independent,
/// builds both git plugins natively (no `gradle_fallback`), and maps both
/// `path:` subdirectories under one shared git checkout key.
library;

import 'dart:convert';
import 'dart:io';

String _readModel() {
  final srcDir = Platform.environment['TEST_SRCDIR'];
  final workspace = Platform.environment['TEST_WORKSPACE'];
  if (srcDir == null || workspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }
  final file = File('$srcDir/$workspace/android_model.json');
  if (!file.existsSync()) {
    stderr.writeln('android_model.json not found at ${file.path}');
    exit(1);
  }
  return file.readAsStringSync();
}

void _require(bool condition, String message) {
  if (!condition) {
    stderr.writeln('FAIL: $message');
    exit(1);
  }
}

void main() {
  final raw = _readModel();
  for (final forbidden in ['/home/', '/Users/', '/work/', r'C:\', 'file:///']) {
    _require(
      !raw.contains(forbidden),
      'android_model.json contains machine-specific path fragment "$forbidden"',
    );
  }
  final model = jsonDecode(raw) as Map<String, dynamic>;
  final projects = model['projects'] as Map<String, dynamic>;
  for (final entry in projects.entries) {
    final proj = entry.value as Map<String, dynamic>;
    _require(
      proj['gradle_fallback'] != true,
      'project ${entry.key} must not use gradle_fallback',
    );
  }

  final pubPackages = model['pub_packages'] as Map<String, dynamic>;
  final alpha = pubPackages['git_alpha-0.1.0'] as Map<String, dynamic>?;
  final beta = pubPackages['git_beta-0.2.0'] as Map<String, dynamic>?;
  _require(alpha != null, 'pub_packages missing git_alpha-0.1.0');
  _require(beta != null, 'pub_packages missing git_beta-0.2.0');
  _require(
    alpha!['url'] == 'ws:git_plugins.git',
    'unexpected alpha url: ${alpha['url']}',
  );
  _require(
    beta!['url'] == 'ws:git_plugins.git',
    'unexpected beta url: ${beta['url']}',
  );
  _require(alpha['path'] == 'plugins/alpha', 'unexpected alpha path');
  _require(beta['path'] == 'plugins/beta', 'unexpected beta path');
  _require(
    alpha['resolved_ref'] == beta['resolved_ref'],
    'expected shared resolved_ref',
  );
  _require(
    alpha['checkout'] == beta['checkout'],
    'expected single shared checkout key for one git repo',
  );

  final checkout = alpha['checkout'] as String;
  final ref = alpha['resolved_ref'] as String;
  final alphaProj = projects[':git_alpha'] as Map<String, dynamic>?;
  final betaProj = projects[':git_beta'] as Map<String, dynamic>?;
  _require(alphaProj != null && betaProj != null, 'missing plugin projects');
  _require(
    alphaProj!['dir'] == 'pub:git/$checkout/plugins/alpha/android',
    'unexpected :git_alpha dir: ${alphaProj['dir']}',
  );
  _require(
    betaProj!['dir'] == 'pub:git/$checkout/plugins/beta/android',
    'unexpected :git_beta dir: ${betaProj['dir']}',
  );

  final androidPlugins = (model['android_plugins'] as List<dynamic>)
      .cast<String>();
  _require(
    androidPlugins.contains('git_alpha 0.1.0 $ref'),
    'android_plugins missing git_alpha commit entry',
  );
  _require(
    androidPlugins.contains('git_beta 0.2.0 $ref'),
    'android_plugins missing git_beta commit entry',
  );
}
