/// Unit tests for `ios_store_check.dart`.
///
/// Tagged `runfiles`: `ios_store_check.dart` imports `package:runfiles`,
/// which Bazel supplies via `@rules_dart//dart/runfiles` on its `dart_test`.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../ios_store_check.dart';
import '../zip_writer.dart';

/// Actual Flutter SDK template `Icon-App-20x20@1x.png` (20x20) bytes.
const List<int> _templateIcon20Png = <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  20,
  0,
  0,
  0,
  20,
  8,
  3,
  0,
  0,
  0,
  186,
  87,
  237,
  63,
  0,
  0,
  0,
  108,
  80,
  76,
  84,
  69,
  255,
  255,
  255,
  84,
  197,
  248,
  250,
  254,
  255,
  247,
  252,
  255,
  1,
  87,
  155,
  244,
  251,
  255,
  142,
  217,
  250,
  217,
  242,
  253,
  152,
  221,
  251,
  139,
  216,
  250,
  135,
  214,
  250,
  86,
  143,
  189,
  147,
  219,
  251,
  41,
  182,
  246,
  191,
  212,
  230,
  239,
  250,
  254,
  224,
  245,
  254,
  247,
  250,
  252,
  190,
  233,
  252,
  132,
  213,
  250,
  239,
  245,
  249,
  117,
  208,
  249,
  87,
  199,
  248,
  60,
  189,
  247,
  40,
  179,
  243,
  232,
  247,
  254,
  209,
  239,
  253,
  198,
  236,
  253,
  241,
  246,
  250,
  104,
  204,
  249,
  77,
  194,
  248,
  192,
  214,
  230,
  75,
  155,
  203,
  91,
  154,
  192,
  16,
  109,
  165,
  1,
  82,
  146,
  18,
  218,
  57,
  23,
  0,
  0,
  0,
  118,
  73,
  68,
  65,
  84,
  24,
  211,
  157,
  144,
  201,
  14,
  131,
  48,
  12,
  5,
  49,
  49,
  109,
  211,
  144,
  176,
  239,
  59,
  252,
  255,
  63,
  18,
  95,
  16,
  14,
  23,
  96,
  142,
  163,
  145,
  158,
  108,
  239,
  13,
  226,
  107,
  9,
  184,
  243,
  67,
  0,
  248,
  59,
  238,
  67,
  142,
  135,
  1,
  117,
  210,
  227,
  80,
  151,
  9,
  222,
  145,
  147,
  226,
  238,
  70,
  252,
  179,
  68,
  135,
  148,
  180,
  17,
  15,
  0,
  101,
  122,
  78,
  51,
  209,
  140,
  214,
  117,
  236,
  24,
  191,
  173,
  116,
  5,
  182,
  99,
  20,
  90,
  215,
  115,
  226,
  200,
  168,
  168,
  87,
  84,
  151,
  119,
  44,
  27,
  162,
  202,
  29,
  155,
  40,
  196,
  107,
  219,
  79,
  198,
  24,
  74,
  31,
  176,
  3,
  245,
  192,
  4,
  133,
  109,
  208,
  70,
  206,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
];

/// Actual Flutter SDK template `LaunchImage.png` (1x1) bytes.
const List<int> _templateLaunchImagePng = <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  4,
  0,
  0,
  0,
  181,
  28,
  12,
  2,
  0,
  0,
  0,
  11,
  73,
  68,
  65,
  84,
  120,
  156,
  99,
  250,
  207,
  0,
  0,
  2,
  7,
  1,
  2,
  154,
  28,
  49,
  113,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
];

Uint8List _minimalPngBytes(int width, int height) {
  final out = BytesBuilder()
    ..add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(const <int>[0x00, 0x00, 0x00, 0x0D])
    ..add(ascii.encode('IHDR'));
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  out
    ..add(ihdr.buffer.asUint8List())
    ..add(const <int>[0, 0, 0, 0, 0, 0, 0, 0])
    ..add(ascii.encode('IEND'))
    ..add(const <int>[0xAE, 0x42, 0x60, 0x82]);
  return out.toBytes();
}

String _xmlPlist(Map<String, String> entries) {
  final buf = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<plist version="1.0">')
    ..writeln('<dict>');
  for (final MapEntry<String, String> entry in entries.entries) {
    buf
      ..writeln('  <key>${entry.key}</key>')
      ..writeln('  <string>${entry.value}</string>');
  }
  buf
    ..writeln('</dict>')
    ..writeln('</plist>');
  return buf.toString();
}

Uint8List _encodeBplistString(String value) {
  final bool isAscii = value.codeUnits.every((int c) => c < 0x80);
  final Uint8List raw = isAscii ? latin1.encode(value) : _utf16BeEncode(value);
  final markerPrefix = isAscii ? 0x50 : 0x60;
  final int count = isAscii ? raw.length : value.length;
  final out = BytesBuilder();
  if (count < 0x0F) {
    out.addByte(markerPrefix | count);
  } else {
    out.addByte(markerPrefix | 0x0F);
    if (count < 256) {
      out
        ..addByte(0x10)
        ..addByte(count);
    } else {
      out
        ..addByte(0x11)
        ..addByte((count >> 8) & 0xFF)
        ..addByte(count & 0xFF);
    }
  }
  out.add(raw);
  return out.toBytes();
}

Uint8List _utf16BeEncode(String value) {
  final out = Uint8List(value.length * 2);
  final bd = ByteData.sublistView(out);
  for (var i = 0; i < value.length; i++) {
    bd.setUint16(i * 2, value.codeUnitAt(i));
  }
  return out;
}

/// Encodes a minimal valid `bplist00` top-level `<dict>` of string entries.
Uint8List _encodeBinaryPlist(Map<String, String> entries) {
  final List<String> keys = entries.keys.toList();
  final objects = <Uint8List>[];
  final keyIndices = <int>[];
  final valIndices = <int>[];

  // Placeholder for root dict at object index 0.
  objects.add(Uint8List(0));
  for (final k in keys) {
    keyIndices.add(objects.length);
    objects.add(_encodeBplistString(k));
    valIndices.add(objects.length);
    objects.add(_encodeBplistString(entries[k]!));
  }

  final dictBuilder = BytesBuilder();
  final int count = keys.length;
  if (count < 0x0F) {
    dictBuilder.addByte(0xD0 | count);
  } else {
    dictBuilder
      ..addByte(0xDF)
      ..addByte(0x10)
      ..addByte(count);
  }
  keyIndices.forEach(dictBuilder.addByte);
  valIndices.forEach(dictBuilder.addByte);
  objects[0] = dictBuilder.toBytes();

  final body = BytesBuilder()..add(ascii.encode('bplist00'));
  final offsets = <int>[];
  for (final obj in objects) {
    offsets.add(body.length);
    body.add(obj);
  }
  final int offsetTableOffset = body.length;
  for (final off in offsets) {
    final bd = ByteData(2)..setUint16(0, off);
    body.add(bd.buffer.asUint8List());
  }
  final trailer = Uint8List(32);
  trailer[6] = 2; // offsetIntSize = 2 bytes
  trailer[7] = 1; // objectRefSize = 1 byte
  ByteData.sublistView(trailer)
    ..setUint64(8, objects.length)
    ..setUint64(16, 0)
    ..setUint64(24, offsetTableOffset);
  body.add(trailer);
  return body.toBytes();
}

String _writeIpa(
  Directory dir,
  String name,
  List<int> plistBytes, {
  String innerPath = 'Payload/Runner.app/Info.plist',
}) {
  final Uint8List zip = encodeDeterministicZip(<ZipEntry>[
    ZipEntry(path: innerPath, data: Uint8List.fromList(plistBytes)),
  ]);
  final file = File('${dir.path}/$name')..writeAsBytesSync(zip);
  return file.path;
}

({List<String> iconFiles, List<String> launchFiles}) _writeAssets(
  Directory dir, {
  required Map<String, List<int>> iconPngs,
  required List<Map<String, String>> iconEntries,
  Map<String, List<int>> launchPngs = const <String, List<int>>{},
}) {
  final iconDir = Directory('${dir.path}/AppIcon.appiconset')
    ..createSync(recursive: true);
  final iconPaths = <String>[];
  final contents = File('${iconDir.path}/Contents.json')
    ..writeAsStringSync(json.encode(<String, Object?>{'images': iconEntries}));
  iconPaths.add(contents.path);
  for (final MapEntry<String, List<int>> e in iconPngs.entries) {
    final f = File('${iconDir.path}/${e.key}')..writeAsBytesSync(e.value);
    iconPaths.add(f.path);
  }

  final launchPaths = <String>[];
  if (launchPngs.isNotEmpty) {
    final launchDir = Directory('${dir.path}/LaunchImage.imageset')
      ..createSync(recursive: true);
    for (final MapEntry<String, List<int>> e in launchPngs.entries) {
      final f = File('${launchDir.path}/${e.key}')..writeAsBytesSync(e.value);
      launchPaths.add(f.path);
    }
  }
  return (iconFiles: iconPaths, launchFiles: launchPaths);
}

String _writeVersionFile(
  Directory dir, {
  required String buildName,
  required String buildNumber,
}) {
  final file = File('${dir.path}/version.json')
    ..writeAsStringSync(
      json.encode(<String, String>{
        'build_name': buildName,
        'build_number': buildNumber,
      }),
    );
  return file.path;
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ios_store_check_test_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('fails on unchanged flutter create app and names icon, launch image, bundle id', () {
    final String ipa = _writeIpa(
      tmp,
      'app.ipa',
      utf8.encode(
        _xmlPlist(<String, String>{
          'CFBundleIdentifier': 'com.example.my_app',
          'CFBundleDisplayName': 'My App',
          'CFBundleShortVersionString': '1.0',
          'CFBundleVersion': '1.0',
          'MinimumOSVersion': '13.0',
        }),
      ),
    );
    final ({List<String> iconFiles, List<String> launchFiles}) assets =
        _writeAssets(
          tmp,
          iconPngs: <String, List<int>>{
            'Icon-App-20x20@1x.png': _templateIcon20Png,
          },
          iconEntries: <Map<String, String>>[
            <String, String>{
              'filename': 'Icon-App-20x20@1x.png',
              'size': '20x20',
              'scale': '1x',
            },
          ],
          launchPngs: <String, List<int>>{
            'LaunchImage.png': _templateLaunchImagePng,
          },
        );
    final String vf = _writeVersionFile(tmp, buildName: '', buildNumber: '');

    final StoreCheckResult res = runStoreChecks(
      StoreCheckConfig(
        appLabel: '//:app_ios',
        allow: const <String>{},
        bundlePaths: <String>[ipa],
        appIconPaths: assets.iconFiles,
        launchImagePaths: assets.launchFiles,
        versionFilePaths: <String>[vf],
        hasExplicitVersion: false,
      ),
    );

    expect(res.ok, isFalse);
    expect(res.errors.length, equals(3));
    expect(res.errors.join('\n'), contains('com.example.my_app'));
    expect(res.errors.join('\n'), contains('App icon uses Flutter template'));
    expect(
      res.errors.join('\n'),
      contains('Launch image uses Flutter template'),
    );
    expect(res.warnings, hasLength(1));
    expect(res.warnings.single, contains('default version "1.0"'));
  });

  test('passes on app with custom icon, bundle id, name, and version', () {
    final String zip = _writeIpa(
      tmp,
      'sim.zip',
      _encodeBinaryPlist(<String, String>{
        'CFBundleIdentifier': 'org.acme.myapp',
        'CFBundleDisplayName': 'Acme App',
        'CFBundleShortVersionString': '2.3.4',
        'CFBundleVersion': '42',
        'MinimumOSVersion': '15.0',
      }),
      innerPath: 'AcmeApp.app/Info.plist',
    );
    final ({List<String> iconFiles, List<String> launchFiles}) assets =
        _writeAssets(
          tmp,
          iconPngs: <String, List<int>>{
            'Icon-App-1024x1024@1x.png': _minimalPngBytes(1024, 1024),
            'Icon-App-60x60@2x.png': _minimalPngBytes(120, 120),
          },
          iconEntries: <Map<String, String>>[
            <String, String>{
              'filename': 'Icon-App-1024x1024@1x.png',
              'size': '1024x1024',
            },
            <String, String>{
              'filename': 'Icon-App-60x60@2x.png',
              'size': '60x60',
              'scale': '2x',
            },
          ],
        );
    final String vf = _writeVersionFile(
      tmp,
      buildName: '2.3.4',
      buildNumber: '42',
    );

    final StoreCheckResult res = runStoreChecks(
      StoreCheckConfig(
        appLabel: '//:acme_ios',
        allow: const <String>{},
        bundlePaths: <String>[zip],
        appIconPaths: assets.iconFiles,
        launchImagePaths: assets.launchFiles,
        versionFilePaths: <String>[vf],
        hasExplicitVersion: false,
      ),
    );

    expect(res.ok, isTrue, reason: res.errors.join('\n'));
    expect(res.warnings, isEmpty);
  });

  test('allow = ["launch_image"] switches only that check off', () {
    final String ipa = _writeIpa(
      tmp,
      'app.ipa',
      utf8.encode(
        _xmlPlist(<String, String>{
          'CFBundleIdentifier': 'org.acme.myapp',
          'CFBundleDisplayName': 'Acme App',
          'CFBundleShortVersionString': '1.2.0',
          'CFBundleVersion': '3',
          'MinimumOSVersion': '14.0',
        }),
      ),
    );
    final ({List<String> iconFiles, List<String> launchFiles}) assets =
        _writeAssets(
          tmp,
          iconPngs: <String, List<int>>{
            'Icon-App-1024x1024@1x.png': _minimalPngBytes(1024, 1024),
          },
          iconEntries: <Map<String, String>>[
            <String, String>{
              'filename': 'Icon-App-1024x1024@1x.png',
              'size': '1024x1024',
              'scale': '1x',
            },
          ],
          launchPngs: <String, List<int>>{
            'LaunchImage.png': _templateLaunchImagePng,
          },
        );

    final StoreCheckResult blocked = runStoreChecks(
      StoreCheckConfig(
        appLabel: '//:app_ios',
        allow: const <String>{},
        bundlePaths: <String>[ipa],
        appIconPaths: assets.iconFiles,
        launchImagePaths: assets.launchFiles,
        versionFilePaths: const <String>[],
        hasExplicitVersion: true,
      ),
    );
    expect(blocked.ok, isFalse);
    expect(blocked.errors.single, contains('Launch image'));

    final StoreCheckResult allowed = runStoreChecks(
      StoreCheckConfig(
        appLabel: '//:app_ios',
        allow: const <String>{'launch_image'},
        bundlePaths: <String>[ipa],
        appIconPaths: assets.iconFiles,
        launchImagePaths: assets.launchFiles,
        versionFilePaths: const <String>[],
        hasExplicitVersion: true,
      ),
    );
    expect(allowed.ok, isTrue, reason: allowed.errors.join('\n'));

    // With template icon also present, allow = ['launch_image'] still fails.
    final ({List<String> iconFiles, List<String> launchFiles}) badAssets =
        _writeAssets(
          Directory('${tmp.path}/bad')..createSync(),
          iconPngs: <String, List<int>>{
            'Icon-App-20x20@1x.png': _templateIcon20Png,
          },
          iconEntries: <Map<String, String>>[
            <String, String>{
              'filename': 'Icon-App-20x20@1x.png',
              'size': '20x20',
              'scale': '1x',
            },
          ],
          launchPngs: <String, List<int>>{
            'LaunchImage.png': _templateLaunchImagePng,
          },
        );
    final StoreCheckResult stillFails = runStoreChecks(
      StoreCheckConfig(
        appLabel: '//:app_ios',
        allow: const <String>{'launch_image'},
        bundlePaths: <String>[ipa],
        appIconPaths: badAssets.iconFiles,
        launchImagePaths: badAssets.launchFiles,
        versionFilePaths: const <String>[],
        hasExplicitVersion: true,
      ),
    );
    expect(stillFails.ok, isFalse);
    expect(stillFails.errors.single, contains('App icon'));
  });

  test(
    'reports missing display name, version, build number, min OS and icon size',
    () {
      final appDir = Directory('${tmp.path}/MyApp.app')..createSync();
      File('${appDir.path}/Info.plist').writeAsBytesSync(
        _encodeBinaryPlist(<String, String>{
          'CFBundleIdentifier': 'com.example.demo',
        }),
      );
      final ({List<String> iconFiles, List<String> launchFiles}) assets =
          _writeAssets(
            tmp,
            iconPngs: <String, List<int>>{
              'Icon-App-1024x1024@1x.png': _minimalPngBytes(512, 512),
            },
            iconEntries: <Map<String, String>>[
              <String, String>{
                'filename': 'Icon-App-1024x1024@1x.png',
                'size': '1024x1024',
                'scale': '1x',
              },
            ],
          );

      final StoreCheckResult res = runStoreChecks(
        StoreCheckConfig(
          appLabel: '//:broken_ios',
          allow: const <String>{},
          bundlePaths: <String>[appDir.path],
          appIconPaths: assets.iconFiles,
          launchImagePaths: assets.launchFiles,
          versionFilePaths: const <String>[],
          hasExplicitVersion: false,
        ),
      );

      expect(res.ok, isFalse);
      final String joined = res.errors.join('\n');
      expect(joined, contains('CFBundleIdentifier'));
      expect(joined, contains('CFBundleDisplayName'));
      expect(joined, contains('CFBundleShortVersionString'));
      expect(joined, contains('CFBundleVersion'));
      expect(joined, contains('MinimumOSVersion'));
      expect(joined, contains('512x512, expected 1024x1024'));

      // Every waiver suppresses its matching error.
      final StoreCheckResult waived = runStoreChecks(
        StoreCheckConfig(
          appLabel: '//:broken_ios',
          allow: knownStoreCheckAllows,
          bundlePaths: <String>[appDir.path],
          appIconPaths: assets.iconFiles,
          launchImagePaths: assets.launchFiles,
          versionFilePaths: const <String>[],
          hasExplicitVersion: false,
        ),
      );
      expect(waived.ok, isTrue);
      expect(waived.warnings, isEmpty);
    },
  );

  test('detects missing app_icons and supports CLI --config execution', () {
    final String ipa = _writeIpa(
      tmp,
      'empty_icons.ipa',
      utf8.encode(
        _xmlPlist(<String, String>{
          'CFBundleIdentifier': 'org.acme.app',
          'CFBundleName': 'Acme',
          'CFBundleShortVersionString': '1.0',
          'CFBundleVersion': '1.0',
          'MinimumOSVersion': '14.0',
        }),
      ),
    );
    final configPath = '${tmp.path}/config.json';
    File(configPath).writeAsStringSync(
      json.encode(<String, Object?>{
        'app_label': '//:app_ios',
        'allow': <String>[],
        'bundle_paths': <String>[ipa],
        'app_icon_paths': <String>[],
        'launch_image_paths': <String>[],
        'version_file_paths': <String>[],
        'has_explicit_version': false,
      }),
    );

    final out = StringBuffer();
    final err = StringBuffer();
    final int code = run(
      <String>['--config=$configPath'],
      out: out,
      err: err,
    );
    expect(code, equals(1));
    expect(out.toString(), contains('default version "1.0"'));
    expect(err.toString(), contains('No app icon files found'));
  });

  test('a refusal is all it says, whatever the app is', () {
    final config = File('${tmp.path}/config.json')
      ..writeAsStringSync(
        json.encode(<String, Object?>{
          'bundle_paths': <String>['${tmp.path}/not_there.ipa'],
          'refusal': '//:app_iphone is always a debug build.',
        }),
      );
    final out = StringBuffer();
    final err = StringBuffer();
    expect(run(<String>['--config=${config.path}'], out: out, err: err), 1);
    expect('$out', isEmpty);
    expect(
      '$err'.trim(),
      'ios_store_check: //:app_iphone is always a debug build.',
    );
  });

  test('suppresses default 1.0 warning when explicit version is set', () {
    final String ipa = _writeIpa(
      tmp,
      'explicit.ipa',
      utf8.encode(
        _xmlPlist(<String, String>{
          'CFBundleIdentifier': 'org.acme.app',
          'CFBundleDisplayName': 'Acme',
          'CFBundleShortVersionString': '1.0',
          'CFBundleVersion': '1.0',
          'MinimumOSVersion': '14.0',
        }),
      ),
    );
    final ({List<String> iconFiles, List<String> launchFiles}) assets =
        _writeAssets(
          tmp,
          iconPngs: <String, List<int>>{
            'Icon-App-1024x1024@1x.png': _minimalPngBytes(1024, 1024),
          },
          iconEntries: <Map<String, String>>[
            <String, String>{
              'filename': 'Icon-App-1024x1024@1x.png',
              'size': '1024x1024',
              'scale': '1x',
            },
          ],
        );

    final StoreCheckResult res = runStoreChecks(
      StoreCheckConfig(
        appLabel: '//:explicit_ios',
        allow: const <String>{},
        bundlePaths: <String>[ipa],
        appIconPaths: assets.iconFiles,
        launchImagePaths: assets.launchFiles,
        versionFilePaths: const <String>[],
        hasExplicitVersion: true,
      ),
    );
    expect(res.ok, isTrue);
    expect(res.warnings, isEmpty);
  });

  test('rejects unknown allow entry in CLI', () {
    final configPath = '${tmp.path}/bad_allow.json';
    File(configPath).writeAsStringSync(
      json.encode(<String, Object?>{
        'app_label': '//:app_ios',
        'allow': <String>['not_a_real_check'],
        'bundle_paths': <String>[],
        'app_icon_paths': <String>[],
        'launch_image_paths': <String>[],
        'version_file_paths': <String>[],
        'has_explicit_version': false,
      }),
    );

    final out = StringBuffer();
    final err = StringBuffer();
    final int code = run(
      <String>['--config=$configPath'],
      out: out,
      err: err,
    );
    expect(code, equals(2));
    expect(err.toString(), contains('Unknown allow entry "not_a_real_check"'));
  });
}
