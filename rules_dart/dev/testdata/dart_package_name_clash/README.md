# dart_package_name_clash

Two pairs of entry points of `app/` whose rules Bazel refuses in one BUILD
file: `bin/tool_gen.dart` and `tool/gen.dart` both get the name `tool_gen`;
`bin/sub.dart` gets `sub` and `test/sub/c_test.dart` gets `sub/c_test`, a
name in the directory `sub`. Gazelle names both pairs, writes no file and
exits 1.
