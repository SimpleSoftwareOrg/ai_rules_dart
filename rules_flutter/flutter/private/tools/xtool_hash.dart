/// The SHA-256 wrapper over `sha256.dart` for the xtool stub runner.

import 'dart:typed_data';

import 'sha256.dart' as sha256lib;

/// Computes the 32-byte SHA-256 digest of [data] per FIPS 180-4.
Uint8List sha256Bytes(List<int> data) =>
    Uint8List.fromList(sha256lib.sha256(data));
