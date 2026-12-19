/// Offline checker comparing `pubspec.yaml` (and workspace members /
/// `pubspec_overrides.yaml`) against `pubspec.lock` and the Dart toolchain
/// version.
library;

import 'pub_lock_spec.dart';
import 'pub_semver_constraint.dart';

/// The command printed at the end of a mismatch report.
const String pubGetCommand = 'bazel run @rules_dart//dart -- pub get';

/// Decoded contents and location metadata for a `pubspec.yaml` file.
typedef PubspecInput = ({String label, String dir, Map<String, Object?> data});

/// Inputs to [checkPubLock].
typedef PubLockCheckInput = ({
  String sdkVersion,
  String lockLabel,
  String lockDir,
  Map<String, Object?> lockData,
  PubspecInput rootPubspec,
  List<PubspecInput> workspaceMembers,
  Map<String, Object?>? rootOverrides,
  Map<String, Map<String, Object?>> memberOverrides,
});

/// Checks [input] and returns a list of human-readable differences (empty when
/// the lock agrees with the pubspec(s) and toolchain SDK version).
List<String> checkPubLock(PubLockCheckInput input) {
  final differences = <String>[];

  _checkSdksConstraint(input.lockData, input.sdkVersion, differences);

  final Object? rawPackages = input.lockData['packages'];
  if (rawPackages == null) {
    differences.add("${input.lockLabel}: missing 'packages' mapping");
    return differences;
  }
  if (rawPackages is! Map<String, Object?>) {
    differences.add("${input.lockLabel}: 'packages' is not a mapping");
    return differences;
  }
  final Map<String, Object?> lockPackages = rawPackages;

  final Map<String, Object?> effectiveRoot = _mergeOverrides(
    input.rootPubspec.data,
    input.rootOverrides,
  );
  final effectiveMembers = <PubspecInput>[
    for (final member in input.workspaceMembers)
      (
        label: member.label,
        dir: member.dir,
        data: _mergeOverrides(member.data, input.memberOverrides[member.label]),
      ),
  ];

  final workspacePackages =
      <String, ({String label, String dir, String version})>{};
  final Object? rootName = effectiveRoot['name'];
  if (rootName is String && rootName.isNotEmpty) {
    workspacePackages[rootName] = (
      label: input.rootPubspec.label,
      dir: input.rootPubspec.dir,
      version: _pubspecVersion(effectiveRoot),
    );
    if (effectiveMembers.isNotEmpty && lockPackages.containsKey(rootName)) {
      differences.add(
        '$rootName: workspace root package in ${input.rootPubspec.label} is also listed in ${input.lockLabel}',
      );
    }
  }

  for (final member in effectiveMembers) {
    final Object? resolution = member.data['resolution'];
    if (resolution != 'workspace') {
      if (resolution == null) {
        differences.add(
          'member ${member.label}: missing `resolution: workspace`',
        );
      } else {
        differences.add(
          'member ${member.label}: sets `resolution: $resolution`, not `resolution: workspace`',
        );
      }
    }
    final Object? memberName = member.data['name'];
    if (memberName is String && memberName.isNotEmpty) {
      if (lockPackages.containsKey(memberName)) {
        differences.add(
          '$memberName: workspace member ${member.label} is also listed in ${input.lockLabel}',
        );
      }
      workspacePackages[memberName] = (
        label: member.label,
        dir: member.dir,
        version: _pubspecVersion(member.data),
      );
    }
  }

  final Map<String, Object?> rootMain = _readDepSection(
    effectiveRoot,
    'dependencies',
    input.rootPubspec.label,
    differences,
  );
  final Map<String, Object?> rootDev = _readDepSection(
    effectiveRoot,
    'dev_dependencies',
    input.rootPubspec.label,
    differences,
  );
  final Map<String, ({String label, String dir, Object? raw})>
  effectiveOverrides = {};
  for (final member in effectiveMembers) {
    final Map<String, Object?> memberOvr = _readDepSection(
      member.data,
      'dependency_overrides',
      member.label,
      differences,
    );
    for (final MapEntry(:key, :value) in memberOvr.entries) {
      effectiveOverrides[key] = (
        label: member.label,
        dir: member.dir,
        raw: value,
      );
    }
  }
  final Map<String, Object?> rootOvr = _readDepSection(
    effectiveRoot,
    'dependency_overrides',
    input.rootPubspec.label,
    differences,
  );
  for (final MapEntry(:key, :value) in rootOvr.entries) {
    effectiveOverrides[key] = (
      label: input.rootPubspec.label,
      dir: input.rootPubspec.dir,
      raw: value,
    );
  }

  final memberDirectDeps = <String>{};
  final List<
    ({String name, String label, String dir, String section, Object? raw})
  >
  declarations = [];

  for (final MapEntry(:key, :value) in rootMain.entries) {
    declarations.add((
      name: key,
      label: input.rootPubspec.label,
      dir: input.rootPubspec.dir,
      section: 'dependencies',
      raw: value,
    ));
  }
  for (final MapEntry(:key, :value) in rootDev.entries) {
    declarations.add((
      name: key,
      label: input.rootPubspec.label,
      dir: input.rootPubspec.dir,
      section: 'dev_dependencies',
      raw: value,
    ));
  }
  for (final member in effectiveMembers) {
    final Map<String, Object?> memberMain = _readDepSection(
      member.data,
      'dependencies',
      member.label,
      differences,
    );
    final Map<String, Object?> memberDev = _readDepSection(
      member.data,
      'dev_dependencies',
      member.label,
      differences,
    );
    for (final MapEntry(:key, :value) in memberMain.entries) {
      memberDirectDeps.add(key);
      declarations.add((
        name: key,
        label: member.label,
        dir: member.dir,
        section: 'dependencies',
        raw: value,
      ));
    }
    for (final MapEntry(:key, :value) in memberDev.entries) {
      memberDirectDeps.add(key);
      declarations.add((
        name: key,
        label: member.label,
        dir: member.dir,
        section: 'dev_dependencies',
        raw: value,
      ));
    }
  }

  final expectedRoles = <String, String>{};

  for (final String name in effectiveOverrides.keys.toList()..sort()) {
    final ({String label, String dir, Object? raw}) ovr =
        effectiveOverrides[name]!;
    expectedRoles[name] = 'direct overridden';
    _checkDeclaredDep(
      name: name,
      pubspecLabel: ovr.label,
      pubspecDir: ovr.dir,
      section: 'dependency_overrides',
      rawSpec: ovr.raw,
      lockLabel: input.lockLabel,
      lockDir: input.lockDir,
      lockPackages: lockPackages,
      workspacePackages: workspacePackages,
      isWorkspaceAllowed: false,
      differences: differences,
    );
  }

  for (final decl in declarations) {
    if (effectiveOverrides.containsKey(decl.name)) continue;
    final bool isWorkspacePkg =
        effectiveMembers.isNotEmpty && workspacePackages.containsKey(decl.name);
    if (!isWorkspacePkg) {
      expectedRoles[decl.name] = _expectedLockRole(
        decl.name,
        rootMain: rootMain,
        rootDev: rootDev,
        memberDirectDeps: memberDirectDeps,
      );
    }
    _checkDeclaredDep(
      name: decl.name,
      pubspecLabel: decl.label,
      pubspecDir: decl.dir,
      section: decl.section,
      rawSpec: decl.raw,
      lockLabel: input.lockLabel,
      lockDir: input.lockDir,
      lockPackages: lockPackages,
      workspacePackages: workspacePackages,
      isWorkspaceAllowed: isWorkspacePkg,
      differences: differences,
    );
  }

  for (final String name in expectedRoles.keys.toList()..sort()) {
    final Object? rawEntry = lockPackages[name];
    if (rawEntry is! Map<String, Object?>) continue;
    final String expected = expectedRoles[name]!;
    final Object? actual = rawEntry['dependency'];
    if (actual != expected) {
      differences.add(
        '$name: ${input.lockLabel} has dependency "$actual", expected "$expected"',
      );
    }
  }

  for (final String name in lockPackages.keys.toList()..sort()) {
    final Object? rawEntry = lockPackages[name];
    if (rawEntry is! Map<String, Object?>) continue;
    final Object? depRole = rawEntry['dependency'];
    if (depRole == 'direct main' ||
        depRole == 'direct dev' ||
        depRole == 'direct overridden') {
      if (!expectedRoles.containsKey(name)) {
        differences.add(
          '$name: ${input.lockLabel} marks dependency "$depRole", but it is not declared in ${input.rootPubspec.label}',
        );
      }
    }
  }

  return differences;
}

/// Formats [differences] into the CLI failure message ending with
/// [pubGetCommand].
String formatPubLockFailure(List<String> differences) {
  final buffer = StringBuffer()
    ..writeln('pubspec.lock does not agree with pubspec.yaml:');
  for (final diff in differences) {
    buffer.writeln('  - $diff');
  }
  buffer
    ..writeln()
    ..write('Run: $pubGetCommand');
  return buffer.toString();
}

String _pubspecVersion(Map<String, Object?> pubspec) {
  final Object? raw = pubspec['version'];
  return raw is String && raw.isNotEmpty ? raw : '0.0.0';
}

Map<String, Object?> _mergeOverrides(
  Map<String, Object?> pubspec,
  Map<String, Object?>? overrides,
) {
  if (overrides == null || overrides.isEmpty) return pubspec;
  return {...pubspec, ...overrides};
}

Map<String, Object?> _readDepSection(
  Map<String, Object?> pubspec,
  String key,
  String label,
  List<String> differences,
) {
  final Object? section = pubspec[key];
  if (section == null) return const {};
  if (section is! Map<String, Object?>) {
    differences.add('$label: "$key" is not a mapping');
    return const {};
  }
  return section;
}

String _expectedLockRole(
  String name, {
  required Map<String, Object?> rootMain,
  required Map<String, Object?> rootDev,
  required Set<String> memberDirectDeps,
}) {
  if (rootMain.containsKey(name)) return 'direct main';
  if (rootDev.containsKey(name)) return 'direct dev';
  if (memberDirectDeps.contains(name)) return 'transitive';
  return 'direct main';
}

void _checkSdksConstraint(
  Map<String, Object?> lockData,
  String sdkVersion,
  List<String> differences,
) {
  final Object? sdks = lockData['sdks'];
  if (sdks is! Map<String, Object?>) return;
  final Object? dartConstraintRaw = sdks['dart'];
  if (dartConstraintRaw == null) return;
  if (dartConstraintRaw is! String || dartConstraintRaw.trim().isEmpty) {
    differences.add(
      'pubspec.lock: invalid sdks.dart constraint "$dartConstraintRaw"',
    );
    return;
  }
  final SemverConstraint? constraint = SemverConstraint.tryParse(
    dartConstraintRaw,
  );
  if (constraint == null) {
    differences.add(
      'pubspec.lock: cannot parse sdks.dart constraint "$dartConstraintRaw"',
    );
    return;
  }
  final Semver? parsedSdk = Semver.tryParse(sdkVersion);
  if (parsedSdk == null) {
    differences.add('toolchain Dart SDK version "$sdkVersion" is not semver');
    return;
  }
  if (!constraint.allows(parsedSdk)) {
    differences.add(
      'Dart SDK version $sdkVersion does not satisfy pubspec.lock sdks.dart constraint "$dartConstraintRaw"',
    );
  }
}

void _checkDeclaredDep({
  required String name,
  required String pubspecLabel,
  required String pubspecDir,
  required String section,
  required Object? rawSpec,
  required String lockLabel,
  required String lockDir,
  required Map<String, Object?> lockPackages,
  required Map<String, ({String label, String dir, String version})>
  workspacePackages,
  required bool isWorkspaceAllowed,
  required List<String> differences,
}) {
  final (DepSpec? spec, String? parseErr) = parseDepSpec(
    name,
    rawSpec,
    pubspecDir: pubspecDir,
    lockDir: lockDir,
  );
  if (parseErr != null || spec == null) {
    differences.add('$name in $pubspecLabel ($section): $parseErr');
    return;
  }

  if (isWorkspaceAllowed) {
    final ({String label, String dir, String version}) member =
        workspacePackages[name]!;
    _checkWorkspaceMemberDep(
      name: name,
      pubspecLabel: pubspecLabel,
      section: section,
      spec: spec,
      member: member,
      lockDir: lockDir,
      differences: differences,
    );
    return;
  }

  final Object? rawLockEntry = lockPackages[name];
  if (rawLockEntry == null) {
    differences.add(
      '$name: declared in $pubspecLabel ($section) but missing from $lockLabel',
    );
    return;
  }
  if (rawLockEntry is! Map<String, Object?>) {
    differences.add('$name: entry in $lockLabel is not a mapping');
    return;
  }

  final Object? lockSource = rawLockEntry['source'];
  final Object? lockVersionRaw = rawLockEntry['version'];
  final Map<String, Object?> lockDesc = _normalizeLockDescription(
    rawLockEntry['description'],
  );

  switch (spec) {
    case HostedDepSpec():
      if (lockSource != 'hosted') {
        differences.add(
          '$name: $pubspecLabel ($section) expects source "hosted", but $lockLabel has "$lockSource"',
        );
        return;
      }
      final String lockUrl = normalizeHostedUrl(
        (lockDesc['url'] as String?) ?? 'https://pub.dev',
      );
      if (lockUrl != spec.url) {
        differences.add(
          '$name: $pubspecLabel ($section) expects hosted url "${spec.url}", but $lockLabel has "$lockUrl"',
        );
      }
      final String lockName = (lockDesc['name'] as String?) ?? name;
      if (lockName != spec.hostedName) {
        differences.add(
          '$name: $pubspecLabel ($section) expects hosted package "${spec.hostedName}", but $lockLabel has "$lockName"',
        );
      }
      _checkConstraint(
        name: name,
        pubspecLabel: pubspecLabel,
        lockLabel: lockLabel,
        constraintText: spec.constraint,
        lockedVersionText: lockVersionRaw,
        differences: differences,
      );
    case GitDepSpec():
      if (lockSource != 'git') {
        differences.add(
          '$name: $pubspecLabel ($section) expects source "git", but $lockLabel has "$lockSource"',
        );
        return;
      }
      final String lockUrl = (lockDesc['url'] as String?) ?? '';
      if (lockUrl != spec.url) {
        differences.add(
          '$name: $pubspecLabel ($section) expects git url "${spec.url}", but $lockLabel has "$lockUrl"',
        );
      }
      final String lockRef = lockDesc['ref'] as String? ?? '';
      if (spec.ref != null) {
        if (lockRef != spec.ref) {
          differences.add(
            '$name: $pubspecLabel ($section) expects git ref "${spec.ref}", but $lockLabel has "$lockRef"',
          );
        }
      } else if (lockRef.isNotEmpty && lockRef != 'HEAD') {
        differences.add(
          '$name: $pubspecLabel ($section) specifies no git ref, but $lockLabel pins ref "$lockRef"',
        );
      }
      final String lockPath = normalizeGitPath(lockDesc['path'] as String?);
      if (lockPath != spec.path) {
        differences.add(
          '$name: $pubspecLabel ($section) expects git path "${spec.path}", but $lockLabel has "$lockPath"',
        );
      }
      if (spec.constraint != 'any') {
        _checkConstraint(
          name: name,
          pubspecLabel: pubspecLabel,
          lockLabel: lockLabel,
          constraintText: spec.constraint,
          lockedVersionText: lockVersionRaw,
          differences: differences,
        );
      }
    case PathDepSpec():
      if (lockSource != 'path') {
        differences.add(
          '$name: $pubspecLabel ($section) expects source "path", but $lockLabel has "$lockSource"',
        );
        return;
      }
      final String lockPathRaw = (lockDesc['path'] as String?) ?? '';
      final Object? relRaw = lockDesc['relative'];
      final bool lockRelative = relRaw == true || relRaw == 'true';
      if (spec.isAbsolute) {
        if (lockRelative) {
          differences.add(
            '$name: $pubspecLabel ($section) expects an absolute path "${spec.path}", but $lockLabel is relative ("$lockPathRaw")',
          );
        } else {
          final String normLockPath = normalizeAbsoluteDepPath(
            lockPathRaw.replaceAll(r'\', '/'),
          );
          if (normLockPath != spec.path) {
            differences.add(
              '$name: $pubspecLabel ($section) expects path "${spec.path}", but $lockLabel has "$normLockPath"',
            );
          }
        }
      } else {
        if (!lockRelative) {
          differences.add(
            '$name: $pubspecLabel ($section) expects relative path "${spec.path}", but $lockLabel is absolute ("$lockPathRaw")',
          );
        } else {
          final String normLockPath = normalizeDepPath(
            lockPathRaw,
            fromDir: lockDir,
            relativeToDir: lockDir,
          );
          if (normLockPath != spec.path) {
            differences.add(
              '$name: $pubspecLabel ($section) expects path "${spec.path}", but $lockLabel has "$normLockPath"',
            );
          }
        }
      }
      if (spec.constraint != 'any') {
        _checkConstraint(
          name: name,
          pubspecLabel: pubspecLabel,
          lockLabel: lockLabel,
          constraintText: spec.constraint,
          lockedVersionText: lockVersionRaw,
          differences: differences,
        );
      }
    case SdkDepSpec():
      if (lockSource != 'sdk') {
        differences.add(
          '$name: $pubspecLabel ($section) expects source "sdk", but $lockLabel has "$lockSource"',
        );
        return;
      }
      final String lockSdk = (lockDesc['name'] as String?) ?? '';
      if (lockSdk != spec.sdk) {
        differences.add(
          '$name: $pubspecLabel ($section) expects sdk "${spec.sdk}", but $lockLabel has "$lockSdk"',
        );
      }
      if (spec.constraint != 'any') {
        _checkConstraint(
          name: name,
          pubspecLabel: pubspecLabel,
          lockLabel: lockLabel,
          constraintText: spec.constraint,
          lockedVersionText: lockVersionRaw,
          differences: differences,
        );
      }
  }
}

void _checkWorkspaceMemberDep({
  required String name,
  required String pubspecLabel,
  required String section,
  required DepSpec spec,
  required ({String label, String dir, String version}) member,
  required String lockDir,
  required List<String> differences,
}) {
  switch (spec) {
    case HostedDepSpec():
      _checkConstraint(
        name: name,
        pubspecLabel: pubspecLabel,
        lockLabel: member.label,
        constraintText: spec.constraint,
        lockedVersionText: member.version,
        differences: differences,
      );
    case PathDepSpec():
      final String memberLockPath = normalizeDepPath(
        '.',
        fromDir: member.dir,
        relativeToDir: lockDir,
      );
      if (spec.isAbsolute || spec.path != memberLockPath) {
        differences.add(
          '$name: $pubspecLabel ($section) points path "${spec.path}", which does not match workspace member ${member.label} at "$memberLockPath"',
        );
      }
      if (spec.constraint != 'any') {
        _checkConstraint(
          name: name,
          pubspecLabel: pubspecLabel,
          lockLabel: member.label,
          constraintText: spec.constraint,
          lockedVersionText: member.version,
          differences: differences,
        );
      }
    case GitDepSpec() || SdkDepSpec():
      differences.add(
        '$name: $pubspecLabel ($section) declares non-workspace source for workspace package ${member.label}',
      );
  }
}

void _checkConstraint({
  required String name,
  required String pubspecLabel,
  required String lockLabel,
  required String constraintText,
  required Object? lockedVersionText,
  required List<String> differences,
}) {
  final SemverConstraint? constraint = SemverConstraint.tryParse(
    constraintText,
  );
  if (constraint == null) {
    differences.add(
      '$name: invalid constraint "$constraintText" in $pubspecLabel',
    );
    return;
  }
  if (lockedVersionText is! String) {
    differences.add(
      '$name: $lockLabel has non-string version "$lockedVersionText"',
    );
    return;
  }
  final Semver? locked = Semver.tryParse(lockedVersionText);
  if (locked == null) {
    differences.add(
      '$name: $lockLabel has invalid version "$lockedVersionText"',
    );
    return;
  }
  if (!constraint.allows(locked)) {
    differences.add(
      '$name: locked version $lockedVersionText in $lockLabel does not satisfy constraint "$constraintText" in $pubspecLabel',
    );
  }
}

Map<String, Object?> _normalizeLockDescription(Object? raw) {
  if (raw is Map<String, Object?>) return raw;
  if (raw is String) return {'name': raw};
  return const {};
}
