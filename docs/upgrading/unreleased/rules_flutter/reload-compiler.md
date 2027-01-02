### `flutter_dev run` uses the rules' own reload compiler

**Who is affected:** everybody who starts debug sessions with `flutter_dev run` and a Flutter release with Dart 3.13
(3.47). Nothing changes on a web device, in profile and release mode, with `--no-hot`, `--no-resident` or
`--local-engine`, for `flutter_dev attach`, and with other Dart versions. `bazel build` and `bazel test` do not use, fetch or build the compiler.

**Before / after:** at a hot reload the compile server of the stock `flutter` tool compiles every library that imports a
changed one, directly or through others. The compiler of the rules is made from the same Dart sources and compiles only
what the edit can change, so a reload after an edit of a file that many others use takes much less work. A hot restart
compiles the whole app as before.

The first session with a Dart version takes longer: Bazel fetches the sources of the Dart SDK and compiles the
compiler, after it has built the app; other Bazel commands in the workspace wait meanwhile. A line says so. Later
sessions find it built, until a version of the rules changes the compiler or `bazel clean`. If it cannot be fetched or built,
the session starts with the stock compile server, and a line says why. The next ones do so too, until
`--bazel-reload-compiler=rules` tries again.

**What to do:** nothing. To go back to the stock compile server:

```sh
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app -d <device> --bazel-reload-compiler=stock
```

`flutter_dev ide` with that option writes it into the launch configurations. If a hot reload shows something else than
the hot restart after it, please report the edit. The
[README of `flutter_dev`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/tools/flutter_dev/README.md#the-reload-compiler)
says when a session has which compile server.
