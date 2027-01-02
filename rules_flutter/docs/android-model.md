# Android from the Gradle model

A Flutter app's Android side is built from a description that Gradle writes once, the *pin file*
(`android_model.json`). Gradle evaluates the app's and every plugin's Android project and resolves the
Maven graph; Bazel builds from the result. No Gradle file is read by the rules, and no Gradle runs in a
build.

## What you run and what you check in

1. The app has its stock Android project (`android/`, as `flutter create --platforms=android .` writes
   it), and `flutter pub get` has run.
2. `bazel run //:android_pin` runs the app's own Gradle wrapper with an init script and writes
   `android_model.json` beside `pubspec.yaml`. Check it in.
3. `bazel build //:app` builds the split APKs of the debug build; `bazel build //:app_apk` the same app
   as one APK; `bazel run //:app_install` sends the splits that changed to a device and starts the app.
   `bazel run //:app_install` also builds the splits (they are its `data`), so after an edit that one
   command is the whole loop. Do not run `bazel build //:app` first: it adds a second Bazel invocation
   (a second analysis and server round trip, about 0.6 s on the 2,000-library app) and builds nothing
   the run would not. See "Installing to a device" below.
4. A release or profile build is another `flutter_android_app` with `variant = "release"` (or
   `"profile"`); see "Release and profile builds" below.

No `.bazelrc` Java flags are required: `android_pin` and Android build, install, signing, and check
targets transition automatically to Java 17+ (`remotejdk_17` by default, tested on JDK 17, 21, and
25) while preserving any `--tool_java_*` setting at `17` or newer. If an app uses third-party
Java 17+ KSP or annotation processors inside Kotlin compilation (which runs in `rules_kotlin`'s
worker rather than the Android tool wrapper), set `common --tool_java_language_version=17` and
`common --tool_java_runtime_version=remotejdk_17` (or `25`).

Pin again when a Gradle file of the app (or its `buildSrc`, a `google-services.json`, see below)
changes, or the plugins of `pubspec.lock` that have an Android
side do (one added, removed, or at another version). A build whose files or plugins differ from what the
pin was computed from fails and names them and the command:

```
//:android_model.json is stale: it was written by Gradle for other contents of
  android/app/build.gradle.kts
//:android_model.json is stale: pubspec.lock has other plugins with an Android side than it was written for
  url_launcher_android 6.3.36 (the pin has 6.3.35)
Pin again and commit the result:
  bazel run //:android_pin
See https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#keep-the-pin-fresh
```

The files the pin records (`inputs`, each with its sha256; paths relative to the app):

- `android/settings.gradle(.kts)`, the wrapper's `android/gradle/wrapper/gradle-wrapper.properties`,
  every version catalog `android/gradle/*.toml`, and each file a catalog of the settings imports
  (`versionCatalogs { create("x") { from(files("...")) } }`; a published catalog is fetched by version);
- the build file and `gradle.properties` of each project in the app's folder (the root one too), and the
  `*.gradle`, `*.gradle.kts` and `*.pro` files beside the build file of each Android project;
- every file of `android/buildSrc/` and of each build that the settings include (`includeBuild`) in the
  app's folder, and the list of those files (`input_dirs`, so that a file added there makes the pin stale);
  both leave out hidden files and folders (`.gradle/`, `.idea/`, `.kotlin/`) and folders named `build`,
  `bin` or `out` at any depth, which Gradle and IDEs write and a checkout does not have;
- each script that a settings or build file applies (`apply from:`), as Gradle reports it;
- each `.jar` and `.aar` that a project takes as a file, and the list of the `.jar` and `.aar` files of
  each folder it takes them from with `fileTree` (`jar_dirs`; [Local .jar and .aar files](#local-jar-and-aar-files)).

The same files of the build that lie in the Bazel workspace but above the app's folder (a shared
`buildSrc` or included build, a script or version catalog of the repository) are recorded by their path
in the workspace (`workspace_inputs`, and `workspace_input_dirs` for the list of a folder's files). The
app's package cannot glob them, so the hub of the pin links them, and the check reads them there; a stale
pin names them as `//shared/versions.gradle`. A folder of build logic linked this way must hold no
`BUILD` file, and no project of the app may lie inside it; the hub fails with the reason otherwise.

Apart from those (`optional_inputs`), each `google-services.json` that the google-services plugin looks
for in a variant of the pin (`android/app/google-services.json`, `android/app/src/<flavor>/`,
`src/<buildType>/`, `src/<flavor><BuildType>/`, ...), with its sha256 or `absent`. A file there that
appears after the pin makes it stale as well (`android/app/src/prod/google-services.json (added)`): the
app would otherwise keep the values of the file Gradle saw. A project that Gradle builds itself
(`gradle_fallback`) does not depend on these files, so changing one does not build it again.

Plugin projects of the pub cache, the Flutter SDK (Flutter's own Gradle plugin is an included build) and
the init scripts of the pin are not recorded. The pin prints a warning, and records nothing, for what
it cannot check: a file of the build outside the Bazel workspace, a script applied from a URL, and the
Gradle home's `gradle.properties` (keep what the app needs in `android/gradle.properties`). Pin again by hand after one of those changes. The list of
applied scripts and of imported catalogs comes from Gradle's internal API; where a Gradle version does
not have it, the pin says so and goes on without them.

A pin written before a rules version recorded one of these files still builds. Where the app has such
files, `android_pin --check` reports that pin as not current after the upgrade: pin again once.

The rest of `pubspec.lock` is not the Android side's business: a package that is Dart only can be
added or upgraded without a new pin. The pin holds the list (`android_plugins`: the names
`.flutter-plugins-dependencies` gives for Android, with the versions of
`.dart_tool/package_graph.json`, and for a `git` dependency its `resolved-ref` commit from
`pubspec.lock`), and the build compares it with
what the app's `pub_packages` say of the lock; an app that names no lock (`pub_packages` and no
package of a `flutter.pub` hub in `deps`) is not compared. A plugin of a package only dev
dependencies reach, which the default `pub_packages` (`@<hub>//packages:main`) leave out and the app
does not build, is taken as the pin has it. A plugin the pin has and the lock holds at the same
version, but whose Bazel target declares no Android side (an overlay that writes the package as a
`dart_library`, or a `flutter_plugin` without `android`), fails the build too, saying so: Gradle reads
the package's pubspec, so pinning again keeps it; give the overlay the pubspec's `android` platform.
The reverse, a Bazel target that declares an Android side the package's pubspec does not have (an
overlay that adds `android`), fails saying so as well: Gradle builds no Android project for it, so take
`android` out of the overlay. The build tells it from a plugin the pin predates by the pin's
`lock_packages`, every package of the lock with the version Gradle saw; a pin written before the pin
recorded them says "not in the pin" instead, and pinning once more records them.

`bazel run //:android_pin -- --check` fails when the file is not what Gradle gives now, without writing
it (for CI). It leaves `lock_packages` out of the comparison, so a package that is Dart only can change,
and a pin written before the list existed stays current. It also leaves the signing configuration name
of non-debuggable variants out of the comparison (the pin step does not see `flutter_android_app`),
so `--check` passes both with and without `android/key.properties` when the Gradle file chooses the
release signing configuration only if that file exists. Two pins of the same inputs are the same bytes.

`MODULE.bazel`:

```starlark
bazel_dep(name = "rules_kotlin", version = "2.4.20")  # 2.3.0 or newer

android_model = use_extension("@rules_flutter//flutter:extensions.bzl", "android_model")
android_model.pin(model = "//:android_model.json")
use_repo(android_model, "android_model")

register_toolchains("@android_model//:kotlin_toolchain")
```

`BUILD.bazel`, beside `pubspec.yaml`:

```starlark
load("@android_model//:defs.bzl", "flutter_android_app")
load("@rules_flutter//flutter:android.bzl", "flutter_android_pin")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(name = "counter", main = "lib/main.dart", tags = ["manual"], deps = [...])

flutter_android_pin(name = "android_pin")

flutter_android_app(
    name = "app",
    application = ":counter",
)
```

The pin step needs what a stock Flutter Android build needs: a JDK, the Android SDK, a Flutter SDK, and
the network for what Gradle has not resolved before. A build needs the Android SDK for the platform
(`android.jar` of the compile SDK and, for a release build, the platform's optional libraries and its
stubs of `java.lang.invoke`, which R8 links against) and the NDK's `llvm-strip`; `ANDROID_HOME` names
it. Everything else is fetched by the hashes in the pin.

### Without the Android SDK

A machine without the Android SDK (no `ANDROID_HOME`), or with an SDK that lacks a package the pin
names (`platforms;android-36`, `build-tools;36.0.0`, `ndk;28.2.13676358`, ...), still loads
`@android_model//:defs.bzl`. The package's other targets build as usual: the web build, the iOS app,
the widget tests, the libraries. Only the Android targets are refused, when they are built (the app's
targets and its tests, and what depends on them), with the reason and what to do:

```
android_model: ANDROID_HOME is not set. ... (pass --repo_env=ANDROID_HOME=<sdk>).
android_model: /opt/android-sdk lacks ndk;28.2.13676358. Install with: sdkmanager "ndk;28.2.13676358"
```

Installing the package, or setting `ANDROID_HOME`, is seen by the next build. `e2e/aar_host` checks
all three cases.

### The NDK's C toolchains (`rules_android_ndk`)

The Android build itself takes nothing from `ANDROID_NDK_HOME`: `llvm-strip` comes from the NDK
package of the SDK above. `rules_android_ndk` is needed only for native code on the Dart side (FFI
libraries, `package:jni`, a package's build hook), which Bazel compiles with the NDK's C toolchains:

```starlark
bazel_dep(name = "rules_android_ndk", version = "0.1.5")  # 0.1.5 or newer

android_ndk_repository_extension = use_extension("@rules_android_ndk//:extension.bzl", "android_ndk_repository_extension")
android_ndk_repository_extension.configure(api_level = 24)  # at most the app's minSdk
use_repo(android_ndk_repository_extension, "androidndk")

register_toolchains("@androidndk//:all")
```

- **API level.** The NDK builds a library for one Android API level, and `rules_android_ndk` takes
  31 unless `configure(api_level = ...)` says otherwise. It must be at most the app's minSdk (24 in
  a new Flutter app): a library built for 31 uses ELF TLS, which only Android 10's loader knows, and
  on Android 7 to 9 the app installs and then fails to load it at start (`dlopen failed:
  unsupported ELF TLS symbol`), losing `package:jni` and with it path_provider, shared_preferences
  and every plugin registered after them. A stock build compiles this code for the minSdk.

  Every library the Dart side packs is checked: one whose `.note.android.ident` names a higher API
  than the variant's minSdk fails the build, naming the library. The fix depends on where it comes
  from, and the message lists all three:

  - built by Bazel with the NDK's C toolchains (a `cc_shared_library`, `package:jni`, a plugin's
    `native_deps`): `android_ndk_repository_extension.configure(api_level = <minSdk>)` in
    `MODULE.bazel`, as above;
  - built by a package's build hook: the hook targets `--@rules_dart//dart:hook_android_api`
    (default 24). That is a build flag, not a `MODULE.bazel` line: an app whose minSdk is below 24
    and that uses build hooks sets `build --@rules_dart//dart:hook_android_api=<minSdk>` in `.bazelrc`;
  - prebuilt (a vendored `.so`, or one that a hook downloads with `hook_network`): a build of it for
    the minSdk or lower from its publisher, or a higher minSdk. A prebuilt library known to load on
    the older devices all the same is listed by file name in `native_above_min_sdk` of
    `flutter_android_app` (`native_above_min_sdk = ["libvendor.so"]`), and is packaged as it is.

  The libraries of AARs and of the Gradle side are not checked: they are packed as their publisher
  built them, as AGP packs them.
- **Version.** 0.1.5 is the first release that loads on Bazel 9; 0.1.2 and 0.1.3 use a `cc_library`
  builtin that Bazel 9 removed.
- **16 KB pages.** 0.1.5 links every arm64 library with a 4 KB page size, and a device that boots with
  16 KB pages refuses to load it: the APK builds and installs, and the app dies on launch (the build
  says so, see [16 KB memory pages](#16-kb-memory-pages)). The fix is upstream but not in a release
  yet; the e2e workspaces take it with an override until one has it:

  ```starlark
  archive_override(
      module_name = "rules_android_ndk",
      sha256 = "0f566314be1257379d42630e068618169e410e4ecf964b28e0c72559e2196658",
      strip_prefix = "rules_android_ndk-987213e7f982de48696f3b9cd031ff4e3e065c7c",
      urls = ["https://github.com/bazelbuild/rules_android_ndk/archive/987213e7f982de48696f3b9cd031ff4e3e065c7c.tar.gz"],
  )
  ```

- **`ANDROID_NDK_HOME`** names the versioned directory (`$ANDROID_HOME/ndk/<version>`, not its
  `ndk/` parent), with `--repo_env`. `rules_android_ndk` fails the fetch of `@androidndk` without it,
  and `register_toolchains("@androidndk//:all")` in `MODULE.bazel` makes every build of the workspace
  fetch it, the web and iOS ones too. For a workspace that also builds on machines without the
  Android SDK, register the NDK's toolchains for Android builds only, in `.bazelrc`
  (`build:android --extra_toolchains=@androidndk//:all`), and build Android with `--config=android`.

## Keep the pin fresh

When an update bot or contributor changes an Android-side plugin in
`pubspec.lock` or modifies the Gradle build, `android_model.json` becomes stale
and builds stop until someone pins again (`bazel run //:android_pin`). Example
workflow checked in alongside an Android example app:
[`e2e/android_example/.github/workflows/refresh-android-pin.yml`](../e2e/android_example/.github/workflows/refresh-android-pin.yml).

### GitHub Actions: check human PRs and refresh bot PRs

Run `--check` whenever `android/**` or `pubspec.lock` changes on a human pull
request (`bazel run //:android_pin -- --check`), and run `flutter pub get`
followed by `bazel run //:android_pin` on `dependabot[bot]` or `renovate[bot]`
pull requests, pushing `android_model.json` back to the bot branch when it
changed:

```yaml
name: Android pin freshness

on:
  pull_request:
    paths:
      - "android/**"
      - "pubspec.lock"

jobs:
  check-android-pin:
    if: github.actor != 'dependabot[bot]' && github.actor != 'renovate[bot]'
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
      - uses: actions/setup-java@3a4f6e1af504cf6a31855fa899c6aa5355ba6c12 # v4.7.0
        with:
          distribution: temurin
          java-version: "21"
      - uses: android-actions/setup-android@9fc6c4e9069bf8d3d10b2204b1fb8f6ef7065407 # v3
      - uses: subosito/flutter-action@fd55f4c5af5b953cc57a2be44cb082c8f6635e8e # v2
        with:
          flutter-version: "3.50.1"
          channel: stable
      - name: Resolve pub packages and local.properties
        run: flutter pub get
      - name: Check android_model.json
        run: bazel run //:android_pin -- --check

  refresh-android-pin:
    if: >-
      (github.actor == 'dependabot[bot]' || github.actor == 'renovate[bot]') &&
      github.event.pull_request.head.repo.full_name == github.repository
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6.0.2
        with:
          ref: ${{ github.head_ref }}
          token: ${{ secrets.BOT_PIN_TOKEN || github.token }}
      - uses: actions/setup-java@3a4f6e1af504cf6a31855fa899c6aa5355ba6c12 # v4.7.0
        with:
          distribution: temurin
          java-version: "21"
      - uses: android-actions/setup-android@9fc6c4e9069bf8d3d10b2204b1fb8f6ef7065407 # v3
      - uses: subosito/flutter-action@fd55f4c5af5b953cc57a2be44cb082c8f6635e8e # v2
        with:
          flutter-version: "3.50.1"
          channel: stable
      - name: Resolve pub packages and local.properties
        run: flutter pub get
      - name: Refresh android_model.json
        run: bazel run //:android_pin
      - name: Commit updated android_model.json
        run: |
          if [ -n "$(git status --porcelain android_model.json)" ]; then
            git config user.name "github-actions[bot]"
            git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
            git add android_model.json
            git commit -m "chore: update android_model.json"
            git push
          fi
```

Keep `flutter-version` aligned with `flutter.toolchain` in `MODULE.bazel`, and
use JDK 17 or 21 for Gradle (older Gradle versions such as 8.14.4 fail under
JDK 25). When downstream CI steps also build Android targets in the same job,
forward `ANDROID_HOME` (and `ANDROID_NDK_HOME` if using `rules_android_ndk`) via
`--repo_env`. See [`rules_dart`'s Update bots guide](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/pub.md#update-bots)
for refreshing `MODULE.bazel.lock` in the same bot pull request.

**Why pushed commits need a separate token to re-run CI.** A commit pushed with
GitHub's default `GITHUB_TOKEN` does not start new `on: pull_request` workflows
(to prevent recursive runs). Passing a fine-grained PAT or GitHub App token
(`secrets.BOT_PIN_TOKEN` with `contents: write` on the repository) to
`actions/checkout` makes the pin commit trigger CI checks normally; if you keep
only the default `GITHUB_TOKEN`, run tests after `bazel run //:android_pin` in
the same workflow or close and reopen the pull request to start CI.

> **Security.** Refreshing the pin executes the Gradle build logic and plugins
> of newly bumped dependency versions. Keep the pin-refresh workflow isolated:
> give it no release signing keystores, keystore passwords, or Play Store / App
> Store upload tokens, restrict it to same-repository pull requests (`head.repo`),
> and grant its token only permission to push to the bot's branch.

### Self-hosted Renovate (`postUpgradeTasks`)

A self-hosted Renovate runner whose container provides Flutter, JDK 21, the
Android SDK (`ANDROID_HOME`), and Bazel can refresh `android_model.json` before
opening the pull request using `postUpgradeTasks` (this works only with a
**self-hosted Renovate**; Renovate Cloud does not allow custom host commands):

```json5
{
  $schema: "https://docs.renovatebot.com/renovate-schema.json",
  extends: ["config:recommended"],
  postUpgradeTasks: {
    commands: ["flutter pub get", "bazel run //:android_pin"],
    fileFilters: ["android_model.json"],
    executionMode: "branch",
  },
}
```

### `.gitattributes` and merge conflicts

Mark `android_model.json` as generated in `.gitattributes` so pull request diffs
collapse it by default:

```gitattributes
android_model.json linguist-generated
```

If two branches create a merge conflict in `android_model.json`, never resolve
the JSON by hand: take either side (`git checkout --ours android_model.json` or
`--theirs`) and run `flutter pub get && bazel run //:android_pin`.

### Files that make a pin stale

A build stops with `<model> is stale` and `bazel run //:android_pin -- --check`
fails whenever any of these tracked inputs differ from what the pin recorded:

- **Settings and wrapper:** `android/settings.gradle` or
  `android/settings.gradle.kts`, and
  `android/gradle/wrapper/gradle-wrapper.properties`.
- **Version catalogs:** every `android/gradle/*.toml` file and any local catalog
  file or `FileCollection` imported via
  `versionCatalogs { create("...") { from(files("...")) } }` in settings.
- **Gradle build files and properties:** every project's `build.gradle` or
  `build.gradle.kts` and `gradle.properties` (root `android/` and every
  subproject), plus every `*.gradle`, `*.gradle.kts`, and `*.pro` file alongside
  each Android project's build file.
- **Build logic and included builds:** all non-hidden files and directory file
  listings (`input_dirs`, catching added or removed files) under
  `android/buildSrc/` and local `includeBuild` directories inside the app folder,
  skipping `.gradle/`, `.idea/`, `.kotlin/`, `build/`, `bin/`, and `out/`.
- **Applied scripts:** every local Gradle script applied with `apply from:`.
- **Local `.jar` and `.aar` files:** every file taken with `files(...)` or
  `fileTree(...)`, and the listing of the `.jar` and `.aar` files of each
  `fileTree` folder (`jar_dirs`, `workspace_jar_dirs`).
- **Shared workspace build logic:** any of the build-logic files, `buildSrc/` /
  included builds, catalogs, or applied scripts above located above the app
  folder inside the Bazel workspace (`workspace_inputs` and
  `workspace_input_dirs`).
- **Per-variant Firebase configuration:** every `google-services.json` path
  checked by the google-services plugin for any pinned variant
  (`android/app/google-services.json`, `android/app/src/<flavor>/`,
  `src/<buildType>/`, `src/<flavor><BuildType>/`, ...), whether modified,
  removed, or newly added (`(added)`).
- **Android-side pub plugins:** any plugin with an Android side in
  `pubspec.lock` (from `.flutter-plugins-dependencies` and
  `.dart_tool/package_graph.json`, excluding SDK packages such as
  `integration_test`) that is added, removed, or moved to another version.
  Dart-only packages in `pubspec.lock` can change without re-pinning.

By design, `android_pin` does **not** record files outside the Bazel workspace,
scripts applied from URLs, `~/.gradle/gradle.properties`, published catalogs
(`from("group:name:version")`), Flutter SDK's included Gradle plugin, pub-cache
plugin projects, or extra `flutter_android_pin(init_scripts = [...])` scripts
(re-pin manually when one of those changes).

### Apple and Swift package pins

iOS apps keep separate pins for CocoaPods and Swift Package Manager:

- **CocoaPods (`apple_model`):** `bazel run //:apple_pin` (`-- --check` to
  verify) — see [apple-model.md](apple-model.md) and
  [ios-pods-from-model.md](ios-pods-from-model.md).
- **Swift Package Manager (`swiftpm_model`):** `bazel run //:swiftpm_pin`
  (`-- --check` to verify) — see
  [iOS plugins with Swift Package Manager](swiftpm-user-guide.md).

## What is built

| Model item | Target | Actions |
|---|---|---|
| Maven artifact | its own repository, fetched by sha256 (an AAR is unpacked at fetch time); an import, a dex archive, compiled resources | `RdfDex`, `RdfResCompile` |
| Plugin project, library module of the app | one `kt_jvm_library` or `java_library` on the project's own compile classpath in Gradle's order; `BuildConfig`; the R class it compiles against; its manifest; dex; compiled resources | `KotlinCompile`, `Javac`, `RdfSymbols`, `RdfRJar`, `RdfManifestMerge`, `RdfDex`, `RdfResCompile` |
| App | the same, the merged manifest, the linked resources, the R classes of the app and of every library | `RdfManifestMerge`, `RdfAapt2Link`, `RdfRJar` |
| `//:app` | split APKs: `base` (manifest, resources, R classes, Maven code, native libraries, assets), one split per Gradle project (its dex), `dart` (`flutter_assets`) | `RdfDexMerge` for the Maven code, one `RdfApk` per split (the `dart` split packs its payload itself) |
| `//:app_apk` | the whole app as one APK, as `flutter build apk --debug` gives | `RdfDexMerge` per scope, one `RdfApk` |

A hosted plugin of the pub cache is built from its archive, fetched by the hash pub recorded. A git
plugin of the pub cache is fetched from its repository at the `url`, `resolved-ref` commit and `path`
recorded from `pubspec.lock` (shared `(url, commit)` checkouts are fetched once; if a `build.gradle`
reads files outside its `path` in the same checkout, the whole checkout is materialized; repositories
with git submodules are refused, and SSH/private repositories use the host git transport
configuration). A project of the workspace other than the app (a library module of the app, a plugin
under development as a path dependency) is built through a link to its directory, so an edit there
rebuilds that project only. The app's own sources are read in the package that calls
`flutter_android_app`.

A plugin of the pub cache is fetched once more for this, by the same hash, although the pub layer has
the same archive: the Android model is its own module extension, and a repository of one extension
cannot name the repositories of another unless the user lists each one. Bazel's download cache
serves both, so nothing is downloaded twice. A plugin of the Flutter SDK itself (integration_test)
is linked from the SDK of the build.

The Dart side's native libraries (FFI libraries, the libraries of build hooks, which are a directory
whose names are known only when it is built) are packaged under `lib/<abi>/` with the Gradle side's.
Every native library is checked where it is packaged: a file under `lib/<abi>/` that is not an ELF
library of that ABI's machine fails the build, naming the file, instead of failing on the device; so
does a library of the Dart side built for a higher Android API than the app's minSdk (see the NDK's
API level above).

The tools are AGP's own, at the versions the pin records: D8 and L8 from R8, the manifest merger, the
resource compiler and aapt2, the R class writer, the APK signer. Kotlin is compiled by `rules_kotlin`,
kapt, KSP, serialization (`org.jetbrains.kotlin.plugin.serialization`) and parcelize
(`org.jetbrains.kotlin.plugin.parcelize`) included; its compiler must read the Kotlin standard library
the model resolved (for the Kotlin 2.4.0 of a Flutter 3.47 app: `rules_kotlin` 2.3.0 or newer).
The serialization and parcelize compiler plugins (`@android_model//:serialization_plugin` and
`@android_model//:parcelize_plugin`, public `kt_compiler_plugin` targets in the hub) come from
`rules_kotlin` so they always match the Kotlin compiler version, and are wired only into projects
that apply them in Gradle; their runtime dependencies (`kotlinx-serialization-core`,
`kotlin-parcelize-runtime`) come from the pin as Gradle resolved them. `rules_kotlin` 2.3.0+
compiles with Kotlin 2.3/2.4 and fits `kotlinx-serialization-core` 1.7.x and newer cleanly (earlier
1.5.x and older runtimes built for pre-2.0 Kotlin compiler ABIs may not match `rules_kotlin`'s
compiler plugin). In release builds, R8 reads the keep rules bundled in `kotlinx-serialization-core`
(`META-INF/com.android.tools/r8/`) and AGP's default `Parcelable.CREATOR` rule. `rules_android` and
`rules_jvm_external` are not used, and `rules_flutter` does not depend on them. The persistent `AndroidTool`
worker JVM runs with `-XX:+UseG1GC -XX:MaxRAMPercentage=75 -XX:G1PeriodicGCInterval=15000` by default: it
has no fixed heap cap, grows to three quarters of host memory, and its periodic G1 collections return unused
heap to the OS while idle. Pass `--jvmopt=-Xmx...` to cap it at a fixed size.

The pin belongs to one Flutter version: the Java embedding and `libflutter.so` are Maven artifacts of
that version's engine. A build whose Flutter SDK has another engine fails and says to pin again.

An edit rebuilds its own part: a Kotlin edit in the app compiles the app's library, dexes one jar and
packages one split; a Dart edit builds the kernel and packages the `dart` split, and runs no compile,
dex, resource or signing action of native code.

A Dart edit of a debug build does that work once, whatever the ABIs: the kernel is the same for every ABI, so
the modules of the application compile for the host platform and are shared by the app's ABIs (the same
replacement of the platform that an iOS and a macOS app get, see `app_modules_transition`), and only the first
ABI's `flutter_android_bundle` links the kernel. The other ABIs' bundles are read for their native libraries and
the targets of their native-assets manifest, from the application's assets, and never copy the kernel. The
`dart` split is then packed by one `RdfApk` that reads the application's `flutter_assets` directory, the
native-assets manifest, `kernel_blob.bin` and the VM snapshots where they are built (`stored_files`,
`stored_trees` and `stored_overlays` of `rdf_apk`, written uncompressed and in the order of the zip part
they replace), without the `FlutterAndroidDebugAssets` copy and the `RdfZip` part. `//:app_apk` stores
`kernel_blob.bin` from where it is built too (`stored_files`); the assets and the VM snapshots, which no
Dart edit changes, are one zip part. The app bundle of a debug build has the kernel in a zip part of its own.

`versionCode` and `versionName` are the app's build number and build name, as in a stock build: the
flags `--@rules_flutter//flutter:build_number` and `build_name` (stock's `--build-number` and
`--build-name`), else `build_number` and `build_name` of the `flutter_application`, else the pubspec's
`version: 1.2.3+4` (README, "App version"). Where the app's Gradle file takes them from Flutter
(`flutter.versionCode`, `flutter.versionName`), the pin holds a marker and an action of the build fills
it in, so neither a version bump nor a CI build number needs a new pin; it fails on a build number that
is not a whole number from 1 to 2100000000, or, with `split_per_abi`, whose largest per-ABI code
would be above that. The merged manifest of each APK and of the bundle, the
manifests of the split APKs and `BuildConfig` all get the same values, and an APK of one ABI
(`split_per_abi`) gets `1000 * <ABI number>` more. Where the Gradle file
sets its own values, those are used. A flavor's `versionNameSuffix` is kept. A Gradle file made from an
older Flutter template reads `flutter.versionCode` and `flutter.versionName` from
`android/local.properties` itself: for the time of its Gradle run the pin writes the markers there and
then puts the file's own bytes back, so such an app also gets the app's version (pin it again once
if its pin predates this). Each write renames a complete copy over the file, so a pin run stopped at any
point leaves the file whole, and the next run puts its bytes back. Where the pinned version code still is not the pubspec's although that file
reads `flutter.versionCode` itself, the pin warns and names the fix, `versionCode = flutter.versionCode`.

## Where the Maven artifacts come from

The pin records, for each artifact, its sha256 and the address of the repository Gradle took it from.
The repositories are those Gradle resolves the project from: the project's own, or those of
`dependencyResolutionManagement` in the settings file, as its `repositoriesMode` says.
The sha256 decides what is accepted; the addresses are where Bazel asks, in order. For an artifact of
Maven Central (`repo.maven.apache.org` or `repo1.maven.org`) the rules add Google's mirror of Central
(`maven-central.storage-download.googleapis.com/maven2`) after the address in the pin, so a Central
that refuses a download (`429 Too Many Requests` when many jobs behind one address fetch at once, or
an outage) does not fail the build: Bazel retries the address (eight attempts, about 13 seconds of
backoff in all, and it does not read `Retry-After`) and then asks the mirror. Gradle gives up on a
repository after three attempts and does not ask another. The mirror serves the same files: every
Maven Central artifact of the e2e pins has its pinned sha256 there. Nothing is added to the pin or the
lockfile; the second address is derived when the build loads. Artifacts of Google's Maven and of the
Flutter engine's repository are fetched from their one address.

A repository inside the Bazel workspace (a vendored AAR served from a Maven-layout directory, a `file:`
repository of a plugin) is recorded as `ws:<path relative to the workspace>`, never as the absolute
`file:` address of the machine that pinned, so the pin is the same on every machine and checkout. The
build turns it into a `file:` address of its own workspace. A `file:` address outside the workspace has
no portable form: it is recorded as it is, and a pin that holds one cannot be fetched from another
machine.

An artifact that no address gives fails with its coordinate and sha256, the addresses tried and the
answer of each (as `WARNING` lines above the error).

To add, replace or remove an address, use what Bazel already has. A downloader config rewrites the
address a rule asks for, whichever rule asks, and several `rewrite` lines for one address give several
addresses, in the order written:

```
# downloader.cfg: ask the company's mirror first, then Maven Central and Google's mirror as before.
rewrite repo.maven.apache.org/maven2/(.*) maven.example.com/central/$1
rewrite repo.maven.apache.org/maven2/(.*) repo.maven.apache.org/maven2/$1
```

with `common --downloader_config=downloader.cfg` in `.bazelrc`. A line that matches replaces the
address it matches, so keep the second line to keep the original as a fallback. `block
maven-central.storage-download.googleapis.com` in the same file keeps the build from asking Google's
mirror (a build that may reach no other host than the company's). `--distdir=<dir>` names a directory
of files named as in the addresses (`kotlin-stdlib-2.4.0.jar`); a file there with the pinned sha256 is
used without any request. Bazel's repository cache (`--repository_cache`) serves a download by its
sha256, so a CI that keeps it between jobs asks no server for an artifact it has had before.

### Private repositories

A Maven server that wants a login needs it twice: Gradle uses its own when it pins
(`credentials { }` in the Gradle file), and Bazel asks the server again when it fetches. Bazel does
not see Gradle's login. Give it to Bazel with a
[credential helper](https://github.com/EngFlow/credential-helper-spec), a program that prints the
header the server wants, in `.bazelrc`:

```
common --credential_helper=maven.example.com=%workspace%/tools/maven_credentials
```

[Private servers and tokens](../../rules_dart/docs/pub.md#private-servers-and-tokens) has a helper that
takes the token from the environment, which is also the way for a CI.

Without a helper for the server, the login your `~/.netrc` has for it is used (or the file `NETRC`
names; on Windows `.netrc` in `%USERPROFILE%`):

```
machine maven.example.com login ci password <token>
```

- A server gets a login only when the file names it. An entry `default` is not used.
- The login goes over `https` only, and over `http` to `localhost` and `127.0.0.1`. Gradle takes an
  `http` server only with `isAllowInsecureProtocol = true`, and then sends its login over it; Bazel
  needs a helper there.
- When the server sends the download on to another host, that host gets no login, neither the one of
  the file nor the one of a helper.
- A helper goes before the file, for these downloads as for every one Bazel makes. Pub packages take
  a helper only.
- Neither the file nor a digest of it is recorded, so a changed password fetches nothing again. An
  artifact that is there stays, and a fetch that failed for its login works at the next build.

Bazel records no login: none is in the pin, `MODULE.bazel.lock`, an action or a log.

The pin is checked in, so an address may not hold a login: `bazel run //:android_pin` fails on
`https://user:password@...`, on an address with a query (`?token=...`) and on a `dl.cloudsmith.io`
address with its token in the path (use `/basic/` there and a login). It names the repository and the
server, not the login. A key in the path is known for `dl.cloudsmith.io` only. The pin cannot tell it
from a folder name on any other server, so look at the addresses in `repositories` of the pin yourself
before you check it in.

The pin also fails on an artifact from an Ivy repository (`ivy { layout("maven") }` works) or from a
`flatDir` repository that Bazel has to fetch, and names the repository: Bazel fetches only from the
Maven layout. Replace `flatDir` with [the files themselves](#local-jar-and-aar-files).

## Local .jar and .aar files

`implementation(files("libs/scanner.aar"))` and `implementation(fileTree("libs"))` work as in Gradle, in
the app, in its library modules and in plugins, and nothing has to be set. The pin records each file with
its path, its sha256 and what it holds, and the build treats it like an artifact of a Maven repository:
classes, resources, manifest, assets, native libraries and shrinker rules. The files stay where they are,
checked in.

A changed file needs a new pin, since Gradle has to read it again: until then the build stops and names
the file. The same happens when a `.jar` or `.aar` is added to or removed from a folder that `fileTree`
names, at any depth and also when its pattern does not take that file. Hidden folders and folders named
`build`, which Gradle writes, are not watched for new files; the pin warns when a `fileTree` takes a
library from one. A file that Git LFS did not fetch is reported as such, at the
pin and in the build.

Not built, and said by name when the app is built: a file that a Gradle task makes (check the file in, or
for a `.jar` list the project in `gradle_fallback`), a file outside the Bazel workspace, and a file that is neither a
`.jar` nor an `.aar`. The last comes from a `fileTree("libs")` without a pattern beside a `README`; the
error has the line with the pattern to write. An artifact of a `flatDir` repository (`implementation(":scanner@aar")`) that Bazel has to fetch fails the pin:
write `implementation(files("libs/scanner.aar"))` instead.

## Variants and flavors

The pin records every variant of the app (`debug`, `profile`, `release`, and with flavors `devDebug`,
`devRelease`, ...); `flutter_android_pin(variants = ["debug", "devRelease"])` records fewer.
`flutter_android_app(variant = "devRelease")` builds one. The variant decides the mode, as the flag of
`flutter build apk` does, whatever `-c` the Bazel command line has: a debuggable build type is a debug
build, the `profile` build type a profile build, any other a release build. The variants of a
project have nearly the same classpath, so the pin stores a classpath that differs little from another
as that one's id and the differences (where Gradle orders the two alike; it does not always). With
every variant the pin of an app with nine plugins is about 1.8 times the pin of its debug variant
alone, where it was 2.2 times.

A variant's flavor and the flavor of its `application` must agree. `flutter build apk --flavor dev`
sets both from one flag: it builds the Gradle variant of `dev` and compiles the Dart code with
`appFlavor` `dev` and the assets of `dev`. Here they are two values, `flutter_android_app(variant)`
and `flutter_application(flavor)`, and an app of one flavor's variant and another flavor's
application would have the application id, manifest and resources of the one and the Dart code and
assets of the other. So:

- A variant of another flavor than the application's fails the build and names both
  (`variant = "devRelease"` with `flavor = "prod"`).
- The case of the first letter does not count: `flavor = "Dev"` (an iOS scheme often starts with a
  capital) builds the variant `devRelease`.
- With several flavor dimensions the flavor is the joined name, as Gradle names it and as
  `flutter build apk --flavor` takes it: the flavors `dev` and `free` make the flavor `devFree` and
  the variant `devFreeRelease`.
- A variant of `dev` with an application without `flavor` fails the build too: the Dart code would
  run without the flavor (`appFlavor` null, no flavor's assets) in the app of `dev`.
- An application with a flavor and a variant without flavors builds, and prints one warning per app.
  It is allowed because one application often serves iOS schemes with flavors and an Android project
  without product flavors; the Android side is then the same for every flavor. To silence it, give
  the Gradle project that flavor and build its variant, or build Android from an application without
  `flavor`.

One small loop declares the targets of every flavor, for Android and iOS:

```starlark
load("@android_model//:defs.bzl", "flutter_android_app")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")

_FLAVORS = ["dev", "prod"]

[flutter_application(
    name = "my_app_" + f,
    package_name = "my_app",
    srcs = glob(["lib/**/*.dart"]),
    flavor = f,
    main = "lib/main.dart",
    deps = ["@deps//:flutter"],
) for f in _FLAVORS]

[flutter_android_app(
    name = "app_" + f,
    application = ":my_app_" + f,
    variant = f + "Release",
) for f in _FLAVORS]

[flutter_ios_app(
    name = "ios_" + f,
    application = ":my_app_" + f,
    bundle_id = "com.example.myapp." + f,
) for f in _FLAVORS]
```

## Manifest placeholders set in Bazel

The pin records each variant's `manifestPlaceholders` (the `${name}` values of a manifest), and the
manifest merge substitutes them. A value Gradle computes when it is evaluated (from the environment,
`local.properties` or a file the build writes) is frozen in the checked-in pin. For a value that must
not be pinned, a secret or one that changes from build to build, set it in Bazel instead:

```starlark
flutter_android_app(
    name = "app",
    application = ":counter",
    manifest_values = {"mapsApiKey": "..."},
)
```

`manifest_values` is merged over the variant's placeholders of the pin, and Bazel's value wins. It
may name a placeholder that Gradle does not set. The values go to every output of the target (the
split APKs, `_apk`, the per-ABI APKs and the bundle) and to the merge of the app's manifest, which
fills the placeholders of the plugins' and libraries' manifests too, as in a stock build. It is an
attribute like any other, so it can be a `select()`, for example on a `--define` or a flag of the
workspace; there is no per-variant form, because one target builds one variant. A secret in
`manifest_values` is in the merged manifest of the APK, and so in Bazel's outputs and caches, as it
is in a stock build's.

`flutter_integration_test(android_app = ...)` calls the macro it is given without these values;
pass a function of a `.bzl` file that adds them:

```starlark
def flutter_android_app_with_key(**kwargs):
    flutter_android_app(manifest_values = {"mapsApiKey": "..."}, **kwargs)
```

## Installing to a device

`bazel run //:app_install` (`<name>_install` of a `flutter_android_app`, debug, profile, or release) builds the app and runs `Install`, which needs `adb` (from `ANDROID_HOME`, else on `PATH`) and one device (`-s <serial>` or `ANDROID_SERIAL` when there are several; `--no-launch` leaves the app stopped).

- **Release and profile variants (`//:app_release_install`, `//:app_profile_install`).** `<name>_install` is always generated, even when the variant uses an external release signing configuration:
  - It signs the APK into a temporary directory using `android/key.properties` (or `-- --key-properties <file>`) or `ANDROID_KEYSTORE_*` environment variables, installs it, launches the app, and deletes the temporary directory afterwards.
  - `-- --debug-key` signs with the debug key for a quick local test.
  - With `split_per_abi = True`, it queries `ro.product.cpu.abilist` on the connected device and signs and installs the first matching ABI APK.
  - `-- --from-bundle` passes the `.aab` through `bundletool` (`build-apks --connected-device` and `install-apks`) with the same key (passwords passed via temporary owner-only files deleted afterwards, never on a command line) and launches the app.

- **One command.** The splits are the target's `data`, so the run builds what it installs. The
  documented loop after an edit is `bazel run //:app_install`, nothing before it.
  The measured loop, and when to use hot reload instead, are in [Fast edit loops](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_dart/docs/fast-edit-loops.md).
- **Only what changed travels.** The device keeps `/data/local/tmp/rdf-install-<package>.txt`: the
  sha256 of each installed split. A split with the same digest stays; after a Dart edit that is the
  `dart` split only. A changed `base`, a changed set of splits or a device that lost the app installs
  every split.
- **Hashing is remembered, never trusted blindly.** A second file, `rdf-install-<package>.fp` next to
  the state (so an older tool still reads the state), holds per split the digest together with the real
  path, size, mtime, ctime, inode and device of the file it was taken from. The digest is reused only when all of these are unchanged and the file had been quiet
  for two seconds when it was looked at (the file system clock is coarse). Writing a file always moves
  its ctime, whatever mtime it is given afterwards, and a file moved over it changes its inode, so a
  split that changed is hashed and sent again. On a platform that cannot tell (no ctime or file key),
  or when a line does not parse, the split is hashed. Hashing of all splits starts at once, in
  parallel with the first `adb` call, and is dropped for a split the remembered digest answers.
- **Fewer round trips.** One `adb shell` reads the package state and both files; one writes what changed
  and starts the app.
- **Another key.** When the device has the app signed with another key (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`),
  the run says so and prints the `adb uninstall` to run once (see "Debug key").

## Narrowing ABIs in a debug build

`--@rules_flutter//flutter:android_abis=<abi[,...]>` narrows a debug `flutter_android_app` to the
intersection of its ABIs (from `abis`, else the model's `ndk.abiFilters`) and the flag, pruning
unselected ABIs from the action graph (native libraries, `flutter_assets`, build hooks, and
`<app>_seed.apk`) without changing profile or release builds. An empty intersection fails analysis
naming both ABI sets. `flutter_dev run` in debug mode reads `ro.product.cpu.abi` via `adb` and
passes this flag automatically unless `--bazel-arg` already sets it.

## Release and profile builds

```starlark
flutter_android_app(
    name = "app_release",
    application = ":counter",
    tags = ["manual"],  # keeps `bazel test //...` from compiling the app for release
    variant = "release",
    split_per_abi = True,
)
```

`bazel build //:app_release_apk` is what `flutter build apk --release` gives; with `split_per_abi`,
`//:app_release_apk_armeabi_v7a`, `//:app_release_apk_arm64_v8a` and `//:app_release_apk_x86_64` are
what `--split-per-abi` gives, with Flutter's version codes (`1000 * <ABI number> + versionCode`). `//:app_release_mapping` is the mapping
file that retraces a stack trace of that build.

| Step | As the stock build | Actions |
|---|---|---|
| The Dart program | one AOT library per ABI, `lib/<abi>/libapp.so`; `flutter_assets` without the kernel | the Dart side's AOT compile |
| Code | R8 over the whole program when the build type says `minifyEnabled` (Flutter's default for release): R8 by hash, with the command AGP's own driver builds (through the API R8 publishes), full mode, with the rules of the app (AGP's default file and the Flutter tool's rules, carried in the pin; the app's own files), of the plugin projects (`consumerProguardFiles`) and of the Maven artifacts (`proguard.txt` of an AAR, `META-INF/com.android.tools/r8*` or `META-INF/proguard` of a jar) | `RdfR8` |
| Resources | linked to the proto format, shrunk by R8 in the same run when the build type says `shrinkResources`, converted and optimized (`aapt2 optimize --shorten-resource-paths`) | `RdfAapt2Link`, `RdfAapt2Convert`, `RdfAapt2Optimize` |
| Core library desugaring | the desugared library shrunk to what the app's final dex uses | `RdfL8` |
| Baseline profiles | those of the app (`src/main/baseline-prof.txt`) and of the AARs merged, rewritten by R8 and L8, compiled into `assets/dexopt/` | `RdfArtProfile` |
| Without `minifyEnabled` | D8 in release mode, no shrinking | `RdfDex`, `RdfDexMerge` |

A profile or release build carries the Dart program as machine code, one AOT library per ABI. The
ABIs are the Gradle project's, which for a stock app are the three of `flutter build apk`:
`armeabi-v7a`, `arm64-v8a` and `x86_64`; `abis = ["arm64-v8a"]` builds fewer. An ABI the Flutter SDK
has no AOT compiler for (`x86`, `riscv64`) fails the build, which says to set `abis`. A release build
has no split APKs (R8 works on the whole program); `//:app_release` is the APK.

### App bundles

`bazel build //:app_release_bundle` is what `flutter build appbundle` gives
(`bazel-bin/app_release_bundle.aab`): one module, `base`, with the manifest and the (shrunk) resources
in the proto format, the dex files, the native libraries, the assets and the Java resources, put
together as AGP's module task does and built by bundletool at the version AGP uses (by hash, from the
pin), with AGP's bundle configuration (`bundle { abi, density, language }` of the Gradle file,
uncompressed native libraries at 16 KB boundaries). Under `BUNDLE-METADATA` it carries the mapping
file, the baseline profile, R8's build record, AGP's marker file, and what AGP writes for the variant:

- `com.android.tools.build.libraries/dependencies.pb`, the Maven libraries of the app, which depends
  on which, and the repository of each (unless the Gradle file says `dependenciesInfo {
  includeInBundle = false }`). The pin records the report from the inputs of AGP's own task, in its
  order, and the build writes it with AGP's own message classes: the same bytes as the stock file.
- `com.android.tools.build.debugsymbols/<abi>/<library>.so.sym`, the symbol table of each native
  library that stripping makes smaller (`ndk { debugSymbolLevel }`: by default `SYMBOL_TABLE` in a
  build that is not debuggable; `FULL` gives `.so.dbg`), taken with the NDK's `llvm-objcopy` as AGP
  takes it. For this the AOT library is compiled without `--strip`, as in a stock build, and
  stripped when it is packaged. With `obfuscate` the compiler strips it all the same (its symbols
  would hold the names), so such a bundle has no symbol file for `libapp.so`.

Every variant has a bundle target (`//:app_bundle` is the debug one).

### Signing

A release key store and its passwords are never in a checked-in file, an attribute, an action or a
log.

- A debug build, and a release build whose signing configuration is the debug one (what the Flutter
  template writes: `signingConfig = signingConfigs.getByName("debug")`), are signed in the build with
  the debug key, which is no secret (see "Debug key"). In the default `signing = "auto"` mode,
  building a non-debuggable variant (such as `release`) that uses the debug key prints a one-line
  note that a store will refuse it and suggests `signing = "external"`. Set `signing = "debug"` to
  sign with the debug key explicitly without that note.
- A release build with any other signing configuration (or any variant with `signing = "external"`) is
  built **unsigned** (`bazel-bin/app_release_apk-unsigned.apk`), and `bazel run //:app_release_sign`
  signs it outside the build, with AGP's signer and the schemes the signing configuration names (or
  AGP's defaults for v1 to v3 when the pin has none).
  Many Gradle files follow Flutter's deployment guide and choose `release` signing only when
  `key.properties` exists on disk:

  ```kotlin
  signingConfig = if (keystorePropertiesFile.exists()) signingConfigs.getByName("release")
                  else signingConfigs.getByName("debug")
  ```

  Because `android/key.properties` is normally not checked in, a pin made without it records
  `debug` signing for `release`. Set `signing = "external"` on the release `flutter_android_app` so
  Bazel always builds it unsigned and generates `_sign` and `_bundle_sign`:

  ```starlark
  flutter_android_app(
      name = "app_release",
      application = ":my_app",
      variant = "release",
      signing = "external",
  )
  ```

  The pin records the configuration's name and schemes only. The key comes from where the stock tools' users keep it:
  - `android/key.properties` (the file Flutter's deployment guide has you write and keep out of
    version control: `storeFile`, `storePassword`, `keyAlias`, `keyPassword`), or another such file
    named with `-- --key-properties <file>`; or
  - the environment, for CI: `ANDROID_KEYSTORE_FILE`, `ANDROID_KEYSTORE_PASSWORD`,
    `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`, set from the CI system's secret store.

  The signed APKs are written to `build/app/outputs/flutter-apk/` of the app (where the stock tools
  put theirs), or into `-- --out <directory>`. `bazel run //:app_release_bundle_sign` does the same
  for the bundle (`build/app/outputs/bundle/release/app-release.aab`), signed as a jar.

### Output files

Every `flutter_android_app(name = "app", ...)` (and `"app_release"` for `variant = "release"`) builds the same deliverables under `bazel-bin/<package>/` (shown below at the repository root `//`) that Flutter writes under `build/app/outputs/`:

| Stock command | Stock file | Our target | Our file |
|---|---|---|---|
| `flutter run` | Built and installed on device | `bazel run //:app_install` (or `//:app_release_install` / `//:app_profile_install`) | Launcher executable; in debug builds and installs changed split APKs and starts the app; in profile and release signs (when using an external key, from `android/key.properties` or `ANDROID_KEYSTORE_*`, or when `-- --key-properties` / `-- --debug-key` is passed) into a temporary directory, picks the matching ABI with `split_per_abi`, or installs via `bundletool` with `-- --from-bundle` |
| `flutter build apk --debug` | `build/app/outputs/flutter-apk/app-debug.apk` | `bazel build //:app_apk` | `bazel-bin/app_apk.apk` |
| `flutter build apk --release` | `build/app/outputs/flutter-apk/app-release.apk` | `bazel build //:app_release_apk` | `bazel-bin/app_release_apk.apk` (when signed with the debug key), or `bazel-bin/app_release_apk-unsigned.apk` (when release-signed outside the build) |
| `flutter build apk --release --split-per-abi` | `build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk`, `app-arm64-v8a-release.apk`, `app-x86_64-release.apk` | `bazel build //:app_release_apk_armeabi_v7a` `//:app_release_apk_arm64_v8a` `//:app_release_apk_x86_64` (with `split_per_abi = True`) | `bazel-bin/app_release_apk_<abi>.apk` (or `bazel-bin/app_release_apk_<abi>-unsigned.apk` when release-signed) |
| `flutter build appbundle` | `build/app/outputs/bundle/release/app-release.aab` | `bazel build //:app_release_bundle` | `bazel-bin/app_release_bundle.aab` (or `bazel-bin/app_release_bundle-unsigned.aab` when release-signed) |
| `flutter build apk --release` (R8 mapping) | `build/app/outputs/mapping/release/mapping.txt` | `bazel build //:app_release_mapping` | `bazel-bin/app_release_r8/mapping.txt` (or `bazel-bin/app_release_desugared_lib_dex/mapping.txt` when `core_library_desugaring` is enabled) |
| `flutter build ... --split-debug-info=<dir> --obfuscate` | `<dir>/app.android-<arch>.symbols` and obfuscation map JSON | `bazel build //:app_release_symbols` | `bazel-bin/<application>.android-<arch>.symbols` (output group `debug_info`) and `bazel-bin/<application>.android-<arch>.obfuscation_map.json` (output group `obfuscation_map`) |
| `flutter build apk --release` (signed output) | `build/app/outputs/flutter-apk/app-release.apk` (and `app-<abi>-release.apk` with `--split-per-abi`) | `bazel run //:app_release_sign` | `build/app/outputs/flutter-apk/app-release.apk` (and `app-<abi>-release.apk` with `split_per_abi = True`, or `-- --out <directory>`) |
| `flutter build appbundle` (signed output) | `build/app/outputs/bundle/release/app-release.aab` | `bazel run //:app_release_bundle_sign` | `build/app/outputs/bundle/release/app-release.aab` (or `-- --out <directory>`) |

If the `flutter_android_app` target is in a subpackage `//<pkg>`, replace `bazel-bin/` above with `bazel-bin/<pkg>/`.

To upload a release bundle and its R8 mapping file to Google Play with fastlane `supply`:

```sh
bazel build //:app_release_mapping
bazel run //:app_release_bundle_sign
fastlane supply --aab build/app/outputs/bundle/release/app-release.aab \
  --mapping bazel-bin/app_release_r8/mapping.txt --track internal
```

If the Gradle model enables `core_library_desugaring`, `--mapping` takes `bazel-bin/app_release_desugared_lib_dex/mapping.txt` instead. If the release variant uses `signingConfigs.debug` (so `_bundle_sign` is omitted), build `//:app_release_bundle` and pass `--aab bazel-bin/app_release_bundle.aab`. For full GitHub Actions signing, attestation, and Play/App Distribution workflows, see [Release pipelines](release-pipelines.md).

### Debug key

The key that signs a debug build (and a release whose signing configuration is the debug one) is,
first that wins:

1. `debug_key` of `flutter_android_app`: a `flutter_android_debug_key` with a JKS or PKCS12 key store,
   `alias`, `keystore_password` and `key_password` (defaults `androiddebugkey`, `android`,
   `android`):

   ```starlark
   load("@rules_flutter//flutter:android.bzl", "flutter_android_debug_key")

   flutter_android_debug_key(
       name = "debug_key",
       keystore = "android/app/debug.keystore",
   )

   flutter_android_app(
       name = "app",
       application = ":my_app",
       debug_key = ":debug_key",
   )
   ```

2. The key store of the Gradle file's `signingConfigs.debug { storeFile ... }`, when a debuggable
   variant signs with that configuration. The pin records its path, alias and passwords (as Gradle
   reads them) only when the store is inside the Bazel workspace, git does not ignore it, and no
   other signing configuration (`release`, an upload key) names the same file. Otherwise the pin
   prints a warning that names the reason and records nothing (no warning for Gradle's default,
   `~/.android/debug.keystore`). A recorded store becomes the app's target `<name>_debug_key`.
3. The `flutter_android_debug_key` that `--@rules_flutter//flutter:android_debug_key` names,
   which one developer can set in `.bazelrc.user`:
   `build --@rules_flutter//flutter:android_debug_key=//:my_debug_key`. It stands for Gradle's
   `~/.android/debug.keystore`, which the build never reads, so that every machine builds the same
   APK.
4. Otherwise the key of these rules, checked in to the repository
   (`@rules_flutter//flutter/private/android_model:debug_key`, the flag's default):

   | | |
   |---|---|
   | SHA-1 | `1F:10:FA:A9:3C:CF:EC:D0:25:F5:2A:2E:34:40:06:05:F5:29:26:74` |
   | SHA-256 | `52:51:B8:CA:16:B7:7E:2A:67:DF:F6:09:23:9F:EC:13:25:72:A3:9D:B7:90:5A:0B:FE:B2:D9:98:CD:36:B9:B5` |

   Its private key is public: anybody can sign an app with it. Register it with a service only for an
   app nobody else installs.

The key store must be committed: the build reads it on every machine. Flutter's template ignores key
stores (`**/*.keystore` and `**/*.jks` in `android/.gitignore`), so add an exception for the debug
store (`!app/debug.keystore`) or keep it elsewhere; the pin does not record a store that git ignores.

A debug key's passwords are no secret: the pin writes those of `signingConfigs.debug` into
`android_model.json`, and every debug key's are in the action graph (`bazel aquery`), the build event
protocol and the remote cache. Never use an upload or release key as the debug key. The pin warns when
it records a store whose file name or alias contains `upload` or `release`, but this rule is yours to
keep.

A service that checks the app's key, such as Google Sign-In (which fails with `DEVELOPER_ERROR`, code
10, for a key it does not know), needs the SHA-1 of the key that signs the build. Give the app a key of
its own (1 or 2), print its fingerprints with
`keytool -list -v -keystore android/app/debug.keystore -storepass android`, and add the SHA-1 to the
app's Android OAuth client in the Google Cloud console (or the app's settings in the Firebase console).

When the key changes (an app or a pin that names a key store for the first time, or a stock
`flutter run` build on the device), Android refuses to update the installed app:
`bazel run //:app_install` says so and prints the `adb uninstall <package>` to run once (it deletes the
app's data).

### A Flutter module in a native app (add-to-app)

`flutter_android_aar` packages a `flutter_application` as an AAR: the AOT library
(`jni/<abi>/libapp.so`), `assets/flutter_assets/` and a manifest. A native Android app that is built
from its own pin carries it with `aars`. The AAR is a release build whatever `-c` says (or a profile build,
with `--@rules_flutter//flutter:profile` or in an app with the profile engine), so `bazel build //...`
compiles the module ahead of time; `tags = ["manual"]` leaves the target out of `//...`:

```starlark
flutter_android_aar(name = "module_aar", application = ":module", android_package = "com.example.module", android_abi = "x86_64")

flutter_android_app(name = "host_app", variant = "release", aars = [":module_aar"])
```

The host's Gradle file names the Flutter engine and its Java embedding itself
(`io.flutter:flutter_embedding_release:1.0.0-<engine revision>` and `io.flutter:<abi>_release` from
`https://storage.googleapis.com/download.flutter.io`), as the pom of a stock `flutter build aar`
names them, so they are in the pin. Name the `_release` artifacts for the debug variant too, as `e2e/aar_host`
does: there is no debug AAR, and an app with the debug engine fails to build, because that engine cannot run
the module. An AAR of the build gives its manifest to the merge, its classes
to the dex and its native libraries and assets to the APK; it cannot carry resources or bundled jars
(the build fails and says so). `e2e/aar_host` is such an app. Not built: the Maven repository layout
of `flutter build aar` (the pom, one AAR per plugin); a module with plugins needs the plugins'
Android projects in the host's Gradle build.

### Firebase Crashlytics

An app whose Gradle file applies the Crashlytics Gradle plugin (`com.google.firebase.crashlytics`, 3.x,
what `flutterfire configure` adds) pins and builds without running the plugin; pin again after adding
it. The plugin writes one resource the app needs, the string
`com.google.firebase.crashlytics.mapping_file_id`: the Crashlytics SDK reads it at start (and fails
with `The Crashlytics build ID is missing` when it is absent and the resource
`com.crashlytics.RequireBuildId` is not false), and Crashlytics finds a crash's mapping file by it. The
build writes it into the app's resources, `values/com_google_firebase_crashlytics_mappingfileid.xml`:

- A variant that uploads no mapping file (`mappingFileUploadEnabled`, by default on when the variant
  is minified, so off in a debug build) gets the plugin's blank id, `00000000000000000000000000000000`:
  one fixed file, so that a Kotlin edit compiles no resource.
- A minified variant that uploads it (a release) gets 32 hex digits from a hash of the application
  id and the mapping file R8 wrote, so the id changes exactly when the mapping does, whatever changed
  it (sources, rules, manifests, resources, the R8 version). R8 reads the resources, so the id cannot
  be among them: they carry a placeholder of the same length, and after R8 the build writes the id over
  it in the resource table of the APK's and the bundle's resources. A Dart edit runs no R8 and keeps
  the id (the plugin itself writes a random id on every build). A variant that is not minified has no
  mapping file and gets the blank id.

`//:app_release_crashlytics_id` is the values file and `//:app_release_mapping` the mapping file it
names, for an upload outside the build: the plugin's upload tasks are not run. The pin records, per
variant, whether the plugin would upload the mapping file and the native symbols; the symbol upload
(`nativeSymbolUploadEnabled`) needs the build ids of the native libraries (`build_ids_*` resources),
which the rules do not write: the pin fails on it.

**CI upload step.** When the pin says Crashlytics is on, each release variant gets an executable
target `<name>_crashlytics_upload` (omitted for debug and profile variants, and when Crashlytics is
not applied):

```
bazel run //:app_release_crashlytics_upload -- --dry-run
GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json bazel run //:app_release_crashlytics_upload
```

The upload never runs during `bazel build`, so builds stay offline and need no credentials. Running
`<name>_crashlytics_upload`:

1. Reads the Firebase app id from the pin's `google_app_id` (from `google-services`; pass
   `-- --app <id>` to override it).
2. Locates `firebase` via `FIREBASE_CLI` or `PATH` (including `firebase.cmd` on Windows) without
   downloading anything; prints install instructions (`npm install -g firebase-tools`) if missing.
3. Prints each command before running it (with `-- --dry-run`, prints without running):
   - `firebase crashlytics:mappingfile:upload --app=<APP_ID> --resource-file=<values.xml> <mapping.txt>`
     from `<name>_crashlytics_id` and `<name>_mapping` (skipped with a message if R8/minify or
     `mappingFileUploadEnabled` is off);
   - `firebase crashlytics:symbols:upload --app=<APP_ID> <folder>` from a temporary directory holding
     every ABI's `.symbols` file of `<name>_symbols` (when `split_debug_info = True` on
     `flutter_application`; skipped with a message when none are built).

### Firebase Performance

An app whose Gradle file applies the Firebase Performance Gradle plugin
(`com.google.firebase.firebase-perf`) pins and builds without running the plugin. The plugin only
rewrites Java and Kotlin bytecode to measure network calls (`URLConnection`, `OkHttp`, `HttpClient`)
and `@AddTrace` annotations; it writes no resources, manifest entries or dependencies. The Firebase
Performance Android SDK starts from the `google-services` values and its own registrar, and Dart
traces and `HttpMetric` are unaffected.

Every build of an instrumented variant prints one warning (`the Firebase Performance Gradle plugin is
not run: network calls of Java and Kotlin code get no automatic traces; Dart traces are not
affected`). The warning is omitted when `instrumentationEnabled` is `false` for the variant (in
`FirebasePerformance { ... }` or `firebasePerformanceInstrumentationEnabled=false` in
`gradle.properties`) or when the plugin is listed in `ignored_gradle_plugins` of
`flutter_android_pin` (for example `ignored_gradle_plugins = ["com.google.firebase.perf."]`).

### What a release build has that differs from the stock one

- `META-INF/version-control-info.textproto` (the commit of the checkout) and
  `kotlin-tooling-metadata.json` (a record of the Kotlin Gradle plugin) are not written, nor, in an
  app with Crashlytics, the string `com.google.firebase.crashlytics.version_control_info` its plugin
  writes from the first. The Crashlytics mapping file id is a hash of the mapping file, not a random
  id (see [Firebase Crashlytics](#firebase-crashlytics)).
- A release APK has no dependency block in its APK Signing Block (id `0x504b4453`: the dependency
  report, compressed and encrypted with a key of Google Play, which AGP adds unless the Gradle file
  says `dependenciesInfo { includeInApk = false }`). The encryption draws a new key every time, so
  the block cannot be an output of a build that gives the same bytes twice. The bundle has the report.
- The code is compiled by the Java and Kotlin compilers of the Bazel workspace, not by Gradle's, so
  compiler-made names (lambda numbers, synthetic classes) can differ; R8 then names classes in
  another order. Given the same class files, R8's output here is byte for byte the stock one.
- On Android Gradle plugin 8, resources are shrunk by R8 itself, as plugin 9 does by default; plugin 8
  shrinks them in a pass of its own after R8 (`android.r8.optimizedResourceShrinking` is off there).
  Both leave out the resources the code does not reach, so the two APKs can keep other unused ones.

## CMake projects

A project whose Gradle file configures `externalNativeBuild { cmake { ... } }` (a plugin, library
module, or app) can have its native libraries built by Bazel as cached actions (`rdf_cmake`, one
action per project and ABI):

```starlark
flutter_android_app(
    name = "app",
    application = ":counter",
    cmake_build = [":app", ":desktop_drop"],
)
```

- **What the pin records.** `android_model.json` records the project's `CMakeLists.txt` path,
  the CMake version (`3.22.1` by default when `cmake.version` is unset), and per variant the
  `abiFilters`, `arguments`, `cFlags`, `cppFlags`, `targets`, `ANDROID_STL` (`c++_static` by
  default), and `ANDROID_PLATFORM` (the variant's `minSdk`).
- **Inputs and SDK.** The action reads the project's sources (including files referenced outside
  `android/`, such as `../src`; for `":app"`, globbed in the calling package), the NDK of the pin,
  and `cmake/<version>` of `ANDROID_HOME`. If the Android SDK lacks that CMake version, the build
  fails with the `sdkmanager "cmake;<version>"` command to install it.
- **Flags and reproducibility.** CMake runs with the NDK toolchain file, `Ninja`,
  `ANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON`, the recorded flags and targets, and `-ffile-prefix-map` /
  `-fdebug-compilation-dir=.` so builds in different output bases produce byte-identical `.so`
  files in the `rdf_cmake` output folder (`<name>_cmake`). When `ANDROID_STL` is `c++_shared`,
  `libc++_shared.so` is collected from the NDK sysroot and packaged once even across multiple
  `cmake_build` projects.
- **Offline and unsupported features.** CMake runs without network (`block-network`). A
  `CMakeLists.txt` that attempts a network download (`FetchContent`, `ExternalProject`,
  `file(DOWNLOAD ...)`) fails with a message that network downloads are not supported. CMake
  projects that require `prefab` packages (`buildFeatures.prefab = true`) and `ndk-build` projects
  are refused; use `gradle_fallback` for those, or `native_built_elsewhere` when Bazel builds the
  library on the Dart side (`package:jni`).
- **Packaging and 16 KB check.** For each active ABI (honoring variant `abiFilters` and
  `--@rules_flutter//flutter:android_abis`), `rdf_native_dir` strips the `.so` files from
  `rdf_cmake`, extracts their debug symbol tables (`.sym`/`.dbg`), feeds them into the app's 16 KB
  page-alignment check (`page_size_check`), and packages them under `lib/<abi>/` in the APK,
  per-ABI APKs, debug base split, and app bundle (AAB), honoring `packaging.jniLibs.pickFirsts` on
  collisions with Maven AARs or other native inputs.

## Packaging settings

Packaging options read from the app's Gradle file and applied automatically after a new pin:

| Gradle setting | Where it applies | Notes |
|---|---|---|
| `androidResources.ignoreAssetsPattern` | APK assets/parts, app bundle | Files that stay out of the app: from the Android asset folders and from AARs of a repository. Without it, the Android plugin's own list: hidden files, folders that start with `_`, `*~`, `*.scc`, `CVS`, `thumbs.db`, `picasa.ini`. A library's own patterns count for its files first. What the Flutter app's own `pubspec.yaml` lists is never filtered, a Flutter module's AAR from a repository is. The assets of `aars` are not filtered, unlike in Gradle. |
| `androidResources.noCompress` | `aapt2 link` (`-0`), APK assets/parts, debug `base` split, app bundle `uncompressed_globs` | Matches the ending of the name, as Gradle does: `"model"` covers `x.model` and `x.supermodel`, `".model"` the first alone; files that come from jars (Java resources) follow it too in an APK, as they follow Gradle's own list of endings that are never compressed (`.png`, `.tflite`); `""` leaves resource, asset, literal entry, and Java-resource entries uncompressed (`dex` and native libraries still follow `useLegacyPackaging`). The `dart` split already stores all files uncompressed. What `androidComponents { onVariants { … } }` sets for a variant counts for that variant. |
| `androidResources.localeFilters` / `resConfigs` | `aapt2 link` (`-c`), binary and proto formats | Merged per variant from `defaultConfig` and flavors; supports qualifiers such as `pt-rBR` and BCP-47 tags. |
| `packaging.jniLibs.keepDebugSymbols` | `rdf_native_libs`, `rdf_native_dir` | Uses AGP glob matching against `/lib/<abi>/<name>`; matched libraries stay unstripped with exact input bytes and emit no bundle symbol entry. |
| `packaging.resources.{excludes,pickFirsts,merges}` / `packaging.jniLibs.{excludes,pickFirsts}` | APK and app bundle packagers | Matched using AGP packaging globs. |
| `packaging.jniLibs.useLegacyPackaging` / `packaging.dex.useLegacyPackaging` | APK and app bundle packagers | Booleans controlling native library and dex compression. |

## What is not built, and how it fails

Nothing is left out silently. Settings of the app's Gradle file that the build leaves out or does
not apply yet print a warning once naming the setting and module, and the app is built without them:
dynamic feature modules (`dynamicFeatures`, or a subproject applying `com.android.dynamic-feature` /
`DynamicFeaturePlugin` that the app does not name), asset packs (`assetPacks`), and the generated
locale config (`androidResources { generateLocaleConfig = true }`), and arguments for `aapt2 link`
(`androidResources { additionalParameters(...) }`). What a new pin repairs (a variant the pin does not hold, a feature the
rules do not build) fails when the app is built, not when its package is loaded, so that the pin
target beside it still runs. The pin fails on a Gradle plugin class the rules cannot stand in for
(see [Gradle plugins](#gradle-plugins) below), on a Gradle task that a variant's build waits for and
that the rules do not stand in for (see [Gradle tasks](#gradle-tasks)), on a project outside the app, the
pub cache and the Bazel workspace, on an app variant with several outputs, and on library projects
that depend on each other (two plugins whose pubspecs name each other: Gradle reports a circular
dependency between their tasks when it builds them). Generating the targets
fails, naming the project and the feature, on: data binding, view binding, Compose, RenderScript, ML
model binding, prefab; AIDL and shader sources; Java resource directories; a Kotlin compiler plugin
other than kapt, KSP, serialization and parcelize; a Kotlin compiler plugin option the rules do not know; a Kotlin compiler argument the rules do not know; annotation processor
arguments in a Kotlin project; a file dependency that a Gradle task makes, that lies outside the workspace or that is neither a `.jar` nor an `.aar` (see [Local .jar and .aar files](#local-jar-and-aar-files)); a shrinker rules file outside the
app; resource shrinking with `android.r8.optimizedResourceShrinking=false`; `minifyEnabled` on a
debuggable build type (AGP runs R8 in its debug mode there; here R8 runs for a build type that is
not debuggable, and a debuggable build is packaged from per-project dex files); and native code built by
CMake or ndk-build. For CMake, `flutter_android_app(cmake_build = [":plugin"])` runs the project's
CMake build as a cached action (see [CMake projects](#cmake-projects)), or
`flutter_android_app(native_built_elsewhere = [":jni"])` says that Bazel builds that library on the
Dart side.

The pin also fails, naming each, when Gradle cannot resolve something the app needs: a dependency no
repository has, or a module whose file Gradle looks for under a name it does not have (a `flatDir` AAR
remapped to a Maven coordinate with `resolutionStrategy.eachDependency { useTarget(...) }` is looked up
as `<requested name>-<version>.aar`). Gradle's own artifact views hide such failures, and the pin used
to finish without the artifact.

`flutter_android_pin(init_scripts = ["//:pin.init.gradle"])` adds init scripts to the pin run only
(`gradlew -I <script>` after the rules' own), for what the app's Gradle files should not carry for
Bazel: a coordinate and a Maven-layout directory for a vendored flat-file AAR, for example. A Bazel
build and the Gradle build of a `gradle_fallback` project never run them, and the pin does not record
them, so pin again when one changes. They run in the builds the app includes too (Flutter's tool
build, for example), and some of those forbid project repositories: a script that adds repositories
starts with `if (gradle.parent != null) return`.

A plugin project the model cannot express can be built by Gradle itself, as one action:
`flutter_android_pin(gradle_fallback = [":the_plugin"])`, then pin again. The build prints which
projects take this path. That one action is not hermetic: it runs the app's Gradle wrapper where the
app's Android project is, offline, with the JDK, Android SDK, Gradle home and pub cache of the machine
(pass them with `--action_env`), and needs `flutter pub get` done. Because it builds the library's AAR
(`bundle<Variant>Aar`), run `./gradlew :the_plugin:bundle<Variant>Aar` once online if the offline
build reports a missing cached `com.android.tools.lint:lint-gradle` artifact (an app build such as
`:app:assembleDebug` does not fetch it). It runs again when the project's
sources, the app's Gradle files or the pin change. Since the machine's toolchain decides its result
too, the result is never stored in a disk or remote cache (`no-cache`), where another machine or a
later JDK could be served it. What the project's AAR holds is packaged as AGP would: `libs/*.jar` are
merged into its classes, `jni/<abi>/*.so` become `lib/<abi>/*.so` for the ABIs of the app, and its code
(it may have none) goes in the base APK of a debug build, not in a split of its own. In a release
build its consumer rules (`proguard.txt`), the shrinker rules of its bundled jars and its baseline
profile (`baseline-prof.txt`) reach R8 as AGP hands them on; an AAR entry the app does not use is named
in a warning. Gradle runs one
at a time on a machine and without a daemon: runs that overlap share the journal cache of the Gradle
home, and a daemon that idles out while a client waits for that lock leaves the client timing out. The
lock is a file in the Gradle home (`GRADLE_USER_HOME`, else `~/.gradle`). Gradle's client JVM gets
`-Djava.net.preferIPv4Stack=true` in `GRADLE_OPTS` (added to yours), as `localhost` may resolve to IPv6
first where the daemon does not listen; set `GRADLE_OPTS` with `java.net.preferIPv6Addresses` to choose
otherwise.

### Gradle plugins

The rules never run a Gradle plugin. The pin reads the class of every plugin each Android project
applies and sorts it into one of three kinds: *built* (the rules build what the plugin adds to the
app), *ignored* (the plugin only tests, checks, documents or uploads, so the APK is the same without
it), or *refused* (the pin fails and names the project and the class). Plugins of Gradle itself
(classes in `org.gradle.`, Jacoco among them) are not checked. A class ends with `.` here when every
class of that package and below counts.

| Plugin | Classes | The rules |
| --- | --- | --- |
| Android Gradle plugin | `com.android.build.gradle.`, `com.android.build.api.`, `com.android.internal.` | built |
| Flutter's Gradle plugin | `com.flutter.gradle.`, `io.flutter.`, `dev.flutter.` | built |
| Kotlin | `org.jetbrains.kotlin.gradle.plugin.KotlinAndroidPluginWrapper`, `org.jetbrains.kotlin.gradle.plugin.KotlinBaseApiPlugin`, `org.jetbrains.kotlin.gradle.scripting.internal.ScriptingGradleSubplugin` | built |
| kapt | `org.jetbrains.kotlin.gradle.internal.Kapt3GradleSubplugin` | built |
| KSP | `com.google.devtools.ksp.gradle.KspGradleSubplugin`, `com.google.devtools.ksp.gradle.KspAATransformPlugin` | built |
| Kotlin serialization | `org.jetbrains.kotlinx.serialization.gradle.SerializationGradleSubplugin` | built |
| Kotlin parcelize | `org.jetbrains.kotlin.gradle.internal.ParcelizeSubplugin` | built |
| google-services | `com.google.gms.googleservices.GoogleServicesPlugin` | built: the pin runs its task once and records the resource values it generates |
| Firebase Crashlytics | `com.google.firebase.crashlytics.buildtools.gradle.CrashlyticsPlugin` | built: the build writes the mapping file id resource it generates; the upload tasks are not run (see [Firebase Crashlytics](#firebase-crashlytics)) |
| Firebase Performance | `com.google.firebase.perf.plugin.FirebasePerfPlugin` | ignored: accepted, not run; network calls of Java and Kotlin code get no automatic traces (Dart traces are not affected); builds warn unless instrumentation is off or the plugin is in `ignored_gradle_plugins` (see [Firebase Performance](#firebase-performance)) |
| Kotlin build metrics | `org.jetbrains.kotlin.gradle.plugin.BuildMetricsPlugin` | ignored: reports build metrics |
| android-junit5 | `de.mannodermaus.gradle.plugins.junit5.AndroidJUnitPlatformPlugin` | ignored: JUnit 5 for tests; the packaging excludes it adds are in the pin, as the variant has them |
| ktlint-gradle | `org.jlleitschuh.gradle.ktlint.` | ignored: style checks |
| Kover | `kotlinx.kover.` | ignored: test coverage |
| detekt | `io.gitlab.arturbosch.detekt.DetektPlugin`, `dev.detekt.gradle.plugin.` | ignored: static analysis |
| Spotless | `com.diffplug.gradle.spotless.SpotlessPlugin` | ignored: formatting |
| Dokka | `org.jetbrains.dokka.gradle.` | ignored: documentation |
| gradle-versions | `com.github.benmanes.gradle.versions.` | ignored: dependency update reports |
| Gradle Play Publisher | `com.github.triplet.gradle.play.PlayPublisherPlugin` | ignored: uploads to Google Play; the pin refuses `resolutionStrategy` `AUTO` and `AUTO_OFFSET`, which set versionCode from what Google Play has |
| Sentry | `io.sentry.android.gradle.SentryPlugin`, `io.sentry.kotlin.gradle.SentryKotlinCompilerGradlePlugin` | refused: it rewrites bytecode, adds the Sentry SDK as a dependency, generates sources and assets and edits the manifest |
| OSS licenses | `com.google.android.gms.oss.licenses.plugin.OssLicensesPlugin` | refused: it generates the list of licenses as resources of the app |
| kotlin-android-extensions | `org.jetbrains.kotlin.gradle.internal.AndroidExtensionsSubpluginIndicator` | refused: deprecated; migrate `@Parcelize` to `org.jetbrains.kotlin.plugin.parcelize` |
| Any other | | refused |

A plugin that is refused but leaves the app as it is can be accepted with
`flutter_android_pin(ignored_gradle_plugins = ["com.example.FooPlugin"])` (a class name, or a prefix
that ends with `.`), then pin again. The error names the class to list; a plugin that applies a second
plugin may need both, or a prefix. The pin records the classes it ignored in each project
(`ignored_gradle_plugins` of the project in the pin file), and every build of the app prints them.
Listed this way, a plugin that does change the app is simply missing from it: Sentry's app has no
bytecode instrumentation, no dependency the plugin adds and none of its generated sources and assets;
the OSS licenses plugin's app has no license list (its licenses screen is empty). A plugin project
whose plugin changes it can be built by Gradle with the plugin instead (`gradle_fallback`, above); the
app project cannot.

### Gradle tasks

The pin runs no task that builds a variant; the rules stand in for the tasks of AGP, Kotlin (kapt
too), KSP, google-services, Crashlytics' resource tasks and Flutter's Gradle plugin (Flutter's `copyFlutterAssets<Variant>`, a
plain `Copy` before Flutter 3.50, included). A task of any other kind that a variant's build waits
for makes files that are then missing from the app: an `Exec`, `Copy` or `Download` task, or a task
class of `buildSrc` or of another plugin. So the pin follows the task dependencies of `preBuild`,
`pre<Variant>Build`, `merge<Variant>JniLibFolders`, `merge<Variant>Assets`, `generate<Variant>Sources`
and `generate<Variant>Resources` in every Android project it records, and fails on each such task,
naming the project, the task and its class. It also fails on a `doFirst` or `doLast` action that a
build file adds to a task it meets, AGP's and Flutter's included. Lifecycle tasks (no action of their
own, such as `preBuild`) and the projects in `gradle_fallback` are not checked. When Gradle cannot say
what a task waits for (a missing SDK package, such as a build tools version, is the usual cause), the
pin fails and names the task and Gradle's error, rather than leave the task's dependencies unchecked.

What a task the rules replay waits for is theirs, so the walk does not go on through it: the R
classes that kapt and KSP compile against, and Flutter's asset copy that AGP's resource step waits for,
are not checked. Nor is a task hooked onto a task outside these roots (`compile<Variant>Kotlin`,
`merge<Variant>NativeLibs`, an external native build), a task that runs only through `finalizedBy`, or
a `doFirst`/`doLast` action on such a task. The tasks that make a variant's generated sources,
resources, assets or native libraries are direct dependencies of the roots, so they are checked.

`rive_native` is one: its `android/build.gradle` has an `Exec` task that runs
`dart run rive_native:setup` before the build, to download its native libraries into
`src/main/jniLibs`. A Bazel build would make an APK without them, and the app would fail when it runs.
For such a plugin project, build it with Gradle: `flutter_android_pin(gradle_fallback =
[":rive_native"])`, then pin again; Gradle's build of the project runs the task, as a stock build
does. For a task of the app project, which cannot fall back, make what the task
writes part of the app's sources (run it once and check the files in, under `src/main/jniLibs` for
example), or produce them in Bazel, and then list the task.

`flutter_android_pin(ignored_gradle_tasks = ["setupLibs", ":app:lint"])` accepts tasks by name (in
every project) or by path (in one), then pin again: a task that changes nothing the app is built from
(a lint or report task), or one whose files are already in the sources. A task of one variant is
one entry: list `uploadDebugSymbols`, `uploadProfileSymbols` and `uploadReleaseSymbols` each. The pin records the tasks it
ignored in each project (`ignored_gradle_tasks` of the project in the pin file), and every build of the
app prints them. An entry that matches no task is printed by the pin.

## 16 KB memory pages

New Android devices can use memory pages of 16 KB. A 64-bit native library (`arm64-v8a`, `x86_64`)
linked for 4 KB pages does not load there: the app dies at start, or runs in a compatibility mode
with a warning. Google Play requires 16 KB support of every app that targets Android 15 (API level
35) or higher, and from 1 February 2027 it refuses an update without it
([page sizes](https://developer.android.com/guide/practices/page-sizes), read 2026-12-15; the
date was moved before, so read it again).

Every build of `flutter_android_app` checks the 64-bit libraries it packages, as Google's page
asks:

- each `LOAD` segment is aligned to at least 16 KB (`p_align` 16384), and
- a `GNU_RELRO` segment ends at a multiple of 16 KB, or no writable data follows it in its `LOAD`
  segment (else the page that turns read-only after loading holds data that is written later).

One message names every library that fails, why, and where it comes from: the Maven coordinate,
the Gradle project, or the label (the Dart side's AOT library, FFI libraries and code assets of
build hooks, an AAR of `aars`):

```
warning: 1 native library is not ready for Android devices with 16 KB memory pages:
  lib/arm64-v8a/libfoo.so (from com.example:foo:1.2.0): a LOAD segment is aligned to 4 KB, not 16 KB
```

`page_size_check` of `flutter_android_app` says what it is: `"warn"` prints the message, `"error"`
fails the APKs and the bundle, `"off"` checks nothing. Unset, a release build whose targetSdk is 35 or
higher fails (Google Play would refuse it), and every other build (debug, profile, a lower
targetSdk) warns. To build such a release anyway, set `page_size_check = "warn"`; the fix is a
library that is ready. The check is an action of
its own (`<name>_page_size_check`), so the message is printed when it runs, not again from the cache.
32-bit libraries are not checked; a library of legacy (compressed) packaging is, as it has the same
problem. A library that `packaging.jniLibs.excludes` leaves out is not checked.

The fixes: update the library to a version built for 16 KB pages, or link it with
`-Wl,-z,max-page-size=16384` (NDK r28 and later do this by default; for the RELRO rule of NDK r27
and older, also `-Wl,-z,common-page-size=16384`). A prebuilt library cannot be fixed by the build.

## Testing what was built

`flutter_android_apk_test` of the pin's `defs.bzl` builds an app's APKs and checks them: classes and
entries that must (or must not) be there, which split holds what, the version, and always that no class
is defined twice, that native libraries are stored uncompressed at 16 KB boundaries and that the 64-bit
ones are ready for [16 KB pages](#16-kb-memory-pages) (`page_size = False` for an app that packages
one that is not), that the APK is signed, and that the splits hold what the whole APK holds. `abi = "x86_64"` checks that ABI's APK of
an app built with `split_per_abi`. `certificate_sha256` checks that the APK and its splits are signed
with that certificate (the SHA-256 that `keytool -list -v` prints). `flutter_android_bundle_test` does
the same for the app bundle, with `version_code` and `version_name` read from its manifest.

`flutter_android_sign_test(name, app)` is for an app whose signing configuration is its own: it makes
a key store in the test, runs `<app>_sign` and `<app>_bundle_sign` with that key in their
environment, and checks that the APK has a v2 signature with the key's certificate and that the
bundle verifies as a jar signed with it. No key is checked in.

## Android Gradle plugin versions

The build's tools are compiled, in the pin's repository, against the libraries of the Android Gradle
plugin the pin names, so an app is built with its own plugin's R8, aapt2, manifest merger and
bundletool. R8, D8, L8 and trace references are driven through the API R8 publishes (`R8Command`,
`D8Command`, `L8Command`, `TraceReferencesCommand`), which holds from one version to the next. The
resource compiler, the manifest merger, the R class writer, the baseline profile compiler and the
dependency report are classes of the plugin itself, which a later version can change. The pin
records how the plugin runs R8 where a Gradle property decides, by the plugin's own default: plugin 9
reads keep rules strictly and shrinks resources in R8, plugin 8 does neither.

The versions built and tested in this repository, per Flutter version:

| Flutter | Android Gradle plugin | Pin command |
|---|---|---|
| 3.50 | 9.1.1 (the oldest it accepts) to 9.3.1 (its template's, `e2e/android_template`) | `bazel run //:android_pin` |
| 3.47 | 8.11.1 (the oldest it accepts), with Gradle 8.14 and Kotlin 2.2.20 (`e2e/android_agp8`); 9.1.1 (most e2e apps) | `bazel run //:android_pin` |
| 3.44 | 9.0.1 (its template's, `e2e/oldest_line`) | `bazel run //:android_pin` |

`e2e/android_agp8` is the project `flutter create` wrote with the plugin, Gradle and Kotlin versions
changed and nothing else: it builds debug and release APKs and runs the debug app on the emulator.
Plugin 8 on Flutter 3.47 needs nothing: the project of an older `flutter create`, at its versions,
is pinned and built as it is (the Flutter tool warns that support for them ends soon).

**Experimental, not supported: plugin 8 on Flutter 3.50.** It rests on a property internal to
Flutter, which a later Flutter release can drop, and the pin warns for it. `e2e/android_agp812`
(plugin 8.12.0, Gradle 9.0.0, Kotlin 2.2.20, Flutter 3.50.1) builds it in CI, as an early warning,
pinned with:

```
bazel run //:android_pin -- -- -PskipDependencyChecks=true -Pflutter.internal.agpVersion=8.12.0
```

It needs two Gradle properties at the pin, and no file changes. The Gradle
plugin of Flutter 3.50 stops a build below plugin 9.1.1, Gradle 9.3.1 and Kotlin 2.4.10;
`-PskipDependencyChecks=true` is what `flutter build --android-skip-build-dependency-validation` sets.
It is also compiled against plugin 9.1.1's API and fails to apply to a plugin 8 build (a
`NoSuchMethodError` for `ApplicationExtension.getDefaultConfig()`), in a stock build as here;
`-Pflutter.internal.agpVersion=<the app's plugin version>` compiles it against the app's plugin
instead. That property is the Flutter Gradle plugin's own and internal: a later Flutter release can
drop it. The pin then records Kotlin 2.4.10: the Kotlin Gradle plugin that Flutter's plugin brings
wins over the app's 2.2.20. `--check` takes the same arguments
(`bazel run //:android_pin -- --check -- -PskipDependencyChecks=true ...`). A build reads the pin
alone and needs neither.

A pin with a plugin outside the tested versions (8.11.1, and 9.0.1 to 9.3.1) is built all the same,
and Bazel prints, when it reads the pin (8.12.0 too, which is experimental):

```
android_model: //:android_model.json was pinned with Android Gradle plugin 9.4.0. The build tools of
these rules are compiled against the libraries of the plugin the pin names, and are tested with 8.11.1
and 9.0.1 to 9.3.1. It may just work; if `tool_lib` does not compile or a tool fails, this is the
reason: ...
```

## Hosts

The pin records `aapt2` for Linux, macOS and Windows, and the hub (`_host` in
`rules_flutter/flutter/private/android_model/extension.bzl`) picks the host's tools and the NDK's
host directory:

| Host | Support | CI proof |
|---|---|---|
| Linux `x86_64` | Tested across all Android e2e workspaces | `.github/workflows/flutter-ci.yaml` (`e2e-linux-android`, `e2e-linux-app`, `e2e-linux-examples`, `e2e-linux-integration`) and `.github/workflows/flutter-full.yaml` (`e2e-linux-nightly`, the `android_example` workspace) |
| macOS `arm64` | Tested on `e2e/hello_world` (nightly) | `.github/workflows/flutter-full.yaml` (`e2e-macos`, step `Android on a macOS host (e2e/hello_world)`) |
| Windows `x86_64` | Tested on `e2e/hello_world` targets without `no-windows-ci` (pushes to `main`, nightlies, dispatches), and on the release app of `e2e/android_plugins` (nightly) | `.github/workflows/flutter-ci.yaml` (`e2e-windows`, leg `hello_world android`): `:android_pin`, `:hello_world_android`, `:hello_world_android_apk`, `:hello_world_android_bundle`, `:hello_world_android_install`, `:hello_world_android_symbols`, `:android_build_test`, `:android_app_outputs_test`, `:android_apk_outputs_test`, `:android_bundle_outputs_test`, `:android_install_outputs_test`, `:android_symbols_outputs_test`, and `:android_internals_test` (`:android_apk_test` and `:verify_android_platform_assets_test` carry `no-windows-ci` because `windows-latest` runs with `--noenable_runfiles`, and `:verify_android_app_test` is `manual`). `.github/workflows/flutter-full.yaml` (`e2e-windows-android`, nightly): the release and the profile APK and the app bundle of `e2e/android_plugins` |
| Linux `arm64` (`aarch64`) | Debug apps. Google has the build tools and the NDK's compilers for x86-64 only, so the kernel must emulate x86-64 (binfmt) and the NDK's `linux-x86_64` folder needs compilers for this host | `.github/workflows/flutter-container.yaml` (`image (test)`, the debug app of `e2e/hello_world`) in the image of [`flutter-container`](flutter-container.md), which brings both |

Linux on any other processor is refused when the repository is fetched: `android_model: the Android SDK has no build tools for Linux on <arch>`.

## Integration and drive tests

`flutter_integration_test(platform = "android", android_app = flutter_android_app)` builds the test
app's Android side with the app macro of the pin (pass the function loaded from the pin's
`defs.bzl`; `android_variant = "devDebug"` for a flavor), so the test runs the app's own Android
project with the plugins of its pubspec, integration_test's included, as `flutter test
integration_test` does. `flutter_drive_test(app = ":app_apk")` takes the whole APK of a debug app.
Both run on the pinned headless emulator. `e2e/integration_android` has both.

## Moving from the removed `android_binary` macros

`flutter_android_app` and `flutter_android_aab` of `@rules_flutter//flutter:android.bzl` (an
`android_binary` with the Flutter payload spliced in, plugins read from their Gradle files by a
lexer), the composable pieces around them (`flutter_android_engine`, `flutter_android_registrant`,
`flutter_android_manifest_gen`, `flutter_android_runner_lib_gen`, `flutter_android_plugin_library`,
`flutter_android_manifest_merge`, `flutter_android_apk_overlay`, ...) and the Android side of the pub
layer are removed. An app's Android side is built one way.

- **The Android project.** Add the app's stock Android project if it has only `android/app/src/main`
  (`flutter create --platforms=android .`), run `flutter pub get`, then `bazel run //:android_pin`, and
  check `android_model.json` in.
- **`MODULE.bazel`.** Add the `android_model` lines above and `rules_kotlin`. Remove the Android SDK
  repository of `rules_android`, the `rules_android_maven` install and its lock file, the `go_sdk`
  block, and `android_maven_deps` and `android_maven_ignore` of `flutter.pub` (both attributes are
  gone). Keep `rules_android_ndk` if the app has native code on the Dart side (FFI libraries,
  `package:jni`).
- **`BUILD.bazel`.** Load `flutter_android_app` from `@android_model//:defs.bzl`.

| Before | Now |
|---|---|
| `package_name`, `app_name`, `min_sdk_version`, `target_sdk_version` | `applicationId`, `android:label`, `minSdk`, `targetSdk` of the Gradle project |
| `manifest`, `debug_manifest`, `profile_manifest`, `permissions`, `resources` | the manifests and `res/` of `android/app/src/main`, `src/debug`, `src/profile` |
| `android_abi = "x64"` | `abis = ["x86_64"]`; by default the ABIs of the Gradle project |
| `-c dbg`, `-c opt`, `--@rules_flutter//flutter:profile` choosing the mode | `variant = "debug"`, `"profile"`, `"release"` (or a flavor's) |
| `keystore`, `keystore_password_file`, `key_alias`, the `//flutter:android_release_*` flags | the signing configuration of the Gradle file, and `bazel run //:<name>_sign` with `android/key.properties` or the environment (see "Signing") |
| `flutter_android_aab` | `//:<name>_bundle` of any `flutter_android_app` |
| `proguard_specs` | `proguardFiles` of the release build type |
| `deps = [":my_plugin_android"]`, `flutter_plugin(android_libs = ...)`, `flutter_android_plugin_library` | the plugin's own `android/build.gradle`; the app names the package as a path dependency in `pubspec.yaml` |
| `@<hub>//android:all_android_plugin_libs` | gone: an app has the plugins of its pubspec |
| `analyze_size = True` | `flutter_android_bundle(analyze_size = True)` |
| `//flutter:android_pure_go` | gone: no Go tool is built |
| `flutter_integration_test(android_package, android_deps, pub_hub_name)` | `android_app = flutter_android_app` |
| `flutter_drive_test(app = ":app", package_name = ...)` | `app = ":app_apk"` |

What changes in behaviour: an app has every Android plugin of its pubspec, as a stock build does (the
old macro packaged only the plugins the Dart graph of the target reached); a debug build is the
`debug` variant whatever `-c` says; and `INTERNET` in a release build comes from the main manifest
only, as in a stock project.
