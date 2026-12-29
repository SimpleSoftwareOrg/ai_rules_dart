/// Checks an iOS `.ipa`, `.zip`, or `.app` bundle and its source assets for
/// App Store release mistakes (template icons, template launch images,
/// `com.example` bundle IDs, and missing Info.plist store metadata).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

import 'plist_parse.dart';
import 'sha256.dart';
import 'zip_reader.dart';

/// Supported `allow` tokens that suppress individual store checks.
const Set<String> knownStoreCheckAllows = <String>{
  'app_icon',
  'bundle_id',
  'display_name',
  'icon_size',
  'launch_image',
  'minimum_os_version',
  'version',
};

/// SHA-256 digests of Flutter SDK template `AppIcon.appiconset` PNGs across
/// Flutter 2.x and 3.x template generations.
const Set<String> templateAppIconSha256 = <String>{
  // Flutter 3.x template (`flutter_tools/templates/module/ios/host_app_ephemeral`
  // and `flutter create` on Flutter 3.44 / 3.47 / 3.50).
  '7770183009e914112de7d8ef1d235a6a30c5834424858e0d2f8253f6b8d31926',
  'cab10a0d391ec5bc09ef50ce49e8ad401cee7ef03707ec0923a222c5c2b3d212',
  'b9ad02cf6576a04d1b6806ac02a2431481b448dd0c2e505ce25842d1f7c4730b',
  'c6e6d3b215ae744a9c391f4c4d44157eff5e739d6ad6c39f9bfa5df66dddd267',
  '5dee24dc104ac76dc162e42ae0beb163d426bf365562ee28ba7b3ad368559a60',
  'a9b21eb6f4271385655a8771f76e29eef8c1107d7879cbcfc567e6619d1f716a',
  'e677d701ffe4af7bc2935098d6b3984cc9ab7ace573e6900955a5535b12410cf',
  '7c61c42fc7b657d9cf314d32a4ec458f0647c3aaf360be1b9377857266ec2499',
  '19be171481dc71a0b2803ebcd01dd8b0c5fd5778dee34c0a3cabc948c225f24e',
  '4209a49e44a92ec40a327d3455eb1b1c153ee83d75de1c2be0a12ab18b2ff9de',
  '836c918cb613249eba0483a6b02fa3df3c1c0a89a315ee4d3b88509b83c7ab73',
  '41c7d42f6e61f8fe7f30b1ffa2256aecbc9682be06d18c4a3062043e1a2e547c',
  '5d7e5bdf01b93802bc973345b3a78c038907147625035952a08a115a563b7f81',
  // Earlier Flutter template generation (older `flutter create` apps).
  'b5792ca06f48a431d4379aba2160bd5de92339fc64c6a0d3417aa359634cd905',
  '5925dab509451f9ecbb12ce8a625f9d4c104718ee20caff8b1b51032d1cd8946',
  'c4d9a284c12301d0f50e248ec53ed51a19a10147b774b23308399250b0d44c55',
  'bf97f9d3233f33e1389b09f7b8add53741300cb834d6c7a5ca32cbed363a4fb2',
  '285442f69a06b45d9d79df80321815b546473548a37b78819b68959c7b8ed237',
  '2ab64af8ac727ea99c6ab9eaff847f46fbf2a9a0a78a0abcbf3180f3851645b4',
  '9dca09f4e5ed5684d3c4dff41f4e8b7cb864b438172d72be069315fa362930f9',
  'd5ad04de321ef37cacc5a7b960afcce71bdcb96fa020c48249c1545dd1a0f497',
  '809abfe75c440770c13c4e2e46d09603c22053e9d4e0e2275dcb9c1dcfbb2c75',
  '3db08cb79e7b01b9e81f956e3a0ae10148d0fafde3ea7aa70048df905aa52cfd',
  '23c13d463f5dca5c1f14a14934003601c29f1218fd461016d8a22cef579a665f',
  '6db7726530d71d3f52cb59793eb691313baa04796e129e1e043c0a58a1bffd2f',
  'cee565f5e62116569b64980b209fd5ca4b3d3739011f5343250b33a1a2c6eb65',
};

/// SHA-256 digests of Flutter SDK template `LaunchImage.imageset` PNGs.
const Set<String> templateLaunchImageSha256 = <String>{
  '93ae7d494fad0fb30cbf3ae746a39c4bc7a0f8bbf87fbb587a3f3c01f3c5ce20',
};

/// Inputs to [runStoreChecks], after resolving runfiles paths.
class StoreCheckConfig {
  /// Creates a store-check configuration.
  const StoreCheckConfig({
    required this.appLabel,
    required this.allow,
    required this.bundlePaths,
    required this.appIconPaths,
    required this.launchImagePaths,
    required this.versionFilePaths,
    required this.hasExplicitVersion,
    this.refusal = '',
  });

  /// Label of the app target under test.
  final String appLabel;

  /// Allowed check overrides (`allow` attribute).
  final Set<String> allow;

  /// Built `.ipa`, `.zip`, or `.app` paths.
  final List<String> bundlePaths;

  /// Source `app_icons` files (`AppIcon.appiconset/*.png`, `Contents.json`).
  final List<String> appIconPaths;

  /// Source `LaunchImage.imageset` files.
  final List<String> launchImagePaths;

  /// `FlutterApplicationInfo.version_file` paths, when the app uses
  /// `flutter_apple_bundle_version`.
  final List<String> versionFilePaths;

  /// Whether an explicit `version` target (`apple_bundle_version`) was passed.
  final bool hasExplicitVersion;

  /// Why the app under test can never go to the store, or empty.
  final String refusal;
}

/// Outcome of [runStoreChecks].
class StoreCheckResult {
  /// Creates a store-check result.
  const StoreCheckResult({
    required this.errors,
    required this.warnings,
    required this.summary,
  });

  /// Failing problems (one line per problem).
  final List<String> errors;

  /// Non-failing warning lines.
  final List<String> warnings;

  /// Summary line on success.
  final String summary;

  /// Whether all required checks passed.
  bool get ok => errors.isEmpty;
}

/// Lowercase hex SHA-256 digest of [bytes].
String sha256Hex(List<int> bytes) => sha256(
  bytes,
).map((int b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Pixel dimensions parsed from a PNG IHDR chunk, or `null` when invalid.
({int width, int height})? readPngDimensions(Uint8List bytes) {
  const pngMagic = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < 24) return null;
  for (var i = 0; i < pngMagic.length; i++) {
    if (bytes[i] != pngMagic[i]) return null;
  }
  final bd = ByteData.sublistView(bytes);
  return (
    width: bd.getUint32(16),
    height: bd.getUint32(20),
  );
}

String _unescapeXml(String text) => text
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String? _scalarXmlElementValue(String rawXml) {
  final String trimmed = rawXml.trim();
  if (trimmed == '<true/>' || trimmed == '<true />') return 'true';
  if (trimmed == '<false/>' || trimmed == '<false />') return 'false';
  for (final tag in const <String>['string', 'integer', 'real']) {
    if (trimmed == '<$tag/>' || trimmed == '<$tag />') return '';
    final open = '<$tag>';
    final close = '</$tag>';
    if (trimmed.startsWith(open) && trimmed.endsWith(close)) {
      return _unescapeXml(
        trimmed.substring(open.length, trimmed.length - close.length),
      );
    }
  }
  return null;
}

int _readBigEndianInt(Uint8List bytes, int offset, int length) {
  var value = 0;
  for (var i = 0; i < length; i++) {
    value = (value << 8) | bytes[offset + i];
  }
  return value;
}

({int value, int nextOffset}) _readBplistIntObject(
  Uint8List bytes,
  int offset,
) {
  final int marker = bytes[offset];
  if ((marker & 0xF0) != 0x10) {
    throw const FormatException('Expected binary plist integer length.');
  }
  final int byteCount = 1 << (marker & 0x0F);
  return (
    value: _readBigEndianInt(bytes, offset + 1, byteCount),
    nextOffset: offset + 1 + byteCount,
  );
}

({int count, int dataOffset}) _readBplistCount(
  Uint8List bytes,
  int offset,
  int lowNibble,
) {
  if (lowNibble != 0x0F) {
    return (count: lowNibble, dataOffset: offset + 1);
  }
  final ({int nextOffset, int value}) lengthInfo = _readBplistIntObject(
    bytes,
    offset + 1,
  );
  return (count: lengthInfo.value, dataOffset: lengthInfo.nextOffset);
}

String? _readBplistScalar(
  Uint8List bytes,
  List<int> offsets,
  int objectIndex,
  String source,
) {
  if (objectIndex < 0 || objectIndex >= offsets.length) {
    throw FormatException('Invalid object reference $objectIndex in $source.');
  }
  final int offset = offsets[objectIndex];
  if (offset < 8 || offset >= bytes.length) {
    throw FormatException('Invalid object offset $offset in $source.');
  }
  final int marker = bytes[offset];
  final int kind = marker & 0xF0;
  final int info = marker & 0x0F;
  if (marker == 0x08) return 'false';
  if (marker == 0x09) return 'true';
  if (kind == 0x10) {
    return '${_readBplistIntObject(bytes, offset).value}';
  }
  if (kind == 0x20) {
    final int byteCount = 1 << info;
    final bd = ByteData.sublistView(bytes, offset + 1, offset + 1 + byteCount);
    if (byteCount == 4) return '${bd.getFloat32(0)}';
    if (byteCount == 8) return '${bd.getFloat64(0)}';
    return null;
  }
  if (kind == 0x50) {
    final ({int count, int dataOffset}) len = _readBplistCount(
      bytes,
      offset,
      info,
    );
    return latin1.decode(
      Uint8List.sublistView(bytes, len.dataOffset, len.dataOffset + len.count),
    );
  }
  if (kind == 0x60) {
    final ({int count, int dataOffset}) len = _readBplistCount(
      bytes,
      offset,
      info,
    );
    final units = Uint16List(len.count);
    final bd = ByteData.sublistView(bytes);
    for (var i = 0; i < len.count; i++) {
      units[i] = bd.getUint16(len.dataOffset + i * 2);
    }
    return String.fromCharCodes(units);
  }
  return null;
}

Map<String, String> _parseBinaryPlistDict(Uint8List bytes, String source) {
  if (bytes.length < 40) {
    throw FormatException('Truncated binary plist $source.');
  }
  final String header = latin1.decode(bytes.sublist(0, 8));
  if (!header.startsWith('bplist0')) {
    throw FormatException('Unsupported binary plist header "$header".');
  }
  final int trailer = bytes.length - 32;
  final int offsetIntSize = bytes[trailer + 6];
  final int objectRefSize = bytes[trailer + 7];
  final bd = ByteData.sublistView(bytes);
  final int numObjects = bd.getUint64(trailer + 8);
  final int topObject = bd.getUint64(trailer + 16);
  final int offsetTableOffset = bd.getUint64(trailer + 24);
  if (offsetTableOffset + numObjects * offsetIntSize > trailer) {
    throw FormatException('Malformed binary plist offset table in $source.');
  }
  final offsets = <int>[
    for (var i = 0; i < numObjects; i++)
      _readBigEndianInt(
        bytes,
        offsetTableOffset + i * offsetIntSize,
        offsetIntSize,
      ),
  ];
  final int rootOffset = offsets[topObject];
  final int rootMarker = bytes[rootOffset];
  if ((rootMarker & 0xF0) != 0xD0) {
    throw FormatException('Root object of $source is not a plist dictionary.');
  }
  final ({int count, int dataOffset}) dictInfo = _readBplistCount(
    bytes,
    rootOffset,
    rootMarker & 0x0F,
  );
  final result = <String, String>{};
  for (var i = 0; i < dictInfo.count; i++) {
    final int keyRef = _readBigEndianInt(
      bytes,
      dictInfo.dataOffset + i * objectRefSize,
      objectRefSize,
    );
    final int valRef = _readBigEndianInt(
      bytes,
      dictInfo.dataOffset + (dictInfo.count + i) * objectRefSize,
      objectRefSize,
    );
    final String? key = _readBplistScalar(bytes, offsets, keyRef, source);
    final String? val = _readBplistScalar(bytes, offsets, valRef, source);
    if (key != null && val != null) {
      result[key] = val;
    }
  }
  return result;
}

/// Parses scalar top-level dictionary entries from XML or `bplist00` [bytes].
Map<String, String> readInfoPlist(Uint8List bytes, {required String source}) {
  if (bytes.length >= 6 &&
      bytes[0] == 0x62 &&
      bytes[1] == 0x70 &&
      bytes[2] == 0x6C &&
      bytes[3] == 0x69 &&
      bytes[4] == 0x73 &&
      bytes[5] == 0x74) {
    return _parseBinaryPlistDict(bytes, source);
  }
  final String xml = utf8.decode(bytes);
  final List<PlistEntry> entries = parsePlistEntries(xml, source: source);
  final values = <String, String>{};
  for (final entry in entries) {
    final String? value = _scalarXmlElementValue(entry.rawValue);
    if (value != null) {
      values[entry.key] = value;
    }
  }
  return values;
}

bool _isBundleInfoPlistPath(String entryPath) {
  final List<String> parts = entryPath.split('/')
    ..removeWhere((String p) => p.isEmpty);
  if (parts.length == 2 &&
      parts[0].endsWith('.app') &&
      parts[1] == 'Info.plist') {
    return true;
  }
  if (parts.length == 3 &&
      parts[0] == 'Payload' &&
      parts[1].endsWith('.app') &&
      parts[2] == 'Info.plist') {
    return true;
  }
  return false;
}

/// Reads raw `Info.plist` bytes from an `.ipa`/`.zip` archive or `.app` folder.
({Uint8List bytes, String source}) readInfoPlistFromBundle(String bundlePath) {
  if (FileSystemEntity.isDirectorySync(bundlePath)) {
    final direct = File('$bundlePath/Info.plist');
    if (direct.existsSync()) {
      return (bytes: direct.readAsBytesSync(), source: direct.path);
    }
    final List<Directory> appDirs = Directory(bundlePath)
        .listSync()
        .whereType<Directory>()
        .where(
          (Directory d) =>
              d.path.endsWith('.app') &&
              File('${d.path}/Info.plist').existsSync(),
        )
        .toList();
    if (appDirs.length == 1) {
      final plist = File('${appDirs.single.path}/Info.plist');
      return (bytes: plist.readAsBytesSync(), source: plist.path);
    }
    throw FormatException(
      'Expected Info.plist inside "$bundlePath" or a single *.app directory.',
    );
  }

  final file = File(bundlePath);
  if (!file.existsSync()) {
    throw FormatException('iOS bundle "$bundlePath" does not exist.');
  }
  final Uint8List zipBytes = file.readAsBytesSync();
  final List<ZipRawEntry> matches = readZipRawEntries(
    zipBytes,
  ).where((ZipRawEntry e) => _isBundleInfoPlistPath(e.path)).toList();
  if (matches.isEmpty) {
    throw FormatException(
      'Archive "$bundlePath" does not contain Payload/<App>.app/Info.plist '
      'or <App>.app/Info.plist.',
    );
  }
  if (matches.length > 1) {
    throw FormatException(
      'Archive "$bundlePath" contains multiple app Info.plist entries: '
      '${matches.map((ZipRawEntry e) => e.path).join(', ')}.',
    );
  }
  final ZipRawEntry entry = matches.single;
  final plistBytes = entry.method == 0
      ? Uint8List.fromList(entry.rawData)
      : Uint8List.fromList(ZLibCodec(raw: true).decode(entry.rawData));
  return (bytes: plistBytes, source: '$bundlePath!/${entry.path}');
}

String _basename(String path) {
  final int slash = path.lastIndexOf('/');
  return slash < 0 ? path : path.substring(slash + 1);
}

String _dirname(String path) {
  final int slash = path.lastIndexOf('/');
  return slash < 0 ? '' : path.substring(0, slash);
}

bool _hasOwnVersionFromFiles(List<String> versionFilePaths) {
  for (final path in versionFilePaths) {
    final Object? decoded = json.decode(File(path).readAsStringSync());
    if (decoded is Map<String, Object?>) {
      final String buildName = '${decoded['build_name'] ?? ''}'.trim();
      final String buildNumber = '${decoded['build_number'] ?? ''}'.trim();
      if (buildName.isNotEmpty || buildNumber.isNotEmpty) {
        return true;
      }
    }
  }
  return false;
}

void _checkPlistSettings({
  required Map<String, String> plist,
  required Set<String> allow,
  required bool hasOwnVersion,
  required List<String> errors,
  required List<String> warnings,
}) {
  if (!allow.contains('bundle_id')) {
    final String bundleId = (plist['CFBundleIdentifier'] ?? '').trim();
    if (bundleId.isEmpty) {
      errors.add(
        'ERROR: Info.plist is missing CFBundleIdentifier; set `bundle_id` on '
        'flutter_ios_app.',
      );
    } else if (bundleId.startsWith('com.example')) {
      errors.add(
        'ERROR: Info.plist CFBundleIdentifier "$bundleId" starts with '
        '"com.example"; set `bundle_id` on flutter_ios_app to your own '
        'reverse-domain identifier.',
      );
    }
  }

  if (!allow.contains('display_name')) {
    final String displayName =
        (plist['CFBundleDisplayName'] ?? plist['CFBundleName'] ?? '').trim();
    if (displayName.isEmpty) {
      errors.add(
        'ERROR: Info.plist is missing CFBundleDisplayName / CFBundleName; set '
        '`app_name` on flutter_ios_app or CFBundleDisplayName in Info.plist.',
      );
    }
  }

  if (!allow.contains('version')) {
    final String shortVersion = (plist['CFBundleShortVersionString'] ?? '')
        .trim();
    final String buildNumber = (plist['CFBundleVersion'] ?? '').trim();
    if (shortVersion.isEmpty) {
      errors.add(
        'ERROR: Info.plist is missing CFBundleShortVersionString; set '
        '`version:` in pubspec.yaml or pass `version` on flutter_ios_app.',
      );
    }
    if (buildNumber.isEmpty) {
      errors.add(
        'ERROR: Info.plist is missing CFBundleVersion; set `version:` in '
        'pubspec.yaml (for example 1.0.0+1) or pass `version` on '
        'flutter_ios_app.',
      );
    }
    if (shortVersion == '1.0' && buildNumber == '1.0' && !hasOwnVersion) {
      warnings.add(
        'WARNING: Info.plist uses the default version "1.0" with no own '
        'version set; set `version:` in pubspec.yaml or pass `version` on '
        'flutter_ios_app.',
      );
    }
  }

  if (!allow.contains('minimum_os_version')) {
    final String minOs = (plist['MinimumOSVersion'] ?? '').trim();
    if (minOs.isEmpty) {
      errors.add(
        'ERROR: Info.plist is missing MinimumOSVersion; set '
        '`minimum_os_version` on flutter_ios_app or flutter_application.',
      );
    }
  }
}

void _checkAppIcons({
  required List<String> appIconPaths,
  required Set<String> allow,
  required List<String> errors,
}) {
  final bool checkTemplate = !allow.contains('app_icon');
  final bool checkSize =
      !allow.contains('icon_size') && !allow.contains('app_icon');
  if (!checkTemplate && !checkSize) return;

  if (appIconPaths.isEmpty) {
    if (checkTemplate) {
      errors.add(
        'ERROR: No app icon files found; add '
        'ios/Runner/Assets.xcassets/AppIcon.appiconset icons or set '
        '`app_icons` on flutter_ios_app.',
      );
    }
    return;
  }

  final pngPaths = <String>[];
  final contentsJsonPaths = <String>[];
  for (final path in appIconPaths) {
    final String lower = path.toLowerCase();
    if (lower.endsWith('.png')) {
      pngPaths.add(path);
    } else if (_basename(path) == 'Contents.json' &&
        path.contains('.appiconset/')) {
      contentsJsonPaths.add(path);
    }
  }

  if (checkTemplate) {
    final templateMatches = <String>[];
    for (final path in pngPaths) {
      final Uint8List bytes = File(path).readAsBytesSync();
      if (templateAppIconSha256.contains(sha256Hex(bytes))) {
        templateMatches.add(_basename(path));
      }
    }
    if (templateMatches.isNotEmpty) {
      final String sample = templateMatches.take(3).join(', ');
      final more = templateMatches.length > 3
          ? ' (+${templateMatches.length - 3} more)'
          : '';
      errors.add(
        'ERROR: App icon uses Flutter template image ($sample$more); replace '
        'ios/Runner/Assets.xcassets/AppIcon.appiconset or set `app_icons` on '
        'flutter_ios_app.',
      );
    }
  }

  if (checkSize) {
    final byFullPath = <String, String>{
      for (final p in pngPaths) p: p,
    };
    final byBasename = <String, String>{
      for (final p in pngPaths) _basename(p): p,
    };
    for (final contentsPath in contentsJsonPaths) {
      _checkIconContentsJsonSizes(
        contentsPath: contentsPath,
        byFullPath: byFullPath,
        byBasename: byBasename,
        errors: errors,
      );
    }
  }
}

void _checkIconContentsJsonSizes({
  required String contentsPath,
  required Map<String, String> byFullPath,
  required Map<String, String> byBasename,
  required List<String> errors,
}) {
  final Object? decoded = json.decode(File(contentsPath).readAsStringSync());
  if (decoded is! Map<String, Object?>) return;
  final Object? images = decoded['images'];
  if (images is! List<Object?>) return;
  final String dir = _dirname(contentsPath);

  for (final Object? rawEntry in images) {
    if (rawEntry is! Map<String, Object?>) continue;
    final Object? filename = rawEntry['filename'];
    final Object? sizeStr = rawEntry['size'];
    if (filename is! String || sizeStr is! String) continue;
    final List<String> parts = sizeStr.split('x');
    if (parts.length != 2) continue;
    final double? ptW = double.tryParse(parts[0]);
    final double? ptH = double.tryParse(parts[1]);
    if (ptW == null || ptH == null) continue;

    final Object? scaleObj = rawEntry['scale'];
    var scale = 1;
    if (scaleObj is String) {
      final int? parsed = int.tryParse(scaleObj.replaceAll('x', ''));
      if (parsed == null) continue;
      scale = parsed;
    }
    final int expectedW = (ptW * scale).round();
    final int expectedH = (ptH * scale).round();

    final String candidate = dir.isEmpty ? filename : '$dir/$filename';
    final String? imagePath = byFullPath[candidate] ?? byBasename[filename];
    if (imagePath == null) {
      errors.add(
        'ERROR: App icon "$filename" declared in $contentsPath is missing; '
        'check ios/Runner/Assets.xcassets/AppIcon.appiconset or `app_icons`.',
      );
      continue;
    }
    final ({int height, int width})? dims = readPngDimensions(
      File(imagePath).readAsBytesSync(),
    );
    if (dims == null) {
      errors.add(
        'ERROR: App icon "$filename" is not a valid PNG (expected '
        '${expectedW}x$expectedH); replace it in `app_icons`.',
      );
      continue;
    }
    if (dims.width != expectedW || dims.height != expectedH) {
      errors.add(
        'ERROR: App icon "$filename" is ${dims.width}x${dims.height}, expected '
        '${expectedW}x$expectedH from Contents.json; replace it or update '
        '`app_icons`.',
      );
    }
  }
}

void _checkLaunchImages({
  required List<String> launchImagePaths,
  required Set<String> allow,
  required List<String> errors,
}) {
  if (allow.contains('launch_image') || launchImagePaths.isEmpty) return;
  final matches = <String>[];
  for (final path in launchImagePaths) {
    if (!path.toLowerCase().endsWith('.png')) continue;
    final Uint8List bytes = File(path).readAsBytesSync();
    if (templateLaunchImageSha256.contains(sha256Hex(bytes))) {
      matches.add(_basename(path));
    }
  }
  if (matches.isNotEmpty) {
    errors.add(
      'ERROR: Launch image uses Flutter template image '
      '(${matches.join(', ')}); replace '
      'ios/Runner/Assets.xcassets/LaunchImage.imageset, remove it to use '
      'LaunchScreen.storyboard, or pass allow = ["launch_image"].',
    );
  }
}

/// Validates the iOS bundle and source icon/launch-image assets in [config].
StoreCheckResult runStoreChecks(StoreCheckConfig config) {
  final Set<String> unknownAllows = config.allow.difference(
    knownStoreCheckAllows,
  );
  if (unknownAllows.isNotEmpty) {
    throw FormatException(
      'Unknown allow entry "${unknownAllows.first}"; valid entries: '
      '${(knownStoreCheckAllows.toList()..sort()).join(', ')}.',
    );
  }

  final errors = <String>[];
  final warnings = <String>[];

  if (config.bundlePaths.isEmpty) {
    errors.add(
      'ERROR: ${config.appLabel} produced no iOS .ipa, .zip, or .app bundle.',
    );
  } else {
    final ({Uint8List bytes, String source}) plistData =
        readInfoPlistFromBundle(
          config.bundlePaths.first,
        );
    final Map<String, String> plist = readInfoPlist(
      plistData.bytes,
      source: plistData.source,
    );
    final bool hasOwnVersion =
        config.hasExplicitVersion ||
        _hasOwnVersionFromFiles(config.versionFilePaths);
    _checkPlistSettings(
      plist: plist,
      allow: config.allow,
      hasOwnVersion: hasOwnVersion,
      errors: errors,
      warnings: warnings,
    );
  }

  _checkAppIcons(
    appIconPaths: config.appIconPaths,
    allow: config.allow,
    errors: errors,
  );
  _checkLaunchImages(
    launchImagePaths: config.launchImagePaths,
    allow: config.allow,
    errors: errors,
  );

  return StoreCheckResult(
    errors: errors,
    warnings: warnings,
    summary: 'OK: ${config.appLabel} passed iOS App Store checks.',
  );
}

List<String> _stringList(Object? raw, String field) {
  if (raw == null) return const <String>[];
  if (raw is! List<Object?>) {
    throw FormatException('Expected string list for "$field".');
  }
  return [
    for (final item in raw)
      if (item is String)
        item
      else
        throw FormatException('Bad entry in $field'),
  ];
}

StoreCheckConfig _parseConfigFile(
  String configPath,
  String Function(String) resolvePath,
) {
  final Object? decoded = json.decode(File(configPath).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw FormatException(
      'Store check config "$configPath" must be a JSON object.',
    );
  }
  return StoreCheckConfig(
    appLabel: '${decoded['app_label'] ?? ''}',
    allow: _stringList(decoded['allow'], 'allow').toSet(),
    bundlePaths: _stringList(
      decoded['bundle_paths'],
      'bundle_paths',
    ).map(resolvePath).toList(),
    appIconPaths: _stringList(
      decoded['app_icon_paths'],
      'app_icon_paths',
    ).map(resolvePath).toList(),
    launchImagePaths: _stringList(
      decoded['launch_image_paths'],
      'launch_image_paths',
    ).map(resolvePath).toList(),
    versionFilePaths: _stringList(
      decoded['version_file_paths'],
      'version_file_paths',
    ).map(resolvePath).toList(),
    hasExplicitVersion: decoded['has_explicit_version'] == true,
    refusal: '${decoded['refusal'] ?? ''}',
  );
}

/// Runs `ios_store_check` from CLI [args] or `IOS_STORE_CHECK_CONFIG`.
int run(
  List<String> args, {
  StringSink? out,
  StringSink? err,
}) {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;

  String? explicitConfig;
  for (final arg in args) {
    if (arg.startsWith('--config=')) {
      explicitConfig = arg.substring('--config='.length);
    } else {
      stderrSink.writeln('ios_store_check: unknown argument "$arg"');
      return 2;
    }
  }

  final StoreCheckConfig config;
  try {
    if (explicitConfig != null) {
      config = _parseConfigFile(explicitConfig, (String p) => p);
    } else {
      final String? envConfig = Platform.environment['IOS_STORE_CHECK_CONFIG'];
      if (envConfig == null || envConfig.isEmpty) {
        stderrSink.writeln(
          'ios_store_check: IOS_STORE_CHECK_CONFIG env var or --config= is required.',
        );
        return 2;
      }
      final runfiles = Runfiles.create();
      config = _parseConfigFile(
        runfiles.rlocation(envConfig),
        runfiles.rlocation,
      );
    }
    if (config.refusal.isNotEmpty) {
      stderrSink.writeln('ios_store_check: ${config.refusal}');
      return 1;
    }
    final StoreCheckResult result = runStoreChecks(config);
    result.warnings.forEach(stdoutSink.writeln);
    if (!result.ok) {
      result.errors.forEach(stderrSink.writeln);
      return 1;
    }
    stdoutSink.writeln(result.summary);
    return 0;
  } on FormatException catch (e) {
    stderrSink.writeln('ios_store_check: ${e.message}');
    return 2;
  } on FileSystemException catch (e) {
    stderrSink.writeln('ios_store_check: ${e.message}');
    return 2;
  }
}

void main(List<String> args) {
  exitCode = run(args);
}
