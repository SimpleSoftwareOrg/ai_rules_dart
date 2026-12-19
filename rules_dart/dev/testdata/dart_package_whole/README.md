# dart_package_whole

The rules of a Dart package go in the BUILD file beside its `pubspec.yaml`.

- `app/`: one `dart_library` for all of `lib/` (`lib/src/models/b.dart` too,
  which `lib/a.dart` imports by a relative URI), a `dart_binary` for
  `bin/tool.dart`, a `dart_test` for `test/sub/c_test.dart` with the helper it
  imports, and a `dart_binary` for each file of `tool/` and `example/` with a
  `main()`: `tool_gen` beside `tool` of `bin/tool.dart`, no `/` in their names.
  `web/` and `integration/` get no rule. `test/fixture_pkg/` is a package of
  its own, with its own BUILD file, and not in the `srcs` of `app`.
- `per_dir/`: `# gazelle:dart_per_directory` keeps a BUILD file per directory.
  `per_dir/bin/run.dart` is a `dart_binary`: `bin/` is found relative to the
  `pubspec.yaml`.
