# Upgrading rules_dart and rules_flutter

How to move a workspace to a newer release of `ai_rules_dart` or `ai_rules_flutter`. The first part holds the
steps of every upgrade. The second part holds one entry for each breaking change, newest first, with what to
change in your files.

This page is in the root of the repository, not in a release archive. Its address is
<https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading.md>; each release note links to it.

## Every upgrade

Do these in order, from the workspace root. Skip a step that names something your workspace does not have.

1. **Copy the new `MODULE.bazel` block.** Each release note starts with the block to paste: the `bazel_dep`
   lines and the `archive_override` blocks, with their `urls`, `integrity` and `strip_prefix`. Replace your old
   block with it as a whole. A `rules_flutter` release names two modules, `ai_rules_flutter` and the
   `ai_rules_dart` release it needs: change both. With an older `ai_rules_dart` than the one the note names,
   the build can fail to load. If you skip releases, read the entries below of every version in between.
2. **Read the toolchain line.** `flutter.toolchain(flutter_version = ...)` and `dart.toolchain(dart_version = ...)`
   keep the version you name. The README of the new release lists the versions it has: check that yours is
   still among them. A workspace that names no version gets the new release's default.
3. **Resolve `pubspec.lock` again** with the SDK of the rules, not one installed on your machine:

   ```sh
   bazel run @rules_flutter//flutter:pub -- get     # a Flutter workspace
   bazel run @rules_dart//dart -- pub get           # a Dart workspace
   ```

   Run it again with `--directory <path>` for each other package that has its own lock. Commit the new lock.
4. **Run the pins again**, for the platforms you build:

   ```sh
   bazel run //:android_pin     # Android: android_model.json
   bazel run //:apple_pin       # iOS and macOS with CocoaPods: apple_model.json
   bazel run //:swiftpm_pin     # iOS and macOS with SwiftPM: swiftpm_model.json
   ```

   The names are those of your `flutter_android_pin`, `flutter_apple_pin` and `flutter_swiftpm_pin` targets.
   `-- --check` says whether a pin is current without writing it. Commit what they write.
5. **Bring the stock Flutter to the same version.** `flutter_dev` hands the app to the `flutter` tool installed
   on your machine, and refuses one whose version differs from `flutter.toolchain`'s. Install that version and
   point `flutter_dev` at it (`--bazel-flutter=<its bin/flutter>` or `FLUTTER_ROOT`).
6. **Build and test everything:**

   ```sh
   bazel test //...
   ```

   A failure that names a rule, an attribute or a file of the rules: look for it in the entries below.

## Not released yet

The changes on `main` that no release has yet are in
[docs/upgrading/unreleased](https://github.com/SimpleSoftwareOrg/ai_rules_dart/tree/main/docs/upgrading/unreleased),
one file each. They come to this page with their release.

## Breaking changes

### 1.19.0: iOS apps can be analysed with Linux and a Mac execution platform (rules_flutter)

**Who is affected:** Linux workspaces that analyse an iOS app with both `@platforms//host` and a macOS execution platform in `--extra_execution_platforms`.

**Before / after:** analysis used to stop with conflicting `DartQuietVm` and `DartPatchSnapshot` actions when the Flutter toolchain reached the Dart SDK repository on Linux while toolchain resolution chose the Mac. Now the targets that run the programs of the Dart SDK bundled with Flutter (`dart_toolchain`, `module_compiler`, `assets_tool`) carry the constraints of the machine those programs are made for. Mixed builds are experimental and only their analysis is proven so far.

**What to do:** builds that choose their toolchains through Bazel need no change. Naming such a target of another machine by its label (`@..._darwin-arm64//:dart_toolchain` on Linux) now stops with "Unable to find an execution platform"; its steps could not run there before either. To try the analysis with both platforms on Linux, use a configuration that sets `--extra_execution_platforms=@platforms//host,@apple_support//platforms:macos_arm64` and run `bazel build --nobuild --ios_multi_cpus=arm64 -c opt //:app_device` (or `-c dbg //:app` for the simulator).

### 1.19.0: `declare_dart_sdk_toolchains` accepts `exec_compatible_with` (rules_dart)

**Who is affected:** repository rules and rule sets that call `declare_dart_sdk_toolchains` and build with execution platforms of more than one kind.

**Before / after:** the new optional `exec_compatible_with` pins the targets that run the SDK's own programs (the native and cross `dart_toolchain` targets and the module compiler) to the SDK host platform. Omitted or `None`, the targets stay unconstrained as before.

**What to do:** pass the SDK host platform's constraint labels to `exec_compatible_with` when the SDK repository can be selected beside execution platforms of another kind; existing calls need no change.

### 1.18.0: `@rules_dart//dart:test_module_aspect` is removed (rules_dart)

**Who is affected:** builds that set `--@rules_dart//dart:test_module_aspect` in `.bazelrc` or on the command line.

**Before / after:**

```sh
# before
common --@rules_dart//dart:test_module_aspect

# after (remove the line; dart_test uses its default configuration transition)
```

**What to do:**

Remove `--@rules_dart//dart:test_module_aspect` from `.bazelrc` and scripts. Bazel stops with an error if the unknown flag remains. `dart_test_runner_binary` stays as another name of `dart_binary`. `library_kernel_options` still accepts `test_vm` and ignores it.

### 1.18.0: `//flutter:test_bundle_hub_packages` now defaults to `False` (rules_flutter)

**Who is affected:** pubspec-less `flutter_test` targets without an explicit `pub_packages` that rely on assets, fonts, shaders, or licences from a package of the project's `flutter.pub` hub outside their `deps` closure.

**Before / after:**

```starlark
# Before (1.17.x): pubspec-less flutter_test bundled every regular dependency of @<hub>//packages:main.
# After (1.18.0): pubspec-less flutter_test drops the hub edge and bundles only its deps (plus sky_engine in the package config for NOTICES).
flutter_test(
    name = "widget_test",
    main = "test/widget_test.dart",
    deps = ["@deps//:flutter", "@deps//:flutter_test", "@deps//:cupertino_icons"],
)
```

**What to do:**

If a test fails with `Unable to load asset: "packages/<pkg>/<path>".`, add `@<hub>//:<pkg>` to the test's `deps`. For icons from an undeclared hub package (such as `cupertino_icons`), a comparison with a golden turns red since the picture differs, and a test without a golden stays green; add that package to `deps` or restore the old default. To bring back the old behaviour across the whole workspace, add this line to `.bazelrc`:

```text
test --@rules_flutter//flutter:test_bundle_hub_packages=true
```

### 1.17.0: Android: files that come from jars follow `noCompress` (rules_flutter)

**Who is affected:** an Android app with a library whose jar holds files that are no classes, for example a picture
or a model, if

- the file has an ending that Gradle never compresses, such as `.png`, `.webp`, `.mp3`, `.mp4` or `.tflite`; or
- its name ends in an entry of `androidResources.noCompress` in the app's Gradle file.

**Before / after:** these files were compressed in the APK. Now they are stored, as Gradle does it. The app reads the
same bytes as before. A stored file takes its full size, so the APK can become larger. App bundles do not change.

**What to do:** nothing, if you want the APK that Gradle makes. A test that compares the size of the APK with a fixed
number may need a new number.

### 1.17.0: `bazel run //:android_pin` refuses a login in the address of a Maven repository (rules_flutter)

**Who is affected:** Android apps with a repository in a Gradle file whose address holds a login:
`https://user:password@...`, a query such as `?token=...`, or `dl.cloudsmith.io` with its token in the path. A pin
that exists goes on building; the next run of `bazel run //:android_pin` stops and names the repository.

**The password is in your repository:** the pin took over the address as it was, so the login is in
`android_model.json` and in the history of the repository. Change the password or the token on the server; a new pin
alone does not take it out of the history. A key in the path is known for `dl.cloudsmith.io` only: for any other
server, look at `repositories` in `android_model.json` yourself.

**Before / after:** the login leaves the address, and Gradle gets it from the environment or from
`~/.gradle/gradle.properties`:

```kotlin
maven { url = uri("https://user:password@maven.example.com/releases") }  // before

maven {                                                                  // after
    url = uri("https://maven.example.com/releases")
    credentials {
        username = providers.environmentVariable("MAVEN_USER").get()
        password = providers.environmentVariable("MAVEN_PASSWORD").get()
    }
}
```

**What to do:** change the Gradle file as above, give the same login to Bazel with a credential helper in `.bazelrc`,
and pin again:

```
common --credential_helper=maven.example.com=%workspace%/tools/maven_credentials
```

[Private repositories](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#private-repositories)
says what the helper is and has the link to one that takes the token from the environment. A login in `~/.netrc`
works too.

### 1.17.0: `bazel run //:android_pin` refuses Ivy (non-Maven) and `flatDir` artifacts that Bazel fetches (rules_flutter)

**Who is affected:** Android apps whose Gradle build resolves an artifact that Bazel must fetch from an Ivy repository
without `layout("maven")`, or from a `flatDir` repository. An existing pin keeps building; the next run of
`bazel run //:android_pin` stops and names the repository. Compile-only and annotation-processor dependencies of
`gradle_fallback` projects and unreachable library variants are allowed.

**Before / after:** `android_pin` previously wrote wrong Maven addresses (or other repositories' addresses) for
artifacts from pattern-only Ivy and `flatDir` repositories. Now it refuses those repositories because Bazel fetches
only from the Maven layout.

**What to do:** move the artifact to a Maven repository, switch an Ivy repository to `ivy { layout("maven") }`, or, for
a local `.jar`/`.aar` file inside the workspace, reference it with `files(...)` or `fileTree(...)`. See
[Private repositories](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#private-repositories)
and [Local `.jar` and `.aar` files](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md).

### 1.15.0: A program with two builds of one library prints a warning (rules_dart)

**Who is affected:** a `dart_binary`, `dart_test`, or Flutter program whose dependency graph reaches the same library
in two configurations with the same outline but different code (for example, when a transition changes an option on one
path to the library). Programs from sources, web programs, and libraries in the shared base of tests are not covered.

**Before / after:** the linker kept the build that came first in `deps` and dropped the other without saying anything.
Now it compares the two builds and prints a warning naming the library, the folder of each build, and a `bazel cquery`
command to find the path that changes the options:

```text
WARNING: //app:main uses a library in two builds that are not the same. A program can hold only one of the two; the order of `deps` decides which.
```

The linked program does not change yet. A later minor release turns this warning into an error. Equal builds stay
silent.

**What to do:** run the `bazel cquery` command printed by the warning to find the target or attribute that changes the
options on one path, and set the option for the whole program (or remove the extra transition). More on version rules is
in [API stability](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/API-STABILITY.md).

### 1.16.0: Android: hidden files in the asset folders stay out of the app (rules_flutter)

**Who is affected:**

- an Android app that has one of the files below in an Android asset folder: `android/app/src/main/assets`, that of a
  library, or an AAR that Gradle takes from a repository;
- a native app that takes a Flutter module's AAR from a repository, if the module's `pubspec.yaml` lists such a file,
  for example `.env`: for the native app the module's assets are assets of an AAR;
- an app that sets `ignoreAssetsPattern` in its Gradle file.

A Flutter app is not affected in what its own `pubspec.yaml` lists: a `.env` there stays in the app. Nor is an AAR
that `aars` of `flutter_android_app` names: all its assets stay in, though Gradle would filter them.

**Before / after:** the APK and the app bundle held every file of these folders. Now they leave out what Gradle leaves
out:

- files and folders whose name starts with a dot: `.env`, `.gitkeep`, `.DS_Store`, `.well-known/`;
- folders whose name starts with `_`: `_drafts/`;
- `*~`, `*.scc`, `CVS`, `thumbs.db` and `picasa.ini`.

So a file like `.env` in such a folder **was in the apps built before**. If it holds a secret, take the secret as known
to others and replace it.

**What to do:** nothing, if you want the app that Gradle makes. If the app reads one of these files, name the patterns
yourself in the app's Gradle file, for example `android/app/build.gradle.kts`. Your list replaces the whole list
above. This one keeps `.env` and `_drafts/`:

```kotlin
android {
    androidResources {
        ignoreAssetsPattern = "!.svn:!.git:!.ds_store:!*.scc:!CVS:!thumbs.db:!picasa.ini:!*~"
    }
}
```

Then pin again (`bazel run //:android_pin`). Also pin again if your Gradle file has such a list already. A file of a
library also has to pass the patterns of the library's own Gradle file.

### 1.16.0: Android: `noCompress` covers every file whose name ends in the entry (rules_flutter)

**Who is affected:** an Android app whose Gradle file sets `androidResources.noCompress` (`aaptOptions` in old
files), if it has an asset whose name ends in an entry without a dot before it, or if it adds entries for one
variant in `androidComponents`.

**Before / after:** what `noCompress += "model"` does to an asset in the APK. Now it is what Gradle does:

| Asset | Before | Now |
|---|---|---|
| `x.model` | stored | stored |
| `x.supermodel`, `mymodel` | compressed | stored |
| an asset for which only `androidComponents { onVariants { ... } }` has an entry | compressed | stored, after a new pin |

The plain ending counted for resources in `res/raw` already. A stored file takes its full size, so the APK can become
larger. A pin written again can name more entries than before.

**What to do:** nothing, if you want the APK that Gradle makes. Pin again (`bazel run //:android_pin`) when a variant
has entries of its own. To keep `x.supermodel` compressed, write the entry with its dot: `noCompress += ".model"`.

### 1.16.0: `flutter_ios_simulator_debug_app` compiles Dart without `ios_multi_cpus` (rules_flutter)

**Who is affected:** apps of `flutter_ios_simulator_debug_app` over a Dart library whose `srcs`, `deps` or other
attributes are a `select()` on `ios_multi_cpus`.

**Before / after:** the rule sets `ios_multi_cpus` to `sim_arm64`, and the library took that branch. It now takes the
branch of a plain `bazel test`, so that the app and the tests share their modules, and the first build of the app prints
a warning that names the library. With `--ios_multi_cpus=sim_arm64` on the command line nothing changes. Native code,
plugins and assets are built for the simulator as before.

**What to do:** if the app needs the `sim_arm64` branch, put
`common --@rules_flutter//flutter:share_platform_modules=false` into `.bazelrc`.

### 1.16.0: `flutter_test` tracks widget creation, as stock `flutter test` does (rules_flutter)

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

### 1.14.0: On Windows a build hook that downloads fails unless `hook_network` lists its package (rules_dart)

**Who is affected:** workspaces that build on Windows with a pub package whose build hook downloads (such as
`sqlite3` without a user define) and that do not list the package in `hook_network`. On Linux and macOS such a
build fails already.

**Before / after:** the hook downloaded on Windows, and nothing said so. Now its download is refused, and the
build fails with the same message as on the other systems: "The build hook of package:sqlite3 tried to
download at build time". A hook that downloads with another program (`curl`) fails with that program's error,
and the last line names `hook_network`; the cure is the same. Bazel cannot keep an action offline on Windows,
so this is a proxy that refuses connections, not a sandbox: a program that ignores proxy settings still gets
through.

**What to do:** give the package a user define that builds from source, if it has one, or list it:

```starlark
pub.from_lock(
    # ...
    hook_network = ["sqlite3"],
)
```

`flutter.pub` takes the same attribute. [Build hooks](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/pub.md)
describes both ways.

### 1.14.0: A file that lists a web-only library as its part always fails the build (rules_dart)

**Who is affected:** a workspace with a Dart file that has a `part 'x.dart';` line by mistake, where `x.dart` has no
`part of` line and cannot be compiled for the target, for example because it imports `dart:js_interop` and the build is
for the VM. Nothing changes when the listed file compiles for the target: that was an error already.

In a package of another repository, such as one from pub, the file with the mistake is left out, and only a program that
imports it fails. A module of your own under `local_path_override` counts as another repository too, so its mistake is
not reported until a program imports the file.

**Before / after:** the build failed or passed by the order of the two file names. When it passed, the file with the
mistake was left out without a word, as if it were web-only. Now it fails in both orders, with the error that `dart`
gives, and a line that says why the listed file does not compile:

```
org-dartlang-root:///lib/n.dart:1:6: Error: Can't use 'org-dartlang-root:///lib/x.dart' as a part, because it has no 'part of' declaration.
org-dartlang-root:///lib/x.dart cannot be compiled for the target, and a library that compiles names it: compile error: org-dartlang-root:///lib/x.dart:1:8: Error: Dart library 'dart:js_interop' is not available on this platform.
```

**What to do:** import the file instead of listing it, or delete the `part` line. If it is meant to be a part, add
`part of 'n.dart';` to it and move its imports to the library.

### 1.15.0: `flutter_dist --out /folder` writes to another drive on Windows (rules_flutter)

**Who is affected:** scripts on Windows that run `flutter_dist` with `--out` and a path from the root
(`/releases`, `\releases`) or a network folder, and scripts on any system that use one `--out` folder for
apps of different names.

**Before / after:** what `--out` writes to, for a command typed on `D:` with Bazel's output on `C:`:

| `--out` | Before | Now |
|---|---|---|
| `/releases`, `\releases` | `C:\releases` | `D:\releases` |
| `\\server\share\releases`, `//server/share/releases` | `C:\server\share\releases` | the network folder |
| `D:releases`, `\\server`, a name with a `:` | an error, or a folder on `C:` | refused, with the reason |
| a `.git` folder and what is in it, on every system | written | refused |

`flutter_dist` said nothing about the folder. It now names it in its last line, `flutter_dist: written to ...`.
It also deletes the files of its last run only when that run was for the same `app_name`. Files of the old
name stay after you rename an app, and two apps no longer delete each other's files.

`flutter_desktop_export --dest` reads the same spellings now. It took `/releases` for `D:\releases` before,
too, and gave an error for most network folders. It never writes into a `.git` folder.

**What to do:** look for `--out` and `--dest` in the scripts that run on Windows. When a later step takes the
files from `C:\releases`, write the drive: `--out C:\releases`. Otherwise that step finds the files of the
release before the update, without an error.

### 1.15.0: A build without `-c` is now a debug build: add `-c opt` to what you ship (rules_flutter)

**Who is affected:** everybody who builds a Flutter app without `-c`, also through `bazel test //...`, and
takes the result for a release. An Android app is not affected: its `variant` decides. Nor are builds with
`-c dbg` or `-c opt`, `flutter_android_aar` and `flutter_ios_xcframeworks`.

**Before / after:** `bazel build //:my_app_linux` made a release build; now it makes the debug app of `-c dbg`
and prints one line that says so. The same holds for macOS, Windows, web and iOS apps, and for
`flutter_android_bundle` and `flutter_aot_target`. The first such build downloads the debug engine.

**What to do:** add `-c opt` to every command and CI job whose result goes to a user, a store or a tester:

```sh
bazel build -c opt //:my_app_linux
```

`bazel-bin` points to the output of the last command. A `bazel test //...` after the release build points it back
to the debug app. So copy from `bazel-bin` directly after the `-c opt` build, or ask for the path:

```sh
bazel cquery -c opt --output=files //:my_app_linux
```

Give `cquery` the same flags as the build: for an Android release that you build without `-c`, leave `-c opt` out.
If your `.bazelrc` turns on the lint checks, their files are listed too.

Look above all at rules that are not ours (`pkg_tar`, `pkg_deb`, a `genrule`, a script that copies the web
folder): they cannot refuse a debug app. The README shows a guard for them. To keep the old meaning, add this
line to `.bazelrc`:

```
common --@rules_flutter//flutter:fastbuild_mode=release
```

With `fastbuild_mode=debug` in its place you take the new meaning and the printed line goes away.

**Take `-c dbg` out** of your commands, scripts, editor tasks and `.bazelrc`, except to debug native code (C++, Swift)
or for a debug app on a real iPhone. The plain build is now the same debug app, and when `-c` changes between two
commands, Bazel throws its analysis away: `bazel build -c dbg //:my_app_linux` makes the next `bazel test //...`
configure everything again. `flutter_dev` builds without `-c` too. If you keep `fastbuild_mode=release`, keep
`-c dbg` as well.

```sh
bazel build //:my_app_linux    # before: bazel build -c dbg //:my_app_linux
```

**What costs more:** a debug desktop app is about four times as large as a release, so a CI that uploads it or fills
a remote cache with it moves more. And the app that you ship with `-c opt` takes little from a plain
`bazel test //...` that ran before it.

These need a change even when nothing is shipped:

- **A web app** has WebAssembly only in a debug build, no JavaScript. It starts in current versions of Chrome, Edge,
  Firefox and Safari. A browser without WebAssembly garbage collection or WebGL shows a sentence that says so in
  place of the app. For such a browser build with `-c opt`, which has JavaScript too. All of this needs the
  `flutter.js` of the bundle: a page that loads another one, from a CDN for example, stays blank in Firefox and
  Safari.
- **An iOS app for a real device** does not build without `-c`: say `-c dbg` or `-c opt`. If `.bazelrc` has
  `--ios_multi_cpus=arm64` and the app has `tags` without `"manual"`, `bazel test //...` fails on it. Give it
  `tags = ["manual"]`. The simulator now works without `-c`.
- **The size file of an app with `analyze_size = True`** exists in a release or profile build only. The app builds;
  `--output_groups=analyze_size` needs `-c opt`.
- **A test or a script that reads `libapp.so`, `App.framework` machine code or `main.dart.js`** from a plain build
  finds a kernel file or a much larger script there. Build what it reads with `-c opt`.
- **A `flutter_application` inside a transition of your own to `-c opt`** no longer builds in an app without
  `-c`: put the transition around the app.

### 1.15.0: A `flutter_test` with `track_widget_creation = True` no longer quotes the asserts of packages (rules_flutter)

**Who is affected:** a `flutter_test` with `track_widget_creation = True` that reads the message of a
failed `assert` in a package it depends on, one of yours or one from pub, or that you step through with
`bazel run //app:my_test -- --debug`. A test without that attribute never had the source text of its
packages, and does not change.

**Before / after:** the kernel of such a test held the source text of every package it links, and each
test process loaded all of it. It now holds none, so the message of a failed `assert` in a package does
not quote the condition. File, line and column stay, in the message and in the stack trace:

```
before: 'package:my_app/total.dart': Failed assertion: line 3 pos 10: 'n >= 0 && n < 10': is not true.
after:  'package:my_app/total.dart': Failed assertion: line 3 pos 10: '<optimized out>': is not true.
```

Stock `flutter test` shows the condition; these rules do not. An `assert` in the test's own `srcs` still
quotes its condition, and one with a message of its own still prints that message. The asserts of
`package:flutter` change only where tests do not start from a snapshot (Windows, or
`--@rules_flutter//flutter:test_snapshot=false`): elsewhere they did not quote the condition before either.

A debugger attached to such a test reads the source of a package from the test's kernel. A frame in one of
your packages or one from pub now opens an empty document. The stack still names file and line, and the
test's own files still show their source.

**What to do:** nothing, or ask for the text, for one run or in `.bazelrc`. Each test then loads the source
text of everything it links, as before. The flag is experimental:

```
bazel test //app:my_test --@rules_flutter//flutter:embed_test_sources
bazel run //app:my_test --@rules_flutter//flutter:embed_test_sources -- --debug
```

### 1.15.0: The program of an app with an accent in its name is called `Runner` (rules_flutter)

**Who is affected:** apps of `flutter_ios_app` and `flutter_macos_app` whose `app_name` has a letter that
Apple splits into a letter and a mark: `Café`, Korean, Japanese with が, Cyrillic with й or ё, Greek with
accents, Vietnamese. Plain English names, `Straße`, Chinese and most Cyrillic names are not affected.

**Before / after:** the file of the program inside the app had the app's name, and the app's signature was
broken from the start (#1817). The program is now called `Runner`, as in every iOS app of `flutter create`,
and the signature is right. People see the same name as before: on the screen, in the menu bar, in Activity
Monitor and in the messages of the system. `Runner` shows in the names of crash reports, in `ps` and `top`,
and as the file inside the `.dSYM` folder.

**What to do:** for an iPhone app nothing, unless a script of yours names the program's file. Give a Mac app
a program name of its own, for example `executable_name = "Cafe"`. Otherwise `killall Café` and `pkill Café`
find nothing any more, and `pkill -x Runner` ends every app whose program has that name. A `select()` as
`app_name` or `executable_name` is not checked: give such an app a plain `executable_name` yourself.
An `executable_name` with such a letter is now an error of the build. An app extension or a watch app of
your own has the same fault: give it a plain `executable_name` too.

### 1.15.0: A `flutter_test_group` fails when a file loads a font or creates a binding it cannot share (rules_flutter)

**Who is affected:** workspaces that use the experimental `flutter_test_group`. A group that passes today can
fail after the update, also when none of its tests is wrong, if one of its files

- loads a font in its `main()`, a test, `setUp` or `setUpAll`;
- creates a widget binding in a test, `setUp` or `setUpAll`, such as
  `setUpAll(TestWidgetsFlutterBinding.ensureInitialized)`, and no `main()` and no `flutter_test_config.dart`
  creates one;
- creates a binding of another class than `AutomatedTestWidgetsFlutterBinding` in its `main()`, most often with
  `WidgetsFlutterBinding.ensureInitialized()`.

A single `flutter_test` does not change.

**Before:** the font or the binding stayed for the files after it, so a test could pass in a group and fail alone.

**After:** the group fails, and the message names the file and says what to do.

**What to do:**

- A font: load it in `flutter_test_config.dart` before `testMain()`.
- A binding: make this the first line of `main()` in the file, and in every other file that creates one:

  ```dart
  TestWidgetsFlutterBinding.ensureInitialized();
  ```

  A file that needs a binding class of its own: create it in `flutter_test_config.dart`.
- Or take the file out of the group.
- A group also refuses members that differ in `language_version`, or where only some state one: set the same on all.

### 1.15.0: Which rules of your own see a debug build without `-c` (rules_flutter)

**Who is affected:** workspaces that decide something by the compilation mode themselves. There are two kinds:

- a `config_setting` of your own on `compilation_mode`, or a rule that reads `ctx.var["COMPILATION_MODE"]`;
- a rule that calls `flutter_kernel_compile_action` and does not have `FLUTTER_KERNEL_COMPILE_ATTRS` in its
  `attrs`, but copies of single attributes.

**Before / after:** a build without `-c` is a debug build of the app, but Bazel's `compilation_mode` is still
`fastbuild`. A `select()` on `{"compilation_mode": "dbg"}` then gives the app its release side. A rule with
`FLUTTER_KERNEL_COMPILE_ATTRS` follows the mode of the app, also when it compiles ahead of time: the code then has
its asserts on, as with `-c dbg`. A rule without them cannot see the mode: as before, only `-c dbg` turns the
asserts on.

**What to do:** in a `select()`, use the setting of the rules in place of your own:

```starlark
select({
    "@rules_flutter//flutter:debug": [...],
    "//conditions:default": [...],
})
```

In a rule that has the app, read `ctx.attr.app[FlutterApplicationInfo].mode`: `"debug"`, `"profile"` or
`"release"`. In a rule over `flutter_kernel_compile_action`, add the attributes, as the documentation of
`flutter:utils.bzl` shows:

```starlark
attrs = {...} | FLUTTER_KERNEL_COMPILE_ATTRS,
```

### 1.15.0: A debug web app has one output, its folder (rules_flutter)

**Who is affected:** a script, a `filegroup` or a `$(locations)` that takes one of the files a `flutter_web_app` or
`flutter_web_bundle` had beside its folder with `-c dbg`.

**Before / after:** `<name>_web` had eight or more files beside it. `flutter_dev` read them when it still served
the app itself, and they made `$(rootpath :web)` fail. The folder is now the only output, as in a release. It
does not hold those files.

**What to do:** take the file from where it comes from:

| Before | Now |
|---|---|
| `<name>_ddc_outline.dill` | `@flutter_web_sdk//:web-sdk/kernel/ddc_outline.dill` |
| `<name>_ddc_libraries.json` | `@flutter_web_sdk//:libraries_json` |
| `<name>_ddc_dart_sdk.js` | `@flutter_web_sdk//:ddc_dart_sdk_js` |
| `<name>_ddc_module_loader.js` | `@flutter_web_sdk//:dart-sdk/lib/dev_compiler/ddc/ddc_module_loader.js` |
| `<name>_ddc_stack_trace_mapper.js` | `@flutter_web_sdk//:dart-sdk/lib/dev_compiler/web/dart_stack_trace_mapper.js` |
| `<name>.package_config.json`, `<name>_build_package_config.json` and the package folders beside it | `flutter_dev ide` writes `.dart_tool/package_config.json` |
| `<name>_dev_flutter_bootstrap.js`, `<name>_plugin_registrant.dart` | none: they were parts of the old dev loop |

### 1.15.0: Commands that ship an app refuse a debug build, and an AAR is always a release (rules_flutter)

**Who is affected:** scripts that run `flutter_macos_notarize` with `-c dbg`; Android apps that take a
`flutter_android_aar`, and builds of one with `-c dbg`; workspaces with a transition of their own around a
`flutter_application`; Linux integration tests with `profile = True`.

**Before / after:** `flutter_macos_notarize` took a debug app; now it stops and names the command with `-c opt`.
`flutter_android_aar` failed with `-c dbg`; now it builds the release AAR whatever `-c` says, or the profile
AAR with `--@rules_flutter//flutter:profile`. An Android app that takes an AAR through `aars` gets one of
the mode of the Flutter engine that its Gradle file names. Before, a release app built with the profile setting
carried a profile AAR, which its engine cannot start. With the debug engine the app does not build: there is no
debug AAR.

An app does not build when its `flutter_application` has another mode than the app around it, as with a
transition of your own around the `flutter_application` alone. Before, it built and could not start.

`flutter_dist`, `flutter_desktop_export` and `flutter_symbols_upload` refuse a debug app that was built without
`-c`. With `-c dbg` they take it.

A Linux `flutter_integration_test` with `profile = True` is now a profile app under every `-c`. Before, only its
program was: the engine followed the build, and with `-c dbg` the test did not compile. `//...` therefore
builds the packages, plugins and engine files of such a test a second time, in profile mode, unless the whole
build is `-c opt --@rules_flutter//flutter:profile`.

**What to do:** notarize with `-c opt`. Name the `_release` artifacts of `io.flutter` in the Gradle file
of an app that takes an AAR, for its debug variant too, and run the pin again. Put a transition of your own
around the app (`flutter_linux_app`, `flutter_ios_app`, ...), so that its `flutter_application` follows it.

### 1.13.1: The lint and format checks reach the `manual` members of a test group (rules_dart)

**Who is affected:** workspaces that apply the `dart_analyze` aspect and have a `dart_test_group` or a
`flutter_test_group` with members tagged `manual`. The check is in rules_dart, so for a Flutter
workspace it begins with the `ai_rules_dart` release it names.

**Before / after:** the aspect did not check `manual` members, and nothing said so. Now the group
checks them. If one has a finding, `bazel test //...` fails, although it passed before the update.

**What to do:** repair what the build prints. To put it off, tag the member `no-dart-analyze` or
`no-dart-format`; on the group these tags do nothing. A `dart_analysis_test` that you wrote only for
such members is no longer needed.

### 1.13.0 / 1.14.0: Module compiler workers keep large packages that you edit, up to 3 GB each (rules_dart / rules_flutter)

**Who is affected:** workspaces where large packages of fewer than 2,048 files are edited: two or
more in turn, or one that alone takes a worker over its budget (seen with 40 MB of dense code).
Nothing breaks, and no output changes: a `DartKernel` worker holds more memory after such edits. A
build that nobody edits, on workers that hold no edited package, takes what it took before. So does
`DartKernelBig`, and a workspace that imports `dart/consumer_low_ram.bazelrc` or sets `--max-rss-mb`
or `--evict-others-above-mb` for `DartKernel` below 3072 itself. A Flutter workspace compiles with
the worker that its rules_flutter ships, so there this begins with the rules_flutter release.

**Before / after:** a worker dropped the packages being edited when it held more than 1,024 or 1,536
MB after a request, so each edit compiled a whole package. It now keeps them below 3,072 MB. With
two packages of 55 MB of source the later edits take 3 to 4 % of the instructions, and the idle
worker holds 2.3 GB instead of 1.2 GB. A package of 40 MB, made for the measurement of dense
generated classes and edited alone, took a whole compile at almost every edit; its later edits now
take 1 to 4 % of that, and the idle worker holds 1.8 GB instead of 0.04 GB. In all, an idle worker
held 0.7 to 1.8 GB more after edits of such packages, up to 2.4 GB more with two of 95 MB, and
nothing more after edits of a package of 300 files. That is for each worker: `dart/consumer.bazelrc`
allows two, and two that each held a pair of 55 MB packages held 4.7 GB together (an older count,
from before this was the default).

If you set `--experimental_total_worker_memory_limit_mb`, Bazel may stop such a worker when it is
idle, and the next edit starts over. With `--experimental_worker_memory_limit_mb`, a limit for a
single worker, Bazel may stop one that is at work, which can fail the build: if yours is below 3 GB,
set `--max-rss-mb` for `DartKernel` to the same number or less, or turn this off.

While a worker holds an edited package, the whole compile of another large one takes more: for 55 MB
of source next to 55 MB that is 15 % more instructions, and a peak of 2.9 GB instead of 1.7 GB (an
older count too).

**What to do:** nothing, or turn it off with one line in `.bazelrc`:

```
common --worker_extra_flag=DartKernel=--kept-rss-cap-mb=0
```

### 1.0.0: `flutter_test` coverage writes workspace paths and obeys `--instrumentation_filter` (rules_flutter)

**Who is affected:** scripts or CI checks that parse `SF:` paths from `flutter_test` LCOV reports, or coverage runs that expected the test entrypoint itself or external packages to appear without `--instrument_test_targets=true` (`#523`).

**Before / after:** `flutter_test` previously wrote raw VM script URIs (`package:...`, `org-dartlang-app:///...`) for the test's own package. It now matches `dart_test`: `SF:` records use workspace-relative paths (`app/lib/foo.dart`, or `bazel-out/<cfg>/bin/...` for generated `.dart` files), obey Bazel's `--instrumentation_filter` and `--instrument_test_targets`, and drop unmapped framework/SDK scripts so combined `dart_test` + `flutter_test` LCOV reports resolve directly against workspace sources. (`flutter_prebuilt_test` has no `deps` or `srcs` and keeps the VM's script URIs.)

**What to do:** update any report checks that matched `SF:package:...` or `SF:org-dartlang-app:///...` to workspace-relative paths, pass `--instrumentation_filter` when scoping libraries across packages, and pass `--instrument_test_targets=true` if test files themselves should appear in LCOV.

### 1.0.0: `//dart/lints:rules_dart_project_lints` is private and custom lints are unsupported (rules_dart)

**Who is affected:** targets or custom analyzer workers that depend on
`@rules_dart//dart/lints:rules_dart_project_lints` (`#1151`). Normal `BUILD` and `MODULE.bazel`
users are unaffected.

**Before / after:** `@rules_dart//dart/lints:rules_dart_project_lints` previously had
`//visibility:public`, which implied downstream targets or extended analyzer workers could reuse
or depend on custom lints. It is now restricted to `rules_dart`'s internal analyzer tools
(`//dart/private/tools:__pkg__`), and custom lints are documented as unsupported (only the pinned
SDK lint rules and `analysis_options.yaml` settings are supported).

**What to do:** remove any dependency on `@rules_dart//dart/lints:rules_dart_project_lints` from
your `BUILD` files and stop relying on custom lints or analyzer `plugins:` in `dart_analyze` (see
`docs/API-STABILITY.md` and `rules_dart/README.md#analyzer-limits`).

```starlark
# before
deps = [
    "@rules_dart//dart/lints:rules_dart_project_lints",
]

# after: remove the internal dependency (custom lints are unsupported)
deps = []
```

### 1.0.0: App macro internal targets are private, and Android `<name>_symbols` replaces `_debug_info` / `_obfuscation_map` (rules_flutter)

**Who is affected:**

- Any target or script outside the app's own `BUILD` package that referenced internal helper targets created by `flutter_android_app`, `flutter_linux_app`, `flutter_windows_app`, `flutter_ios_app`, `flutter_macos_app`, `flutter_ios_framework_gen`, `flutter_ios_xcframeworks`, or `flutter_ios_simulator_build_test` (`#436`).
- Android builds that referenced an app's removed `<name>_debug_info` or `<name>_obfuscation_map` targets (`#436`).

**What to do:**

- Depend only on the public targets documented in `rules_flutter/README.md` (**Outputs**): `<name>` (and `<name>_version` on iOS/macOS when `version` is unset, plus `<name>_apk`, `<name>_bundle`, `<name>_symbols`, `<name>_install`, `<name>_mapping`, `<name>_sign`, and `<name>_bundle_sign` on Android). Every other target an app macro declares is now `visibility = ["//visibility:private"]` and `manual`; for custom Apple assembly, use the composable Tier-2 rules (`flutter_ios_framework_gen`, `flutter_ios_registrant_gen`, `flutter_macos_framework_gen`, etc.) instead of an app macro's `__<name>_*` internals.
- On Android, replace `<name>_debug_info` and `<name>_obfuscation_map` with `<name>_symbols` (or its `debug_info` and `obfuscation_map` output groups):

```starlark
# before
filegroup(
    name = "symbols",
    srcs = [
        ":app_debug_info",
        ":app_obfuscation_map",
    ],
)

# after
filegroup(
    name = "symbols",
    srcs = [":app_symbols"],
)
```

### 1.0.0: Internal attributes, settings, and plumbing files moved out of the public API (rules_flutter)

**Who is affected:** targets that passed internal attributes (`module_deps` on
`flutter_application`, `apple_model` or `pod_linkage` on `flutter_ios_app`, `engine_revision`,
`native_debug_symbols`, `flutter_mode`, or `android_abi` on `flutter_android_bundle`, `ios` on
`flutter_drive_test`), code that loaded moved plumbing files or helpers
(`@rules_flutter//flutter:dev_files.bzl`, `@rules_flutter//flutter:repositories.bzl`,
`flutter_assets_tool`, `flutter_assets_tool_sources`, `HOST_COMPATIBLE`,
`flutter_aot_gen_snapshot_flags`, `flutter_pub_scc_member_target`, `pinned_download`,
`pinned_download_and_extract`), targets referencing `//flutter/settings:plugins_from_model` or
`:plugins_from_model_on`, or rules calling `resolve_exec_dart(ctx, ...)` /
`resolve_exec_dart_vm(ctx, ...)` with a second argument (`#435`).

**What to do:**

- Remove internal attributes from `BUILD` files (`flutter_ios_app` with a pinned CocoaPods model is
  loaded from `@apple_model//:defs.bzl`; `flutter_android_bundle` reads mode from `-c dbg` /
  `-c opt` / `--@rules_flutter//flutter:profile` and ABI from `--platforms` /
  `--android_platforms`).
- Replace internal loads of `//flutter:dev_files.bzl`, `//flutter:repositories.bzl`,
  `//flutter:toolchain.bzl` (asset tool helpers), and `//flutter:utils.bzl` (download,
  `HOST_COMPATIBLE`, `flutter_aot_gen_snapshot_flags`, `flutter_pub_scc_member_target`) with
  `//flutter/internal:dev_files.bzl`, `//flutter/internal:repositories.bzl`,
  `//flutter/internal:toolchain.bzl`, and `//flutter/internal:utils.bzl` if needed; external users
  should use only the public `//flutter:*.bzl` APIs.
- Update any reference to `//flutter/settings:plugins_from_model` or `:plugins_from_model_on` to
  `//flutter/private/settings:plugins_from_model` / `:plugins_from_model_on`.
- Call `resolve_exec_dart(ctx)` and `resolve_exec_dart_vm(ctx)` with `ctx` only.

### 1.0.0: Unified `minimum_os_version`, `android_package`, and `flutter_ios_simulator_debug_app` (rules_flutter)

**Who is affected:** targets that pass both the old and new attribute names together (`min_os_version` + `minimum_os_version` on `flutter_application` or `flutter_aot_target`, or `package_name` + `android_package` on `flutter_android_aar` or `flutter_drive_test`), or any caller of the old names (`min_os_version`, `package_name` on AAR/drive tests, or `ios_sim_debug_app`) (#438).

**Before / after:** passing both old and new attribute names on the same target now fails analysis; each old name still works on its own with a deprecation notice (including a `buildozer` migration command) and will be removed in 2.0.0. In addition, `flutter_ios_app` and `flutter_macos_app` warn when their explicit `minimum_os_version` differs from an explicit `minimum_os_version` on `flutter_application`.

**What to do:** migrate to the unified names (or run the printed `buildozer` commands):

```sh
buildozer 'rename min_os_version minimum_os_version' //...:%flutter_application //...:%flutter_aot_target
buildozer 'rename package_name android_package' //...:%flutter_android_aar //...:%flutter_drive_test
buildozer 'set kind flutter_ios_simulator_debug_app' //...:%ios_sim_debug_app
```

And update `load("@rules_flutter//flutter:ios.bzl", ...)` imports from `ios_sim_debug_app` to `flutter_ios_simulator_debug_app`.

### 1.0.0: Internal helpers moved to `dart/internal` and `dart/pub/internal` (rules_dart)

**Who is affected:** rule sets and custom `.bzl` extensions that load internal helpers from
`@rules_dart//dart:import_check.bzl`, `@rules_dart//dart:prebuilt_tools.bzl`,
`@rules_dart//dart:project.bzl`, `@rules_dart//dart/pub:*.bzl` (other than `defs.bzl` and
`extensions.bzl`), or the non-public helpers previously re-exported from
`@rules_dart//dart:utils.bzl`, or that load `dart_toolchain` from
`@rules_dart//dart:extensions.bzl` (#434). Normal `BUILD` and `MODULE.bazel` consumers are
unaffected.

**What to do:** `@rules_dart//dart:utils.bzl` now exports only the public Dart rule helpers
(`DartKernelInfo`, `dart_info`, `dart_info_no_package`, `dart_analyzable_info`, `collect_packages`,
`collect_transitive_srcs`, `generate_package_config`, `runfiles_path`, `derive_lib_root`,
`derive_package_name`). Load internal helpers from `@rules_dart//dart/internal:*` and
`@rules_dart//dart/pub/internal:*` instead (1-release compatibility shims remain at the old paths
and print a deprecation notice on load).

### 1.0.0: The `xtool` backend is removed (rules_flutter)

**Who is affected:** builds that target iOS or macOS on Linux with `xtool`, pass `backend = "xtool"` or
xtool signing attributes, set `--@rules_flutter//flutter/settings:apple_backend=xtool`, call
`flutter.darwin_sdk(...)`, or load `flutter_darwin_xcframework_import`, `flutter_xtool_ios_bundle`,
or `flutter_xtool_macos_bundle` (#884).

**What to do:** build iOS and macOS apps on a Mac with the default backend, `rules_apple`. Delete
these from your build:

- `backend = "xtool"` on `flutter_ios_app`, `flutter_macos_app`, the engines, the runner libraries,
  and `flutter_apple_plugin_library`.
- The signing attributes `zsign`, `certificate`, `certificate_password`, `certificate_password_env`,
  and `certificate_password_file`.
- `--@rules_flutter//flutter/settings:apple_backend=xtool`.
- Any `flutter.darwin_sdk(...)` tag in `MODULE.bazel`.

Replace `flutter_darwin_xcframework_import` with `flutter_apple_xcframework_import`. Replace
`flutter_xtool_ios_bundle` and `flutter_xtool_macos_bundle` with `flutter_ios_app` and
`flutter_macos_app`. An unsigned iOS device bundle has no replacement.

### 1.0.0: Android native code on the Dart side must target at most the app's `minSdk` (rules_flutter)

**Who is affected:** Android apps (`flutter_android_app`) whose Dart side packages native libraries
(FFI libraries, `package:jni`, a plugin's `native_deps`, or build hooks) targeting an Android API
level higher than the variant's `minSdk` (#894). Previously, `rules_android_ndk` defaulted to API
31, so libraries like `libdartjni.so` built with ELF TLS and failed to load on Android 7 to 9.

**What to do:** depending on where the library comes from:

- **Built with the NDK's C toolchains** (`cc_shared_library`, `package:jni`, `native_deps`): call
  `android_ndk_repository_extension.configure(api_level = <minSdk>)` in `MODULE.bazel`.
- **Built by a package's build hook** (when `minSdk` is below 24): add
  `build --@rules_dart//dart:hook_android_api=<minSdk>` to `.bazelrc` (the flag defaults to 24).
- **Prebuilt** (a vendored `.so` or one downloaded by a hook): obtain a build for `minSdk` or lower,
  raise `minSdk`, or—if the library is known to load on the older devices—list its file name in
  `native_above_min_sdk = ["libvendor.so"]` on `flutter_android_app`.

```starlark
# MODULE.bazel (when the app's minSdk is 24)
android_ndk = use_extension("@rules_android_ndk//:extension.bzl", "android_ndk_repository_extension")
android_ndk.configure(api_level = 24)
use_repo(android_ndk, "androidndk")
```

### 1.0.0: `flutter_test` honours `// coverage:ignore-*` comments and rejects unbalanced blocks (rules_flutter)

**Who is affected:** `flutter_test` targets run under `bazel coverage` whose covered workspace or generated `.dart` files contain `// coverage:ignore-line`, `// coverage:ignore-start`/`// coverage:ignore-end`, or `// coverage:ignore-file` directives (#914). Targets that previously counted ignored lines will now omit them from LCOV output (matching `flutter test --coverage`), and coverage collection will fail if a covered file contains an unmatched or nested `coverage:ignore-start` / `coverage:ignore-end` directive.

**What to do:** balance or remove stray `// coverage:ignore-start` / `// coverage:ignore-end` comments in covered files, and update any coverage assertions or thresholds that previously included ignored lines.

### 1.0.0: Removed internal `identity_from_pubspec` attribute from `dart_binary` and `dart_test` (rules_dart)

**Who is affected:** `dart_binary` and `dart_test` targets that set `identity_from_pubspec` in a
`BUILD` file (`#435`).

**What to do:** delete `identity_from_pubspec` from `BUILD` files; the `dart_binary` and
`dart_test` macros infer package identity from `pubspec.yaml` automatically.

### 1.0.0: `flutter_engine_artifacts` requires `engine_revision` and `*_sha256` when called directly (rules_flutter)

**Who is affected:** direct callers of `flutter_engine_artifacts` (moved to
`@rules_flutter//flutter/internal:repositories.bzl`) that omit `engine_revision`, `dart_sdk_sha256`,
`host_tools_sha256`, or `patched_sdk_sha256` without `local_path` (#799). Callers using
`flutter.toolchain(...)` or `flutter_register_toolchains(...)` are unaffected.

**What to do:** pass `engine_revision`, `dart_sdk_sha256`, `host_tools_sha256`, and
`patched_sdk_sha256` explicitly on direct `flutter_engine_artifacts` calls (or switch to
`flutter_register_toolchains`).

### 1.0.0: `flutter_ios_app(exclude_plugins = ...)` no longer compiles or links excluded plugins, and `ios_plugin_*` renamed to `apple_plugin_*` (rules_flutter)

**Who is affected:**

- Any `flutter_ios_app` or `flutter_ios_runner_lib_gen` setting `exclude_plugins` whose app relied
  on the excluded plugin's native library still being compiled and linked while omitting only
  registration (#437).
- Any `flutter.pub` tag using `ios_plugin_defines` or `ios_plugin_deps` (deprecated, still
  working in 1.x with a message).

**What to do:**

- If you used `exclude_plugins` to omit registration while still linking the pub plugin's library,
  that is no longer supported under `exclude_plugins`: `exclude_plugins` now neither compiles, nor
  links, nor registers the named implementing package (`url_launcher_ios`). If your runner provides
  the native library itself and still wants the registrant to register it, use
  `runner_provided_plugins` instead.
- Rename `ios_plugin_defines` -> `apple_plugin_defines` and `ios_plugin_deps` ->
  `apple_plugin_deps` on `flutter.pub`. Both attributes apply to iOS and macOS alike; the old names
  print a deprecation warning and will be removed in 2.0.0.
- `android_model` and `apple_model` are now also exported from
  `@rules_flutter//flutter:extensions.bzl` (the existing `@rules_flutter//flutter:android.bzl` and
  `@rules_flutter//flutter:ios.bzl` paths stay valid and share the exact same repositories).

```starlark
# before
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    ios_plugin_defines = {"permission_handler_apple": ["PERMISSION_CAMERA=1"]},
    ios_plugin_deps = {"my_plugin": "//third_party:bigint"},
)

# after
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    apple_plugin_defines = {"permission_handler_apple": ["PERMISSION_CAMERA=1"]},
    apple_plugin_deps = {"my_plugin": "//third_party:bigint"},
)
```

### 1.0.0: Project `flutter_test`s share one asset tree (rules_flutter)

**Who is affected:** qualifying `flutter_test` targets in a project's own package (`PROJECTS`)
whose tests read `LicenseRegistry` or `NOTICES.Z` expecting licences from each test's own `deps`
closure (#868).

**Before / after:** a project's `flutter_test`s with `pubspec = "pubspec.yaml"`, matching
`pubspec_srcs` and `pub_packages`, and no `asset_transformers`, `build_name`, `build_number`, or
code assets now share one hidden `flutter_test_assets` target (`_flutter_test_assets`) per
package. Previously, each test built its own bundle whose `NOTICES` reflected that test's own
`deps` closure; now `NOTICES` comes from the shared target's `pub_packages` (the project's regular
dependencies, `@<hub>//packages:main`) and project licence (`NOTICES` / `LICENSE`), matching stock
`flutter test`.

**What to do:** if a test needs closure-scoped `NOTICES`, opt out on that target with
`test_assets = False`; if it expects dev dependencies from the lock in `NOTICES`, pass
`pub_packages = "@<hub>//packages"` (or point `test_assets` at a custom `flutter_test_assets`
target).

```starlark
# before (each test bundled its own closure's NOTICES)
flutter_test(
    name = "license_test",
    main = "test/license_test.dart",
    pubspec = "pubspec.yaml",
    deps = ["@deps//:flutter", "@deps//:flutter_test", ":extra_pkg"],
)

# after (opt out to keep per-test closure-scoped NOTICES)
flutter_test(
    name = "license_test",
    main = "test/license_test.dart",
    pubspec = "pubspec.yaml",
    test_assets = False,
    deps = ["@deps//:flutter", "@deps//:flutter_test", ":extra_pkg"],
)
```

### 1.0.0: `ios_podfile_lock`, `ios_pod_deps` and `ios_pod_ignore` are removed (rules_flutter)

**Who is affected:** a `flutter.pub` tag that sets any of the three. They never built a pod
themselves: every pod had to be mapped by hand or ignored (#756).

**What to do:** delete the three attributes. Then pick one of these:

- If you mapped pods to your own targets, map each plugin once with `apple_plugin_deps`. The label
  holds every native dependency of that plugin.
- If your app uses CocoaPods and you want the pods built for you, pin them with `flutter_apple_pin`
  (`apple_model.json`, see `rules_flutter/docs/ios-pods-from-model.md`).
- If your app uses SwiftPM and you want the Swift packages built for you, pin them with
  `flutter_swiftpm_pin` (`swiftpm_model.json`, see `rules_flutter/docs/swiftpm-user-guide.md`).

Both models (`apple_model.pin` and `swiftpm_model`) are stable and supported on iOS for all of 1.x, and neither is preferred (on Flutter 3.44, iOS uses `apple_model.pin` only for now; see [the support policy](SUPPORT.md)). An app can also use both on one hub, as stock Flutter's mixed mode does; that is stable too ([support policy](SUPPORT.md)).

```starlark
# before
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    ios_podfile_lock = "//ios:Podfile.lock",
    ios_pod_deps = {"BigInt": "//third_party:bigint"},
)

# after
flutter.pub(
    name = "deps",
    lock = "//:pubspec.lock",
    apple_plugin_deps = {"my_plugin": "//third_party:bigint"},
)
```

**Deprecated in the same release, still working:** `swift_package_resolved`,
`swift_package_sha256` and `swift_package_build_files`. An iOS app moves to `swiftpm_model` (or to
`apple_model.pin` if it builds its plugins with CocoaPods).
A macOS app keeps them until a macOS model exists. They are removed in 2.0.0.

### Before 1.0.0

Releases before 1.0.0 have no entries here. Their release notes list the breaking changes under **Breaking**:
[releases of both modules](https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases). These guides cover the
larger ones:

- [Moving from the removed `android_binary` macros](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#moving-from-the-removed-android_binary-macros)
  to the Android model (rules_flutter).
- [Migrating from the attribute-based asset rules](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/assets.md#migrating-from-the-attribute-based-rules)
  (rules_flutter).
- [Migrating to `dart_build_runner`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/build_runner.md#migration)
  (rules_dart).
- [Migrating to the kernel default](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/dev-loop.md#migrating-to-the-kernel-default)
  of the dev loop (rules_dart).
- [Moving from `flutter_bazel` to `flutter_dev`](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/tools/flutter_dev/README.md#moving-from-flutter_bazel)
  (rules_flutter).

## Writing an entry

Each entry is a file of its own until its release: see
[Writing an upgrade entry](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/docs/upgrading/unreleased/README.md).
