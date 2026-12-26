// Strips function, method, getter, setter, and constructor bodies from Dart
// source files so `dart_build_runner` can depend on body-stripped dependency
// outlines instead of raw dependency sources.
//
// Preserves directives, annotations, type declarations, member signatures,
// `const` and variable/field initializers, constructor initializers,
// redirecting factory targets, enum constant arguments, default parameter
// values, and `// @dart=...` language-version comments. Files with syntax errors
// or invalid UTF-8 are copied unchanged.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:rules_dart_worker/worker_protocol.dart';

Future<void> main(List<String> rawArgs) async {
  final List<String> args = expandParamFiles(rawArgs);
  if (args.contains('--persistent_worker')) {
    await _runPersistentWorker();
    exit(0);
  }
  final int rc = runOutlineRequest(args, errSink: stderr);
  if (rc != 0) exit(rc);
}

Future<void> _runPersistentWorker() async {
  await for (final Uint8List bytes in WorkerFrames(stdin)) {
    final request = WorkerRequest.read(bytes);
    if (request.cancel) continue;
    final output = StringBuffer();
    var code = 1;
    try {
      final List<String> expanded = expandParamFiles(request.arguments);
      code = runOutlineRequest(expanded, errSink: output);
    } on Object catch (e, st) {
      output
        ..writeln(e)
        ..writeln(st);
      code = 1;
    }
    stdout.add(
      WorkerResponse(
        exitCode: code,
        output: output.toString(),
        requestId: request.requestId,
      ).write(),
    );
    await stdout.flush();
  }
}

/// Processes one outline request with paired `--in` and `--out` arguments.
int runOutlineRequest(List<String> args, {StringSink? errSink}) {
  final inPaths = <String>[];
  final outPaths = <String>[];
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    switch (arg) {
      case '--in':
        if (i + 1 >= args.length) {
          errSink?.writeln('Missing value for --in');
          return 1;
        }
        inPaths.add(args[++i]);
      case '--out':
        if (i + 1 >= args.length) {
          errSink?.writeln('Missing value for --out');
          return 1;
        }
        outPaths.add(args[++i]);
      default:
        errSink?.writeln('Unknown argument: $arg');
        return 1;
    }
  }
  if (inPaths.length != outPaths.length) {
    errSink?.writeln(
      'Mismatched --in (${inPaths.length}) and --out (${outPaths.length}) counts.',
    );
    return 1;
  }
  for (var i = 0; i < inPaths.length; i++) {
    final inFile = File(inPaths[i]);
    final outFile = File(outPaths[i]);
    final List<int> bytes = inFile.readAsBytesSync();
    final List<int> outBytes;
    String? decoded;
    try {
      decoded = utf8.decode(bytes);
    } on FormatException {
      decoded = null;
    }
    if (decoded == null) {
      outBytes = bytes;
    } else {
      final String stripped = stripDartBodies(decoded, path: inPaths[i]);
      outBytes = identical(stripped, decoded) ? bytes : utf8.encode(stripped);
    }
    outFile.parent.createSync(recursive: true);
    outFile.writeAsBytesSync(outBytes);
  }
  return 0;
}

/// Returns [source] with top-level and member function bodies replaced by
/// minimal stubs that preserve static types and signatures.
///
/// Returns [source] unchanged when parsing produces diagnostics or no bodies
/// are stripped.
String stripDartBodies(String source, {String? path}) {
  final ParseStringResult parsed = parseString(
    content: source,
    path: path,
    throwIfDiagnostics: false,
  );
  if (parsed.errors.isNotEmpty) return source;

  final collector = _BodyCollector();
  parsed.unit.accept(collector);
  final List<_BodyEdit> edits = collector.edits;
  if (edits.isEmpty) return source;

  edits.sort((a, b) => a.offset.compareTo(b.offset));
  final out = StringBuffer();
  var cursor = 0;
  for (final edit in edits) {
    if (edit.offset < cursor) continue;
    out
      ..write(source.substring(cursor, edit.offset))
      ..write(edit.text);
    cursor = edit.end;
  }
  out.write(source.substring(cursor));
  return out.toString();
}

final class _BodyEdit {
  _BodyEdit(this.offset, this.end, this.text);
  final int offset;
  final int end;
  final String text;
}

final class _BodyCollector extends RecursiveAstVisitor<void> {
  final List<_BodyEdit> edits = [];

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (node.parent is CompilationUnit) {
      _collectBody(node.functionExpression.body);
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _collectBody(node.body);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    _collectBody(node.body);
  }

  @override
  void visitPrimaryConstructorBody(PrimaryConstructorBody node) {
    _collectBody(node.body);
  }

  // Keep variable/field initializers, default parameter values, annotations,
  // and enum constant arguments intact so type inference and `const`
  // evaluation see the exact expressions.
  @override
  void visitVariableDeclaration(VariableDeclaration node) {}

  @override
  void visitFormalParameterList(FormalParameterList node) {}

  @override
  void visitAnnotation(Annotation node) {}

  @override
  void visitEnumConstantDeclaration(EnumConstantDeclaration node) {}

  void _collectBody(FunctionBody body) {
    if (body is EmptyFunctionBody || body is NativeFunctionBody) return;
    final String stub;
    if (body.isAsynchronous && !body.isGenerator) {
      stub = "async { throw ''; }";
    } else if (body.isSynchronous && body.isGenerator) {
      stub = 'sync* {}';
    } else if (body.isAsynchronous && body.isGenerator) {
      stub = 'async* {}';
    } else {
      stub = "{ throw ''; }";
    }
    edits.add(_BodyEdit(body.offset, body.end, stub));
  }
}
