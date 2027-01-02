# flutter_dev

Bazel builds the app; the stock `flutter` tool does everything after that: install, launch, hot
reload, hot restart, DevTools and debugging. `flutter_dev` is the small piece in between. It replaced
the rules' own copy of `flutter run`, `flutter_bazel`; see "Moving from `flutter_bazel`" below.

```sh
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app -d emulator-5554
bazel run @rules_flutter//tools/flutter_dev -- attach --bazel-target=//:app -d emulator-5554
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:web -d chrome
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app_iphone -d <iPhone id>
bazel run @rules_flutter//tools/flutter_dev -- ide --all
```

Run it from the Flutter project directory (the one with `pubspec.yaml`). Every argument that does
not start with `--bazel` goes to stock `flutter run` or `flutter attach` unchanged, so device
selection (`-d`), `--machine`, `--dart-define`, `--route`, `--start-paused` and the rest work as
there. Its own options:

| Option | What it does |
|---|---|
| `--bazel-target=<label>` | The app to build: an `.apk`, a desktop bundle, an `.app`/`.ipa`/`.zip`. For the web, a `flutter_web_app` / `flutter_web_bundle`, or a target with a `flutter_application` below it. Required for `run` and `attach`; repeatable for `ide`. |
| `--all` | Query all host-compatible Flutter app targets under the project (`ide` only). Leaves out what Bazel cannot analyse, and says so. |
| `--bazel=<path>` | The Bazel executable. Default: `$BAZEL`, then `bazel`. |
| `--bazel-arg=<arg>` | An extra `bazel build` argument (`--bazel-arg=--config=android`). Repeatable. `--bazel-arg=--compilation_mode=dbg` builds native code with full debug information. An iPhone or iPad needs a `flutter_ios_device_debug_app` as the target, or `--bazel-arg=--ios_multi_cpus=arm64`: without either the build is for the simulator. |
| `--bazel-flutter=<path>` | The stock `flutter` executable or its SDK root. Default: `$FLUTTER_ROOT`, then `flutter` on `PATH`. |
| `--bazel-allow-version-mismatch` | Run a stock tool whose version differs from the rules' Flutter. |
| `--bazel-no-restart` | No hot restart after the launch (see below). |
| `--bazel-reload-compiler=<which>` | The compile server of a debug session: `rules` (the default) or `stock`. See [The reload compiler](#the-reload-compiler). |

## What `run` and `attach` do

1. `bazel build <target>` (with `-c opt` for `--profile` or `--release`; see
   [The mode of the build](#the-mode-of-the-build)) with the
   `flutter_dev_files` aspect, which brings the application's package config and every generated
   Dart source onto disk. The outputs come from the build event file. On `run` in debug mode,
   when the target device is not desktop or web and `--bazel-arg` does not already set
   `--@rules_flutter//flutter:android_abis`, `flutter_dev` queries `adb` (`ro.product.cpu.abi`) for
   the connected Android device's ABI (`arm64-v8a`, `armeabi-v7a`, or `x86_64`) and passes
   `--@rules_flutter//flutter:android_abis=<abi>` so Bazel builds and packs only that ABI.
2. Write `.dart_tool/package_config.json` and `.dart_tool/package_graph.json`. Every package root
   is a `file:` URI: workspace packages and unpatched in-workspace hub `path:` packages are the
   source tree itself, external ones without generated sources are Bazel's repositories, external
   ones with generated Dart sources point to synthesized package directories under
   `.dart_tool/flutter_dev/packages/<package>/`, and `sky_engine` comes from the stock SDK. The
   stock tool, the analyzer and the
   debugger read these. Like `pub get`'s, the config also holds the `dev_dependencies` of
   `pubspec.yaml` and what they depend on (`flutter_test`, `flutter_lints`), which no application
   depends on: the first run builds them from the pub hub the app's `flutter` comes from (their
   package roots only, nothing compiled) and remembers them until the list changes.
3. Link each generated Dart source (gen-l10n output, builder output) pointing at the output Bazel
   writes in the top-level configuration: workspace sources are linked at their source path (where
   the stock generator would write them; exclude those paths from your BUILD globs and `.gitignore`
   them), and external-package sources are linked beside the repository's checked-in files inside
   `.dart_tool/flutter_dev/packages/<package>/` so Bazel's `external/` tree is never written to.
4. Hand over: `flutter run --no-pub --use-application-binary <the build> ...` or
   `flutter attach ...`. On the web, `flutter run -d chrome` compiles and serves the sources
   itself; Bazel's web output is not used. With a `flutter_web_app` or `flutter_web_bundle`
   target, `flutter_dev` passes its `main` (`--target`), `defines` (`--dart-define`),
   `web_defines` (`--web-define`), and `base_href` (`--base-href`, when away from `/`). When
   running a non-web `flutter_application` on a web device in a workspace that also declares a
   `flutter_web_bundle`, `flutter_dev` warns that the web app's settings are not used.

   The stock tool gets the app's `main` as `--target`, relative to the project directory, on
   every platform and for `attach`. Without it the stock tool compiles `lib/main.dart`: at every
   hot restart (the one `flutter_dev` asks for after the launch included), and on the web from the
   start. A `-t`/`--target` of your own must name the same file; another file stops the run
   before the stock tool starts, and so does a `main` outside the project directory. A generated
   `main` is linked at its source path like the other generated sources (step 3).

   The stock tool gets the app's own defines as `--dart-define`s: its `defines`, its
   `dart_defines` and `//flutter:extra_dart_defines`, as Bazel compiled the app with them. So a
   hot restart, a reload and a web session see the same environment as the app Bazel built. A
   `--dart-define` on the command line overrides the app's define of the same key and adds new
   ones. With `--dart-define-from-file` the app's defines are not passed, since they would override
   the file's; put them in the file.

   When the application has a flavor (`flavor` or `default_flavor`), `flutter_dev run` passes
   `--flavor <value>` to the stock tool (on web devices too, where stock `flutter` prints a
   warning that `--flavor` is only supported on Android/desktop/iOS while still setting
   `FLUTTER_APP_FLAVOR` for `appFlavor`; stock `flutter` refuses `--dart-define=FLUTTER_APP_FLAVOR=...`).
   Passing a `--flavor` that differs from the target's flavor—or passing `--flavor` to an
   unflavored target—fails before launching the stock tool; passing the same `--flavor` is
   accepted without duplication. Stock `flutter attach` does not accept `--flavor` (or
   `--dart-define=FLUTTER_APP_FLAVOR=...`), so `flutter_dev attach` validates any given
   `--flavor` against the target, omits `--flavor` when invoking `flutter attach`, and prints a
   note that `appFlavor` after hot reload or restart follows `default-flavor` in `pubspec.yaml`
   if set.

   When the application has a version (`build_name`, `build_number`, their flags, or the pubspec's),
   `flutter_dev run` passes it to the stock compiler (`--extra-front-end-options`), so
   `appBuildName` and `appBuildNumber` stay the application's when the stock tool compiles the
   framework itself, as it does without Bazel's kernel (below). A value with a comma is not passed
   on; a line says so. Stock `flutter attach` has no such option: the two are the pubspec's there
   after such a compile, and a line at the start says so when they differ. A web app gets them in
   debug mode. In profile and release mode, and with `--wasm`, the stock tool gives its web
   compilers the pubspec's after every option, so the app shows those; a line says so when they
   differ.

   In debug mode the stock compiler starts from the kernel Bazel built
   (`--initialize-from-dill=.dart_tool/flutter_dev/seed.dill`), so its first compile is
   incremental instead of the whole program again. The seed is that kernel with the stock tool's
   file URIs, the text of every file older than the build, and the source text cleared for files
   that changed since the build began and for `package:flutter/src/dart_plugin_registrant.dart` (even when the
   incoming kernel embeds source text via `@rules_flutter//flutter:embed_sources`), so the stock
   compiler recompiles them with its own defines (including `-Dflutter.dart_plugin_registrant` for
   hot restart). A seed that left such a newer file without text is written again in the next session.
   On first launch from the seed, the compiled constant in
   `dart_plugin_registrant.dart` still runs Bazel's registrant. It is only used when the stock tool
   would compile the same: no
   `--dart-define` that changes a define of the app's or adds one, widget tracking as the rule
   has it, and no `--dart-define-from-file`, `--extra-front-end-options` or
   `--enable-experiment`. Otherwise the stock tool compiles everything, as it would without
   `flutter_dev`, and the tool prints why.
5. On Android, Linux, and Windows in debug mode, when the seed is used, `flutter_dev run`
   launches directly from the seed kernel so breakpoints bind from the start without a
   post-launch hot restart and `main()` runs only once:
   - On Android, `flutter_dev` requests the `flutter_stock_dev_seed_apk` output group in place of
     the plain APK. Bazel's `FlutterSeedKernel` action rewrites the debug kernel's source URIs
     and embeds source text for the local checkout while clearing the embedded text of
     `package:flutter/src/dart_plugin_registrant.dart`, and `RdfApk` packs `<app>_seed.apk` with
     that
     seed kernel as `assets/flutter_assets/kernel_blob.bin`. `flutter_dev` passes `<app>_seed.apk`
     to `--use-application-binary` and the same seed `.dill` to `--initialize-from-dill`.
   - On Linux and Windows desktop, `flutter_dev run` starts the app from a folder of its own,
     `.dart_tool/flutter_dev/launch/<process id>/`, where `data/flutter_assets/kernel_blob.bin` is
     `.dart_tool/flutter_dev/seed.dill`, so the app starts directly with `file:` URIs. On Linux the
     folder has a copy of the executable (so `/proc/self/exe` and `$ORIGIN/lib` resolve inside it)
     and links to the rest.

   On Windows an app always starts from such a folder, also without the seed, and the folder is a
   copy of the whole app, as big as the app (80 to 100 MB for a small debug app). Windows does not
   delete files that a running program has open, so while an app from `bazel-bin/` runs, the next
   build fails. `flutter_dev` deletes the folder when the session ends. If it was itself ended hard,
   or the app still runs, the next session of the project deletes it once the app is closed.

   Elsewhere (iOS, macOS, `attach`, or when the seed cannot be used), once the app has started `flutter_dev` asks the stock tool for one hot restart (unless `--bazel-no-restart` or
   `--no-hot` is passed). The app starts with the kernel Bazel compiled, whose library URIs no
   file on disk matches, so breakpoints cannot bind to it; after the restart it runs the stock
   tool's own compile, and breakpoints bind from the start (code in `main()` runs again). In
   `--machine` mode `app.started` is held back until the restart is done. The restart costs about
   one second on an Android emulator.

   An app that starts from the seed gets this restart too when a Dart file changed after the build began, for example
   while Bazel compiled: the app was built without that edit. A line names the file.

## The mode of the build

A debug session builds without `-c`, as `bazel test` does. When the compilation mode changes between
two commands, Bazel throws its analysis away and configures everything again; with `-c dbg` here, a
session and the tests beside it would do that to each other. Before the app the tool builds one small file that
says what a build without `-c` is, with your `.bazelrc` and `--bazel-arg`s. It adds `-c dbg`, and says why, where the
plain build does not do:

- it is a release (`--@rules_flutter//flutter:fastbuild_mode=release`, or `-c opt` in `.bazelrc` or in a `--config`);
- it is for a real iPhone (`--bazel-arg=--ios_multi_cpus=arm64`), and `-d` names no other kind of device.

It comes after your `--bazel-arg`s, so a `--config` with `-c opt` in it still gives a debug session. A `-c` of your own
in `--bazel-arg` wins. The tool remembers that a session needs `-c dbg` until your `--bazel-arg`s, `.bazelrc` or
the kind of device change. After a change in a file that `.bazelrc` imports, delete `.dart_tool/flutter_dev/needs_dbg`.

When the app is no debug build after all, for example an Android app with `variant = "release"`, the tool warns that
hot reload does not work.

The Dart side of the app is the same either way. C++, Swift and other native code follow Bazel's mode: without
`-c` they have less debug information, so pass `--bazel-arg=--compilation_mode=dbg` to debug them. Then nothing is asked.

A flag that only the session has also costs the analysis: a `--bazel-arg` that sets a build option, and the
`android_abis` of step 1. Put it in `.bazelrc`, for example
`common --@rules_flutter//flutter:android_abis=arm64-v8a` for the device on your desk. Release builds ignore that setting.

## After an edit

- Dart, in the app or in any workspace package: hot reload (`r`), as with stock `flutter run`.
- An input of a generator (an `.arb` file, a builder input): run `bazel build <generator>`
  (the tool prints the labels), then hot reload. The link already points at that output.
- A project that keeps `l10n.yaml` gets the stock tool's own gen-l10n, which runs at start and
  before every reload and restart and writes `lib/l10n/*.dart` into the source tree (the same
  bytes Bazel writes). `flutter_dev` then does not link those files.
- Kotlin, Swift or any other native code: run `flutter_dev run` again. It rebuilds, and the stock
  tool reinstalls (the APK changed) and relaunches.

## The reload compiler

At a hot reload the stock tool's compile server compiles every library that imports a changed one, directly or
through others. In a large app an edit of a file that many others use takes long for that reason. The rules have a
compile server of their own, built from the same Dart sources, which compiles only what the edit can change.
`flutter_dev run` uses it by default in a debug session with a Dart version that has one: Dart 3.13 (Flutter 3.47).

Nothing else of the session changes: the stock tool starts this compiler in place of its own and sends it the same
requests, so hot reload, hot restart and the expressions of a debugger go through it. What to know:

- **The first session takes longer.** Once for each Dart version Bazel downloads the sources of the Dart SDK and
  compiles the compiler from them, after it has built the app; a line says so. Later sessions find it built, and a
  disk or remote cache serves it too. A version of the rules with another compiler builds it again, and so does a
  session after `bazel clean`. Meanwhile other Bazel commands in the workspace wait, as for every build. Only
  `flutter_dev run` does this: `bazel build` and `bazel test` never fetch or build it.
- **A hot restart compiles the whole app**, as with the stock compiler, and gives the same result. If a hot reload ever
  shows something you do not expect, restart; if the restart shows something else, please report the edit.
- **Errors in other files can come later.** While the file you edit has an error, a file that uses it may not be
  compiled yet. Its own errors then show at the reload after you have cured the first one.

### Back to the stock one

```sh
bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app -d emulator-5554 --bazel-reload-compiler=stock
```

`flutter_dev ide` with the option writes it into the launch configurations. If the stock tool says `The Dart compiler
exited unexpectedly`, run the session again with `--bazel-reload-compiler=stock`, and please report the edit that did it.

### When a session has the stock one

These sessions have the stock compile server without a word. With `--bazel-reload-compiler=rules` on the command line,
one line says why:

- `attach`: stock `flutter attach` has no option for another compile server;
- a web device;
- profile and release mode, `--no-hot`, `--no-resident`, and an app that is no debug build (`-c opt`, an Android app
  with `variant = "release"`), where nothing is reloaded;
- `--local-engine`, whose engine has its own;
- a Dart version that the rules have no compiler for, or a stock tool with another Dart version than the rules
  (`--bazel-allow-version-mismatch`);
- the stock tool's own `--frontend-server-starter-path`: your file is used.

When the compiler cannot be fetched or built, or does not run on your machine, the session starts with the stock one
and a line always says why. The app is built before, so it never fails for that reason. The next sessions of the
project do not try again, because an attempt can take a minute or more, and say so in a line:
`--bazel-reload-compiler=rules` tries again, and so does a new version of the rules, another `--bazel-arg`, a change
of `.bazelrc`, or another proxy (`HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`). The sources come from `github.com` and
`pub.dev`, through Bazel's downloader, so its mirrors and `--distdir` apply.

`flutter_dev` writes `.dart_tool/flutter_dev/reload_compiler/<process id>/`, with the small Dart file that the stock
tool starts, and deletes it when the session ends. On Linux and macOS that file's process becomes the compiler, so the
session has no process more than with the stock one. On Windows a small Dart program stays beside the compiler until
the session ends.

## What the stock tool writes into the project

With `--no-pub` (which `run` passes) the stock tool does not regenerate platform tooling, so it
writes only below `.dart_tool/` (`flutter_build/`, the plugin registrant it compiles in) and
`build/` (its compiler state), both ignored by a `flutter create` `.gitignore`. `flutter_dev`
writes `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, `.dart_tool/flutter_dev/`
and the links of step 3.

## IDEs

`flutter_dev ide --all` (or one or more `--bazel-target=<label>` flags) does the package-config and
generated-source set-up of `run`, copies itself to `.dart_tool/flutter_dev/flutter_dev`, and writes:

- `.vscode/settings.json` (created or updated non-destructively — missing keys are added while
  existing keys, comments, and formatting are never overwritten; if a key already exists, the
  recommended settings are printed without modifying it):
  ```json
  {
    "dart.runPubGetOnPubspecChanges": "never",
    "dart.flutterSdkPath": "<pinned Flutter SDK root>",
    "files.watcherExclude": {"**/bazel-*/**": true},
    "search.exclude": {"**/bazel-*/**": true}
  }
  ```
- `.vscode/launch.json` (merged as JSON with comments — only configurations whose `name` starts
  with `flutter_dev` are updated or pruned when targets are removed, leaving user configurations and
  comments byte-for-byte intact; if the file cannot be parsed, the configurations are printed and
  the command exits non-zero): three entries per target (`flutter_dev run <label>`,
  `flutter_dev run <label> (profile)` with `"flutterMode": "profile"`, and
  `flutter_dev attach <label>`), each carrying `program` (`main` of the application), `--flavor`
  when set, `customTool` pointing at `.dart_tool/flutter_dev/flutter_dev`, and that target's
  `--bazel*` flags in `toolArgs`.
- `.run/flutter_dev<target>.run.xml` (one file per target, with stale `flutter_dev` configs for
  removed targets pruned on the next run): a Flutter run configuration for IntelliJ and Android
  Studio starting from the app's `main` with `--bazel-target=<label>` (and `--flavor` when set) in
  `additionalArgs`, plus an SDK shim in `.dart_tool/flutter_dev/sdk` holding only shared `--bazel*`
  options. Set the project's Flutter SDK path to the shim: its `bin/flutter` is `flutter_dev` and
  every other entry links to the real SDK so commands other than `run` and `attach` pass through.

Do **not** create a `WORKSPACE` file in a `MODULE.bazel` project just to trigger VS Code's legacy
Bazel support — the extension disables the Dart Tooling Daemon when it detects `WORKSPACE`.

The package config holds the `dev_dependencies` as well, so the analyzer resolves
`package:flutter_lints/flutter.yaml` and a test's `package:flutter_test` (`flutter analyze --no-pub`).

## Which `flutter`

The stock tool recompiles the app with its own frontend server and `dart:ui`, so it must be the
Flutter version the rules build with; `flutter_dev` checks the version and refuses another. Neither
`flutter_dev` nor the platform pin commands (`android_pin`, `apple_pin`, `swiftpm_pin`) download
Flutter themselves; they look in order at `--bazel-flutter`, an IDE shim, `$FLUTTER_ROOT`, `flutter`
on `PATH` whose version matches, and the unpacked cache under
`$XDG_CACHE_HOME/rules_flutter/sdk/<version>`. If you do not already have a matching Flutter install,
fetch the pinned release once:

```sh
bazel run @rules_flutter//flutter:flutter -- --version
```

`@rules_flutter//flutter:flutter` prints the archive size, downloads and verifies its SHA-256 digest,
unpacks it into your user cache directory, and forwards commands in your working directory (`--print-root`
prints the unpacked directory; `upgrade`, `downgrade`, and `channel` are disabled because the version is
pinned by `flutter_version` in `MODULE.bazel`).

## Platforms

Linux desktop (`-d linux`), Android emulator (`-d emulator-5554`, x86_64), iOS simulator (`--device=ios-simulator`, `flutter_ios_app`, debug), and macOS desktop (`-d macos`, `flutter_macos_app` `.zip`/`.app`, debug) are wired into the nightly jobs `e2e-hot-reload-linux`, `e2e-hot-reload-android`, `e2e-hot-reload-ios`, and `e2e-hot-reload-macos` in [`.github/workflows/flutter-full.yaml`](../../../.github/workflows/flutter-full.yaml), which run `agent_e2e` against `e2e/stock_dev_loop`. Linux desktop and Android emulator run every night (across both the default and newest listed Flutter lines on Linux desktop, plus a red case verifying broken reload fails); the iOS simulator and macOS desktop nightly legs are wired and await macOS CI verification (iOS simulator was previously tested manually). iOS devices, and iOS/macOS profile and release builds, are untested.

**The iOS app it hands over.** For an iOS app (`.ipa`, or the `.app` of tree outputs) the tool gives the
stock tool a copy in `.dart_tool/flutter_dev/ios_app/<process id>/` whose file dates follow the content, not the
build output. `simctl install` over the app installed before keeps every file whose size and date did
not change, and every file of Bazel's `.ipa` has the date 1980-01-01: given the `.ipa`, the stock tool
unpacks it with those dates, and after an edit that keeps a file's size (one letter of a string) the
simulator runs the old app, its native code included. A run makes the copy afresh; a file whose content
did not change keeps its date, and the app's data on the device stays. Each session has its own copy,
and a run removes the copies of sessions that have ended. A change of a file's mode alone (its size and
content the same) is not installed.
The copy is named after the app's program, by which the stock tool finds the app's lines in the log.

## Driving the app from a script

Agents and end-to-end tests drive a running app through the stock tool's `--machine` protocol:
`flutter_dev run --machine`, then `app.callServiceExtension` against the debug agent,
`app.restart` for reload and restart, `device.takeScreenshot`, and the app's log lines (plain
stdout lines under `flutter run --machine`, or `app.log` events from `flutter daemon`). The agent
is a Dart-only plugin the app depends on; its README (`flutter/debug_agent/README.md`) lists every
command. `agent_e2e` (`tool/agent_e2e.dart`) runs the shared end-to-end dev-loop verification against
`e2e/stock_dev_loop` inside a temporary workspace copy (so sources stay clean): first frame,
all `ext.rules_flutter.*` commands, Dart edit + hot reload preserving widget state, `.arb` edit +
hot reload visibility, VM service breakpoint binding, hot restart resetting state, Dart syntax error
injection + recovery reload, and clean exit with zero orphan child processes (not
looked for on Windows; passing `--device=ios-simulator` also boots an iOS simulator via `ios_simulator_boot.dart` and sets
`--bazel-arg=--ios_multi_cpus=sim_arm64`):

```sh
cd e2e/stock_dev_loop
bazel build @rules_flutter//tools/flutter_dev @rules_flutter//tools/flutter_dev:agent_e2e
FLUTTER_DEV=$PWD/$(bazel cquery @rules_flutter//tools/flutter_dev --output=files 2>/dev/null)
bazel run @rules_flutter//tools/flutter_dev:agent_e2e -- \
  --device=emulator-5554 --target=//:app_x64 --flutter-dev="$FLUTTER_DEV" --screenshot=/tmp/shot.png
```

`--flutter-version=<ver>` sets `flutter.toolchain(flutter_version = ...)` in the temporary copy's
`MODULE.bazel`; when the workspace has a per-line lock folder `line_<major>_<minor>/pubspec.lock` for
that version (for example `line_3_50` for 3.50.3), `agent_e2e` also copies it over the temporary
copy's `pubspec.lock` (keeping `lock = "//:pubspec.lock"` so relative `path:` dependencies still
resolve from the workspace root, and leaving the source workspace untouched).

Legacy `-- <command...>` invocation (for example `-- "$FLUTTER_DEV" run --machine --bazel-target=//:app_x64 -d emulator-5554`) continues to work as well.

## Moving from `flutter_bazel`

`flutter_bazel` (`//tools/dev_tool:flutter_bazel`) is gone. Run `flutter_dev` from the Flutter
project directory; options other than `--bazel*` are the stock tool's.

| `flutter_bazel` | Now |
|---|---|
| `run -t //:app` | `run --bazel-target=//:app` |
| `-d macos`, `-d android:emulator-5554`, `-d ios-simulator:<udid>`, `-d chrome` | `-d macos`, `-d emulator-5554`, `-d <udid>`, `-d chrome`: the stock tool's device ids |
| `-c <config>`, `--build-arg <arg>` | `--bazel-arg=--config=<config>`, `--bazel-arg=<arg>` |
| `--dart-define`, `--route`, `--start-paused`, `--no-hot`, `--profile`, `--machine`, `--web-port`, `--web-hostname`, `--web-launch-url`, `--web-header`, `--web-browser-flag` | the same stock flags |
| `--web-run-headless` | `--web-browser-flag=--headless=new` |
| `--no-devtools` | `--no-devtools` (stock) |
| `--wasm` | `--wasm` (stock), which compiles with the stock tool |
| `--single-apk`, `--vm-service-timeout`, `--allow-no-vm-service` | not needed: the stock tool installs the whole APK and waits for the VM service itself |
| `--watch`, `--no-watch` | none: reload with `r` in a terminal, or `app.restart` |
| `--web-viewport` | none; size the browser window with `--web-browser-flag=--window-size=<w>,<h>` |
| `build -t //:app` | `bazel build //:app` |
| `attach --debug-url <uri>` | `attach --bazel-target=//:app --debug-url <uri>` |
| the HTTP control channel (`/command`, `/commands`) | the stock `--machine` protocol on stdin and stdout: `app.callServiceExtension` with `ext.rules_flutter.<command>` (the app depends on the debug agent) |
| `app.tap`, `app.enterText`, `app.getText`, ... | `app.callServiceExtension` with `ext.rules_flutter.tap`, `enterText`, `getText`, ... |
| `app.pressKey` with a Playwright key name | `ext.rules_flutter.pressKey` with the key's DOM `code`, `modifiers` and `text`; not on the web |
| `app.dumpWidgetTree` | `ext.flutter.inspector.getRootWidgetTree` |
| `app.hotReload`, `app.restart` | `app.restart` with `fullRestart` `false` or `true` |
| `app.buildInfo` | none |
| `app.setViewport` (web) | none |
| `/sessions/<appId>/logs` | plain stdout lines under `flutter run --machine` (`app.log` events from `flutter daemon`) |
| `/sessions/<appId>/screenshot/native` | `device.takeScreenshot` (Android and iOS; the stock tool has none for desktop) |
| native hot patching (`flutter_native_library.hot_patch`), relaunch on a native library change | none: a native change needs `flutter_dev run` again, which rebuilds, reinstalls and restarts |
