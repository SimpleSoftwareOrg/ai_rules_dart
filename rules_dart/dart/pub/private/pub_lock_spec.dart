/// Parsing and normalization of declared `pubspec.yaml` dependency specs.
library;

/// Normalizes a hosted pub repository URL (trims trailing slashes, lowercases
/// scheme and host).
String normalizeHostedUrl(String raw) {
  String trimmed = raw.trim();
  while (trimmed.endsWith('/') && trimmed.length > 1) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  final Uri? uri = Uri.tryParse(trimmed);
  if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
    var normalized = uri.toString();
    while (normalized.endsWith('/') && normalized.length > 1) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }
  return trimmed;
}

/// Resolves [declaredPath] written inside [fromDir] to a path relative to
/// [relativeToDir] (or an absolute normalized POSIX path when [declaredPath] is
/// absolute).
String normalizeDepPath(
  String declaredPath, {
  required String fromDir,
  required String relativeToDir,
}) {
  final String slashPath = declaredPath.replaceAll(r'\', '/');
  if (isAbsoluteDepPath(slashPath)) {
    return normalizeAbsoluteDepPath(slashPath);
  }
  final List<String> prefix = _relativeSegments(relativeToDir, fromDir);
  final List<String> combined = normalizeRelativeSegments([
    ...prefix,
    ...slashPath.split('/'),
  ]);
  return combined.isEmpty ? '.' : combined.join('/');
}

/// Normalizes a git `path` subdirectory (`null`, empty, and `./` become `.`).
String normalizeGitPath(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '.';
  final List<String> parts = normalizeRelativeSegments(
    raw.trim().replaceAll(r'\', '/').split('/'),
  );
  return parts.isEmpty ? '.' : parts.join('/');
}

/// Returns whether [p] (forward-slashed) is an absolute POSIX or Windows path.
bool isAbsoluteDepPath(String p) {
  if (p.startsWith('/') || p.startsWith(r'\')) return true;
  if (p.length >= 2 && p[1] == ':') {
    final int code = p.codeUnitAt(0);
    return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
  }
  return false;
}

/// Normalizes an absolute POSIX or Windows path (collapsing `.` and `..`).
String normalizeAbsoluteDepPath(String p) {
  final String prefix = p.length >= 2 && p[1] == ':'
      ? p.substring(0, p.length >= 3 && p[2] == '/' ? 3 : 2)
      : '/';
  final String rest = p.substring(prefix.length);
  final out = <String>[];
  for (final String seg in rest.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else {
      out.add(seg);
    }
  }
  return '$prefix${out.join('/')}';
}

/// Collapses `.`, empty segments, and interior `..` segments.
List<String> normalizeRelativeSegments(List<String> segments) {
  final out = <String>[];
  for (final seg in segments) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (out.isNotEmpty && out.last != '..') {
        out.removeLast();
      } else {
        out.add('..');
      }
    } else {
      out.add(seg);
    }
  }
  return out;
}

/// Parsed dependency declaration from `pubspec.yaml`.
sealed class DepSpec;

/// A hosted pub repository dependency (`https://pub.dev` or custom server).
final class HostedDepSpec extends DepSpec {
  /// Creates a hosted dependency specification.
  HostedDepSpec({
    required this.url,
    required this.hostedName,
    required this.constraint,
  });

  /// Normalized hosted repository URL.
  final String url;

  /// Package name on the hosted repository.
  final String hostedName;

  /// Version constraint string (`"any"` when omitted).
  final String constraint;
}

/// A git repository dependency (`url`, optional `ref`, normalized `path`).
final class GitDepSpec extends DepSpec {
  /// Creates a git dependency specification.
  GitDepSpec({
    required this.url,
    required this.ref,
    required this.path,
    required this.constraint,
  });

  /// Git repository URL.
  final String url;

  /// Optional git ref (`null` when omitted in `pubspec.yaml`).
  final String? ref;

  /// Normalized subdirectory path inside the repository (`"."` for root).
  final String path;

  /// Version constraint string (`"any"` when omitted).
  final String constraint;
}

/// A local filesystem path dependency.
final class PathDepSpec extends DepSpec {
  /// Creates a path dependency specification.
  PathDepSpec({
    required this.path,
    required this.isAbsolute,
    required this.constraint,
  });

  /// Normalized path (relative to `pubspec.lock`'s directory, or absolute).
  final String path;

  /// Whether the declared path was absolute.
  final bool isAbsolute;

  /// Version constraint string (`"any"` when omitted).
  final String constraint;
}

/// An SDK-provided dependency (`sdk: flutter`, etc.).
final class SdkDepSpec extends DepSpec {
  /// Creates an SDK dependency specification.
  SdkDepSpec({required this.sdk, required this.constraint});

  /// SDK identifier (e.g. `"flutter"`).
  final String sdk;

  /// Version constraint string (`"any"` when omitted).
  final String constraint;
}

/// Parses a raw YAML dependency entry [raw] for package [name] declared in
/// [pubspecDir], normalizing relative paths to [lockDir].
(DepSpec?, String?) parseDepSpec(
  String name,
  Object? raw, {
  required String pubspecDir,
  required String lockDir,
}) {
  if (raw == null) {
    return (
      HostedDepSpec(
        url: 'https://pub.dev',
        hostedName: name,
        constraint: 'any',
      ),
      null,
    );
  }
  if (raw is String) {
    return (
      HostedDepSpec(url: 'https://pub.dev', hostedName: name, constraint: raw),
      null,
    );
  }
  if (raw is! Map<String, Object?>) {
    return (null, 'invalid dependency specification "$raw"');
  }

  final Object? rawVersion = raw['version'];
  if (rawVersion != null && rawVersion is! String) {
    return (null, 'invalid version constraint "$rawVersion"');
  }
  final String constraint = rawVersion is String && rawVersion.trim().isNotEmpty
      ? rawVersion
      : 'any';

  final sourceKeys = [
    if (raw.containsKey('git')) 'git',
    if (raw.containsKey('path')) 'path',
    if (raw.containsKey('sdk')) 'sdk',
  ];
  if (sourceKeys.length > 1) {
    return (
      null,
      'dependency specifies multiple sources: ${sourceKeys.join(', ')}',
    );
  }

  if (raw.containsKey('git')) {
    return _parseGitSpec(raw['git'], constraint);
  }
  if (raw.containsKey('path')) {
    return _parsePathSpec(
      raw['path'],
      constraint,
      pubspecDir: pubspecDir,
      lockDir: lockDir,
    );
  }
  if (raw.containsKey('sdk')) {
    final Object? sdkRaw = raw['sdk'];
    if (sdkRaw is! String || sdkRaw.isEmpty) {
      return (null, 'sdk dependency is missing "sdk"');
    }
    return (SdkDepSpec(sdk: sdkRaw, constraint: constraint), null);
  }

  return _parseHostedSpec(name, raw['hosted'], constraint);
}

(DepSpec?, String?) _parseGitSpec(Object? gitRaw, String constraint) {
  if (gitRaw is String) {
    return (
      GitDepSpec(url: gitRaw, ref: null, path: '.', constraint: constraint),
      null,
    );
  }
  if (gitRaw is! Map<String, Object?>) {
    return (null, 'invalid git dependency specification "$gitRaw"');
  }
  final Object? url = gitRaw['url'];
  if (url is! String || url.isEmpty) {
    return (null, 'git dependency is missing "url"');
  }
  final Object? ref = gitRaw['ref'];
  if (ref != null && ref is! String) {
    return (null, 'git dependency has non-string "ref"');
  }
  final Object? subPath = gitRaw['path'];
  if (subPath != null && subPath is! String) {
    return (null, 'git dependency has non-string "path"');
  }
  return (
    GitDepSpec(
      url: url,
      ref: (ref as String?)?.isNotEmpty == true ? ref : null,
      path: normalizeGitPath(subPath as String?),
      constraint: constraint,
    ),
    null,
  );
}

(DepSpec?, String?) _parsePathSpec(
  Object? pathRaw,
  String constraint, {
  required String pubspecDir,
  required String lockDir,
}) {
  if (pathRaw is! String || pathRaw.isEmpty) {
    return (null, 'path dependency is missing "path"');
  }
  final String slashPath = pathRaw.replaceAll(r'\', '/');
  return (
    PathDepSpec(
      path: normalizeDepPath(
        pathRaw,
        fromDir: pubspecDir,
        relativeToDir: lockDir,
      ),
      isAbsolute: isAbsoluteDepPath(slashPath),
      constraint: constraint,
    ),
    null,
  );
}

(DepSpec?, String?) _parseHostedSpec(
  String name,
  Object? hostedRaw,
  String constraint,
) {
  if (hostedRaw == null) {
    return (
      HostedDepSpec(
        url: 'https://pub.dev',
        hostedName: name,
        constraint: constraint,
      ),
      null,
    );
  }
  if (hostedRaw is String) {
    return (
      HostedDepSpec(
        url: normalizeHostedUrl(hostedRaw),
        hostedName: name,
        constraint: constraint,
      ),
      null,
    );
  }
  if (hostedRaw is Map<String, Object?>) {
    final Object? url = hostedRaw['url'];
    final Object? hostedName = hostedRaw['name'];
    if (url != null && url is! String) {
      return (null, 'hosted dependency has non-string "url"');
    }
    if (hostedName != null && hostedName is! String) {
      return (null, 'hosted dependency has non-string "name"');
    }
    return (
      HostedDepSpec(
        url: normalizeHostedUrl((url as String?) ?? 'https://pub.dev'),
        hostedName: (hostedName as String?) ?? name,
        constraint: constraint,
      ),
      null,
    );
  }
  return (null, 'invalid hosted specification "$hostedRaw"');
}

List<String> _splitDirSegments(String dir) => [
  for (final String seg in dir.replaceAll(r'\', '/').split('/'))
    if (seg.isNotEmpty && seg != '.') seg,
];

List<String> _relativeSegments(String fromDir, String toDir) {
  final List<String> fromParts = _splitDirSegments(fromDir);
  final List<String> toParts = _splitDirSegments(toDir);
  var common = 0;
  while (common < fromParts.length &&
      common < toParts.length &&
      fromParts[common] == toParts[common]) {
    common++;
  }
  return [
    for (var i = common; i < fromParts.length; i++) '..',
    ...toParts.sublist(common),
  ];
}
