### `flutter_test` tracks widget creation, as stock `flutter test` does

**Who is affected:** every `flutter_test` that does not set `track_widget_creation`. Two kinds of tests can fail:

- a test that expects two equal `const` widgets, written at different places, to be `identical`;
- a test that compares the text of a widget error: it now names the file and line where the widget was created.

**Before / after:** such a test compiled modules of its own, without tracking. It now shares them with a debug
`flutter_application`, so tests and a debug app on one machine, or with one cache, compile each module once instead of
twice. Where only tests are built there is nothing to share and nothing to gain, and starting Bazel again may cost a
little more. The `package:flutter` that comes compiled in advance tracks too.

**What to do:** nothing, if your tests pass. If one of them fails for a reason above, change what it expects, or set
`track_widget_creation = False` on it. For all tests at once, in `.bazelrc`, for all of 1.x:

```
common --no@rules_flutter//flutter:test_track_widget_creation
```

- With this line `package:flutter` still comes compiled in advance, in a second download that nobody else makes. Before
  you build offline, fetch or vendor with the line in `.bazelrc`.
- Without it, a test with `track_widget_creation = False` takes no `package:flutter` compiled in advance: it is compiled
  once on each machine or cache. So do debug apps with the line.

Take `-c dbg` out of all commands and out of `.bazelrc`, and `-c opt` out of those that run tests: with either, Bazel
configures the dependencies of a test twice. With `--experimental_output_paths=strip` as well, each test also links its
whole program instead of the shared test part. The results are right; it only costs time and disk.

With either `-c`, a coverage report names a generated source below the folder of a build without `-c`, for example
`bazel-out/k8-fastbuild/bin`. Where a test that tracks and one that does not reach the same library, the combined report
lists each generated source of that library twice, once for each folder.
