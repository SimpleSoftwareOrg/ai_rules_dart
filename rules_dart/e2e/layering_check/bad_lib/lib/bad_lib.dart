// Imports `leaf`, which only `mid` depends on: caught by the module compile's
// `--check-imports` when a linked binary or test reaches `bad_lib`.
import 'package:leaf/leaf.dart';
import 'package:mid/mid.dart';

const badLib = '$leaf $mid';
