# `@rules_flutter//flutter:web.bzl`

[API reference](README.md)

Flutter rules for web builds.

Two tiers of API:

    Tier 1 — flutter_web_app (recommended):

        load("@rules_flutter//flutter:web.bzl", "flutter_web_app")

        flutter_web_app(
            name = "my_web_app",
            package_name = "my_app",
            deps = [":lib"],
        )

    The project's `pubspec.yaml` and its `web/` directory (`flutter create
    --platforms=web .` writes it) are read as `flutter build web` reads them:
    the assets the pubspec names, `web/index.html` and
    `web/flutter_bootstrap.js` substituted, the rest of `web/` copied.

    Tier 2 — the rule itself:

        load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")

        flutter_web_bundle(
            name = "my_web_app",
            main = "lib/main.dart",
            deps = [":lib"],
            pubspec = "pubspec.yaml",
            pubspec_srcs = glob(["web/**", "assets/**"]),
            base_href = "/myapp/",
            web_defines = {"API_URL": "https://api.example.com"},
        )

Unlike other platform rules, web rules take `main` + `deps` (Dart source)
directly — NOT a `flutter_application` target. This is because web compilation
uses dart2wasm/dart2js which consume Dart source directly, so the compilation
pipeline is structurally different from AOT platforms.

## Contents

- [`flutter_integration_test`](#flutter_integration_test)
- [`flutter_web_app`](#flutter_web_app)
- [`flutter_web_bundle`](#flutter_web_bundle)
- [`flutter_web_test`](#flutter_web_test)

## `flutter_integration_test`

*Macro* — Re-exported from [`@rules_flutter//flutter:defs.bzl`](defs.md#flutter_integration_test).

## `flutter_web_app`

*Macro*

```starlark
load("@rules_flutter//flutter:web.bzl", "flutter_web_app")

flutter_web_app(name, package_name = "", deps = [], main = "lib/main.dart", base_href = "/", static_assets_url = "/", web_sdk = None, **kwargs)
```

Builds a Flutter web application from the project's `pubspec.yaml` and `web/`.

`pubspec` defaults to the package's `pubspec.yaml`, and the files under
`web/` are added to `pubspec_srcs`: the tool copies that directory and
substitutes its `index.html` and `flutter_bootstrap.js`, as
`flutter build web` does.

This macro always uses dart2wasm + skwasm (modern defaults). For dart2js
or canvaskit, use flutter_web_bundle directly.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the web application target. |
| `package_name` | No | `""` | Dart package name: keys the web bootstrap's `package:` URI for `main` and anchors codegen sibling co-location. Defaults to the `name:` of the project's `pubspec.yaml` in a project of a `flutter.pub` lock (where another value fails), else to name. The pubspec's `default-flavor` sets `default_flavor` there too, as `flutter build web` builds that flavor (`FLUTTER_APP_FLAVOR`). |
| `deps` | No | `[]` | dart_library or flutter_library dependencies. |
| `main` | No | `"lib/main.dart"` | The main .dart entry point (default "lib/main.dart"). |
| `base_href` | No | `"/"` | `--base-href` (default "/"). Must start and end with "/". |
| `static_assets_url` | No | `"/"` | `--static-assets-url` (default "/"). Must end with "/". |
| `web_sdk` | No | `None` | Optional web SDK repo name (e.g. "@my_flutter_web_sdk"). |
| `**kwargs` | No | — | Additional arguments forwarded to flutter_web_bundle (`gen_l10n = False` is taken here: it keeps the committed gen-l10n files instead of generating them in the build) (e.g. pubspec_srcs, pub_packages, defines, pwa, web_defines, tags, visibility). The compiler settings live there too: `profile`, `optimization_level_js`, `optimization_level_wasm`, `minify_js`, `minify_wasm`, `strip_wasm`, `native_null_assertions`, `frequency_based_minification`, `enable_experiments`, `dump_info`, `source_maps` and `js_fallback`. Note this macro always compiles with dart2wasm, so `minify_wasm`, `optimization_level_wasm`, `strip_wasm` and `js_fallback` are live here while a `compiler = "dart2js"` bundle refuses them. A debug build skips the dart2js fallback by default, as `flutter run -d chrome --wasm` does; `js_fallback = "true"` keeps it. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_web_bundle`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `asset_transformers` | `LABEL_STRING_DICT` | No | `{}` | Executables run for the pubspec's asset `transformers`, each to the package name the pubspec names: what `dart run <package>` runs for `flutter build`. |
| `build_name` | `STRING` | No | `""` | The version name, as `flutter build --build-name` takes it; by default the pubspec's `version`. An application's `--@rules_flutter//flutter:build_name` wins over it. It reaches `version.json`. |
| `build_number` | `STRING` | No | `""` | The build number, as `flutter build --build-number` takes it; by default the pubspec's. An application's `--@rules_flutter//flutter:build_number` wins over it. It reaches `version.json`. |
| `compiler` | `STRING` | No | `"dart2wasm"` | Web compiler: 'dart2wasm' (default) or 'dart2js'. |
| `debug_compiler` | `STRING` | No | `"auto"` | Experimental. What a debug build compiles with. "same" is what `compiler` says: one whole-program compile, as in a release. "dartdevc" compiles each library to a module of JavaScript, as `flutter run -d chrome` does, so that an edit compiles the edited library alone. In return a clean build and each start of the page cost more than with dart2wasm. The page renders with CanvasKit, and a setting of the whole-program compilers (`minify_js`, `optimization_level_wasm`, `js_fallback`, `dump_info`, `enable_experiments`, ...) is refused. "auto" (default) follows `--@rules_flutter//flutter:web_debug_compiler`, which is "same" unless you set it; a target with such a setting then keeps `compiler`. Profile and release builds do not read it. |
| `default_flavor` | `STRING` | No | `""` | The `default-flavor` of the project's `pubspec.yaml`: defines `FLUTTER_APP_FLAVOR` (read via `appFlavor`) in every compile, as `flutter build web` does. A web bundle has no `flavor` of its own, and its assets are not filtered by flavor (nor are stock's). The `flutter_web_app` macro sets it from the pubspec in a project of a `flutter.pub` lock whose `pubspec` is the package's own, and fails on another value; `""` written out there builds without a flavor. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `dump_info` | `BOOLEAN` | No | `False` | If True, dart2js writes a JSON description of what ended up in the output and why, for `package:dart2js_info` and the size tooling built on it — matching `flutter build web --dump-info`. Note the flag `flutter build web` passes through today is `--stage=dump-info-all`; the bare `--dump-info` it is named after now writes a binary `.info.data` instead. The file is a build diagnostic, not part of the app, so unlike upstream it is kept OUT of the bundle and produced as a named output instead: `bazel build //your:app --output_groups=dump_info` writes `<name>_dart2js_info.json`. It can be megabytes and describes your whole program, so shipping it to visitors is not something to do by default. Note which compilation it describes: only dart2js produces a report, so under the default `compiler = "dart2wasm"` it describes the JS *fallback* — not the WASM build most visitors run. |
| `enable_experiments` | `STRING_LIST` | No | `[]` | Dart language experiments to enable, by name and without the flag (e.g. ["records"]), matching `flutter build web --enable-experiment`. Reaches both web compilers and the kernel compile the icon tree-shaker reads, since an experiment changes how the source parses and every step that parses it has to agree. |
| `frequency_based_minification` | `BOOLEAN` | No | `True` | Whether dart2js's minifier may choose short names by how often an identifier occurs. True (default) produces the smallest output. False passes `--no-frequency-based-minification`, matching `flutter build web --no-frequency-based-minification`: names then depend only on the program, so an unrelated edit stops renaming half the output and two builds can be diffed to see what actually changed. Costs some output size. Named for what it enables, so the default reads as the behaviour rather than as a double negative. Only minified output has names to choose, so this does nothing alongside `minify_js = "false"`. |
| `js_fallback` | `STRING` | No | `"auto"` | Whether a `compiler = "dart2wasm"` target also compiles the dart2js fallback that `flutter build web --wasm` ships for browsers without WasmGC. "auto" (default) compiles it in profile and release and skips it in a debug build, as `flutter run -d chrome --wasm` does: the fallback is a second whole-program compile, as slow and as large in memory as the WASM one, and a debug bundle runs in a current browser, where WasmGC is always there. "true" compiles it in every mode, for a debug bundle served to an older browser; "false" never does, for a WASM-only deployment. Without the fallback the bundle lists the WASM build alone, and the dart2js settings (`minify_js`, `optimization_level_js`, ...) reach nothing. `dump_info` describes the fallback, so it keeps it under "auto" and is refused with "false". Only a WASM target has a fallback, so setting this under `compiler = "dart2js"` is refused rather than ignored. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `minify_js` | `STRING` | No | `"auto"` | Whether the dart2js output minifies names, matching `flutter build web --minify-js`. "auto" (default) minifies in release and not in debug or profile, as upstream does; "true" and "false" state it outright and hold across every build mode. Applies in both `compiler` modes — a dart2wasm target also builds the dart2js fallback. Always passed to the compiler explicitly rather than left to be inferred from the optimization level, so the two stay independent — `-O2` and above minify on their own, which would otherwise minify a debug build. |
| `minify_wasm` | `STRING` | No | `"auto"` | Whether the dart2wasm output minifies the names kept for runtime use (the ones `runtimeType.toString()` reads), matching `flutter build web --minify-wasm`. "auto" (default) minifies in release and not in debug or profile; "true" and "false" hold across every build mode. Only the WASM compile takes it, so setting it away from "auto" under `compiler = "dart2js"` is refused rather than ignored. |
| `module_deps` | `LABEL_LIST` | No | `[]` | Set to `deps` by the rule; leave it unset. The edge a debug build with `debug_compiler = "dartdevc"` compiles `deps` into web modules on. |
| `native_modules` | `LABEL_LIST` | No | `[]` | Native modules the page instantiates, each declaring what its bindings were generated from. Each entry is a `flutter_native_library` wrapping a `.wasm` module. The module is served from the bundle exactly as a `web_assets` entry is — same destination derivation, so do not list it in both — and its contract is what lets a hot reload tell an edit the instantiated module can still serve from one it cannot. Declared rather than detected, and that is the point: the bundle also holds Flutter's own `main.dart.wasm`, which changes on every Dart edit. Nothing but the build knows which served file is a native module. |
| `native_null_assertions` | `BOOLEAN` | No | `True` | Whether the dart2js output checks, at runtime, that values arriving from JS interop and the web libraries actually match the nullability they were declared with. True by default, as `flutter build web` defaults it: a JS value that is null where Dart was promised non-null otherwise surfaces much later, as a failure in code that did nothing wrong. Set False to drop the checks once an interop surface is trusted. Applies to the dart2js compile in both `compiler` modes — a dart2wasm target also builds the JS fallback. |
| `optimization_level_js` | `STRING` | No | `"auto"` | The `-O` level the dart2js compile runs at, matching `flutter build web --optimization-level`. "auto" (default) takes upstream's per-mode default — 1 in debug, 4 in profile and release — and an explicit level holds across every build mode. One attr per compiler because upstream's own defaults disagree: dart2wasm stops at 2 in release while dart2js goes to 4, so a single shared level could not state both. Applies in both `compiler` modes — a dart2wasm target also builds the dart2js fallback. Note upstream's single `--optimization-level` sets BOTH compilers, and its per-compiler default only applies when the flag is absent; here each compiler is asked separately, so setting this one leaves the WASM compile on its own default. "0" is accepted but comes with upstream's warning that dart2js level 0 is not well supported, which is why debug defaults to 1. From 2 up the level minifies on its own; `minify_js` is stated to the compiler regardless, so it decides minification here and this does not. |
| `optimization_level_wasm` | `STRING` | No | `"auto"` | The `-O` level the dart2wasm compile runs at, matching `flutter build web --optimization-level`. "auto" (default) takes upstream's per-mode default — 0 in debug, 2 in profile and release — and an explicit level holds across every build mode. Upstream stops at 2 for release on purpose: it is the highest level using only sound optimizations, and their web benchmarks put the rest at marginal. Debug takes 0 because that is the trade a debug build exists to make — on this repo's own web example it halves the compile at twice the module size. Only the WASM compile takes it, so setting it under `compiler = "dart2js"` is refused rather than ignored, and setting it leaves the dart2js fallback on its own default — upstream's single `--optimization-level` reaches both compilers, this attr reaches one. |
| `profile` | `BOOLEAN` | No | `False` | If True, build in profile mode regardless of the Bazel compilation mode, matching `flutter build web --profile`. A profile build carries `dart.vm.profile=true` instead of `dart.vm.product=true`, runs with asserts off, and drops `toString()` bodies the way release does — so it measures what release does — but is left unminified and unstripped so the profile names a frame reports are readable. It is not a debug build: none of the DDC side files are produced. |
| `pub_packages` | `LABEL` | No | `None` | The packages of the lock the package config the tool reads lists, besides those of `deps`; `NOTICES` holds their licences. By default (set by the macros) `@<hub>//packages:main`, the packages the project's regular dependencies reach, of the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one; failing that, of the hub the first of `deps` that comes from one belongs to; without a hub, the packages of `deps`. For a `flutter_test` without a `pubspec` or explicit `pub_packages`, `--@rules_flutter//flutter:test_bundle_hub_packages=false` omits the hub and leaves only `deps` (plus `sky_engine`). `@<hub>//packages` is every package of the lock, dev dependencies too, as `pub get` writes the package config, for their licences in `NOTICES`. |
| `pubspec` | `LABEL` | No | `None` | The app's `pubspec.yaml`, which says what is bundled, as it does for `flutter build`. Its directory is the project directory. Without one, the bundle holds only what the packages of `deps` contribute. |
| `pubspec_srcs` | `LABEL_LIST` | No | `[]` | The files `pubspec.yaml` names (assets, fonts, shaders, `web/`), and `l10n.yaml` with the files it names. A file the pubspec names that is not listed here fails the build, naming it. |
| `pwa` | `BOOLEAN` | No | `True` | If True (default), ship flutter_service_worker.js and register it from flutter_bootstrap.js, as `flutter build web` does. False is `--pwa-strategy=none`. |
| `renderer` | `STRING` | No | `""` | Web renderer: 'skwasm' or 'canvaskit'. Unset, it follows `compiler`: skwasm for dart2wasm, canvaskit for dart2js. |
| `source_maps` | `BOOLEAN` | No | `False` | If True, generate source maps alongside compiled output. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files. |
| `strip_wasm` | `BOOLEAN` | No | `True` | Whether a release build strips static symbol names from the WASM output, matching `flutter build web --strip-wasm`. Debug and profile builds never strip whatever this says — upstream gates it on release the same way, and those two modes exist to be read. Set False to keep the names in release for a production stack trace, at a cost in bundle size. Only the WASM compile takes it, so setting it False under `compiler = "dart2js"` is refused rather than ignored. |
| `track_widget_creation` | `BOOLEAN` | No | `True` | Track widget creation locations (`--track-widget-creation`), which the widget inspector and the stock tool's hot reload need. On by default, as in stock `flutter run` and `flutter build`; like there, it applies to debug and profile builds and never to release. Set False to compile a debug kernel without it. |
| `tracks_modules` | `BOOLEAN` | No | `True` | Set to `track_widget_creation` by the rule; leave it unset. The parameter of the module aspect. |
| `tree_shake_icons` | `BOOLEAN` | No | `True` | If True, tree-shake icon fonts to only include used glyphs. Requires all IconData instances to be const. Only applies to release builds. |
| `use_local_canvaskit` | `BOOLEAN` | No | `False` | If True, load CanvasKit/Skwasm from the app's own server instead of Google's CDN (gstatic.com). Use this for air-gapped deployments or environments that cannot reach external CDNs. The CDN already sends Cross-Origin-Resource-Policy: cross-origin, so COEP does not require this. The canvaskit/ directory is always included in the build output regardless of this setting. Required to serve under a Content Security Policy: the renderer is a script, so `script-src 'self'` blocks it from the CDN and the app never boots. Note the guarantee stops at `script-src` — the framework still fetches fonts from fonts.gstatic.com, so a `default-src 'self'` policy needs that origin allowed (or the fonts bundled) whatever this is set to. |
| `web_defines` | `STRING_DICT` | No | `{}` | Template variables substituted for `{{NAME}}` placeholders in `web/index.html` and `web/flutter_bootstrap.js`, as `flutter build web --web-define` substitutes them. A placeholder with no value is warned about and left in place, as the Flutter tool does. |

## `flutter_web_bundle`

*Macro*

```starlark
load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")

flutter_web_bundle(name, web_sdk = None, **kwargs)
```

Builds a Flutter web application (WASM or JS) with all deployment artifacts.

This is the low-level assembler rule. For most projects, prefer
flutter_web_app which auto-discovers runner files.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the target that builds the web bundle with its deployment artifacts. |
| `web_sdk` | No | `None` | Optional web SDK repo name (e.g. "@my_flutter_web_sdk"). Defaults to "@flutter_web_sdk". A target with one of its own is never compiled as modules (`debug_compiler`). |
| `**kwargs` | No | — | All other arguments forwarded to the underlying rule. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_web_bundle`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `main` | `LABEL` | Yes | — | The main .dart entry point. |
| `package_name` | `STRING` | Yes | — | Dart package name (same value as `pubspec.yaml`'s `name:`). Required: keys the kernel's libraries under stable `package:` URIs (hot-reload parity with the stock tool), anchors codegen sibling co-location, and resolves `package:<self>/...` imports. There is no signal in the Bazel graph that can determine this reliably, so it must be declared explicitly. A target declared beside the library it covers — a `flutter_test` in the same directory as its `flutter_library`, the layout pub uses — *is* that package rather than a consumer of it: give it the library's `package_name` and list the library's sources in `srcs`, instead of depending on the sibling target. Two Dart packages cannot share a directory, so a dependency declaring a different package name at this target's own root is refused. |
| `asset_transformers` | `LABEL_STRING_DICT` | No | `{}` | Executables run for the pubspec's asset `transformers`, each to the package name the pubspec names: what `dart run <package>` runs for `flutter build`. |
| `base_href` | `STRING` | No | `"/"` | Base URL path for the app (default: '/'), as `flutter build web --base-href` takes it: substituted for `$FLUTTER_BASE_HREF` in `web/index.html`. Must start and end with '/'. |
| `build_name` | `STRING` | No | `""` | The version name, as `flutter build --build-name` takes it; by default the pubspec's `version`. An application's `--@rules_flutter//flutter:build_name` wins over it. It reaches `version.json`. |
| `build_number` | `STRING` | No | `""` | The build number, as `flutter build --build-number` takes it; by default the pubspec's. An application's `--@rules_flutter//flutter:build_number` wins over it. It reaches `version.json`. |
| `compiler` | `STRING` | No | `"dart2wasm"` | Web compiler: 'dart2wasm' (default) or 'dart2js'. |
| `debug_compiler` | `STRING` | No | `"auto"` | Experimental. What a debug build compiles with. "same" is what `compiler` says: one whole-program compile, as in a release. "dartdevc" compiles each library to a module of JavaScript, as `flutter run -d chrome` does, so that an edit compiles the edited library alone. In return a clean build and each start of the page cost more than with dart2wasm. The page renders with CanvasKit, and a setting of the whole-program compilers (`minify_js`, `optimization_level_wasm`, `js_fallback`, `dump_info`, `enable_experiments`, ...) is refused. "auto" (default) follows `--@rules_flutter//flutter:web_debug_compiler`, which is "same" unless you set it; a target with such a setting then keeps `compiler`. Profile and release builds do not read it. |
| `default_flavor` | `STRING` | No | `""` | The `default-flavor` of the project's `pubspec.yaml`: defines `FLUTTER_APP_FLAVOR` (read via `appFlavor`) in every compile, as `flutter build web` does. A web bundle has no `flavor` of its own, and its assets are not filtered by flavor (nor are stock's). The `flutter_web_app` macro sets it from the pubspec in a project of a `flutter.pub` lock whose `pubspec` is the package's own, and fails on another value; `""` written out there builds without a flavor. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` or `flutter_library` dependencies. What the asset bundle holds comes from the app's `pubspec.yaml` and the packages these reach, as `flutter build` bundles it. |
| `dump_info` | `BOOLEAN` | No | `False` | If True, dart2js writes a JSON description of what ended up in the output and why, for `package:dart2js_info` and the size tooling built on it — matching `flutter build web --dump-info`. Note the flag `flutter build web` passes through today is `--stage=dump-info-all`; the bare `--dump-info` it is named after now writes a binary `.info.data` instead. The file is a build diagnostic, not part of the app, so unlike upstream it is kept OUT of the bundle and produced as a named output instead: `bazel build //your:app --output_groups=dump_info` writes `<name>_dart2js_info.json`. It can be megabytes and describes your whole program, so shipping it to visitors is not something to do by default. Note which compilation it describes: only dart2js produces a report, so under the default `compiler = "dart2wasm"` it describes the JS *fallback* — not the WASM build most visitors run. |
| `enable_experiments` | `STRING_LIST` | No | `[]` | Dart language experiments to enable, by name and without the flag (e.g. ["records"]), matching `flutter build web --enable-experiment`. Reaches both web compilers and the kernel compile the icon tree-shaker reads, since an experiment changes how the source parses and every step that parses it has to agree. |
| `frequency_based_minification` | `BOOLEAN` | No | `True` | Whether dart2js's minifier may choose short names by how often an identifier occurs. True (default) produces the smallest output. False passes `--no-frequency-based-minification`, matching `flutter build web --no-frequency-based-minification`: names then depend only on the program, so an unrelated edit stops renaming half the output and two builds can be diffed to see what actually changed. Costs some output size. Named for what it enables, so the default reads as the behaviour rather than as a double negative. Only minified output has names to choose, so this does nothing alongside `minify_js = "false"`. |
| `js_fallback` | `STRING` | No | `"auto"` | Whether a `compiler = "dart2wasm"` target also compiles the dart2js fallback that `flutter build web --wasm` ships for browsers without WasmGC. "auto" (default) compiles it in profile and release and skips it in a debug build, as `flutter run -d chrome --wasm` does: the fallback is a second whole-program compile, as slow and as large in memory as the WASM one, and a debug bundle runs in a current browser, where WasmGC is always there. "true" compiles it in every mode, for a debug bundle served to an older browser; "false" never does, for a WASM-only deployment. Without the fallback the bundle lists the WASM build alone, and the dart2js settings (`minify_js`, `optimization_level_js`, ...) reach nothing. `dump_info` describes the fallback, so it keeps it under "auto" and is refused with "false". Only a WASM target has a fallback, so setting this under `compiler = "dart2js"` is refused rather than ignored. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `minify_js` | `STRING` | No | `"auto"` | Whether the dart2js output minifies names, matching `flutter build web --minify-js`. "auto" (default) minifies in release and not in debug or profile, as upstream does; "true" and "false" state it outright and hold across every build mode. Applies in both `compiler` modes — a dart2wasm target also builds the dart2js fallback. Always passed to the compiler explicitly rather than left to be inferred from the optimization level, so the two stay independent — `-O2` and above minify on their own, which would otherwise minify a debug build. |
| `minify_wasm` | `STRING` | No | `"auto"` | Whether the dart2wasm output minifies the names kept for runtime use (the ones `runtimeType.toString()` reads), matching `flutter build web --minify-wasm`. "auto" (default) minifies in release and not in debug or profile; "true" and "false" hold across every build mode. Only the WASM compile takes it, so setting it away from "auto" under `compiler = "dart2js"` is refused rather than ignored. |
| `module_deps` | `LABEL_LIST` | No | `[]` | Set to `deps` by the rule; leave it unset. The edge a debug build with `debug_compiler = "dartdevc"` compiles `deps` into web modules on. |
| `native_modules` | `LABEL_LIST` | No | `[]` | Native modules the page instantiates, each declaring what its bindings were generated from. Each entry is a `flutter_native_library` wrapping a `.wasm` module. The module is served from the bundle exactly as a `web_assets` entry is — same destination derivation, so do not list it in both — and its contract is what lets a hot reload tell an edit the instantiated module can still serve from one it cannot. Declared rather than detected, and that is the point: the bundle also holds Flutter's own `main.dart.wasm`, which changes on every Dart edit. Nothing but the build knows which served file is a native module. |
| `native_null_assertions` | `BOOLEAN` | No | `True` | Whether the dart2js output checks, at runtime, that values arriving from JS interop and the web libraries actually match the nullability they were declared with. True by default, as `flutter build web` defaults it: a JS value that is null where Dart was promised non-null otherwise surfaces much later, as a failure in code that did nothing wrong. Set False to drop the checks once an interop surface is trusted. Applies to the dart2js compile in both `compiler` modes — a dart2wasm target also builds the JS fallback. |
| `optimization_level_js` | `STRING` | No | `"auto"` | The `-O` level the dart2js compile runs at, matching `flutter build web --optimization-level`. "auto" (default) takes upstream's per-mode default — 1 in debug, 4 in profile and release — and an explicit level holds across every build mode. One attr per compiler because upstream's own defaults disagree: dart2wasm stops at 2 in release while dart2js goes to 4, so a single shared level could not state both. Applies in both `compiler` modes — a dart2wasm target also builds the dart2js fallback. Note upstream's single `--optimization-level` sets BOTH compilers, and its per-compiler default only applies when the flag is absent; here each compiler is asked separately, so setting this one leaves the WASM compile on its own default. "0" is accepted but comes with upstream's warning that dart2js level 0 is not well supported, which is why debug defaults to 1. From 2 up the level minifies on its own; `minify_js` is stated to the compiler regardless, so it decides minification here and this does not. |
| `optimization_level_wasm` | `STRING` | No | `"auto"` | The `-O` level the dart2wasm compile runs at, matching `flutter build web --optimization-level`. "auto" (default) takes upstream's per-mode default — 0 in debug, 2 in profile and release — and an explicit level holds across every build mode. Upstream stops at 2 for release on purpose: it is the highest level using only sound optimizations, and their web benchmarks put the rest at marginal. Debug takes 0 because that is the trade a debug build exists to make — on this repo's own web example it halves the compile at twice the module size. Only the WASM compile takes it, so setting it under `compiler = "dart2js"` is refused rather than ignored, and setting it leaves the dart2js fallback on its own default — upstream's single `--optimization-level` reaches both compilers, this attr reaches one. |
| `profile` | `BOOLEAN` | No | `False` | If True, build in profile mode regardless of the Bazel compilation mode, matching `flutter build web --profile`. A profile build carries `dart.vm.profile=true` instead of `dart.vm.product=true`, runs with asserts off, and drops `toString()` bodies the way release does — so it measures what release does — but is left unminified and unstripped so the profile names a frame reports are readable. It is not a debug build: none of the DDC side files are produced. |
| `pub_packages` | `LABEL` | No | `None` | The packages of the lock the package config the tool reads lists, besides those of `deps`; `NOTICES` holds their licences. By default (set by the macros) `@<hub>//packages:main`, the packages the project's regular dependencies reach, of the `flutter.pub` hub whose lock is in the target's package or the nearest enclosing one; failing that, of the hub the first of `deps` that comes from one belongs to; without a hub, the packages of `deps`. For a `flutter_test` without a `pubspec` or explicit `pub_packages`, `--@rules_flutter//flutter:test_bundle_hub_packages=false` omits the hub and leaves only `deps` (plus `sky_engine`). `@<hub>//packages` is every package of the lock, dev dependencies too, as `pub get` writes the package config, for their licences in `NOTICES`. |
| `pubspec` | `LABEL` | No | `None` | The app's `pubspec.yaml`, which says what is bundled, as it does for `flutter build`. Its directory is the project directory. Without one, the bundle holds only what the packages of `deps` contribute. |
| `pubspec_srcs` | `LABEL_LIST` | No | `[]` | The files `pubspec.yaml` names (assets, fonts, shaders, `web/`), and `l10n.yaml` with the files it names. A file the pubspec names that is not listed here fails the build, naming it. |
| `pwa` | `BOOLEAN` | No | `True` | If True (default), ship flutter_service_worker.js and register it from flutter_bootstrap.js, as `flutter build web` does. False is `--pwa-strategy=none`. |
| `renderer` | `STRING` | No | `""` | Web renderer: 'skwasm' or 'canvaskit'. Unset, it follows `compiler`: skwasm for dart2wasm, canvaskit for dart2js. |
| `source_maps` | `BOOLEAN` | No | `False` | If True, generate source maps alongside compiled output. |
| `srcs` | `LABEL_LIST` | No | `[]` | Additional Dart source files. |
| `static_assets_url` | `STRING` | No | `"/"` | Value substituted for Flutter's `$FLUTTER_STATIC_ASSETS_URL` placeholder in index.html, matching `flutter build web --static-assets-url`. Must end with '/'. Defaults to '/', as upstream does; set it to a CDN origin to serve static assets from elsewhere. |
| `strip_wasm` | `BOOLEAN` | No | `True` | Whether a release build strips static symbol names from the WASM output, matching `flutter build web --strip-wasm`. Debug and profile builds never strip whatever this says — upstream gates it on release the same way, and those two modes exist to be read. Set False to keep the names in release for a production stack trace, at a cost in bundle size. Only the WASM compile takes it, so setting it False under `compiler = "dart2js"` is refused rather than ignored. |
| `track_widget_creation` | `BOOLEAN` | No | `True` | Track widget creation locations (`--track-widget-creation`), which the widget inspector and the stock tool's hot reload need. On by default, as in stock `flutter run` and `flutter build`; like there, it applies to debug and profile builds and never to release. Set False to compile a debug kernel without it. |
| `tracks_modules` | `BOOLEAN` | No | `True` | Set to `track_widget_creation` by the rule; leave it unset. The parameter of the module aspect. |
| `tree_shake_icons` | `BOOLEAN` | No | `True` | If True, tree-shake icon fonts to only include used glyphs. Requires all IconData instances to be const. Only applies to release builds. |
| `use_local_canvaskit` | `BOOLEAN` | No | `False` | If True, load CanvasKit/Skwasm from the app's own server instead of Google's CDN (gstatic.com). Use this for air-gapped deployments or environments that cannot reach external CDNs. The CDN already sends Cross-Origin-Resource-Policy: cross-origin, so COEP does not require this. The canvaskit/ directory is always included in the build output regardless of this setting. Required to serve under a Content Security Policy: the renderer is a script, so `script-src 'self'` blocks it from the CDN and the app never boots. Note the guarantee stops at `script-src` — the framework still fetches fonts from fonts.gstatic.com, so a `default-src 'self'` policy needs that origin allowed (or the fonts bundled) whatever this is set to. |
| `web_defines` | `STRING_DICT` | No | `{}` | Template variables substituted for `{{NAME}}` placeholders in `web/index.html` and `web/flutter_bootstrap.js`, as `flutter build web --web-define` substitutes them. A placeholder with no value is warned about and left in place, as the Flutter tool does. |

## `flutter_web_test`

*Macro* · **Experimental**

```starlark
load("@rules_flutter//flutter:web.bzl", "flutter_web_test")

flutter_web_test(name, **kwargs)
```

Experimental. Runs a Flutter widget test in headless Chrome.

The counterpart of `flutter test --platform chrome`, for a test of code that
exists only on the web (`dart:js_interop`, `package:web`, `HtmlElementView`).
Flutter hides and deprecates that flag, so this rule may go away with it. A
test file costs Chrome about fifteen billion instructions before its first
widget is built: run every other widget test with `flutter_test`. The first
build also compiles the framework to web modules.

Tests give the results, skip reasons and failure texts that stock gives. A
`flutter_test_config.dart` is found as in `flutter_test`, and the file's
`@TestOn`, `@Skip` and `@Tags` are read; `@Timeout`, `@Retry`, `@OnPlatform`
and `dart_test.yaml` are not. Not there yet: golden comparisons
(`matchesGoldenFile` fails the test and says so), coverage, WASM, several
files in one target. As in stock, the page serves no assets. The modules
exist in a debug build only, so `-c opt` is refused. Runs on Linux and macOS;
elsewhere the target is skipped.

A legacy macro over the rule of the same name.

### Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| `name` | Yes | — | Name of the test target. |
| `**kwargs` | No | — | `main` (the test file), `package_name`, `deps` (with the hub's `flutter_test`), `srcs`, `pubspec`, `defines`, `language_version`, `include_tags`, `exclude_tags`, and what every test rule takes. `package_name`, `language_version` and gen-l10n's output come from the project, as in `flutter_test`. |

### Attributes forwarded via `**kwargs`

Forwards keyword arguments to `flutter_web_test`.

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `main` | `LABEL` | Yes | — | The test file. |
| `package_name` | `STRING` | Yes | — | Dart package name (same value as `pubspec.yaml`'s `name:`). Required: keys the kernel's libraries under stable `package:` URIs (hot-reload parity with the stock tool), anchors codegen sibling co-location, and resolves `package:<self>/...` imports. There is no signal in the Bazel graph that can determine this reliably, so it must be declared explicitly. A target declared beside the library it covers — a `flutter_test` in the same directory as its `flutter_library`, the layout pub uses — *is* that package rather than a consumer of it: give it the library's `package_name` and list the library's sources in `srcs`, instead of depending on the sibling target. Two Dart packages cannot share a directory, so a dependency declaring a different package name at this target's own root is refused. |
| `defines` | `STRING_LIST` | No | `[]` | Dart environment defines (-D flags). |
| `deps` | `LABEL_LIST` | No | `[]` | `dart_library` or `flutter_library` dependencies. What the asset bundle holds comes from the app's `pubspec.yaml` and the packages these reach, as `flutter build` bundles it. |
| `exclude_tags` | `STRING_LIST` | No | `[]` | Skip the tests that match one of these tag selectors, as `flutter_test.exclude_tags`. |
| `include_tags` | `STRING_LIST` | No | `[]` | Run only the tests that match each of these tag selectors, as `flutter_test.include_tags`. |
| `language_version` | `STRING` | No | `""` | Dart language version for the app's own package, in `<major>.<minor>` form — the same value pub derives from this package's `environment.sdk` lower bound and writes into `package_config.json` (`sdk: ^3.12.0` → `"3.12"`). Optional, and it lives here for the same reason `package_name` does: it is stated in `pubspec.yaml`, which the analysis phase cannot read. Left unset, the app's entry carries no `languageVersion`, and `package_config.json` reads that as the *current* SDK's — so the build accepts newer syntax than the app's own pubspec permits, and applies newer semantics to code written against an older version. That is a divergence from `flutter build`, not a neutral default. Set it to match your pubspec if the two differ. Same attribute, same meaning, as on `flutter_library` and `flutter_plugin`. |
| `module_deps` | `LABEL_LIST` | No | `[]` | Set to `deps` by the rule; leave it unset. The edge a debug build with `debug_compiler = "dartdevc"` compiles `deps` into web modules on. |
| `pubspec` | `LABEL` | No | `None` | The project's `pubspec.yaml`. `flutter_test_config.dart` is looked for from the test's directory up to its directory; by default, up to the Bazel package. |
| `srcs` | `LABEL_LIST` | No | `[]` | More Dart files of the test, such as its `flutter_test_config.dart`. |
| `tracks_modules` | `BOOLEAN` | No | `True` | Set to `track_widget_creation` by the rule; leave it unset. The parameter of the module aspect. |
