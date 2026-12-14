import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:transitive_ui/ui.dart';

part 'routes.g.dart';

/// `Level` is declared by a package only `transitive_ui` depends on, `Matrix4`
/// by one only Flutter does.
@TypedGoRoute<LevelRoute>(path: '/level/:level')
class LevelRoute extends GoRouteData with $LevelRoute {
  const LevelRoute(this.level, {this.$extra});

  final Level level;
  final Matrix4? $extra;

  @override
  Widget build(BuildContext context, GoRouterState state) => LevelText(level);
}
