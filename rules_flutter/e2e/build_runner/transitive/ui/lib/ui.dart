import 'package:flutter/widgets.dart';
import 'package:transitive_core/core.dart';

export 'package:transitive_core/core.dart';

class LevelText extends StatelessWidget {
  const LevelText(this.level, {super.key});

  final Level level;

  @override
  Widget build(BuildContext context) => Text(level.name);
}
