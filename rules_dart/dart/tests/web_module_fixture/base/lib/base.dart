/// Something with a name.
mixin Named {
  /// The name.
  String get name;

  /// A greeting for it.
  String greeting() => 'hello $name';
}
