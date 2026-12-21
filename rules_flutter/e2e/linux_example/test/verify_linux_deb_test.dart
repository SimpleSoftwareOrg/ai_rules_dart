/// Verifies the `.deb` built by `:app_deb` contains the expected desktop
/// layout, file modes, symlink and `Depends:`, parsing the archive in Dart
/// without `ar` or `dpkg-deb`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

const _binaryPath = 'opt/linux-example/app';
const _desktopPath = 'usr/share/applications/com.example.linuxexample.desktop';
const _iconPath =
    'usr/share/icons/hicolor/256x256/apps/com.example.linuxexample.png';
const _linkPath = 'usr/bin/linux-example';
const _binaryTarget = '/opt/linux-example/app';

void main() {
  final debRlocations = Platform.environment['DEB_RLOCATIONS'];
  if (debRlocations == null || debRlocations.isEmpty) {
    _fail('DEB_RLOCATIONS must be set by the test target');
  }
  final debPaths = debRlocations
      .split(RegExp(r'\s+'))
      .where((path) => path.endsWith('.deb'))
      .toList();
  if (debPaths.isEmpty) {
    _fail('no .deb in DEB_RLOCATIONS: $debRlocations');
  }
  final runfiles = Runfiles.create();
  final debFile = File(runfiles.rlocation(debPaths.first));
  if (!debFile.existsSync()) {
    _fail('deb file not found: ${debFile.path}');
  }
  final members = _readAr(debFile.readAsBytesSync());
  final debianBinary = members['debian-binary'];
  if (debianBinary == null || latin1.decode(debianBinary) != '2.0\n') {
    _fail('unexpected debian-binary member');
  }
  final controlName = _firstMember(members, 'control.tar');
  final dataName = _firstMember(members, 'data.tar');
  final control = _parseTar(_decompressTar(controlName, members[controlName]!));
  final data = _parseTar(_decompressTar(dataName, members[dataName]!));

  final controlEntry = control['control'];
  if (controlEntry == null) {
    _fail('missing control file in $controlName');
  }
  final controlText = utf8.decode(controlEntry.bytes);
  final dependsLine = _controlLine(controlText, 'Depends:');
  final depends = dependsLine
      .substring('Depends:'.length)
      .split(',')
      .map((dep) => dep.trim())
      .toList();
  if (!depends.any(
    (dep) => dep == 'libgtk-3-0' || dep.startsWith('libgtk-3-0 '),
  )) {
    _fail('Depends does not name libgtk-3-0: $dependsLine');
  }

  final binary = _expectRegular(data, _binaryPath, 0x1ed);
  if (binary.bytes.isEmpty) {
    _fail('$_binaryPath is empty');
  }
  final desktop = _expectRegular(data, _desktopPath, 0x1a4);
  final desktopText = utf8.decode(desktop.bytes);
  if (!desktopText.contains('Exec=/usr/bin/linux-example %u')) {
    _fail('desktop entry does not exec /usr/bin/linux-example');
  }
  final icon = _expectRegular(data, _iconPath, 0x1a4);
  if (icon.bytes.length < 8 ||
      icon.bytes[0] != 0x89 ||
      icon.bytes[1] != 0x50 ||
      icon.bytes[2] != 0x4e ||
      icon.bytes[3] != 0x47) {
    _fail('$_iconPath is not a PNG');
  }
  final link = data[_linkPath];
  if (link == null || link.type != '2' || link.linkName != _binaryTarget) {
    _fail(
      'expected symlink $_linkPath -> $_binaryTarget, '
      'got ${link?.type} -> ${link?.linkName}',
    );
  }
  stdout.writeln(
    'OK: .deb contains binary, desktop entry, icon, symlink and Depends',
  );
}

Never _fail(String message) {
  stderr.writeln('FAIL: $message');
  exit(1);
}

_TarEntry _expectRegular(
  Map<String, _TarEntry> entries,
  String path,
  int mode,
) {
  final entry = entries[path];
  if (entry == null) {
    _fail('missing $path in data tar (have ${entries.keys.join(', ')})');
  }
  if (entry.type != '0') {
    _fail('$path has tar type ${entry.type}, expected a regular file');
  }
  if (entry.mode != mode) {
    _fail(
      '$path has mode ${entry.mode.toRadixString(8)}, '
      'expected ${mode.toRadixString(8)}',
    );
  }
  return entry;
}

String _controlLine(String control, String field) {
  for (final line in control.split('\n')) {
    if (line.startsWith(field)) {
      return line;
    }
  }
  _fail('control file has no $field line:\n$control');
}

String _firstMember(Map<String, Uint8List> members, String prefix) {
  for (final name in members.keys) {
    if (name.startsWith(prefix)) {
      return name;
    }
  }
  _fail('missing $prefix.* in ${members.keys.join(', ')}');
}

Map<String, Uint8List> _readAr(Uint8List bytes) {
  if (bytes.length < 8 || latin1.decode(bytes.sublist(0, 8)) != '!<arch>\n') {
    _fail('not an ar archive');
  }
  final members = <String, Uint8List>{};
  var offset = 8;
  while (offset + 60 <= bytes.length) {
    final header = latin1.decode(bytes.sublist(offset, offset + 60));
    if (!header.endsWith('`\n')) {
      _fail('malformed ar header at byte $offset');
    }
    var name = header.substring(0, 16).trim();
    if (name.endsWith('/')) {
      name = name.substring(0, name.length - 1);
    }
    final sizeText = header.substring(48, 58).trim();
    final size = int.tryParse(sizeText);
    if (size == null || size < 0) {
      _fail('malformed ar member size for $name: "$sizeText"');
    }
    final dataStart = offset + 60;
    final dataEnd = dataStart + size;
    if (dataEnd > bytes.length) {
      _fail('truncated ar member $name');
    }
    members[name] = Uint8List.sublistView(bytes, dataStart, dataEnd);
    offset = dataEnd + (size.isOdd ? 1 : 0);
  }
  return members;
}

Uint8List _decompressTar(String name, Uint8List bytes) {
  if (name.endsWith('.tar.gz') || name.endsWith('.tgz')) {
    return Uint8List.fromList(gzip.decode(bytes));
  }
  if (name.endsWith('.tar')) {
    return bytes;
  }
  _fail('unsupported tar compression for $name (expected .tar or .tar.gz)');
}

class _TarEntry {
  const _TarEntry({
    required this.type,
    required this.mode,
    required this.bytes,
    required this.linkName,
  });

  final String type;
  final int mode;
  final Uint8List bytes;
  final String linkName;
}

Map<String, _TarEntry> _parseTar(Uint8List bytes) {
  final entries = <String, _TarEntry>{};
  var offset = 0;
  String? longName;
  while (offset + 512 <= bytes.length) {
    final header = Uint8List.sublistView(bytes, offset, offset + 512);
    if (header.every((byte) => byte == 0)) {
      break;
    }
    var name = _tarString(header, 0, 100);
    final prefix = _tarString(header, 345, 155);
    if (prefix.isNotEmpty) {
      name = '$prefix/$name';
    }
    final mode = _tarOctal(header, 100, 8);
    final size = _tarOctal(header, 124, 12);
    final typeByte = header[156];
    final type = typeByte == 0 ? '0' : String.fromCharCode(typeByte);
    final linkName = _tarString(header, 157, 100);
    final dataStart = offset + 512;
    final dataEnd = dataStart + size;
    if (dataEnd > bytes.length) {
      _fail('truncated tar entry $name');
    }
    final content = Uint8List.sublistView(bytes, dataStart, dataEnd);
    offset = dataStart + ((size + 511) & ~511);
    if (type == 'L') {
      longName = utf8
          .decode(content, allowMalformed: true)
          .replaceAll('\u0000', '');
      continue;
    }
    if (type == 'x' || type == 'g') {
      continue;
    }
    if (longName != null) {
      name = longName;
      longName = null;
    }
    name = name
        .replaceFirst(RegExp(r'^\./'), '')
        .replaceAll(RegExp(r'/+$'), '');
    entries[name] = _TarEntry(
      type: type,
      mode: mode & 0x1ff,
      bytes: content,
      linkName: linkName,
    );
  }
  return entries;
}

String _tarString(Uint8List bytes, int offset, int length) {
  final end = bytes.indexOf(0, offset);
  final endOffset = end < 0 || end > offset + length ? offset + length : end;
  return utf8.decode(
    Uint8List.sublistView(bytes, offset, endOffset),
    allowMalformed: true,
  );
}

int _tarOctal(Uint8List bytes, int offset, int length) {
  final text = latin1
      .decode(bytes.sublist(offset, offset + length))
      .replaceAll('\u0000', '')
      .trim();
  if (text.isEmpty) {
    return 0;
  }
  final value = int.tryParse(text, radix: 8);
  if (value == null) {
    _fail('malformed tar octal field: "$text"');
  }
  return value;
}
