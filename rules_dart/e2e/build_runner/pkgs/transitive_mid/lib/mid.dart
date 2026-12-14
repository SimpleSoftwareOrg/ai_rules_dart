import 'package:injectable/injectable.dart';
import 'package:transitive_core/core.dart';

export 'package:transitive_core/core.dart';

/// What it adds comes from a package of the user's own.
class Base with Titled {
  int size = 0;
}

/// What it adds comes from a pub package.
class Stage extends Environment {
  Stage(super.name);

  int order = 0;
}
