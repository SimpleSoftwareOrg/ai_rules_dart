import 'dart:io';
import 'dart:typed_data';

const _k = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xffffffff;

String _sha256Hex(List<int> input) {
  final bitLen = input.length * 8;
  final padLen = ((56 - (input.length + 1) % 64) + 64) % 64;
  final msg = Uint8List(input.length + 1 + padLen + 8)
    ..setRange(0, input.length, input);
  msg[input.length] = 0x80;
  final lenView = ByteData.sublistView(msg, msg.length - 8);
  lenView.setUint32(0, (bitLen ~/ 0x100000000) & 0xffffffff);
  lenView.setUint32(4, bitLen & 0xffffffff);

  var h0 = 0x6a09e667;
  var h1 = 0xbb67ae85;
  var h2 = 0x3c6ef372;
  var h3 = 0xa54ff53a;
  var h4 = 0x510e527f;
  var h5 = 0x9b05688c;
  var h6 = 0x1f83d9ab;
  var h7 = 0x5be0cd19;
  final w = Uint32List(64);
  for (var off = 0; off < msg.length; off += 64) {
    final block = ByteData.sublistView(msg, off, off + 64);
    for (var i = 0; i < 16; i++) {
      w[i] = block.getUint32(i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (h + s1 + ch + _k[i] + w[i]) & 0xffffffff;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;
      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }
    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }
  return [h0, h1, h2, h3, h4, h5, h6, h7]
      .map((x) => x.toRadixString(16).padLeft(8, '0'))
      .join();
}

Directory _findRunfilesRoot() {
  for (final key in ['RUNFILES_DIR', 'JAVA_RUNFILES', 'TEST_SRCDIR']) {
    final val = Platform.environment[key];
    if (val != null && val.isNotEmpty) {
      final dir = Directory(val);
      if (dir.existsSync()) return dir;
    }
  }
  return Directory.current;
}

File _workFile(String name) {
  final wd = Platform.environment['BUILD_WORKING_DIRECTORY'];
  final base = (wd != null && wd.isNotEmpty) ? Directory(wd) : Directory.current;
  return File('${base.path}${Platform.pathSeparator}$name');
}

void _writeHashes(File outFile) {
  final root = _findRunfilesRoot();
  final hashes = <String, String>{};
  for (final entity in root.listSync(recursive: true, followLinks: true)) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.isEmpty
        ? ''
        : entity.uri.pathSegments.last;
    if (name != 'libgreeter.so') continue;
    final parent = entity.parent.uri.pathSegments
        .where((s) => s.isNotEmpty)
        .lastOrNull ??
        '';
    if (parent.endsWith('_arm64_v8a')) {
      hashes['arm64-v8a'] = _sha256Hex(entity.readAsBytesSync());
    } else if (parent.endsWith('_x86_64')) {
      hashes['x86_64'] = _sha256Hex(entity.readAsBytesSync());
    }
  }
  if (!hashes.containsKey('arm64-v8a') || !hashes.containsKey('x86_64')) {
    throw StateError('Missing .so outputs: $hashes');
  }
  final out = (hashes.keys.toList()..sort())
      .map((k) => '$k=${hashes[k]}\n')
      .join();
  outFile.writeAsStringSync(out);
  stdout.write(out);
}

void _compareHashes(File a, File b) {
  final ca = a.readAsStringSync();
  final cb = b.readAsStringSync();
  if (ca.isEmpty || ca != cb) {
    throw StateError('Hash mismatch:\n--- A ---\n$ca\n--- B ---\n$cb');
  }
  stdout.writeln('IDENTICAL');
  stdout.write(ca);
}

void main(List<String> args) {
  if (args.length == 2 && args[0] == 'write') {
    _writeHashes(_workFile(args[1]));
    return;
  }
  if (args.length == 3 && args[0] == 'compare') {
    _compareHashes(_workFile(args[1]), _workFile(args[2]));
    return;
  }
  throw ArgumentError('Usage: write <file> | compare <fileA> <fileB>');
}
