/// API signatures of files that cover what the analyzer's leave out.
///
/// The analyzer links a library and analyzes its users again only when the
/// API signature of a file changed. A constant is made with the initializers
/// of its class's final fields, and the signature (analyzer 14.5.0,
/// `unlinked_api_signature.dart`) misses two things about them:
///
/// - In a class with a primary const constructor, their text. The signature
///   has it only when a member of the class is a const constructor, and a
///   primary constructor is no member.
/// - In any class, their place, which a finding of another file can show, and
///   that of a redirecting constructor's arguments (see
///   `placed_initializers.dart`).
///
/// [completeApiSignature] adds both. [CompleteSignatures] has an analysis
/// context use its signatures; whoever computes a signature apart from one has
/// to call it as well.
///
/// The pub hub copies this file and `placed_initializers.dart` to
/// `build_runner/lib/` too, where they compile with each `analyzer` that
/// `shares_analysis` in `dart/build_runner/private/versions.bzl` lists.
library;

import 'dart:typed_data';

import 'package:analyzer/src/dart/analysis/file_content_cache.dart'
    show FileContent, FileContentCache;
import 'package:analyzer/src/dart/analysis/unlinked_data.dart'
    show AnalysisDriverUnlinkedUnit;
import 'package:analyzer/src/dart/analysis/unlinked_unit_store.dart'
    show UnlinkedUnitStore, UnlinkedUnitStoreImpl;
import 'package:analyzer/src/summary/api_signature.dart' show ApiSignature;

import 'placed_initializers.dart';

/// Whether anything is added to a signature; tests turn it off to show that
/// they find what the analyzer leaves out.
bool completesSignatures = true;

List<({int start, int end})> _places(String content) =>
    completesSignatures ? placedInitializers(content) : const [];

/// The API signature of a file of [content] whose signature the analyzer
/// computed as [signature], or null when that one covers everything.
Uint8List? completeApiSignature(Uint8List signature, String content) {
  final List<({int start, int end})> places = _places(content);
  return places.isEmpty ? null : _complete(signature, content, places);
}

Uint8List _complete(
  Uint8List signature,
  String content,
  List<({int start, int end})> places,
) {
  final complete = ApiSignature()..addBytes(signature);
  for (final (:int start, :int end) in places) {
    // With where it starts, the text says where each part of it is.
    complete
      ..addInt(start)
      ..addString(content.substring(start, end));
  }
  return complete.toByteList();
}

/// What to open an analysis context with, so that it takes the signatures
/// of [completeApiSignature] for the analyzer's.
///
/// The analyzer computes a file's signature when it parses the file, and
/// keeps it in the parsed unit: one it stores, which [complete] has to be
/// given before, and one it goes on with, which it gives [units]. Both are
/// corrected once, so a unit read from the store needs nothing. A context
/// without a store answers one request and compares no signatures.
final class CompleteSignatures {
  CompleteSignatures(FileContentCache contents) {
    this.contents = _Contents(this, contents);
    units = _Units(this);
  }

  late final FileContentCache contents;
  late final UnlinkedUnitStore units;

  /// The content of the file the analyzer asked for last: it parses one, if
  /// it has to, before it asks for the next.
  String _content = '';

  /// The key and the signature of the unit [complete] corrected last, until
  /// [units] is given the same.
  (String, Uint8List)? _completed;

  /// Corrects the signature in [bytes], the parsed unit the analyzer is about
  /// to store as [key].
  void complete(String key, Uint8List bytes) {
    final List<({int start, int end})> places = _places(_content);
    if (places.isEmpty) return;
    // A view of the bytes: what is written to it is stored.
    final Uint8List signature = AnalysisDriverUnlinkedUnit.fromBytes(bytes)
        .unit
        .apiSignature;
    final Uint8List complete = _complete(signature, _content, places);
    signature.setAll(0, complete);
    _completed = (key, complete);
  }
}

final class _Contents implements FileContentCache {
  _Contents(this._signatures, this._inner);

  final CompleteSignatures _signatures;
  final FileContentCache _inner;

  @override
  FileContent get(String path) {
    final FileContent file = _inner.get(path);
    _signatures._content = file.content;
    return file;
  }

  @override
  void invalidate(String path) => _inner.invalidate(path);

  @override
  void invalidateAll() => _inner.invalidateAll();
}

final class _Units extends UnlinkedUnitStoreImpl {
  _Units(this._signatures);

  final CompleteSignatures _signatures;

  @override
  void put(String key, AnalysisDriverUnlinkedUnit value) {
    if (_signatures._completed case (final String completed, final signature)
        when completed == key) {
      value.unit.apiSignature.setAll(0, signature);
      _signatures._completed = null;
    }
    super.put(key, value);
  }
}
