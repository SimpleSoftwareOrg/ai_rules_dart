/// API signatures of files that cover what the analyzer's leave out.
///
/// The analyzer links a library and analyzes its users again only when the
/// API signature of a file changed. A constant's value depends on the
/// initializers of its class's final fields, so the signature covers them,
/// but only (analyzer 14.5.0, `unlinked_api_signature.dart`) when a member of
/// the class is a const constructor. A primary constructor is no member: in
/// `class const C() { final Object o = 1; }` an edit of the 1 passes for one
/// that no user can see.
///
/// [completeApiSignature] adds those initializers. [CompleteSignatures] has
/// an analysis context use its signatures; whoever computes a signature
/// apart from one has to call it as well.
///
/// The pub hub copies this file and `primary_const.dart` to
/// `build_runner/lib/` too, where they compile with each `analyzer` that
/// `shares_analysis` in `dart/build_runner/private/versions.bzl` lists.
library;

import 'dart:typed_data';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/src/dart/analysis/file_content_cache.dart'
    show FileContent, FileContentCache;
import 'package:analyzer/src/dart/analysis/unlinked_data.dart'
    show AnalysisDriverUnlinkedUnit;
import 'package:analyzer/src/dart/analysis/unlinked_unit_store.dart'
    show UnlinkedUnitStore, UnlinkedUnitStoreImpl;
import 'package:analyzer/src/summary/api_signature.dart' show ApiSignature;

import 'primary_const.dart';

/// The API signature of a file of [content] whose signature the analyzer
/// computed as [signature], or null when that one covers everything.
Uint8List? completeApiSignature(Uint8List signature, String content) {
  if (!mayDeclarePrimaryConst(content)) return null;
  // The newest language version: what declares such a class at an older one is
  // an error, and covering more than needed only analyzes more.
  final CompilationUnit unit = parseString(
    content: content,
    featureSet: FeatureSet.latestLanguageVersion(),
    throwIfDiagnostics: false,
  ).unit;
  ApiSignature? complete;
  for (final ClassDeclaration declaration
      in unit.declarations.whereType<ClassDeclaration>()) {
    final ClassNamePart name = declaration.namePart;
    if (name is! PrimaryConstructorDeclaration || name.constKeyword == null) {
      continue;
    }
    for (final FieldDeclaration field
        in declaration.body.members.whereType<FieldDeclaration>()) {
      // The analyzer covers those of a field without a type, and no constant
      // reads those of a static one that is not const.
      final VariableDeclarationList fields = field.fields;
      if (field.isStatic || !fields.isFinal || fields.type == null) continue;
      for (final VariableDeclaration variable in fields.variables) {
        final Expression? initializer = variable.initializer;
        if (initializer == null) continue;
        (complete ??= ApiSignature()..addBytes(signature)).addString(
          content.substring(initializer.offset, initializer.end),
        );
      }
    }
  }
  return complete?.toByteList();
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
    if (!mayDeclarePrimaryConst(_content)) return;
    // A view of the bytes: what is written to it is stored.
    final Uint8List signature = AnalysisDriverUnlinkedUnit.fromBytes(bytes)
        .unit
        .apiSignature;
    final Uint8List? complete = completeApiSignature(signature, _content);
    if (complete == null) return;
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
