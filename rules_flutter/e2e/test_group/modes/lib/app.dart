import 'package:flutter/widgets.dart';
import 'package:test_group_modes/deep.dart';

const _now = 1;

/// Fails the compile of the app when `deep.dart` comes from a module of an earlier build.
class _Right {
  const _Right(int value, int want) : assert(value == want, 'an old module');
}

const _right = _Right(fourfold, 4 * _now);

void main() => runApp(Text('$_right', textDirection: TextDirection.ltr));
