// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'routes.dart';

// **************************************************************************
// GoRouterGenerator
// **************************************************************************

List<RouteBase> get $appRoutes => [$levelRoute];

RouteBase get $levelRoute => GoRouteData.$route(
  path: '/level/:level',
  hasOverriddenOnExit: false,
  factory: $LevelRoute._fromState,
);

mixin $LevelRoute on GoRouteData {
  static LevelRoute _fromState(GoRouterState state) => LevelRoute(
    _$LevelEnumMap._$fromName(state.pathParameters['level']!)!,
    $extra: state.extra as Matrix4?,
  );

  LevelRoute get _self => this as LevelRoute;

  @override
  String get location => GoRouteData.$location(
    '/level/${Uri.encodeComponent(_$LevelEnumMap[_self.level]!)}',
  );

  @override
  void go(BuildContext context) => context.go(location, extra: _self.$extra);

  @override
  Future<T?> push<T>(BuildContext context) =>
      context.push<T>(location, extra: _self.$extra);

  @override
  void pushReplacement(BuildContext context) =>
      context.pushReplacement(location, extra: _self.$extra);

  @override
  void replace(BuildContext context) =>
      context.replace(location, extra: _self.$extra);
}

const _$LevelEnumMap = {Level.low: 'low', Level.high: 'high'};

extension<T extends Enum> on Map<T, String> {
  T? _$fromName(String? value) =>
      entries.where((element) => element.value == value).firstOrNull?.key;
}
