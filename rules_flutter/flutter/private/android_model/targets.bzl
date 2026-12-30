"""Targets generated from the pinned Gradle model.

`android_model_hub_targets` runs in the hub repository's BUILD file: AGP's tools, one import per Maven
artifact and one library per plugin project. `android_model_app` runs in the app's own BUILD file (as
`flutter_android_app` of the hub's `defs.bzl`) and makes the app's library, its resources, the split
APKs and the whole APK.

Nothing here reads a Gradle file. What the model records and the rules do not build is an error that
names the project and the feature (`_problems`).
"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_binary", "java_import", "java_library", "java_plugin")
load("@rules_kotlin//kotlin:core.bzl", "define_kt_toolchain", "kt_compiler_plugin", "kt_kotlinc_options", "kt_ksp_plugin", "kt_plugin_cfg")
load("@rules_kotlin//kotlin:jvm.bzl", "kt_jvm_library")
load("//flutter/private:flutter_android_application.bzl", "flutter_android_variant_bundle")
load(":ignored_assets.bzl", "DEFAULT_IGNORED_ASSETS", "asset_ignored")
load(":names.bzl", "agp_at_least", "artifact_repo", "artifact_target", "project_target")
load(":page_size.bzl", "page_size_level")
load(
    ":rules.bzl",
    "flutter_android_debug_key",
    "rdf_aapt2_link",
    "rdf_aar_parts",
    "rdf_android_sign_args",
    "rdf_android_tool",
    "rdf_apk",
    "rdf_app_symbols",
    "rdf_app_version",
    "rdf_art_profile",
    "rdf_bundle",
    "rdf_cmake",
    "rdf_crashlytics_id",
    "rdf_crashlytics_upload_config",
    "rdf_dependency_report",
    "rdf_dex",
    "rdf_dex_archive",
    "rdf_dex_merge",
    "rdf_global_synthetics",
    "rdf_gradle_aar",
    "rdf_jar_import",
    "rdf_l8",
    "rdf_manifest_merge",
    "rdf_native_assets",
    "rdf_native_dir",
    "rdf_native_libs",
    "rdf_native_part_group",
    "rdf_output_group",
    "rdf_page_size_check",
    "rdf_pin_check",
    "rdf_r8",
    "rdf_r_jar",
    "rdf_res_compile",
    "rdf_res_finish",
    "rdf_symbols",
    "rdf_unsupported",
    "rdf_version_text",
    "rdf_zip_part",
)

_TOOL_SOURCES = ["Aar.java", "AndroidTool.java", "Apk.java", "AppVersion.java", "Bundle.java", "BundleDeflate.java", "Cmake.java", "Crashlytics.java", "Dexing.java", "GradleAar.java", "HostPaths.java", "Install.java", "NativeApi.java", "NoCompress.java", "PackagingPatterns.java", "PageSize.java", "PinCheck.java", "Release.java", "ReleaseInstall.java", "Resources.java", "Sign.java", "ToolArgs.java", "WorkerLoop.java", "ZipArchive.java"]

# The persistent `AndroidTool` worker JVM uses G1GC with no fixed heap cap: it may
# grow to 75% of host memory, and `G1PeriodicGCInterval` returns unused heap to
# the OS. `--jvmopt=-Xmx...` still caps it (embedded before `jvm_flags`, but `-Xmx` wins).
ANDROID_TOOL_JVM_FLAGS = ["-Xshare:auto", "-XX:+UseG1GC", "-XX:MaxRAMPercentage=75", "-XX:G1PeriodicGCInterval=15000", "-Xss4m"]

# ABIs the Dart side can build native code for (the AOT library of a profile or release build, FFI
# libraries, code assets).
_DART_ABIS = ["armeabi-v7a", "arm64-v8a", "x86_64"]

def _add_sign_target(tool_name, hub, data, sign_args, visibility, common_attrs):
    """Defines a JDK-transitioned Sign target keeping APK/bundle `data` in the caller configuration."""
    args_name = tool_name + "_args"
    pkg = native.package_name()
    sign_file = (pkg + "/" if pkg else "") + args_name + ".sign_args"
    rdf_android_sign_args(
        name = args_name,
        args_list = sign_args,
        data = data,
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )
    java_binary(
        name = tool_name + "_raw",
        main_class = "rules_flutter.android.Sign",
        runtime_deps = [hub + "tool_lib"],
        jvm_flags = ["-Drules_flutter.sign_file=" + sign_file],
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )
    rdf_android_tool(
        name = tool_name,
        binary = ":" + tool_name + "_raw",
        data = data + [":" + args_name],
        visibility = visibility,
        **common_attrs
    )

# Every ABI an APK can carry libraries for: those of a Gradle-built project's AAR when the app names none.
_ANDROID_ABIS = ["armeabi-v7a", "arm64-v8a", "x86", "x86_64"]

_ANDROID_ABI_CONFIG = {
    abi: str(Label("//flutter/private/android_model:android_abi_" + abi.replace("-", "_")))
    for abi in _ANDROID_ABIS
}
_ANDROID_ABI_OTHER = {
    abi: str(Label("//flutter/private/android_model:android_abi_other_than_" + abi.replace("-", "_")))
    for abi in _ANDROID_ABIS
}
_ANDROID_ABI_ANY = str(Label("//flutter/private/android_model:android_abi_any"))

def _select_abi_target(alias_name, abi, target, empty_target, alias_rule, tags = None):
    """Declares an alias resolving to `target` when `abi` is active under `--//flutter:android_abis`, else `empty_target`."""
    tag_kw = {"tags": tags} if tags != None else {}
    fallback = alias_name + "_fallback"
    alias_rule(
        name = fallback,
        actual = select({
            _ANDROID_ABI_OTHER[abi]: empty_target,
            "//conditions:default": target,
        }),
        **tag_kw
    )
    alias_rule(
        name = alias_name,
        actual = select({
            _ANDROID_ABI_CONFIG[abi]: target,
            "//conditions:default": ":" + fallback,
        }),
        **tag_kw
    )
    return ":" + alias_name

def _select_abi_when_explicit(alias_name, abi, target, empty_target, alias_rule, tags = None):
    """Declares an alias resolving to `target` only when `abi` is explicitly selected in `--//flutter:android_abis`."""
    tag_kw = {"tags": tags} if tags != None else {}
    alias_rule(
        name = alias_name,
        actual = select({
            _ANDROID_ABI_CONFIG[abi]: target,
            "//conditions:default": empty_target,
        }),
        **tag_kw
    )
    return ":" + alias_name

def _select_first_bundle(name, dart_abis, alias_rule, tags = None):
    """Declares an alias resolving to the first active `bundle_<abi>` among `dart_abis`."""
    tag_kw = {"tags": tags} if tags != None else {}
    bundles = [":%s_bundle_%s" % (name, a.replace("-", "_")) for a in dart_abis]
    if len(bundles) == 1:
        return bundles[0]
    tail = bundles[-1]
    for i in range(len(bundles) - 2, -1, -1):
        abi = dart_abis[i]
        step = name + ("_first_bundle_nonempty" if i == 0 else "_first_bundle_step_%d" % i)
        alias_rule(
            name = step,
            actual = select({
                _ANDROID_ABI_CONFIG[abi]: bundles[i],
                "//conditions:default": tail,
            }),
            **tag_kw
        )
        tail = ":" + step
    alias_rule(
        name = name + "_first_bundle",
        actual = select({
            _ANDROID_ABI_ANY: tail,
            "//conditions:default": bundles[0],
        }),
        **tag_kw
    )
    return ":" + name + "_first_bundle"

def _wrap_group(group_name, targets, group_rule, tags = None):
    """Returns a single label covering `targets` (directly when one target, else via `group_rule`)."""
    if len(targets) == 1:
        return targets[0]
    tag_kw = {"tags": tags} if tags != None else {}
    group_rule(name = group_name, srcs = targets, **tag_kw)
    return ":" + group_name

def _dart_abis(abis):
    """The ABIs the Dart payload is built for: those of the app, or the first when it names none of them."""
    return [a for a in _DART_ABIS if not abis or a in abis] or _DART_ABIS[:1]

_ABI_VERSION_CODE = {"armeabi-v7a": 1, "arm64-v8a": 2, "x86_64": 4}

# Kotlin compiler arguments that change nothing in the classes (debug information only).
_KOTLIN_ARGS_WITHOUT_EFFECT = ["-Xuse-inline-scopes-numbers"]

# Jars on a Kotlin compile task's plugin classpath that are no compiler plugin of the project's own:
# kapt, KSP, and the Kotlin compiler/daemon/stdlib libraries that plugins bring.
_KOTLIN_PLUGIN_JARS_HANDLED = [
    "kotlin-annotation-processing-",
    "kotlin-build-tools-",
    "kotlin-compiler-embeddable-",
    "kotlin-daemon-embeddable-",
    "kotlin-script-runtime-",
    "symbol-processing-",
    "kotlin-stdlib-",
    "kotlin-reflect-",
    "kotlinx-coroutines-",
    "kotlinx-serialization-core-",
    "annotations-",
]

def _kotlin_compiler_plugin(jar):
    """The hub compiler plugin target name for a recorded `plugin_jars` entry, or None."""
    if jar.startswith("kotlin-serialization-compiler-plugin-") or jar.startswith("kotlin-serialization-compiler-plugin.") or jar.startswith("kotlinx-serialization-compiler-plugin"):
        return "serialization_plugin"
    if jar.startswith("kotlin-parcelize-compiler-") or jar.startswith("kotlin-parcelize-compiler."):
        return "parcelize_plugin"
    return None

def _kotlin_plugin_option(opt):
    """A compiler plugin option as (plugin target name, key, value), or None when it is unknown."""
    if not opt.startswith("plugin:"):
        return None
    rest = opt[len("plugin:"):]
    plugin_id, sep, kv = rest.partition(":")
    if not sep or "=" not in kv:
        return None
    key, _, value = kv.partition("=")
    if plugin_id == "org.jetbrains.kotlinx.serialization" and key == "disableIntrinsic" and value in ("true", "false"):
        return ("serialization_plugin", key, value)
    if plugin_id == "org.jetbrains.kotlin.parcelize" and (
        (key == "additionalAnnotation" and value) or
        (key == "experimentalCodeGeneration" and value in ("true", "false"))
    ):
        return ("parcelize_plugin", key, value)
    return None

# ---------------------------------------------------------------------------------------------------
# Reading the model.

def _app_project(model):
    for k, p in model["projects"].items():
        if p["type"] == "application":
            return k, p
    fail("android_model: the model has no application project")

def _classpath_entries(model, cp):
    """The entries of one stored classpath: a list, or another classpath's id and the differences."""
    stored = model["classpaths"][cp]
    if type(stored) == type([]):
        return stored
    base = model["classpaths"][stored["base"]]
    out = []
    done = 0
    for at, drop, put in stored["edits"]:
        out.extend(base[done:at])
        out.extend(put)
        done = at + drop
    out.extend(base[done:])
    return out

def _classpath(model, v, which):
    """One classpath in Gradle's order, highest priority first: ("p", project, variant) or ("a", artifact)."""
    out = []
    cp = v.get(which)
    if not cp:
        return out
    for e in _classpath_entries(model, cp):
        if e.startswith("project:"):
            path, _, variant = e[len("project:"):].rpartition("@")
            out.append(("p", path, variant))
        elif e.startswith("file:"):
            out.append(("f", e[len("file:"):], None))
        else:
            out.append(("a", e, None))
    return out

def _artifacts(model, v, which):
    return [e[1] for e in _classpath(model, v, which) if e[0] == "a"]

def used_model_artifacts(model):
    """Returns the artifact keys Bazel targets actually use from `model["projects"]`.

    Args:
      model: The decoded `android_model.json` dictionary.

    Returns:
      A dict mapping each used artifact key to `True`.
    """
    used = {}
    for p in model["projects"].values():
        configs = ("runtime",) if p.get("gradle_fallback") and p.get("type") != "application" else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")
        for v in p["variants"].values():
            for which in configs:
                for a in _artifacts(model, v, which):
                    used[a] = True
    return used

def _projects(model, v, which):
    return [(e[1], e[2]) for e in _classpath(model, v, which) if e[0] == "p"]

def _has_jar(a):
    aar = a.get("aar")
    return (not aar) or aar["classes"] or bool(aar["libs"])

def _has_native(a):
    return bool(a.get("native_libs")) or bool(a.get("aar") and a["aar"]["jni"])

def _artifact_jar(path):
    return "@%s//:jar" % artifact_repo(path)

def _sdk_jar(p):
    return "sdk/platforms/%s/android.jar" % p["compile_sdk"]

def _is_local(p):
    """The project whose sources are in the package that calls `flutter_android_app`: the app."""
    return p["type"] == "application"

def _path(rooted, local, info):
    """A model path as a path relative to the package that builds it; None when it belongs elsewhere.

    The app is built in its own package. Every other project is built in the hub: a plugin of the pub
    cache from its archive (`pub/`), a project of the workspace (a library module of the app, a
    plugin under development) through a link to its directory (`ws/`), a plugin of the Flutter SDK
    (integration_test) through a link to the SDK's package (`flutter/`).
    """
    root, _, rest = rooted.partition(":")
    if local:
        return rest if root == "app" else None
    if root == "pub":
        return "pub/" + rest
    if root == "ws":
        return "ws/" + rest
    if root == "flutter" and rest.startswith("packages/"):
        return "flutter/" + rest
    if root == "app":
        return "ws/" + (info["app_dir"] + "/" if info["app_dir"] else "") + rest
    return None

def _paths(rooted, local, info):
    return [p for p in [_path(r, local, info) for r in rooted] if p != None]

model_path = _path

def _dex_config(_model, v):
    """How an app variant dexes: the minimum API level, core library desugaring, debug or release."""
    return "m%s%s%s" % (v["min_sdk"], "d" if v.get("core_library_desugaring") else "", "" if v["debuggable"] else "r")

def _minified(v):
    """Whether the variant's code goes through R8 (then nothing is dexed by D8)."""
    return bool(v.get("minify")) and not v["debuggable"]

def _flutter_mode(v):
    """Flutter's build mode of a variant, as Flutter's Gradle plugin reads it from the build type."""
    if v["build_type"] == "profile":
        return "profile"
    return "debug" if v["debuggable"] else "release"

def _dashed(v):
    """The variant as the stock tools name an output file: `release`, `dev-release`."""
    return "-".join([f["name"] for f in v["flavors"]] + [v["build_type"]])

def variant_flavor(v):
    """The flavor name of a variant: its flavors joined as Gradle joins them (`dev` and `free` make `devFree`).

    It is `BuildConfig.FLAVOR`, and the name `flutter build apk --flavor` takes for a project with
    several flavor dimensions. `""` for a variant without flavors.

    Args:
      v: the variant of the pin (its `flavors`, in dimension order).

    Returns:
      The flavor name.
    """
    names = [f["name"] for f in v["flavors"]]
    return "".join([n if i == 0 else n[:1].upper() + n[1:] for i, n in enumerate(names)])

def _camel(v):
    """The variant as Gradle names it: `release`, `devRelease`."""
    words = [f["name"] for f in v["flavors"]] + [v["build_type"]]
    return words[0] + "".join([w[:1].upper() + w[1:] for w in words[1:]])

def _boot(hub, p):
    """android.jar, the platform's optional libraries and the lambda stubs: what R8 and L8 link against."""
    return hub + "boot_" + p["compile_sdk"]

def _needs_classpath(v):
    # AGP gives D8 the classpath only below API 24, where default and static interface methods are
    # desugared; from 24 on each jar is dexed alone. (With the classpath D8 writes other helper
    # classes than the stock build has.)
    return int(v["min_sdk"]) < 24

def _needs_platform(v):
    # A library (a Maven artifact, a plugin project) is dexed against android.jar only where AGP's
    # dexing transform has it: below API 24 or with core library desugaring. Without it D8 does not
    # see newer platform types (ExecutorService as AutoCloseable since API 34) and writes no helper
    # classes for them. Checked against the stock build's own intermediate dex: equal bytes.
    return int(v["min_sdk"]) < 24 or bool(v.get("core_library_desugaring"))

def _reached(model, v):
    """The (project, variant) pairs an app variant builds, in a stable order."""
    seen = {}
    todo = _projects(model, v, "runtime") + _projects(model, v, "compile")
    for _ in range(10000):
        if not todo:
            break
        key = todo.pop(0)
        if key in seen:
            continue
        seen[key] = True
        q = model["projects"][key[0]]["variants"][key[1]]
        todo += _projects(model, q, "runtime") + _projects(model, q, "compile")
    return seen.keys()

def _agp_major(model):
    """The major version of the Android Gradle plugin the pin was written with; 9 when it is not known."""
    major = ((model.get("tools") or {}).get("agp") or "9").split(".")[0]
    return int(major) if major.isdigit() else 9

def _registrant(text, model, v):
    """The Android plugin registrant of one app variant, from the one the pin recorded.

    The pin records the registrant `flutter pub get` wrote, which registers every plugin. The Flutter
    Gradle plugin leaves a dev dependency's plugin (`integration_test`) out of the release build type,
    and the Flutter tool writes that build's registrant without it; here, a plugin whose project the
    variant does not build loses its block (`try { ... } catch ... { Log.e(TAG, "Error registering
    plugin <name>, ...") }`), as its class would not compile. A plugin's Gradle project is `:<name>`.
    """
    reached = {q: True for q, _ in _reached(model, v)}
    names = [k[1:] for k, p in model["projects"].items() if p["type"] != "application" and k not in reached]
    if not names:
        return text
    marks = ["\"Error registering plugin %s, " % n for n in names]
    lines = text.split("\n")
    out = []
    block = None
    for line in lines:
        if block == None and line == "    try {":
            block = [line]
        elif block != None:
            block.append(line)
            if line == "    }":
                body = "\n".join(block)
                if not [m for m in marks if m in body]:
                    out.extend(block)
                block = None
        else:
            out.append(line)
    if block != None:
        out.extend(block)
    return "\n".join(out)

def _hub_input(model, path):
    """Whether a pin input (a path relative to the app) lies in a library project of the app's tree."""
    for p in model["projects"].values():
        if p["type"] != "application" and p["dir"].startswith("app:") and path.startswith(p["dir"][len("app:"):] + "/"):
            return True
    return False

# What a directory of build logic (`input_dirs` of the pin: buildSrc, an included build) holds that
# is no source, as tools/model.init.gradle leaves it out: hidden entries and output folders.
_PIN_DIR_EXCLUDES = ["/**/.*", "/**/.*/**", "/**/build/**", "/**/bin/**", "/**/out/**"]

def _glob_files(files, dirs, jar_dirs):
    """Those of `files` that are there, the files of `dirs`, and the .jar and .aar files of `jar_dirs`, each once."""
    out = {f: None for f in native.glob(files, allow_empty = True)}
    out.update({f: None for d in dirs for f in native.glob([d + "/**"], exclude = [d + e for e in _PIN_DIR_EXCLUDES], allow_empty = True)})
    for d in jar_dirs:
        out.update({f: None for f in native.glob([d + "/**/*.jar", d + "/**/*.aar"], exclude = [d + e for e in _PIN_DIR_EXCLUDES[:3]], allow_empty = True)})
    return out.keys()

def _pin_files(model, optional):
    """The app's files of the pin (`inputs`, the files of `input_dirs` and `jar_dirs`, with `optional` `optional_inputs`)."""
    dirs = [d for d in model.get("input_dirs", {}) if not _hub_input(model, d + "/")]
    include = [f for f in model["inputs"] if not _hub_input(model, f)]
    if optional:
        include += [f for f in model.get("optional_inputs", {}) if not _hub_input(model, f)]
    return _glob_files(include, dirs, model.get("jar_dirs", {}))

def _workspace_pin_files(model):
    """The pin's files above the app (`workspace_inputs`, the files of `workspace_input_dirs`) as the hub links them."""
    return _glob_files(
        ["ws/" + f for f in model.get("workspace_inputs", {})],
        ["ws/" + d for d in model.get("workspace_input_dirs", {})],
        ["ws/" + d for d in model.get("workspace_jar_dirs", {})],
    )

def _crunch(p, build_type):
    for b in p["build_types"]:
        if b["name"] == build_type:
            return bool(b.get("crunch_pngs"))
    return False

def android_model_native_problems(path, p, built_elsewhere = [], cmake_build = []):
    """A CMake or ndk-build library the model records; the rules do not run those builds.

    Args:
      path: Gradle project path (for example `":app"`).
      p: project dictionary from the pinned model.
      built_elsewhere: project paths built by Bazel on the Dart side (`native_built_elsewhere`).
      cmake_build: project paths whose CMake build runs as Bazel actions (`cmake_build`).

    Returns:
      List of problem messages for unbuilt native builds in this project.
    """
    enb = p.get("external_native_build") or {}
    cmake = enb.get("cmake")
    ndk_build = enb.get("ndk_build")
    native_path = cmake or ndk_build

    # Flutter's own Gradle plugin points every app at an empty CMake project of the SDK.
    if not native_path or native_path.startswith("flutter:") or path in built_elsewhere:
        return []
    if cmake and not ndk_build and path in cmake_build:
        return []
    if cmake and not ndk_build:
        return ["project %s: native code built by CMake (%s). List the project in `cmake_build` of `flutter_android_app`, or in `native_built_elsewhere` if Bazel builds that library on the Dart side" % (path, cmake)]
    return ["project %s: native code built by %s (%s). If Bazel builds that library on the Dart side, list the project in `native_built_elsewhere` of `flutter_android_app`" % (path, "CMake" if cmake else "ndk-build", native_path)]

# All Android Gradle plugin application DSL blocks and settings (`ApplicationExtension`) and how
# these rules handle them:
# - "used": recorded in the pin and built or honored by Bazel targets.
# - "no effect": lint, test, install, or daemon setting with no effect on built app artifacts
#   (or omitted for build reproducibility).
# - "warned": recorded in the pin; `flutter_android_app` prints a warning naming the setting once
#   and builds the app without it.
# - "refused": recorded in the pin and rejected in `_problems` / `android_model_native_problems`
#   (or during pinning for multi-output `splits`).
APP_DSL_BLOCKS = {
    "aaptOptions": "used",
    "adbOptions": "no effect",
    "aidl": "refused",
    "androidComponents": "used",
    "androidResources": "used",
    "androidResources.additionalParameters": "warned",
    "androidResources.generateLocaleConfig": "warned",
    "androidResources.ignoreAssetsPattern": "used",
    "androidResources.localeFilters": "used",
    "androidResources.noCompress": "used",
    "assetPacks": "warned",
    "buildFeatures.androidResources": "used",
    "buildFeatures.buildConfig": "used",
    "buildFeatures.compose": "refused",
    "buildFeatures.dataBinding": "refused",
    "buildFeatures.mlModelBinding": "refused",
    "buildFeatures.prefab": "refused",
    "buildFeatures.prefabPublishing": "refused",
    "buildFeatures.renderScript": "refused",
    "buildFeatures.resValues": "used",
    "buildFeatures.viewBinding": "refused",
    "buildToolsVersion": "used",
    "buildTypes": "used",
    "buildTypes.minifyEnabled (debuggable)": "refused",
    "bundle": "used",
    "compileOptions": "used",
    "compileSdk": "used",
    "compileSdkExtension": "used",
    "compileSdkPreview": "used",
    "compose": "refused",
    "composeOptions": "refused",
    "dataBinding": "refused",
    "defaultConfig": "used",
    "dependenciesInfo": "used",
    "dexOptions": "no effect",
    "dynamicFeatures": "warned",
    "externalNativeBuild": "refused",
    "flavorDimensions": "used",
    "installation": "no effect",
    "jacoco": "no effect",
    "javaResources": "refused",
    "kotlin": "used",
    "kotlinOptions": "used",
    "lint": "no effect",
    "lintOptions": "no effect",
    "mlModelBinding": "refused",
    "namespace": "used",
    "ndkPath": "used",
    "ndkVersion": "used",
    "packaging": "used",
    "packaging.jniLibs.keepDebugSymbols": "used",
    "prefab": "refused",
    "productFlavors": "used",
    "renderScript": "refused",
    "resConfigs": "used",
    "shaders": "refused",
    "signingConfigs": "used",
    "sourceSets": "used",
    "splits": "refused",
    "testBuildType": "no effect",
    "testCoverage": "no effect",
    "testOptions": "no effect",
    "useLibrary": "used",
    "viewBinding": "refused",
}

def _problems(model, path, p, v):
    """What the model records for one project variant and these rules do not build."""
    out = []
    where = "project %s" % path
    cmake_path = (p.get("external_native_build") or {}).get("cmake") or ""
    has_cmake = bool(cmake_path) and not cmake_path.startswith("flutter:")
    if p["build_features"].get("prefab") or (v.get("external_native_build") or {}).get("prefab"):
        if has_cmake:
            out.append("%s: CMake build requires `prefab` packages (not supported)" % where)
        else:
            out.append("%s: build feature `prefab`" % where)
    for feature in ("dataBinding", "viewBinding", "compose", "renderScript", "mlModelBinding", "prefabPublishing"):
        if p["build_features"].get(feature):
            out.append("%s: build feature `%s`" % (where, feature))
    for kind, feature in (("aidl", "AIDL sources"), ("shaders", "shader sources"), ("java_resources", "Java resource directories")):
        if v["sources"].get(kind):
            out.append("%s: %s (%s)" % (where, feature, ", ".join(v["sources"][kind])))

    # R8 over a debuggable build (a debug build type with `minifyEnabled true`, which Gradle allows):
    # AGP runs R8 in its debug mode there. These rules run R8 for a build that is not debuggable and
    # package a debuggable one from per-project dex files, so they would build it without R8, which
    # is another app than the stock one.
    if p["type"] == "application" and v.get("debuggable") and v.get("minify"):
        out.append("%s: `minifyEnabled` on the debuggable build type `%s` (R8 runs for a build type that is not debuggable; take `minifyEnabled` off this one, or build another variant)" % (where, v["build_type"]))
    kotlin = v.get("kotlin") or {}
    plugins_present = {}
    for jar in kotlin.get("plugin_jars", []):
        plugin = _kotlin_compiler_plugin(jar)
        if plugin:
            plugins_present[plugin] = True
        elif not [h for h in _KOTLIN_PLUGIN_JARS_HANDLED if jar.startswith(h)]:
            out.append("%s: Kotlin compiler plugin %s" % (where, jar))
    for opt in kotlin.get("plugin_options", []):
        parsed = _kotlin_plugin_option(opt)
        if parsed == None or parsed[0] not in plugins_present:
            out.append("%s: Kotlin compiler plugin option %s" % (where, opt))
    for arg in kotlin.get("free_compiler_args", []):
        if arg not in _KOTLIN_ARGS_WITHOUT_EFFECT and _kotlin_arg(arg) == None:
            out.append("%s: Kotlin compiler argument %s" % (where, arg))
    if v.get("annotation_processor_args") and v["sources"]["kotlin"] and _has_kotlin_plugin(p):
        out.append("%s: annotation processor arguments in a Kotlin project (%s)" % (where, ", ".join(v["annotation_processor_args"].keys())))
    for which in ("runtime", "compile"):
        for e in _classpath(model, v, which):
            if e[0] == "f":
                again = "" if e[1].endswith(")") else " (the pin was written before these rules took such files; pin again)"
                out.append("%s: file dependency %s%s" % (where, e[1], again))
    return out

def android_model_problems(model, path, p, v):
    """Returns the unsupported-feature problems recorded for one project variant."""
    return _problems(model, path, p, v)

# buildifier: disable=unused-variable
def android_model_warnings(model, app_path, p, v):
    """Returns deduplicated warning messages for settings the model records but does not apply.

    Args:
      model: decoded pinned `android_model.json` dictionary.
      app_path: Gradle project path of the application (for example `":app"`).
      p: application project dictionary from `model["projects"]`.
      v: selected variant dictionary from `p["variants"]`.

    Returns:
      List of distinct warning strings to print once for `app_path`.
    """
    out = []
    dynamic_features = p.get("dynamic_features") or []
    for mod in dynamic_features:
        out.append("project %s: `dynamicFeatures` module `%s` is not built by Bazel; the app will be built without dynamic feature modules" % (app_path, mod))
    listed_df = {m: True for m in dynamic_features}
    for q in sorted(model.get("projects", {}).keys()):
        proj = model["projects"][q]
        if proj.get("type") == "application":
            continue
        has_df_plugin = bool(proj.get("dynamic_feature_plugin")) or "com.android.build.gradle.DynamicFeaturePlugin" in (proj.get("gradle_plugins") or [])
        if has_df_plugin and q not in listed_df:
            out.append("project %s uses `com.android.dynamic-feature` (`DynamicFeaturePlugin`) and is not named in `dynamicFeatures` of %s; Bazel builds the app without dynamic feature modules" % (q, app_path))
    for pack in p.get("asset_packs") or []:
        out.append("project %s: `assetPacks` module `%s` is not built by Bazel; the app will be built without asset packs" % (app_path, pack))
    if p.get("generate_locale_config"):
        out.append("project %s: `androidResources.generateLocaleConfig` is not built by Bazel; the app will be built without `_generated_res_locale_config.xml` and `android:localeConfig`" % app_path)
    if v.get("aapt_parameters"):
        out.append("project %s: `androidResources.additionalParameters` (%s) is not passed to `aapt2 link` by Bazel; the app will be built without them" % (app_path, " ".join(v["aapt_parameters"])))
    return {w: True for w in out}.keys()

def _has_kotlin_plugin(p):
    return bool([c for c in p["gradle_plugins"] if c.startswith("org.jetbrains.kotlin.")])

def _kotlin_arg(arg):
    """A free compiler argument as (kt_kotlinc_options attribute, value), or None when it is unknown."""
    if arg.startswith("-Xjvm-default="):
        return ("x_jvm_default", arg.split("=", 1)[1])
    if arg.startswith("-jvm-default="):
        return ("jvm_default", arg.split("=", 1)[1])
    if arg.startswith("-opt-in=") or arg.startswith("-Xopt-in="):
        return ("x_optin", arg.split("=", 1)[1])
    if arg == "-Xcontext-receivers":
        return ("x_context_receivers", True)
    if arg == "-Xcontext-parameters":
        return ("x_context_parameters", True)
    if arg == "-progressive":
        return ("progressive", True)
    if arg == "-java-parameters":
        return ("java_parameters", True)
    return None

def _problems_message(problems, pin_command):
    """The error for what the model records and the rules do not build, or None."""
    problems = {p: True for p in problems}.keys()
    if not problems:
        return None
    return ("android_model: the Gradle model has what these rules do not build:\n  - " + "\n  - ".join(problems) +
            "\nA plugin project can be built by Gradle itself instead: list it in `gradle_fallback` of the pin target and run `%s`." % pin_command)

def _pin_problems(model, info):
    """What the pin itself lacks for this host (a pin written by a broken pin step)."""
    out = []
    for tools in ("r8", "manifest_merger", "apksig", "r_class_writer", "resource_compiler", "aapt2_" + info["host_os"]):
        if not model["tool_classpaths"].get(tools):
            out.append("the pin names no artifacts for the tool set `%s`; pin again" % tools)
    return out

def _unbuildable_app(name, message, visibility, tag_kw = {}, extra_targets = ()):
    """The app's targets as targets that fail when they are built, with the reason.

    What a new pin repairs must not stop the package from loading: the pin target is in it.
    """
    for target in (name, name + "_apk", name + "_bundle", name + "_install", name + "_sign", name + "_bundle_sign", name + "_symbols") + tuple(extra_targets):
        rdf_unsupported(name = target, message = message, visibility = visibility, **tag_kw)
    return struct(apk = ":" + name + "_apk", application_id = "")

# ---------------------------------------------------------------------------------------------------
# One Android project (the app, a plugin, a library module) as one library.

def _build_config(name, p, v, hub, version, r, tag_kw = {}):
    """What AGP's generateBuildConfig writes: the standard fields, then the variant's own.

    An app's version is `version` (`rdf_app_version`), which the build knows only when it runs.
    """
    ns = v["namespace"]
    lines = [
        "package %s;" % ns,
        "public final class BuildConfig {",
        "  public static final boolean DEBUG = %s;" % ('Boolean.parseBoolean("true")' if v["debuggable"] else "false"),
    ]
    if p["type"] == "application":
        lines.append('  public static final String APPLICATION_ID = "%s";' % v["application_id"])
    else:
        lines.append('  public static final String LIBRARY_PACKAGE_NAME = "%s";' % ns)
    lines.append('  public static final String BUILD_TYPE = "%s";' % v["build_type"])
    flavors = v["flavors"]
    if flavors:
        lines.append('  public static final String FLAVOR = "%s";' % variant_flavor(v))
    if len(flavors) > 1:
        for f in flavors:
            lines.append('  public static final String FLAVOR_%s = "%s";' % (f["dimension"], f["name"]))
    if p["type"] == "application":
        lines.append("  public static final int VERSION_CODE = @VERSION_CODE@;")
        lines.append('  public static final String VERSION_NAME = "@VERSION_NAME@";')
    for fname, f in v["build_config_fields"].items():
        lines.append("  public static final %s %s = %s;" % (f["type"], fname, f["value"]))
    lines += ["}", ""]
    out = name + "_gen/" + ns.replace(".", "/") + "/BuildConfig.java"
    if p["type"] == "application":
        r.rdf_version_text(name = name + "_buildconfig", out = out, content = lines, version = version, tool = hub + "tool", **tag_kw)
    else:
        r.write_file(name = name + "_buildconfig", out = out, content = lines, **tag_kw)
    return ":" + name + "_buildconfig"

def _kotlinc_options(name, kotlin, r):
    kwargs = dict(
        jvm_target = kotlin.get("jvm_target") or "17",
        warn = "off",
        # rules_kotlin compiles lambdas to classes; Gradle's default since Kotlin 2.0 is invokedynamic.
        x_lambdas = "indy",
        x_sam_conversions = "indy",
    )
    if kotlin.get("language_version"):
        kwargs["language_version"] = kotlin["language_version"]
    if kotlin.get("api_version"):
        kwargs["api_version"] = kotlin["api_version"]
    optin = list(kotlin.get("opt_in") or [])
    for arg in kotlin.get("free_compiler_args") or []:
        mapped = _kotlin_arg(arg)
        if mapped == None:
            continue
        if mapped[0] == "x_optin":
            optin.append(mapped[1])
        else:
            kwargs[mapped[0]] = mapped[1]
    if optin:
        kwargs["x_optin"] = optin
    r.kt_kotlinc_options(name = name, **kwargs)

def _processors(name, model, v, hub, r):
    """kapt, KSP and Java annotation processors of the model as rules_kotlin and rules_java plugins."""
    plugins = []
    arts = model["artifacts"]
    seen = {}
    for which in ("annotation_processors", "kapt_processors"):
        paths = _artifacts(model, v, which)
        deps = [hub + artifact_target(a) for a in paths if _has_jar(arts[a])]
        for a in paths:
            for cls in arts[a].get("processors", []):
                if cls in seen:
                    continue
                seen[cls] = True
                plugin = "%s_ap%d" % (name, len(plugins))
                r.java_plugin(name = plugin, processor_class = cls, deps = deps, generates_api = True)
                plugins.append(":" + plugin)
    paths = _artifacts(model, v, "ksp_processors")
    deps = [hub + artifact_target(a) for a in paths if _has_jar(arts[a])]
    for a in paths:
        for cls in arts[a].get("ksp_providers", []):
            plugin = "%s_ksp%d" % (name, len(plugins))
            r.kt_ksp_plugin(name = plugin, processor_class = cls, deps = deps, options = {k: str(val) for k, val in (v.get("ksp_args") or {}).items()})
            plugins.append(":" + plugin)
    return plugins

def _compiler_plugins(name, kotlin, hub, r, tag_kw = {}):
    """Kotlin compiler plugins of the variant (serialization, parcelize) as hub or configured targets."""
    plugins = []
    seen = {}
    for jar in kotlin.get("plugin_jars", []):
        plugin = _kotlin_compiler_plugin(jar)
        if plugin and plugin not in seen:
            seen[plugin] = True
            plugins.append(plugin)
    if not plugins:
        return []
    opts_by_plugin = {}
    for opt in kotlin.get("plugin_options", []):
        parsed = _kotlin_plugin_option(opt)
        if parsed == None:
            continue
        plugin, key, value = parsed
        opts_by_plugin.setdefault(plugin, {}).setdefault(key, []).append(value)
    out = []
    for plugin in plugins:
        opts = opts_by_plugin.get(plugin)
        if opts:
            cfg = "%s_%s_cfg" % (name, plugin)
            r.kt_plugin_cfg(name = cfg, plugin = hub + plugin, options = opts, **tag_kw)
            out.append(":" + cfg)
        else:
            out.append(hub + plugin)
    return out

def _project(name, path, p, v, model, info, hub, label_of, dex_variants, extra_srcs = [], extra_deps = [], exclude = [], version = None, extra_res = [], internal = False, tags = None):
    """One Android project variant: library, compile-time R class, manifest, compiled resources, dex.

    Args:
      name: the target name stem.
      path: the Gradle path of the project.
      p: the project of the model.
      v: its variant.
      model: the model.
      info: what the hub's repository rule found on this host.
      hub: label prefix of the hub's root package.
      label_of: function from (project path, variant) to the label stem of that project's targets.
      dex_variants: the app variants this project is dexed for.
      extra_srcs: generated sources.
      extra_deps: more compile dependencies (the app's R classes).
      exclude: glob patterns of sources to leave out.
      internal: whether the targets are an app's internal ones (see `_internal`).
      tags: optional Bazel tags applied to the project's generated targets.
      version: the app's `rdf_app_version` (the app project only).
      extra_res: generated resource files, highest priority (the Crashlytics mapping file id).
    """
    t = {"tags": tags} if tags else {}
    r = _rules(internal)
    native = r.native
    java_library = r.java_library
    kt_jvm_library = r.kt_jvm_library
    rdf_dex = r.rdf_dex
    rdf_manifest_merge = r.rdf_manifest_merge
    rdf_r_jar = r.rdf_r_jar
    rdf_res_compile = r.rdf_res_compile
    rdf_symbols = r.rdf_symbols
    write_file = r.write_file
    local = _is_local(p)
    src = v["sources"]
    arts = model["artifacts"]
    dirs = []
    for d in _paths(src["kotlin"], local, info) + _paths(src["java"], local, info):
        if d not in dirs:
            dirs.append(d)
    kt = native.glob([d + "/**/*.kt" for d in dirs], exclude = exclude, allow_empty = True)
    jv = native.glob([d + "/**/*.java" for d in dirs], exclude = exclude, allow_empty = True) + extra_srcs
    if p["build_features"].get("buildConfig"):
        jv = jv + [_build_config(name, p, v, hub, version, r, t)]

    sdk_jar = hub + _sdk_jar(p)
    deps = [hub + "android_jar_" + p["compile_sdk"], hub + "ext_r"]
    for e in _classpath(model, v, "compile"):
        if e[0] == "p":
            q = model["projects"][e[1]]
            deps.append(label_of(e[1], e[2]))
            if _res_dirs(q, q["variants"][e[2]]):
                deps.append(label_of(e[1], e[2]) + "_r")
        elif e[0] == "a" and _has_jar(arts[e[1]]):
            deps.append(hub + artifact_target(e[1]))
    deps += extra_deps

    # Resources, and the R class the project's own code compiles against.
    # The pin lists a variant's resource directories highest priority first. The compile takes the files
    # lowest priority first, one directory after the other (a glob alone sorts them by path), so that the
    # later source set wins a resource of the same name.
    res_srcs = []
    for d in reversed(_paths(src["res"], local, info)):
        res_srcs += native.glob([d + "/**"], allow_empty = True)
    if v["res_values"]:
        # resValue of the DSL, and what a generator plugin (google-services) wrote at pin time.
        lines = ['<?xml version="1.0" encoding="utf-8"?>', "<resources>"]
        for rname, res_value in v["res_values"].items():
            value = res_value["value"].replace("&", "&amp;").replace("<", "&lt;")
            if res_value["type"] == "string":
                # As AGP's generator writes a string value: never translatable.
                lines.append('    <string name="%s" translatable="false">%s</string>' % (rname, value))
            else:
                lines.append('    <item name="%s" type="%s">%s</item>' % (rname, res_value["type"], value))
        lines += ["</resources>", ""]
        write_file(name = name + "_res_values", out = name + "_gen/res/values/gradleResValues.xml", content = lines, **t)
        res_srcs = res_srcs + [":" + name + "_res_values"]
    res_srcs = res_srcs + extra_res
    rdf_res_compile(
        name = name + "_res",
        srcs = res_srcs,
        # A project's own PNGs are crunched by build type.
        crunch = _crunch(p, v["build_type"]),
        aapt2 = hub + "aapt2",
        tool = hub + "tool",
        **t
    )
    rdf_symbols(
        name = name + "_symbols",
        srcs = res_srcs,
        package = v["namespace"],
        android_jar = sdk_jar,
        tool = hub + "tool",
        **t
    )
    if p["type"] != "application" and res_srcs:
        rdf_r_jar(
            name = name + "_r",
            mode = "library",
            package = v["namespace"],
            local = ":" + name + "_symbols",
            android_jar = sdk_jar,
            tool = hub + "tool",
            **t
        )
        deps.append(":" + name + "_r")

    plugins = _processors(name, model, v, hub, r)
    kotlin = v.get("kotlin") or {}
    java = p.get("java") or {}
    if kt:
        _kotlinc_options(name + "_kotlinc", kotlin, r)
        kt_jvm_library(
            name = name,
            srcs = kt + jv,
            deps = deps,
            plugins = plugins + _compiler_plugins(name, kotlin, hub, r, t),
            kotlinc_opts = ":" + name + "_kotlinc",
            # Gradle's module name is `<group>:<project>_<variant>`. The compiler mangles `internal`
            # names with it, reading every character that cannot be in an identifier as `_`, so the
            # colon (a path separator to the compiler's classpath) can be written that way.
            module_name = (kotlin.get("module_name") or name).replace(":", "_"),
            **t
        )
    else:
        javacopts = ["-XepDisableAllChecks", "-Xlint:none", "-nowarn"]
        if java.get("source"):
            javacopts += ["-source", java["source"], "-target", java.get("target") or java["source"]]
        javacopts += [a for a in v.get("javac_args") or [] if not a.startswith("-Xlint") and a != "-Werror"]
        javacopts += ["-A%s=%s" % (k, val) for k, val in (v.get("annotation_processor_args") or {}).items()]
        java_library(
            name = name,
            srcs = jv,
            # A library may have only assets or resources, and `deps` needs a source.
            deps = deps if jv else [],
            runtime_deps = [] if jv else deps,
            plugins = plugins,
            javacopts = javacopts,
            **t
        )

    # Dex: AGP's first step, once per way an app variant dexes.
    done = {}
    for av in dex_variants:
        config = _dex_config(model, av)
        if config in done or _minified(av):
            continue
        done[config] = True
        needs_classpath = _needs_classpath(av)
        rdf_dex(
            name = name + "_dex_" + config,
            deps = [":" + name],
            min_sdk = int(av["min_sdk"]),
            debuggable = av["debuggable"],
            store = av["packaging"].get("dex_use_legacy") == False,
            desugared_lib_config = (hub + "desugar_config") if av.get("core_library_desugaring") else None,
            classpath = [hub + "ext_jars_" + config] if needs_classpath else [],
            classpath_deps = [label_of(q, qv) for q, qv in _projects(model, v, "compile")] if needs_classpath else [],
            # The app's own classes are dexed by a task that always has the platform library.
            with_platform = p["type"] == "application" or _needs_platform(av),
            android_jar = sdk_jar,
            tool = hub + "tool",
            **t
        )

    manifests = _paths(src["manifests"], local, info)
    if not manifests and p["type"] != "application":
        # A library may have no AndroidManifest.xml: AGP then takes an empty one, the namespace
        # giving its package (a plugin with only code, such as zulip_plugin).
        write_file(
            name = name + "_empty_manifest",
            out = name + "_empty_manifest/AndroidManifest.xml",
            content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" />', ""],
        )
        manifests = [":" + name + "_empty_manifest"]
    if not manifests:
        fail("android_model: project %s has no manifest in the model" % path)
    if p["type"] == "application":
        native.filegroup(name = name + "_manifest", srcs = manifests[:1], **t)
        native.filegroup(name = name + "_manifest_overlays", srcs = manifests[1:], **t)
    else:
        # As AGP's ProcessLibraryManifest: the library's manifest with its namespace and SDK levels
        # written in, so that the app's merge adds no implicit permission for a missing uses-sdk.
        rdf_manifest_merge(
            name = name + "_manifest",
            main = manifests[0],
            overlays = manifests[1:],
            namespace = v["namespace"],
            merge_type = "LIBRARY",
            properties = {
                "MIN_SDK_VERSION": str(v["min_sdk"]),
                "PACKAGE": v["namespace"],
                "TARGET_SDK_VERSION": str(v["target_sdk"] or v["min_sdk"]),
            },
            placeholders = v["manifest_placeholders"],
            tool = hub + "tool",
            **t
        )
    native.filegroup(
        name = name + "_native",
        srcs = native.glob([d + "/**/*.so" for d in _paths(src["jni_libs"], local, info)], allow_empty = True),
        **t
    )
    ignored_assets = v.get("ignored_assets") or DEFAULT_IGNORED_ASSETS
    native.filegroup(
        name = name + "_assets",
        srcs = {
            f: True
            for d in _paths(src["assets"], local, info)
            for f in native.glob([d + "/**"], allow_empty = True)
            if not asset_ignored(f[len(d) + 1:], ignored_assets)
        }.keys(),
        **t
    )

    # What a release build of the app reads: the resource files (for the keep rules XML carries),
    # the rules the library hands to its consumers, its baseline profile.
    native.filegroup(name = name + "_res_files", srcs = res_srcs, **t)
    native.filegroup(name = name + "_consumer_rules", srcs = _paths(v.get("consumer_proguard_files") or [], local, info), **t)
    native.filegroup(name = name + "_profiles", srcs = _paths(src.get("baseline_profiles") or [], local, info), **t)

def _san_ver(ver):
    return "".join([c if c.isalnum() else "_" for c in ver.elems()])

def _cmake_platform(v, enb):
    raw = enb.get("platform")
    if raw == None:
        return "android-" + str(v["min_sdk"])
    s = str(raw).strip()
    return ("android-" + s) if s.isdigit() else s

def _cmake_build_type(v, enb):
    for a in enb.get("arguments") or []:
        if a.startswith("-DCMAKE_BUILD_TYPE="):
            raw = a.split("=", 1)[1]
            lower = raw.lower()
            if lower in ("debug", "release", "relwithdebinfo", "minsizerel"):
                return {"debug": "Debug", "release": "Release", "relwithdebinfo": "RelWithDebInfo", "minsizerel": "MinSizeRel"}[lower]
            return raw
    if v["debuggable"]:
        return "Debug"
    if "minsizerel" in v["build_type"].lower():
        return "MinSizeRel"
    return "RelWithDebInfo"

def _cmake_project_files(target_stem, p, cmake_path, info, local = False, tag_kw = {}, filegroup_fn = None):
    cmake_rel = _path(cmake_path, local, info)
    proj_rel = _path(p["dir"], local, info)
    if cmake_rel == None or proj_rel == None:
        fail("android_model: CMakeLists.txt %s of project %s is outside the %s" % (cmake_path, p["dir"], "app package" if local else "workspace"))
    cmake_dir = cmake_rel.rpartition("/")[0]
    if not local and p["dir"].startswith("pub:hosted/"):
        parts = proj_rel.split("/", 4)
        roots = ["/".join(parts[:4])]
    elif proj_rel.endswith("/android"):
        roots = [proj_rel.removesuffix("/android")]
    elif local and proj_rel.endswith("/app"):
        roots = [proj_rel.removesuffix("/app")]
    else:
        roots = [proj_rel]
    if cmake_dir and not any([cmake_dir == r or cmake_dir.startswith(r + "/") for r in roots]):
        roots.append(cmake_dir)
    fg = filegroup_fn or native.filegroup
    fg(
        name = target_stem + "_cmake_srcs",
        srcs = native.glob(
            [(r + "/**" if r else "**") for r in roots],
            exclude = ["**/.*", "**/.*/**", "**/build/**", "**/.cxx/**", "**/.gradle/**"],
            allow_empty = True,
        ),
        **tag_kw
    )
    fg(name = target_stem + "_cmake_lists", srcs = [cmake_rel], **tag_kw)

def _res_dirs(p, v):
    # A project Gradle builds always has a symbol list (its AAR's R.txt, which may be empty).
    return bool(v["sources"]["res"]) or bool(v["res_values"]) or bool(p.get("gradle_fallback"))

def _gradle_project(name, path, variant, model, hub, android_dir, dex_variants, inputs, abis):
    """One project built by Gradle itself (the escape hatch), with the targets `_project` makes.

    `abis` are the ABIs of the app, whose `jni/<abi>` libraries of the project's AAR are kept (each
    ABI in `<name>_jni_<abi>`, a directory). They are internal to the app (see `_internal`).
    """
    r = _rules(True)
    native = r.native
    rdf_dex = r.rdf_dex
    rdf_gradle_aar = r.rdf_gradle_aar
    rdf_output_group = r.rdf_output_group
    rdf_r_jar = r.rdf_r_jar
    rdf_res_compile = r.rdf_res_compile
    p = model["projects"][path]
    v = p["variants"][variant]
    sdk_jar = hub + _sdk_jar(p)
    rdf_gradle_aar(
        name = name,
        project = path,
        variant = variant,
        android_dir = android_dir,
        init = Label("//flutter/private/android_model/tools:model.init.gradle"),
        srcs = inputs + [hub + project_target(path, variant) + "_files"],
        tool = hub + "tool",
        abis = abis,
    )
    for abi in abis:
        rdf_output_group(name = "%s_jni_%s" % (name, abi.replace("-", "_")), src = ":" + name, group = "jni_" + abi.replace("-", "_"))
    for group in ("manifest", "res", "assets"):
        rdf_output_group(name = "%s_%s%s" % (name, group, "_files" if group != "manifest" else ""), src = ":" + name, group = group)
    rdf_output_group(name = name + "_symbols", src = ":" + name, group = "rtxt")
    rdf_res_compile(name = name + "_res", srcs = [":" + name + "_res_files"], aapt2 = hub + "aapt2", tool = hub + "tool")
    rdf_r_jar(name = name + "_r", mode = "external", deps = {":" + name + "_symbols": v["namespace"]}, tool = hub + "tool")
    native.filegroup(name = name + "_native", srcs = [])

    # What a release build of the app reads: the AAR's consumer rules and baseline profile (each an
    # empty file when the AAR has none). Its resource files are `<name>_res_files` above.
    rdf_output_group(name = name + "_consumer_rules", src = ":" + name, group = "consumer_rules")
    rdf_output_group(name = name + "_profiles", src = ":" + name, group = "baseline_profile")
    done = {}
    for av in dex_variants:
        config = _dex_config(model, av)
        if config in done or _minified(av):
            continue
        done[config] = True
        rdf_dex(
            name = name + "_dex_" + config,
            deps = [":" + name],
            min_sdk = int(av["min_sdk"]),
            debuggable = av["debuggable"],
            store = av["packaging"].get("dex_use_legacy") == False,
            desugared_lib_config = (hub + "desugar_config") if av.get("core_library_desugaring") else None,
            classpath = [hub + "ext_jars_" + config] if _needs_classpath(av) else [],
            with_platform = _needs_platform(av),
            android_jar = sdk_jar,
            tool = hub + "tool",
        )

# ---------------------------------------------------------------------------------------------------
# The hub: everything that does not depend on the app's own sources.

def android_model_compiler_plugins(prefix = "", visibility = ["//visibility:public"], tags = None):
    """Declares the `kt_compiler_plugin` hub targets matched to `rules_kotlin`'s compiler version.

    Args:
      prefix: optional target name prefix (empty in the hub repository).
      visibility: Bazel visibility for the declared targets.
      tags: optional Bazel tags.
    """
    t = {"tags": tags} if tags else {}
    kt_compiler_plugin(
        name = prefix + "serialization_plugin",
        compile_phase = True,
        id = "org.jetbrains.kotlinx.serialization",
        stubs_phase = True,
        visibility = visibility,
        deps = [Label("@rules_kotlin//kotlin/compiler:kotlinx-serialization-compiler-plugin")],
        **t
    )
    kt_compiler_plugin(
        name = prefix + "parcelize_plugin",
        compile_phase = True,
        id = "org.jetbrains.kotlin.parcelize",
        stubs_phase = True,
        visibility = visibility,
        deps = [Label("@rules_kotlin//kotlin/compiler:parcelize-compiler-plugin")],
        **t
    )

def android_model_hub_targets(name, model, info):
    """Generates the hub's targets.

    Args:
      name: unused; a macro has a name.
      model: the decoded pin file.
      info: what the hub's repository rule found on this host.
    """
    hub = ":"
    arts = model["artifacts"]
    _, app = _app_project(model)
    variants = app["variants"].values()

    # Kotlin through rules_kotlin, with ABI jars: a dependant recompiles only when a library's ABI
    # changed. First, because MODULE.bazel registers it: this package must load whatever the pin holds.
    define_kt_toolchain(name = "kotlin_toolchain", experimental_use_abi_jars = True)

    # What the model records and the rules do not build is an error of the app that is built from it
    # (`android_model_app` reports the same problems, the libraries' too). This package only stops
    # short: failing here would fail toolchain resolution for every target of the workspace, the pin
    # target that repairs the pin among them.
    problems = _pin_problems(model, info)
    for path, p in model["projects"].items():
        if p["type"] == "application" or _is_local(p) or p.get("gradle_fallback"):
            continue
        for v in p["variants"].values():
            problems += _problems(model, path, p, v)
    if problems:
        return

    android_model_compiler_plugins()

    # The Android SDK: platforms and the NDK's strip.
    sdks = {p["compile_sdk"]: True for p in model["projects"].values()}
    for s in sdks:
        java_import(name = "android_jar_" + s, jars = ["sdk/platforms/%s/android.jar" % s], neverlink = True)
    native.exports_files(["sdk/platforms/%s/android.jar" % s for s in sdks])
    for s in sdks:
        native.filegroup(
            name = "boot_" + s,
            # As AGP: the platform's own stubs of java.lang.invoke where it has them, otherwise the
            # build tools'.
            srcs = ["sdk/platforms/%s/android.jar" % s] +
                   native.glob(["sdk/platforms/%s/optional/*.jar" % s], allow_empty = True) +
                   [info["lambda_stubs"][s]],
        )

        # What L8 links against in a build that shrinks: the same without the stubs.
        native.filegroup(
            name = "platform_" + s,
            srcs = ["sdk/platforms/%s/android.jar" % s] +
                   native.glob(["sdk/platforms/%s/optional/*.jar" % s], allow_empty = True),
        )
    strip = "sdk/ndk/%s/toolchains/llvm/prebuilt/%s/bin/llvm-strip%s" % (app["ndk_version"], info["ndk_host"], info["exe"])
    objcopy = strip.replace("llvm-strip", "llvm-objcopy")
    native.exports_files([strip, objcopy])

    # The debug key store of the pin, when the hub links it (extension.bzl).
    stores = {}
    for v in variants:
        store = (v.get("signing") or {}).get("store") or ""
        if store.startswith("ws:"):
            stores[_path(store, False, info)] = True
    if stores:
        native.exports_files(stores.keys())
    native.alias(name = "llvm_strip", actual = strip)
    native.alias(name = "llvm_objcopy", actual = objcopy)
    cmake_info = info.get("cmake") or {}
    if cmake_info:
        ndk_prefix = "sdk/ndk/%s/" % app["ndk_version"]
        toolchain = ndk_prefix + "build/cmake/android.toolchain.cmake"
        native.exports_files([toolchain])
        native.alias(name = "ndk_toolchain", actual = toolchain)
        native.filegroup(
            name = "ndk_cmake_files",
            srcs = native.glob(
                [
                    ndk_prefix + "source.properties",
                    ndk_prefix + "build/**",
                    ndk_prefix + "meta/**",
                    ndk_prefix + "toolchains/llvm/prebuilt/%s/**" % info["ndk_host"],
                    ndk_prefix + "sources/android/**",
                ],
                allow_empty = True,
            ),
        )
        for req, entry in cmake_info.items():
            if not entry:
                continue
            san = _san_ver(req)
            native.exports_files([entry["cmake"], entry["ninja"]])
            native.alias(name = "cmake_bin_" + san, actual = entry["cmake"])
            native.alias(name = "ninja_bin_" + san, actual = entry["ninja"])
            native.filegroup(
                name = "cmake_files_" + san,
                srcs = native.glob(["sdk/cmake/%s/**" % entry["version"]], allow_empty = True),
            )

    # AGP's own tools, from the pin, behind one program.
    tool_jars = []
    tool_modules = {}
    for name in ("r8", "manifest_merger", "apksig", "r_class_writer", "resource_compiler", "profgen", "bundletool"):
        for a in model["tool_classpaths"].get(name, []):
            # One version of a library on the tools' classpath: the first set's, AGP's own first.
            module = a.rsplit("/", 2)[0]
            if module not in tool_modules:
                tool_modules[module] = True
                tool_jars.append(_artifact_jar(a))
    java_import(name = "tool_libs", jars = tool_jars)
    java_library(
        name = "tool_lib",
        srcs = [Label("//flutter/private/android_model/tools:" + s) for s in _TOOL_SOURCES],
        javacopts = ["-XepDisableAllChecks", "-Xlint:none", "-nowarn"],
        deps = [":tool_libs"],
    )
    java_binary(
        name = "tool_raw",
        main_class = "rules_flutter.android.AndroidTool",
        jvm_flags = ANDROID_TOOL_JVM_FLAGS,
        runtime_deps = [":tool_lib"],
    )
    rdf_android_tool(
        name = "tool",
        binary = ":tool_raw",
    )
    aapt2 = model["tool_classpaths"]["aapt2_" + info["host_os"]][0]
    native.alias(name = "aapt2", actual = "@%s//:x/aapt2%s" % (artifact_repo(aapt2), info["exe"]))

    # Maven artifacts: an import, a dex archive per way of dexing, compiled resources.
    used = used_model_artifacts(model)
    reached = {}
    configs = {}
    shrunk = [v for v in variants if _minified(v)]
    for v in variants:
        for key in _reached(model, v):
            reached[key] = True
        if not _minified(v):
            configs.setdefault(_dex_config(model, v), []).append(v)

    for config, vs in configs.items():
        av = vs[0]
        jars = []
        for v in vs:
            for a in _artifacts(model, v, "runtime"):
                if _has_jar(arts[a]) and _artifact_jar(a) not in jars:
                    jars.append(_artifact_jar(a))
        native.filegroup(name = "ext_jars_" + config, srcs = jars)
        if av.get("core_library_desugaring"):
            # Core library desugaring: the configuration D8 rewrites calls with, and the library itself.
            cld = _artifacts(model, av, "core_library_desugaring")
            cfg = [a for a in cld if "desugar_jdk_libs_configuration" in a]
            if not cfg:
                fail("android_model: core library desugaring without com.android.tools:desugar_jdk_libs_configuration in the model")
            _desugar_config(cfg[0])
            rdf_l8(
                name = "desugared_lib_dex_" + config,
                jars = [_artifact_jar(a) for a in cld],
                min_sdk = int(av["min_sdk"]),
                debuggable = av["debuggable"],
                store = av["packaging"].get("dex_use_legacy") == False,
                desugared_lib_config = ":desugar_config",
                android_jar = _sdk_jar(app),
                tool = ":tool",
            )

    for v in shrunk:
        # R8 desugars the core library's uses itself and L8 runs on its result, in the app's package.
        cfg = [a for a in _artifacts(model, v, "core_library_desugaring") if "desugar_jdk_libs_configuration" in a]
        if cfg:
            _desugar_config(cfg[0])

    r_deps = {}
    r_empty = []
    for path in used:
        a = arts[path]
        t = artifact_target(path)
        repo = "@" + artifact_repo(path)
        aar = a.get("aar")
        if _has_jar(a):
            # kotlinx-serialization-core carries Implementation-Version in META-INF/MANIFEST.MF,
            # which ijar strips; keep the jar intact on the compile classpath for the compiler plugin.
            if "kotlinx-serialization-core" in a.get("coordinate", "") or path.rpartition("/")[2].startswith("kotlinx-serialization-core"):
                rdf_jar_import(name = t, jar = repo + "//:jar")
            else:
                java_import(name = t, jars = [repo + "//:jar"])
            for config, vs in configs.items():
                av = vs[0]
                rdf_dex(
                    name = t + "_dex_" + config,
                    jars = [repo + "//:jar"],
                    min_sdk = int(av["min_sdk"]),
                    debuggable = av["debuggable"],
                    store = av["packaging"].get("dex_use_legacy") == False,
                    desugared_lib_config = ":desugar_config" if av.get("core_library_desugaring") else None,
                    classpath = [":ext_jars_" + config] if _needs_classpath(av) else [],
                    with_platform = _needs_platform(av),
                    android_jar = _sdk_jar(app),
                    tool = ":tool",
                )
            native.alias(name = t + "_jar", actual = repo + "//:jar")
        if aar:
            native.alias(name = t + "_manifest", actual = repo + "//:aar/AndroidManifest.xml")
            native.alias(name = t + "_rtxt", actual = repo + "//:aar/R.txt")
            if aar.get("proguard"):
                native.alias(name = t + "_rules", actual = repo + "//:aar/proguard.txt")
            if aar.get("baseline_prof"):
                native.alias(name = t + "_profile", actual = repo + "//:aar/baseline-prof.txt")
            if aar["assets"]:
                native.alias(name = t + "_assets", actual = repo + "//:assets")
            if aar["res"]:
                rdf_res_compile(name = t + "_res", srcs = [repo + "//:res"], aapt2 = ":aapt2", tool = ":tool")
                native.alias(name = t + "_res_files", actual = repo + "//:res")
            if aar.get("namespace"):
                if aar["r_txt"]:
                    r_deps[repo + "//:aar/R.txt"] = aar["namespace"]
                elif aar["namespace"] not in r_empty:
                    r_empty.append(aar["namespace"])
        if _has_native(a):
            native.alias(name = t + "_native", actual = repo + "//:native_libs")

    # The pin's input files that lie in library projects of the workspace (see rdf_pin_check), and
    # those of its files Gradle reads only when they exist (`optional_inputs`, which a project Gradle
    # builds itself does not get).
    native.filegroup(
        name = "pin_inputs",
        srcs = native.glob([_path("app:" + f, False, info) for f in model["inputs"] if _hub_input(model, f)], allow_empty = True),
    )
    native.filegroup(
        name = "pin_optional_inputs",
        srcs = native.glob([_path("app:" + f, False, info) for f in model.get("optional_inputs", {}) if _hub_input(model, f)], allow_empty = True),
    )

    # The pin's files above the app's folder, where the hub links them (`ws/<path in the workspace>`).
    native.filegroup(
        name = "pin_workspace_inputs",
        srcs = _workspace_pin_files(model),
    )

    # The R classes of the AARs that project code compiles against (ids not final), in one jar.
    rdf_r_jar(
        name = "ext_r",
        mode = "external",
        deps = r_deps,
        empty_packages = r_empty,
        tool = ":tool",
    )

    for (path, variant) in reached:
        p = model["projects"][path]
        if _is_local(p):
            continue
        if p.get("gradle_fallback"):
            # Built by Gradle in the app's package (the escape hatch); the hub holds what the
            # result depends on.
            native.filegroup(
                name = project_target(path, variant) + "_files",
                srcs = native.glob([_path(p["dir"], False, info) + "/**"], allow_empty = True),
            )
            continue
        for q, _ in _projects(model, p["variants"][variant], "compile"):
            if model["projects"][q].get("gradle_fallback"):
                fail("android_model: project %s depends on project %s, which Gradle builds (gradle_fallback); list %s in `gradle_fallback` too" % (path, q, path))
        _project(
            project_target(path, variant),
            path,
            p,
            p["variants"][variant],
            model,
            info,
            hub,
            lambda q, qv: ":" + project_target(q, qv),
            variants,
        )
        cmake_path = (p.get("external_native_build") or {}).get("cmake")
        if cmake_path and not cmake_path.startswith("flutter:"):
            _cmake_project_files(project_target(path, variant), p, cmake_path, info)

def _desugar_config(artifact):
    if not native.existing_rule("desugar_config"):
        native.alias(name = "desugar_config", actual = "@%s//:x/META-INF/desugar/d8/desugar.json" % artifact_repo(artifact))

# ---------------------------------------------------------------------------------------------------
# The app.

def _engine_revision(artifacts):
    """The Flutter engine revision of the Java embedding on a classpath, or "" (io.flutter:flutter_embedding_<mode>:1.0.0-<revision>)."""
    for a in artifacts:
        if a.startswith("io/flutter/flutter_embedding_"):
            return a.split("/")[3].removeprefix("1.0.0-")
    return ""

def engine_mode_of(artifacts):
    """The mode of the Flutter engine on a classpath (`io.flutter:flutter_embedding_<mode>`).

    A native app names the engine of a Flutter module in its own Gradle file, so it can differ from the variant's mode.

    Args:
        artifacts: The keys of the classpath's artifacts in the pin.

    Returns:
        `"debug"`, `"profile"` or `"release"`, and `""` for a classpath without an engine.
    """
    for a in artifacts:
        if a.startswith("io/flutter/flutter_embedding_"):
            return a.split("/")[2].removeprefix("flutter_embedding_")
    return ""

def _version(v, model):
    """versionCode and versionName as stock gives them, as templates the build fills in.

    A Flutter app's Gradle files take both from Flutter (`flutter.versionCode`, `flutter.versionName`),
    which the Flutter tool sets on every build from `--build-number` and `--build-name`, else from
    `version:` of pubspec.yaml. The pin records markers there, and the app's version takes their place
    when the build runs (`rdf_app_version`), so neither a version bump nor a CI build number needs a
    new pin. Where Gradle sets a value itself, the pinned value stands; a suffix (a flavor's
    `versionNameSuffix`) is kept.

    Returns:
      `struct(code, code_from_version, name, name_marker)`: `code` is the literal of the Gradle file
      (None when it sets none or takes Flutter's), `name` the versionName with `name_marker` where
      Flutter's goes (None when the variant has none).
    """
    code = v.get("version_code")
    markers = model.get("pubspec_version_markers") or {}
    from_version = code == markers.get("code")
    if not from_version and code != None and markers.get("code") and code > 1000000000:
        fail("android_model: the app's Gradle file computes versionCode from flutter.versionCode (the model has %s); set it from the pubspec's build number or as a literal" % code)
    return struct(
        code = None if from_version else code,
        code_from_version = from_version,
        name = v.get("version_name"),
        name_marker = markers.get("name") or "",
    )

def _app_version(name, v, model, info, hub, first_bundle, abis, split_per_abi, r, tag_kw = {}):
    """The app's versionCode and versionName as the build resolves them: `name_app_version`.

    With `first_bundle`, the version is its `version_file` (the flags, the attributes of the
    `flutter_application`, the pubspec), read from the payload of the first active Dart ABI, whose
    configuration is the app's. A host app without one (add-to-app), or an application without a
    version file, keeps what the pin and the pubspec the hub read say.
    """
    t = _version(v, model)

    # As the Flutter tool: `1.2.3+4` is name 1.2.3 and code 4; a number that is not one is none.
    build_name, _, build_number = (info.get("pubspec_version") or "").partition("+")
    version_file = None
    if first_bundle:
        version_file = ":" + name + "_app_version_file"
        r.rdf_output_group(name = version_file[1:], src = first_bundle, group = "version", optional = True, **tag_kw)
    r.rdf_app_version(
        name = name + "_app_version",
        version_file = version_file,
        fallback_version = json.encode({"build_name": build_name, "build_number": build_number if build_number.isdigit() else ""}),
        code = "" if t.code == None else str(t.code),
        code_from_version = t.code_from_version,
        max_code_offset = max([_ABI_VERSION_CODE[a] * 1000 for a in abis]) if split_per_abi else 0,
        has_name = t.name != None,
        name_template = t.name or "",
        name_marker = t.name_marker,
        tool = hub + "tool",
        **tag_kw
    )
    return ":" + name + "_app_version"

def _internal(declare):
    """`declare`, with each target it declares without a `visibility` internal: private and `manual`.

    The targets an app names in its docs (`name`, `name_apk`, `name_symbols`, ...) are declared with
    the app's `visibility`; every other target the app makes is a step of the build, which another
    package cannot name and `bazel build //pkg:all` builds only as a dependency.
    """

    def declare_internal(**kwargs):
        if "visibility" not in kwargs:
            kwargs["visibility"] = ["//visibility:private"]
            kwargs["tags"] = (kwargs.get("tags") or []) + ["manual"]
        return declare(**kwargs)

    return declare_internal

def _rules(internal):
    """The rules and macros that declare an app's targets; with `internal`, each through `_internal`."""
    rules = dict(
        flutter_android_debug_key = flutter_android_debug_key,
        flutter_android_variant_bundle = flutter_android_variant_bundle,
        java_binary = java_binary,
        java_library = java_library,
        java_plugin = java_plugin,
        kt_jvm_library = kt_jvm_library,
        kt_kotlinc_options = kt_kotlinc_options,
        kt_ksp_plugin = kt_ksp_plugin,
        kt_plugin_cfg = kt_plugin_cfg,
        rdf_aapt2_link = rdf_aapt2_link,
        rdf_aar_parts = rdf_aar_parts,
        rdf_apk = rdf_apk,
        rdf_app_symbols = rdf_app_symbols,
        rdf_app_version = rdf_app_version,
        rdf_art_profile = rdf_art_profile,
        rdf_bundle = rdf_bundle,
        rdf_crashlytics_id = rdf_crashlytics_id,
        rdf_crashlytics_upload_config = rdf_crashlytics_upload_config,
        rdf_dependency_report = rdf_dependency_report,
        rdf_dex = rdf_dex,
        rdf_dex_archive = rdf_dex_archive,
        rdf_dex_merge = rdf_dex_merge,
        rdf_global_synthetics = rdf_global_synthetics,
        rdf_gradle_aar = rdf_gradle_aar,
        rdf_l8 = rdf_l8,
        rdf_manifest_merge = rdf_manifest_merge,
        rdf_native_assets = rdf_native_assets,
        rdf_native_dir = rdf_native_dir,
        rdf_native_libs = rdf_native_libs,
        rdf_native_part_group = rdf_native_part_group,
        rdf_output_group = rdf_output_group,
        rdf_page_size_check = rdf_page_size_check,
        rdf_pin_check = rdf_pin_check,
        rdf_r8 = rdf_r8,
        rdf_r_jar = rdf_r_jar,
        rdf_res_compile = rdf_res_compile,
        rdf_res_finish = rdf_res_finish,
        rdf_symbols = rdf_symbols,
        rdf_version_text = rdf_version_text,
        rdf_zip_part = rdf_zip_part,
        write_file = write_file,
    )
    native_rules = dict(alias = native.alias, existing_rule = native.existing_rule, filegroup = native.filegroup, glob = native.glob, package_name = native.package_name, package_relative_label = native.package_relative_label)
    if internal:
        rules = {k: _internal(r) for k, r in rules.items()}
        native_rules["alias"] = _internal(native.alias)
        native_rules["filegroup"] = _internal(native.filegroup)
    return struct(native = struct(**native_rules), **rules)

# What the Crashlytics Gradle plugin writes when no mapping file is uploaded (a debug build).
_CRASHLYTICS_BLANK_ID = "00000000000000000000000000000000"

# What the resources of a release carry until R8 has run (`PLACEHOLDER` of Crashlytics.java): as long as
# an id, and not hexadecimal.
_CRASHLYTICS_PLACEHOLDER = "RDF-CRASHLYTICS-MAPPING-FILE-ID!"

def _crashlytics_values(mapping_file_id):
    """The values file of the Crashlytics mapping file id, as the Crashlytics Gradle plugin writes it."""
    return [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<resources xmlns:tools="http://schemas.android.com/tools">',
        '<string name="com.google.firebase.crashlytics.mapping_file_id" tools:ignore="UnusedResources,TypographyDashes" translatable="false">%s</string>' % mapping_file_id,
        "</resources>",
        "",
    ]

def _crashlytics_patched(v):
    """Whether the variant's Crashlytics mapping file id is the hash of its R8 mapping file."""
    crashlytics = v.get("crashlytics")
    return bool(crashlytics) and not v["debuggable"] and bool(crashlytics.get("mapping_file_upload")) and _minified(v)

def _crashlytics_res(name, v, t, r):
    """The values file of the Crashlytics mapping file id the app's resources compile.

    The Crashlytics SDK reads the string resource `com.google.firebase.crashlytics.mapping_file_id`, and
    Crashlytics finds a crash's mapping file by it. A variant that uploads no mapping file (by default
    one that is not minified, a debug build), or has none, gets the plugin's blank id. A release gets a
    placeholder here: R8 reads the resources, so the id of its mapping file cannot be among them; after
    R8 the id, a hash of the mapping file, is written over the placeholder (`_crashlytics_patch`). Either
    way the file is fixed, so a Kotlin edit compiles no resource.

    Returns:
      The resource files to add to the app project: none when the plugin is not applied.
    """
    if not v.get("crashlytics"):
        return []
    target = name + "_crashlytics_res"
    r.write_file(
        name = target,
        out = "%s_gen/crashlytics/res/values/com_google_firebase_crashlytics_mappingfileid.xml" % name,
        content = _crashlytics_values(_CRASHLYTICS_PLACEHOLDER if _crashlytics_patched(v) else _CRASHLYTICS_BLANK_ID),
        **t
    )
    return [":" + target]

def _crashlytics_id(name, v, mapping, hub, visibility, t, r):
    """`name_crashlytics_id`: the values file with the id the app carries, for an upload of the mapping file."""
    if not v.get("crashlytics"):
        return
    if _crashlytics_patched(v):
        r.rdf_crashlytics_id(
            name = name + "_crashlytics_id",
            application_id = v["application_id"],
            mapping = mapping,
            out = "%s_gen/crashlytics_id/values/com_google_firebase_crashlytics_mappingfileid.xml" % name,
            tool = hub + "tool",
            visibility = visibility,
            **t
        )
    else:
        r.native.alias(name = name + "_crashlytics_id", actual = ":" + name + "_crashlytics_res", visibility = visibility, **t)

def _crashlytics_patch(v, src, mapping, hub, t, r):
    """A resource archive of a release with the id of `mapping` written over the placeholder."""
    if not _crashlytics_patched(v):
        return src
    target = src.lstrip(":") + "_crashlytics"
    r.rdf_crashlytics_id(
        name = target,
        application_id = v["application_id"],
        mapping = mapping,
        src = src,
        tool = hub + "tool",
        **t
    )
    return ":" + target

def firebase_perf_warning(app_path, project, variant):
    """The warning printed when an app variant uses the Firebase Performance Gradle plugin.

    Returns None when the plugin is absent, instrumentation is disabled on the variant, or the
    plugin class is suppressed via `ignored_gradle_plugins`.

    Args:
      app_path: Gradle path of the application project (for example `":app"`).
      project: the application project entry of the pin.
      variant: the variant entry of the pin.

    Returns:
      The warning line, or None when no warning applies.
    """
    fp = variant.get("firebase_perf")
    has_perf = bool(fp) or ("com.google.firebase.perf.plugin.FirebasePerfPlugin" in (project.get("gradle_plugins") or []))
    if not has_perf:
        return None
    if fp and not fp.get("instrumentation_enabled", True):
        return None
    if (fp and fp.get("ignored")) or ("com.google.firebase.perf.plugin.FirebasePerfPlugin" in (project.get("ignored_gradle_plugins") or [])):
        return None
    return "android_model: project %s: the Firebase Performance Gradle plugin is not run: network calls of Java and Kotlin code get no automatic traces; Dart traces are not affected" % app_path

def debug_signing_note(app_label, variant, v, signing_mode):
    """Returns a one-line build-time note when a non-debuggable variant uses the debug key in `auto` mode.

    Args:
      app_label: target label string of the `flutter_android_app` (for example `"//:app_release"`).
      variant: variant name (for example `"release"`).
      v: the variant entry of the pin.
      signing_mode: `signing` attribute (`"auto"`, `"debug"`, or `"external"`).

    Returns:
      The one-line note, or None when no note applies.
    """
    if signing_mode != "auto" or v["debuggable"]:
        return None
    pin_signing = v.get("signing") or {}
    if pin_signing.get("name") != "debug":
        return None
    return "android_model: %s: variant `%s` is signed with the debug key; a store will refuse it, set `signing = \"external\"`" % (app_label, variant)

def _pinned_debug_key(name, signing, info, hub, r, visibility, tag_kw = {}):
    """The debug key of the pin's store, as a target of the app's package; None when it has none.

    The pin records the key store of the `debug` signing configuration (`store`, `app:` or `ws:`) when
    it is in the workspace, tracked by git and no other signing configuration's, with its alias and
    passwords. A store of the app is a file of its package; one elsewhere in the workspace is linked
    by the hub (extension.bzl).
    """
    root, _, rel = (signing.get("store") or "").partition(":")
    if root not in ("app", "ws"):
        return None
    key = {attr: signing[n] for attr, n in (("alias", "alias"), ("keystore_password", "store_password"), ("key_password", "key_password")) if signing.get(n) != None}
    r.flutter_android_debug_key(
        name = name + "_debug_key",
        keystore = rel if root == "app" else hub + _path(signing["store"], False, info),
        visibility = visibility,
        **(key | tag_kw)
    )
    return ":" + name + "_debug_key"

def android_model_app(
        name,
        model,
        info,
        hub,
        application = None,
        variant = "debug",
        abis = None,
        split_per_abi = False,
        native_built_elsewhere = [],
        native_above_min_sdk = [],
        cmake_build = [],
        aars = [],
        manifest_values = {},
        debug_key = None,
        signing = "auto",
        page_size_check = None,
        visibility = None,
        tags = None):
    """The Android app of a pinned Gradle model, one variant of it.

    The variant decides the mode, as `flutter build apk --debug|--profile|--release` does, whatever
    `-c` the command line has: a debuggable build type is a debug build (the Dart kernel, D8), the
    `profile` build type a profile build (the AOT library), any other a release build (the AOT
    library; R8, resource shrinking and the signing configuration when the build type says so).

    Makes `name_apk` (the whole app as one APK, what `flutter build apk` gives), `name_install`, and
    for a debug build `name` as split APKs (`base`, one per Gradle project, and the Dart payload, so
    that an edit rewrites only its own split); for other builds `name` is the APK. With
    `split_per_abi`, also one APK per ABI, `name_apk_<abi>`, as `flutter build apk --split-per-abi`
    gives. A release whose signing configuration is not the debug one (or any variant with
    `signing = "external"`) is built unsigned (`name_apk` is then `<name>_apk-unsigned.apk`) and
    signed outside the build by `bazel run :name_sign`, which reads the key from the environment: no
    secret enters an action.

    Args:
      name: target name.
      model: the decoded pin file (bound by the hub's `defs.bzl`).
      info: what the hub found on this host (bound by the hub's `defs.bzl`).
      hub: label prefix of the hub's root package (bound by the hub's `defs.bzl`).
      application: the `flutter_application` whose Dart payload the app carries.
      variant: the app variant to build, for example `debug`, `release` or `devRelease`. It must be
        in the pin.
      abis: the ABIs whose native libraries are packaged; the model's `ndk.abiFilters` when None.
      split_per_abi: also build one APK per ABI, with Flutter's version codes
        (`1000 * <ABI number> + versionCode`).
      native_built_elsewhere: Gradle paths of projects whose CMake or ndk-build library Bazel builds on
        the Dart side (it then arrives with `application`), so the model's record of it is not an error.
      native_above_min_sdk: file names (`libvendor.so`) of the Dart side's native libraries that may
        target a higher Android API than the variant's minSdk. Every other library of the Dart side
        (FFI libraries, package:jni, a plugin's `native_deps`, the libraries of build hooks) whose
        `.note.android.ident` names a higher API fails the build: it may not load on the older devices
        the app installs on. Only for a prebuilt library known to load there; a library Bazel or a
        build hook builds is built for the minSdk instead (see docs/android-model.md).
      cmake_build: Gradle paths of projects (library modules, plugins, or the app) whose CMake
        build these rules run as cached `rdf_cmake` actions (one per project and ABI).
      aars: AARs made in this build that the app carries: a Flutter module packaged by
        `flutter_android_aar` in a native host app (add-to-app). Each gives its manifest to the merge,
        its classes to the dex and its native libraries and assets to the APK. Maven AARs are not
        named here: they are in the pin.
      manifest_values: manifest placeholders (`${name}` in a manifest) set in Bazel, for values that
        must not be pinned: a secret, or one that changes from build to build. Each is merged over the
        variant's `manifestPlaceholders` of the pin, and Bazel's value wins; the same values go to
        every APK and the bundle of `name`. It may be a `select()`.
      debug_key: a `flutter_android_debug_key` (`@rules_flutter//flutter:android.bzl`), whose key
        signs a debug build, and a release whose signing configuration is the debug one, as Gradle's
        `signingConfigs.debug`. When None: the key store the pin recorded for the `debug` signing
        configuration (as `name_debug_key`), else the key `--@rules_flutter//flutter:android_debug_key`
        names, by default the checked-in key of these rules (see "Debug key" in docs/android-model.md).
      signing: how the APK and app bundle are signed: `"auto"` (default; debuggable variants and
        variants whose Gradle signing configuration is `debug` are signed in the build with the
        debug key, others are built unsigned with `name_sign` and `name_bundle_sign`; prints a
        one-line note when a non-debuggable variant is signed with the debug key), `"debug"` (always
        signed in the build with the debug key), or `"external"` (always built unsigned with
        `name_sign` and `name_bundle_sign`, using schemes v1 to v3 from the pin or AGP defaults
        when the pin has none).
      page_size_check: what a 64-bit native library that is not ready for devices with 16 KB memory
        pages is (a LOAD segment aligned to less than 16 KB, or a RELRO segment that ends inside a
        16 KB page with writable data after it): `warn` (one message that names each library and
        where it comes from), `error` (the APKs and the bundle fail to build) or `off`. Unset, a
        release build whose targetSdk is 35 or higher fails (Google Play refuses it) and any other
        build warns.
      visibility: visibility of `name`, `name_apk` and the per-ABI APKs.
      tags: optional Bazel tags applied to the app's generated targets.

    Returns:
      A struct with `apk` (the label of `name_apk`) and `application_id`, for a macro that runs the
      app (`flutter_integration_test`).
    """
    t = {"tags": tags} if tags else {}

    # Every target below that names no visibility is internal (#436).
    r = _rules(True)
    native = r.native
    flutter_android_variant_bundle = r.flutter_android_variant_bundle
    java_binary = r.java_binary
    rdf_aapt2_link = r.rdf_aapt2_link
    rdf_aar_parts = r.rdf_aar_parts
    rdf_apk = r.rdf_apk
    rdf_app_symbols = r.rdf_app_symbols
    rdf_art_profile = r.rdf_art_profile
    rdf_bundle = r.rdf_bundle
    rdf_crashlytics_upload_config = r.rdf_crashlytics_upload_config
    rdf_dependency_report = r.rdf_dependency_report
    rdf_dex = r.rdf_dex
    rdf_dex_archive = r.rdf_dex_archive
    rdf_dex_merge = r.rdf_dex_merge
    rdf_global_synthetics = r.rdf_global_synthetics
    rdf_l8 = r.rdf_l8
    rdf_manifest_merge = r.rdf_manifest_merge
    rdf_native_assets = r.rdf_native_assets
    rdf_native_dir = r.rdf_native_dir
    rdf_native_libs = r.rdf_native_libs
    rdf_native_part_group = r.rdf_native_part_group
    rdf_output_group = r.rdf_output_group
    rdf_page_size_check = r.rdf_page_size_check
    rdf_pin_check = r.rdf_pin_check
    rdf_r8 = r.rdf_r8
    rdf_r_jar = r.rdf_r_jar
    rdf_res_finish = r.rdf_res_finish
    rdf_version_text = r.rdf_version_text
    rdf_zip_part = r.rdf_zip_part
    write_file = r.write_file
    for lib in native_above_min_sdk:
        if "/" in lib or not lib.endswith(".so"):
            fail("flutter_android_app %s: native_above_min_sdk takes file names of libraries (`libvendor.so`), not `%s`" % (name, lib))
    if signing not in ("auto", "debug", "external"):
        fail("android_model: `signing` on `%s` is \"auto\", \"debug\" or \"external\", not %s" % (name, repr(signing)))
    app_path, p = _app_project(model)
    cmake_extra = [name + "_cmake"] if cmake_build else ()
    if variant not in p["variants"]:
        return _unbuildable_app(name, "android_model: %s has no variant `%s` of the app (it has %s). Variants are chosen when pinning: set `variants` of the pin target and run `%s`." % (
            info["model_label"],
            variant,
            ", ".join(p["variants"].keys()),
            info["pin_command"],
        ), visibility, t, cmake_extra)
    v = p["variants"][variant]
    arts = model["artifacts"]
    sdk_jar = hub + _sdk_jar(p)
    min_sdk = int(v["min_sdk"])
    config = _dex_config(model, v)
    reached = _reached(model, v)
    debuggable = v["debuggable"]
    minified = _minified(v)
    mode = _flutter_mode(v)
    aot = mode != "debug"
    shrink_resources = minified and bool(v.get("shrink_resources"))

    def label_of(q, qv):
        # In this package: the projects Gradle builds (the escape hatch). Every other is in the hub.
        if model["projects"][q].get("gradle_fallback"):
            return ":%s_%s" % (name, project_target(q, qv))
        return hub + project_target(q, qv)

    for q in cmake_build:
        if q not in model["projects"]:
            fail("android_model: `cmake_build` on `%s` names unknown project %s" % (name, q))
        if q in native_built_elsewhere:
            fail("android_model: project %s is listed in both `cmake_build` and `native_built_elsewhere` on `%s`" % (q, name))
        qp = model["projects"][q]
        if qp.get("gradle_fallback"):
            fail("android_model: project %s is built by Gradle (`gradle_fallback`), so do not list it in `cmake_build`" % q)
        qc = (qp.get("external_native_build") or {}).get("cmake")
        if not qc or qc.startswith("flutter:"):
            fail("android_model: project %s in `cmake_build` has no CMake build in the model" % q)

    # The Gradle plugins and tasks the pin was told to accept without running them: never silent.
    for q in {q: True for q in [app_path] + [q for q, _ in reached]}.keys():
        ignored = [c for c in (model["projects"][q].get("ignored_gradle_plugins") or []) if c != "com.google.firebase.perf.plugin.FirebasePerfPlugin"]
        if ignored:
            # buildifier: disable=print
            print("android_model: project %s: Gradle plugin %s not run (ignored_gradle_plugins of %s)" % (q, ", ".join(ignored), info["pin_command"]))
        ignored = model["projects"][q].get("ignored_gradle_tasks")
        if ignored:
            # buildifier: disable=print
            print("android_model: project %s: Gradle task %s not run (ignored_gradle_tasks of %s)" % (q, ", ".join(ignored), info["pin_command"]))
    for warning in android_model_warnings(model, app_path, p, v):
        # buildifier: disable=print
        print("android_model: %s" % warning)
    perf_warning = firebase_perf_warning(app_path, p, v)
    if perf_warning:
        # buildifier: disable=print
        print(perf_warning)

    problems = _pin_problems(model, info) + _problems(model, app_path, p, v) + android_model_native_problems(app_path, p, native_built_elsewhere, cmake_build)
    if min_sdk < 21:
        problems.append("project %s: minSdk %d (below 21 an app needs a main dex list)" % (app_path, min_sdk))
    missing_cmake = []
    if app_path in cmake_build:
        av_enb = v.get("external_native_build") or {}
        areq = av_enb.get("cmake_version") or (p.get("external_native_build") or {}).get("cmake_version") or "3.22.1"
        if not (info.get("cmake") or {}).get(areq):
            apkg = (info.get("cmake_missing") or {}).get(areq) or ("cmake;" + areq.removesuffix("+"))
            missing_cmake.append("android_model: %s lacks %s. Install with: sdkmanager \"%s\"" % (info.get("sdk", "Android SDK"), apkg, apkg))
    for q, qv in reached:
        project = model["projects"][q]
        if not project.get("gradle_fallback"):
            # Everything at once, the libraries' too (the hub would say the same when it loads).
            problems += _problems(model, q, project, project["variants"][qv])
            problems += android_model_native_problems(q, project, native_built_elsewhere, cmake_build)
            if q in cmake_build:
                qv_enb = project["variants"][qv].get("external_native_build") or {}
                req = qv_enb.get("cmake_version") or (project.get("external_native_build") or {}).get("cmake_version") or "3.22.1"
                if not (info.get("cmake") or {}).get(req):
                    pkg = (info.get("cmake_missing") or {}).get(req) or ("cmake;" + req.removesuffix("+"))
                    missing_cmake.append("android_model: %s lacks %s. Install with: sdkmanager \"%s\"" % (info.get("sdk", "Android SDK"), pkg, pkg))
    for f in v.get("proguard_files") or []:
        if not f.startswith("text:") and _path(f, True, info) == None:
            problems.append("project %s: the shrinker rules file %s is outside the app" % (app_path, f))
    r8_flags = p.get("r8") or {}

    # Resources are shrunk by R8 itself, plugin 9's default. Plugin 8 shrinks them in a pass of its
    # own after R8 unless the property says otherwise; its app is shrunk the plugin 9 way here (see
    # docs/android-model.md, "What a release build has that differs from the stock one").
    if shrink_resources and r8_flags.get("optimized_resource_shrinking") == False and _agp_major(model) >= 9:
        problems.append("project %s: android.r8.optimizedResourceShrinking=false (resources are shrunk by R8 itself, AGP's default)" % app_path)
    message = _problems_message(problems, info["pin_command"])
    if message:
        return _unbuildable_app(name, message, visibility, t, cmake_extra)
    if missing_cmake:
        return _unbuildable_app(name, "\n".join({m: True for m in missing_cmake}.keys()), visibility, t, cmake_extra)

    # The ABIs. A profile or release build carries the Dart program as one AOT library per ABI.
    # Debug builds may narrow ABIs at analysis time via `--@rules_flutter//flutter:android_abis`.
    narrow_debug = not aot
    abis = list(abis or v["ndk_abi_filters"] or [])
    if aot and application:
        missing = [a for a in abis if a not in _DART_ABIS]
        if missing or not abis:
            fail(("android_model: variant `%s` is a %s build, whose Dart program is an AOT library per ABI, and these rules build " +
                  "that library for %s only (the model asks for %s). Set `abis = %s` on `%s`.") % (
                variant,
                mode,
                ", ".join(_DART_ABIS),
                ", ".join(abis) or "every ABI",
                repr([a for a in abis if a in _DART_ABIS] or _DART_ABIS),
                name,
            ))
    page_size_check = page_size_level(page_size_check, mode, int(v.get("target_sdk") or v["min_sdk"]))
    if split_per_abi and not abis:
        fail("android_model: `split_per_abi` needs the ABIs: set `abis` on `%s` (the model has no ndk.abiFilters)" % name)

    dart_abis = _dart_abis(abis) if application else []
    empty_target = None
    if narrow_debug:
        rdf_native_part_group(name = name + "_abi_empty", srcs = [], **t)
        empty_target = ":" + name + "_abi_empty"
    first_bundle = (
        _select_first_bundle(name, dart_abis, native.alias, tags = tags) if (narrow_debug and len(dart_abis) > 1) else (":%s_bundle_%s" % (name, dart_abis[0].replace("-", "_")) if dart_abis else None)
    )
    version = _app_version(name, v, model, info, hub, first_bundle, abis, split_per_abi, r, t)

    # The pin must describe these files and these plugins: a build with other Gradle files, or whose
    # lock has other plugins with an Android side or other versions of them, fails. The rest of the
    # lock (packages that are Dart only) is not the Android side's business.
    plugin_list = None
    if application and "android_plugins" in model:
        rdf_output_group(name = name + "_pin_plugins_bundle", src = first_bundle, group = "android_plugins", optional = True, **t)
        plugin_list = ":" + name + "_pin_plugins_bundle"
    rdf_pin_check(
        name = name + "_pin_check",
        check_plugins = "android_plugins" in model,
        plugins = model.get("android_plugins") or [],
        packages = model.get("lock_packages") or [],
        records_packages = "lock_packages" in model,
        plugin_list = plugin_list,
        inputs = model["inputs"],
        # The sha256 of each directory's list of files: a file added there makes the pin stale.
        input_dirs = model.get("input_dirs", {}),
        jar_dirs = model.get("jar_dirs", {}),
        # Each with its hash or `absent`: a file that appears makes the pin stale too. A glob sees it.
        optional_inputs = model.get("optional_inputs", {}),
        # Files and folders above the app, by their path in the workspace, read where the hub links them.
        workspace_inputs = model.get("workspace_inputs", {}),
        workspace_input_dirs = model.get("workspace_input_dirs", {}),
        workspace_jar_dirs = model.get("workspace_jar_dirs", {}),
        workspace_srcs = [hub + "pin_workspace_inputs"],
        # The Gradle files of the workspace's library projects are read where the hub links them.
        srcs = _pin_files(model, True) + [hub + "pin_inputs", hub + "pin_optional_inputs"],
        hub_prefix = _path("app:", False, info),
        model = info["model_label"],
        pin_command = info["pin_command"],
        tool = hub + "tool",
        **t
    )

    runtime = _classpath(model, v, "runtime")
    rt_artifacts = [e[1] for e in runtime if e[0] == "a"]
    rt_projects = [(e[1], e[2]) for e in runtime if e[0] == "p"]

    # AARs of this build (a Flutter module in a native host app), taken apart.
    aar_manifests = []
    aar_classes = []
    aar_parts = []
    engine_mode = engine_mode_of(rt_artifacts)
    for i, aar in enumerate(aars):
        parts = "%s_aar%d" % (name, i)
        rdf_aar_parts(name = parts, aar = aar, engine_mode = engine_mode, flutter_mode = engine_mode or mode, tool = hub + "tool", **t)
        for group in ("manifest", "classes", "part"):
            rdf_output_group(name = "%s_%s" % (parts, group), src = ":" + parts, group = group, **t)
        aar_manifests.append(":%s_manifest" % parts)
        aar_classes.append(":%s_classes" % parts)
        aar_parts.append(":%s_part" % parts)

    # CMake builds of listed projects, one action per project and ABI.
    cmake_abis = abis or _ANDROID_ABIS
    cmake_srcs_by_abi = {}
    cmake_origins_by_abi = {}
    if cmake_build:
        cmake_targets = []
        for q, qv in [(app_path, variant)] + reached:
            if q not in cmake_build:
                continue
            project = model["projects"][q]
            pv = project["variants"][qv]
            enb = pv.get("external_native_build") or {}
            req = enb.get("cmake_version") or (project.get("external_native_build") or {}).get("cmake_version") or "3.22.1"
            san = _san_ver(req)
            abi_filters = enb.get("abi_filters") or pv.get("ndk_abi_filters") or []
            proj_abis = [a for a in cmake_abis if not abi_filters or a in abi_filters]
            stem = project_target(q, qv)
            if _is_local(project):
                _cmake_project_files(name + "_" + stem, project, project["external_native_build"]["cmake"], info, local = True, tag_kw = t, filegroup_fn = r.native.filegroup)
                srcs_label = ":%s_%s_cmake_srcs" % (name, stem)
                lists_label = ":%s_%s_cmake_lists" % (name, stem)
            else:
                srcs_label = hub + stem + "_cmake_srcs"
                lists_label = hub + stem + "_cmake_lists"
            for abi in proj_abis:
                tname = "%s_%s_cmake_%s" % (name, stem, abi.replace("-", "_"))
                rdf_cmake(
                    name = tname,
                    abi = abi,
                    arguments = enb.get("arguments") or [],
                    build_type = _cmake_build_type(pv, enb),
                    c_flags = enb.get("c_flags") or [],
                    cmake = hub + "cmake_bin_" + san,
                    cmake_files = [hub + "cmake_files_" + san],
                    cmake_lists = lists_label,
                    cmake_version = req,
                    cpp_flags = enb.get("cpp_flags") or [],
                    ndk_files = [hub + "ndk_cmake_files"],
                    ninja = hub + "ninja_bin_" + san,
                    platform = _cmake_platform(pv, enb),
                    prefab = bool(project["build_features"].get("prefab") or enb.get("prefab")),
                    project = q,
                    srcs = [srcs_label],
                    stl = enb.get("stl") or "c++_static",
                    targets = enb.get("targets") or [],
                    tool = hub + "tool",
                    toolchain = hub + "ndk_toolchain",
                    visibility = visibility,
                    **t
                )
                cmake_srcs_by_abi.setdefault(abi, []).append(":" + tname)
                cmake_origins_by_abi.setdefault(abi, []).append("Gradle project %s (cmake_build)" % q)

                # A debug build narrowed by `--@rules_flutter//flutter:android_abis` builds only those ABIs.
                if narrow_debug:
                    cmake_targets.append(_select_abi_target(tname + "_sel", abi, ":" + tname, empty_target, native.alias, tags = tags))
                else:
                    cmake_targets.append(":" + tname)
        if cmake_targets:
            native.filegroup(name = name + "_cmake", srcs = cmake_targets, visibility = visibility, **t)

    # The projects Gradle itself builds (the escape hatch).
    asset_trees = {}
    gradle_abis = abis or _ANDROID_ABIS
    for q, qv in reached:
        project = model["projects"][q]
        if project.get("gradle_fallback"):
            # buildifier: disable=print
            print("android_model: project %s is built by Gradle itself (gradle_fallback of %s)" % (q, info["pin_command"]))
            target = label_of(q, qv)[1:]
            _gradle_project(
                target,
                q,
                qv,
                model,
                hub,
                (native.package_name() + "/android").lstrip("/"),
                [v],
                _pin_files(model, False) + [hub + "pin_inputs", hub + "pin_workspace_inputs", info["model_label"]],
                gradle_abis,
            )
            asset_trees[":" + target + "_assets_files"] = "assets"

    # What is packaged: the whole app, and with `split_per_abi` one APK per ABI, whose version code
    # is Flutter's (`1000 * n` above the app's). Each has its own manifest and so its own linked
    # resources.
    outputs = [struct(suffix = "", abis = abis, version_offset = 0)]
    if split_per_abi:
        for abi in abis:
            outputs.append(struct(
                suffix = "_" + abi.replace("-", "_"),
                abis = [abi],
                version_offset = _ABI_VERSION_CODE[abi] * 1000,
            ))

    # Manifest and linked resources, per output.
    legacy_jni = v["packaging"].get("jni_use_legacy")
    if legacy_jni == None:
        legacy_jni = min_sdk < 23
    no_compress = v.get("no_compress", p.get("no_compress") or [])
    locale_filters = v.get("locale_filters") or []
    compiled = []
    for e in reversed(runtime):
        # Dependencies first, the app last, so that the app wins.
        if e[0] == "p":
            compiled.append(label_of(e[1], e[2]) + "_res")
        elif e[0] == "a" and arts[e[1]].get("aar") and arts[e[1]]["aar"]["res"]:
            compiled.append(hub + artifact_target(e[1]) + "_res")
    compiled.append(":" + name + "_project_res")
    for o in outputs:
        properties = {
            "MIN_SDK_VERSION": str(v["min_sdk"]),
            "PACKAGE": v["application_id"],
            "TARGET_SDK_VERSION": str(v["target_sdk"]),
        }
        if v.get("max_sdk") != None:
            properties["MAX_SDK_VERSION"] = str(v["max_sdk"])

        # As AGP: said both ways (`true` with legacy packaging, where the libraries are compressed).
        properties["EXTRACT_NATIVE_LIBS"] = "true" if legacy_jni else "false"
        rdf_manifest_merge(
            name = name + o.suffix + "_manifest",
            main = ":" + name + "_project_manifest",
            overlays = [":" + name + "_project_manifest_overlays"],
            libs = [
                (label_of(e[1], e[2]) if e[0] == "p" else hub + artifact_target(e[1])) + "_manifest"
                for e in runtime
                if e[0] == "p" or (e[0] == "a" and arts[e[1]].get("aar"))
            ] + aar_manifests,
            properties = properties,
            version = version,
            version_code_offset = o.version_offset,
            placeholders = v["manifest_placeholders"],
            placeholder_overrides = manifest_values,
            namespace = v["namespace"],
            # The features AGP's ProcessApplicationManifest passes for an application.
            merger_features = ["REMOVE_TOOLS_DECLARATIONS"] + (["DEBUGGABLE"] if debuggable else []),
            tool = hub + "tool",
            **t
        )
        rdf_aapt2_link(
            # With resource shrinking the link is to the proto format, which R8 shrinks.
            name = name + o.suffix + ("_res_linked" if not debuggable else "_res"),
            manifest = ":" + name + o.suffix + "_manifest",
            compiled = compiled,
            android_jar = sdk_jar,
            min_sdk_version = str(v["min_sdk"]),
            target_sdk_version = str(v["target_sdk"]),
            no_compress = no_compress,
            locale_filters = locale_filters,
            proto = shrink_resources,
            aapt2 = hub + "aapt2",
            **t
        )
    linked = name + ("_res_linked" if not debuggable else "_res")
    rdf_output_group(name = name + "_rtxt", src = ":" + linked, group = "rtxt", **t)

    # R classes: one per library from that library's own symbols, and the app's own, with final ids.
    r_deps = {}
    r_empty = []
    for e in runtime:
        if e[0] == "a":
            aar = arts[e[1]].get("aar")
            if aar and aar.get("namespace"):
                if aar["r_txt"]:
                    r_deps[hub + artifact_target(e[1]) + "_rtxt"] = aar["namespace"]
                elif aar["namespace"] not in r_empty:
                    r_empty.append(aar["namespace"])
        elif e[0] == "p":
            q = model["projects"][e[1]]
            qv = q["variants"][e[2]]
            if _res_dirs(q, qv):
                r_deps[label_of(e[1], e[2]) + "_symbols"] = qv["namespace"]
            elif qv["namespace"] not in r_empty:
                r_empty.append(qv["namespace"])
    rdf_r_jar(
        name = name + "_r",
        mode = "app",
        package = v["namespace"],
        rtxt = ":" + name + "_rtxt",
        local = ":" + name + "_project_symbols",
        deps = r_deps,
        empty_packages = [e for e in r_empty if e not in r_deps.values()],
        final_ids = p.get("non_final_res_ids") == False,
        tool = hub + "tool",
        **t
    )

    # The app's own code. The plugin registrant is the one the Flutter tool wrote when the model was
    # pinned, without the plugins this variant does not build (`_registrant`); a copy in the source
    # tree (not checked in by a stock project) is left out.
    generated = []
    for rel, text in (model.get("generated_sources") or {}).items():
        if rel.endswith("/GeneratedPluginRegistrant.java"):
            text = _registrant(text, model, v)
        gen = "%s_src_%d" % (name, len(generated))
        write_file(name = gen, out = "%s_gen/%s" % (name, rel), content = text.split("\n"), **t)
        generated.append(":" + gen)
    _project(
        name + "_project",
        app_path,
        p,
        v,
        model,
        info,
        hub,
        label_of,
        [v],
        extra_srcs = generated,
        extra_deps = [":" + name + "_r"],
        exclude = ["**/" + rel for rel in (model.get("generated_sources") or {}).keys()],
        internal = True,
        tags = tags,
        version = version,
        extra_res = _crashlytics_res(name, v, t, r),
    )

    packaging = v["packaging"]
    ext_jars = [hub + artifact_target(a) + "_jar" for a in rt_artifacts if _has_jar(arts[a])] + aar_classes
    project_libs = [label_of(q, qv) for q, qv in rt_projects]
    dex_store = packaging.get("dex_use_legacy") == False
    desugared = []
    java_resources = dict(java_resource_deps = [":" + name + "_project"] + project_libs, java_resource_jars = ext_jars)
    res_of = {}  # output suffix to the resources its APK carries

    # Baseline profiles of the app, its library projects and the AARs: a release build carries them
    # compiled, in `assets/dexopt/`.
    profiles = []
    if not debuggable:
        if v["sources"].get("baseline_profiles"):
            profiles.append(":" + name + "_project_profiles")
        for e in runtime:
            # A project Gradle builds may have a profile in its AAR that the model does not list.
            if e[0] == "p" and (model["projects"][e[1]]["variants"][e[2]]["sources"].get("baseline_profiles") or model["projects"][e[1]].get("gradle_fallback")):
                profiles.append(label_of(e[1], e[2]) + "_profiles")
            elif e[0] == "a" and arts[e[1]].get("aar") and arts[e[1]]["aar"].get("baseline_prof"):
                profiles.append(hub + artifact_target(e[1]) + "_profile")
    final_profiles = profiles  # the rules in the names of the final dex

    # Set by the dex branch below (a build that is not minified), which the split packaging of a
    # debuggable build reads. A debuggable build is never minified here: `minifyEnabled` on a
    # debuggable build type is refused above (`_problems`), so the two branches cannot both miss.
    agp = (model.get("tools") or {}).get("agp") or ""
    use_global_synthetics = (not minified) and mode in ("debug", "profile") and agp_at_least(agp, 9, 3)
    global_synthetics = []
    ext, libs, app_dex, r_dex, merge = None, None, None, None, None
    if minified:
        # A release build: the whole program through R8, as AGP's R8 task runs it.
        rules = []
        written = {}
        for i, f in enumerate(v.get("proguard_files") or []):
            if f.startswith("text:"):
                # AGP's default file and the Flutter tool's own rules: the pin carries their text.
                # AGP can list one of them twice: it is written once, and its target is reused.
                key = f[len("text:"):]
                if key not in written:
                    write_file(name = "%s_rules_%d" % (name, i), out = "%s_gen/rules/%s" % (name, key), content = model["proguard_texts"][key].split("\n"), **t)
                    written[key] = ":%s_rules_%d" % (name, i)
                rules.append(written[key])
            else:
                rules.append(_path(f, True, info))

        # AGP can name one file twice (a build type's file that the variant lists again).
        rules = {r: True for r in rules}.keys()
        rules += [label_of(q, qv) + "_consumer_rules" for q, qv in rt_projects]
        rules += [hub + artifact_target(a) + "_rules" for a in rt_artifacts if arts[a].get("aar") and arts[a]["aar"].get("proguard")]
        compile_only = [a for a in _artifacts(model, v, "compile") if a not in rt_artifacts and _has_jar(arts[a])]
        resource_files = [":" + name + "_project_res_files"]
        for e in runtime:
            if e[0] == "p":
                resource_files.append(label_of(e[1], e[2]) + "_res_files")
            elif e[0] == "a" and arts[e[1]].get("aar") and arts[e[1]]["aar"]["res"]:
                resource_files.append(hub + artifact_target(e[1]) + "_res_files")
        rdf_r8(
            name = name + "_r8",
            deps = [":" + name + "_project", ":" + name + "_r"] + project_libs,
            jars = ext_jars,
            # A jar's own rules apply; an AAR's are its proguard.txt. The classes of a project Gradle
            # builds hold the rules of the jars its AAR bundles (`libs/`), as their own jars would.
            rules_jars = [hub + artifact_target(a) + "_jar" for a in rt_artifacts if _has_jar(arts[a]) and not arts[a].get("aar")] +
                         [label_of(q, qv) for q, qv in rt_projects if model["projects"][q].get("gradle_fallback")],
            classpath = [hub + artifact_target(a) + "_jar" for a in compile_only],
            libraries = [_boot(hub, p)],
            configs = rules,
            min_sdk = min_sdk,
            full_mode = r8_flags.get("full_mode") != False,
            strict_keep_rules = r8_flags.get("strict_full_mode_for_keep_rules") != False,
            desugared_lib_config = (hub + "desugar_config") if v.get("core_library_desugaring") else None,
            resources = [":" + name + o.suffix + "_res_linked" for o in outputs] if shrink_resources else [],
            resource_files = resource_files if shrink_resources else [],
            excludes = packaging["excludes"],
            pick_firsts = packaging["pick_firsts"],
            merges = packaging["merges"],
            profiles = profiles,
            tool = hub + "tool",
            **(java_resources | t)
        )
        if profiles:
            # R8 rewrote the rules to the names it gave.
            rdf_output_group(name = name + "_r8_profile", src = ":" + name + "_r8", group = "profile", **t)
            rdf_output_group(name = name + "_merged_profile", src = ":" + name + "_r8", group = "merged_profile", **t)
            final_profiles = [":" + name + "_r8_profile"]
        rdf_output_group(name = name + "_r8_java_res", src = ":" + name + "_r8", group = "java_res", **t)
        rdf_output_group(name = name + "_r8_metadata", src = ":" + name + "_r8", group = "metadata", **t)
        rdf_output_group(name = name + "_r8_mapping", src = ":" + name + "_r8", group = "mapping", **t)
        mapping = ":" + name + "_r8_mapping"
        dex = [":" + name + "_r8"]
        if v.get("core_library_desugaring"):
            # The desugared library, shrunk to what the app's final dex uses.
            rdf_l8(
                name = name + "_desugared_lib_dex",
                jars = [hub + artifact_target(a) + "_jar" for a in _artifacts(model, v, "core_library_desugaring")],
                min_sdk = min_sdk,
                debuggable = False,
                store = dex_store,
                desugared_lib_config = hub + "desugar_config",
                android_jar = sdk_jar,
                libraries = [hub + "platform_" + p["compile_sdk"]],
                app_dex = [":" + name + "_r8"],
                mapping = ":" + name + "_r8_mapping",
                profile = (":" + name + "_merged_profile") if profiles else None,
                tool = hub + "tool",
                **t
            )
            desugared = [":" + name + "_desugared_lib_dex"]
            rdf_output_group(name = name + "_l8_mapping", src = ":" + name + "_desugared_lib_dex", group = "mapping", **t)
            mapping = ":" + name + "_l8_mapping"
            if profiles:
                rdf_output_group(name = name + "_l8_profile", src = ":" + name + "_desugared_lib_dex", group = "profile", **t)
                final_profiles.append(":" + name + "_l8_profile")

        # `name_mapping`: the file that retraces a stack trace of this build (upload it with the app).
        native.filegroup(name = name + "_mapping", srcs = [mapping], visibility = visibility, **t)

        # R8 rewrote the Java resources (service files follow renamed classes): they are packaged
        # as R8 left them.
        java_resources = dict(java_resource_jars = [":" + name + "_r8_java_res"])
        for i, o in enumerate(outputs):
            if shrink_resources:
                rdf_output_group(name = name + o.suffix + "_res_shrunk", src = ":" + name + "_r8", group = "resources_%d" % i, **t)
            rdf_res_finish(
                name = name + o.suffix + "_res",
                src = ":" + name + o.suffix + ("_res_shrunk" if shrink_resources else "_res_linked"),
                convert = shrink_resources,
                aapt2 = hub + "aapt2",
                **t
            )
            res_of[o.suffix] = _crashlytics_patch(v, ":" + name + o.suffix + "_res", ":" + name + "_mapping", hub, t, r)
    else:
        # Dex, AGP's second step: one merge per scope (Maven libraries, plugin projects, the app).
        rdf_dex(
            name = name + "_r_dex",
            deps = [":" + name + "_r"],
            min_sdk = min_sdk,
            debuggable = debuggable,
            store = dex_store,
            android_jar = sdk_jar,
            tool = hub + "tool",
            **t
        )
        ext = [hub + artifact_target(a) + "_dex_" + config for a in rt_artifacts if _has_jar(arts[a])]
        for i, classes in enumerate(aar_classes):
            rdf_dex(
                name = "%s_aar%d_dex" % (name, i),
                jars = [classes],
                min_sdk = min_sdk,
                debuggable = debuggable,
                store = dex_store,
                desugared_lib_config = (hub + "desugar_config") if v.get("core_library_desugaring") else None,
                classpath = [hub + "ext_jars_" + config] if _needs_classpath(v) else [],
                with_platform = _needs_platform(v),
                android_jar = sdk_jar,
                tool = hub + "tool",
                **t
            )
            ext.append(":%s_aar%d_dex" % (name, i))
        libs = [label_of(q, qv) + "_dex_" + config for q, qv in rt_projects]
        app_dex = ":%s_project_dex_%s" % (name, config)
        r_dex = ":" + name + "_r_dex"
        merge = dict(
            min_sdk = min_sdk,
            debuggable = debuggable,
            store = dex_store,
            android_jar = sdk_jar,
            tool = hub + "tool",
            **t
        )
        if use_global_synthetics:
            rdf_global_synthetics(
                name = name + "_global_synthetics",
                android_jar = sdk_jar,
                min_sdk = min_sdk,
                tool = hub + "tool",
                **t
            )
            global_synthetics = [":" + name + "_global_synthetics"]
        rdf_dex_merge(name = name + "_dex_ext", archives = ext, **merge)
        rdf_dex_merge(name = name + "_dex_libs", archives = libs, **merge)
        rdf_dex_merge(
            name = name + "_dex_project",
            archives = [app_dex, r_dex],
            globals = [] if use_global_synthetics else ext + libs + [app_dex, r_dex],
            **merge
        )
        desugared = [hub + "desugared_lib_dex_" + config] if v.get("core_library_desugaring") else []
        dex = [":" + name + "_dex_project", ":" + name + "_dex_libs", ":" + name + "_dex_ext"]
        for o in outputs:
            if debuggable:
                res_of[o.suffix] = ":" + name + o.suffix + "_res"
            else:
                # A release build without shrinking: the resources optimized as AGP's optimizeResources does.
                rdf_res_finish(name = name + o.suffix + "_res", src = ":" + name + o.suffix + "_res_linked", convert = False, aapt2 = hub + "aapt2", **t)
                res_of[o.suffix] = ":" + name + o.suffix + "_res"

    _crashlytics_id(name, v, ":" + name + "_mapping", hub, visibility, t, r)

    # Native libraries, per ABI: of the AARs, the plugin projects and the app, and the Dart side's
    # (the AOT library of a profile or release build as libapp.so, FFI libraries, code assets).
    # Each with where it comes from, for the 16 KB page check.
    native_srcs = [hub + artifact_target(a) + "_native" for a in rt_artifacts if _has_native(arts[a])]
    native_origins = [arts[a]["coordinate"] for a in rt_artifacts if _has_native(arts[a])]
    native_srcs += [label_of(q, qv) + "_native" for q, qv in rt_projects] + [":" + name + "_project_native"]
    native_origins += ["Gradle project " + q for q, _ in rt_projects] + ["Gradle project " + app_path]
    native_of = {}
    native_parts = []

    # What the app bundle keeps of the native libraries before they are stripped, as AGP does
    # (`ndk.debugSymbolLevel`; by default the symbol tables of a build that is not debuggable).
    bundle_options = v.get("bundle") or {}
    symbol_level = bundle_options.get("native_debug_symbols")
    symbols = {"symbols": symbol_level, "objcopy": hub + "llvm_objcopy"} if symbol_level in ("symbol_table", "full") else {}
    keep_debug_symbols = packaging.get("jni_keep_debug_symbols") or []
    native_opts = symbols | ({"keep_debug_symbols": keep_debug_symbols} if keep_debug_symbols else {})
    symbol_parts = []
    symbol_parts_by_abi = {}
    if narrow_debug and not abis:
        rdf_native_libs(name = name + "_native", srcs = native_srcs, origins = native_origins, abis = [], strip = hub + "llvm_strip", tool = hub + "tool", **(native_opts | t))
        native_of[""] = [":" + name + "_native"]
        native_parts.append(":" + name + "_native")
        symbol_parts.append(name + "_native")
        for abi in _ANDROID_ABIS:
            target = name + "_native_" + abi.replace("-", "_")
            rdf_native_libs(name = target, srcs = native_srcs, origins = native_origins, abis = [abi], strip = hub + "llvm_strip", tool = hub + "tool", **(native_opts | t))
            native_of[abi] = [":" + target]
            symbol_parts_by_abi[abi] = symbol_parts_by_abi.get(abi, []) + [target]
    else:
        for abi in abis or [""]:
            target = name + "_native" + ("_" + abi.replace("-", "_") if abi else "")
            rdf_native_libs(name = target, srcs = native_srcs, origins = native_origins, abis = [abi] if abi else [], strip = hub + "llvm_strip", tool = hub + "tool", **(native_opts | t))
            native_of[abi] = [":" + target]
            native_parts.append(":" + target)
            symbol_parts.append(target)
            if abi:
                symbol_parts_by_abi[abi] = symbol_parts_by_abi.get(abi, []) + [target]
    dart_zip = []
    dart_files = {}
    dart_kernel = {}
    dart_kernel_zip = []
    dart_payload = False
    native_dir_parts = []
    dart_native_of = {}
    dart_native_dir_of = {}
    if application:
        app_label = str(native.package_relative_label(application)).replace("@@//", "//", 1)
        for abi in dart_abis:
            bundle = "%s_bundle_%s" % (name, abi.replace("-", "_"))
            flutter_android_variant_bundle(
                name = bundle,
                application = application,
                android_abi = abi,
                # The variant's flavor and the application's must agree; the warning of a flavored
                # application with a variant without flavors is printed by the first ABI's bundle alone.
                variant = variant,
                variant_flavor = variant_flavor(v),
                flavor_warning = abi == dart_abis[0],
                flutter_mode = mode,
                engine_revision = _engine_revision(rt_artifacts),
                # The AOT library keeps its symbols for the bundle, as in a stock build; it is stripped below.
                native_debug_symbols = aot and bool(symbols),
                # Narrow the shared AOT kernel's native-assets mappings to the ABIs this app builds.
                android_aot_abis = dart_abis if (aot and list(dart_abis) != list(_DART_ABIS)) else [],
                **t
            )
            rdf_output_group(name = bundle + "_native", src = ":" + bundle, group = "plugin_native_libs", **t)
            rdf_native_libs(
                name = bundle + "_native_stripped",
                srcs = [":" + bundle + "_native"],
                origins = ["%s (native libraries of the Dart side)" % app_label],
                abi = abi,
                min_sdk = min_sdk,
                above_min_sdk = native_above_min_sdk,
                strip = hub + "llvm_strip",
                tool = hub + "tool",
                **(native_opts | t)
            )
            dart_libs = [":" + bundle + "_native_stripped"]
            symbol_parts.append(bundle + "_native_stripped")
            symbol_parts_by_abi[abi] = symbol_parts_by_abi.get(abi, []) + [bundle + "_native_stripped"]

            # The libraries of build hooks: a directory per ABI, listed when it is built.
            rdf_output_group(name = bundle + "_native_dirs", src = ":" + bundle, group = "native_lib_dirs", **t)
            rdf_native_dir(
                name = bundle + "_native_dir",
                srcs = [":" + bundle + "_native_dirs"],
                origins = ["%s (code assets of build hooks)" % app_label],
                abi = abi,
                min_sdk = min_sdk,
                above_min_sdk = native_above_min_sdk,
                strip = hub + "llvm_strip",
                tool = hub + "tool",
                **(native_opts | t)
            )
            native_dir_parts.append(":" + bundle + "_native_dir")
            dart_native_dir_of[abi] = [":" + bundle + "_native_dir"]
            symbol_parts.append(bundle + "_native_dir")
            symbol_parts_by_abi[abi] = symbol_parts_by_abi.get(abi, []) + [bundle + "_native_dir"]
            for group in ("debug_info", "obfuscation_map"):
                rdf_output_group(name = "%s_%s" % (bundle, group), src = ":" + bundle, group = group, optional = True, **t)
            if aot:
                rdf_output_group(name = bundle + "_aot", src = ":" + bundle, group = "aot", **t)
                rdf_native_libs(
                    name = bundle + "_libapp",
                    srcs = [":" + bundle + "_aot"],
                    origins = ["%s (the Dart AOT library)" % app_label],
                    abi = abi,
                    rename = "libapp.so",
                    strip = hub + "llvm_strip",
                    tool = hub + "tool",
                    **(native_opts | t)
                )
                dart_libs.append(":" + bundle + "_libapp")
                symbol_parts.append(bundle + "_libapp")
            dart_native_of[abi] = dart_libs
            if not narrow_debug:
                native_of[abi if abis else ""] = native_of.get(abi if abis else "", []) + dart_libs
                native_parts += dart_libs

        # `name_symbols`: what `--split-debug-info` and `--obfuscate` write beside a stock build, the
        # `.symbols` file of each ABI (output group `debug_info`) and the obfuscation map (output group
        # `obfuscation_map`), from `split_debug_info` and `obfuscate` of the application. Empty in a
        # debug build and when the application sets neither. Keep it with the release.
        rdf_app_symbols(
            name = name + "_symbols",
            debug_info = [":%s_bundle_%s_debug_info" % (name, a.replace("-", "_")) for a in dart_abis] if aot else [],
            obfuscation_map = [":%s_bundle_%s_obfuscation_map" % (name, a.replace("-", "_")) for a in dart_abis] if aot else [],
            visibility = visibility,
            **t
        )

        # The payload is the first ABI's, but its native-assets manifest lists that build's target only
        # (`android_arm`); the app's lists the targets of every ABI it ships, as a stock build writes it.
        files = {}

        # The application's assets, without what a debug build adds (the kernel and snapshots, below).
        rdf_output_group(name = name + "_app_flutter_assets", src = first_bundle, group = "app_flutter_assets", **t)
        if len(dart_abis) > 1:
            if narrow_debug:
                assets = []
                for abi in dart_abis:
                    ident = abi.replace("-", "_")
                    group_target = "%s_app_flutter_assets_%s" % (name, ident)
                    rdf_output_group(name = group_target, src = ":%s_bundle_%s" % (name, ident), group = "app_flutter_assets", **t)
                    assets.append(_select_abi_target("%s_app_flutter_assets_sel_%s" % (name, ident), abi, ":" + group_target, empty_target, native.alias, tags = tags))
            else:
                assets = []
                for abi in dart_abis:
                    manifest = "%s_native_assets_manifest_%s" % (name, abi.replace("-", "_"))
                    rdf_output_group(name = manifest, src = ":%s_bundle_%s" % (name, abi.replace("-", "_")), group = "native_assets_manifest", **t)
                    assets.append(":" + manifest)
            rdf_native_assets(name = name + "_native_assets_manifest", assets = assets, tool = hub + "tool", **t)
            files = {":" + name + "_native_assets_manifest": "assets/flutter_assets/NativeAssetsManifest.json"}
        snapshots = {}
        if not aot:
            for g in ("kernel_blob", "seed_kernel", "vm_snapshot", "isolate_snapshot"):
                rdf_output_group(name = "%s_debug_%s" % (name, g), src = first_bundle, group = "debug_" + g, optional = g == "seed_kernel", **t)
            snapshots = {
                ":" + name + "_debug_vm_snapshot": "assets/flutter_assets/vm_snapshot_data",
                ":" + name + "_debug_isolate_snapshot": "assets/flutter_assets/isolate_snapshot_data",
            }
            dart_files = files
            dart_payload = True

            # The one file of the assets that a Dart edit changes. The APK stores it from where it is, so the
            # zip part of the rest stays as it was; the app bundle takes it as a zip part of its own.
            dart_kernel = {":" + name + "_debug_kernel_blob": "assets/flutter_assets/kernel_blob.bin"}
            rdf_zip_part(name = name + "_dart_kernel", files = dart_kernel, no_compress = no_compress, release = not debuggable, tool = hub + "tool", **t)
            dart_kernel_zip = [":" + name + "_dart_kernel"]
        rdf_zip_part(name = name + "_dart", trees = {":" + name + "_app_flutter_assets": "assets/flutter_assets"}, files = files | snapshots, no_compress = no_compress, release = not debuggable, tool = hub + "tool", **t)
        dart_zip = [":" + name + "_dart"]

    # The native libraries of the projects Gradle builds (gradle_fallback), from their AARs.
    fallback_jni = [q for q, _ in rt_projects if model["projects"][q].get("gradle_fallback")]
    gradle_native_dir_of = {}
    if fallback_jni:
        for abi in gradle_abis:
            part = "%s_gradle_native_dir_%s" % (name, abi.replace("-", "_"))
            rdf_native_dir(
                name = part,
                srcs = [label_of(q, qv) + "_jni_" + abi.replace("-", "_") for q, qv in rt_projects if q in fallback_jni],
                origins = ["Gradle project %s (gradle_fallback)" % q for q, _ in rt_projects if q in fallback_jni],
                abi = abi,
                strip = hub + "llvm_strip",
                tool = hub + "tool",
                **(native_opts | t)
            )
            native_dir_parts.append(":" + part)
            gradle_native_dir_of[abi] = [":" + part]
            symbol_parts.append(part)
            symbol_parts_by_abi.setdefault(abi, []).append(part)

    # Native libraries built by CMake actions (`cmake_build`), per ABI.
    cmake_native_dir_of = {}
    for abi in cmake_abis:
        if abi not in cmake_srcs_by_abi:
            continue
        part = "%s_cmake_native_dir_%s" % (name, abi.replace("-", "_"))
        rdf_native_dir(
            name = part,
            srcs = cmake_srcs_by_abi[abi],
            origins = cmake_origins_by_abi[abi],
            abi = abi,
            jni_pick_firsts = packaging["jni_pick_firsts"],
            strip = hub + "llvm_strip",
            tool = hub + "tool",
            **(native_opts | t)
        )
        native_dir_parts.append(":" + part)
        cmake_native_dir_of[abi] = [":" + part]
        symbol_parts.append(part)
        symbol_parts_by_abi.setdefault(abi, []).append(part)

    # Debug ABI narrowing: select only the active ABIs' native library and code-asset targets so
    # unselected ABIs never enter the configured action graph.
    debug_allowed_abis = abis or (_DART_ABIS if application else _ANDROID_ABIS)
    selected_native_all = []
    selected_dirs_all = []
    if narrow_debug:
        if abis:
            for abi in abis:
                ident = abi.replace("-", "_")
                abi_libs = native_of.get(abi, []) + dart_native_of.get(abi, [])
                if abi_libs:
                    selected_native_all.append(_select_abi_target(name + "_sel_native_" + ident, abi, _wrap_group(name + "_all_native_" + ident, abi_libs, rdf_native_part_group, tags = tags), empty_target, native.alias, tags = tags))
                abi_dirs = dart_native_dir_of.get(abi, []) + gradle_native_dir_of.get(abi, []) + cmake_native_dir_of.get(abi, [])
                if abi_dirs:
                    selected_dirs_all.append(_select_abi_target(name + "_sel_dirs_" + ident, abi, _wrap_group(name + "_all_dirs_" + ident, abi_dirs, rdf_native_part_group, tags = tags), empty_target, native.alias, tags = tags))
        else:
            all_dart_libs = [lib for a in dart_abis for lib in dart_native_of.get(a, [])]
            unfiltered_libs = native_of.get("", []) + all_dart_libs
            if unfiltered_libs:
                native.alias(
                    name = name + "_sel_native_unfiltered",
                    actual = select({
                        _ANDROID_ABI_ANY: empty_target,
                        "//conditions:default": _wrap_group(name + "_all_native_unfiltered", unfiltered_libs, rdf_native_part_group, tags = tags),
                    }),
                    **t
                )
                selected_native_all.append(":" + name + "_sel_native_unfiltered")
            if native_dir_parts:
                native.alias(
                    name = name + "_sel_dirs_unfiltered",
                    actual = select({
                        _ANDROID_ABI_ANY: empty_target,
                        "//conditions:default": _wrap_group(name + "_all_dirs_unfiltered", native_dir_parts, rdf_native_part_group, tags = tags),
                    }),
                    **t
                )
                selected_dirs_all.append(":" + name + "_sel_dirs_unfiltered")
            for abi in _ANDROID_ABIS:
                ident = abi.replace("-", "_")
                abi_libs = native_of.get(abi, []) + dart_native_of.get(abi, [])
                if abi_libs:
                    selected_native_all.append(_select_abi_when_explicit(name + "_sel_native_" + ident, abi, _wrap_group(name + "_all_native_" + ident, abi_libs, rdf_native_part_group, tags = tags), empty_target, native.alias, tags = tags))
                abi_dirs = dart_native_dir_of.get(abi, []) + gradle_native_dir_of.get(abi, []) + cmake_native_dir_of.get(abi, [])
                if abi_dirs:
                    selected_dirs_all.append(_select_abi_when_explicit(name + "_sel_dirs_" + ident, abi, _wrap_group(name + "_all_dirs_" + ident, abi_dirs, rdf_native_part_group, tags = tags), empty_target, native.alias, tags = tags))

    # The 16 KB page check of every native library the app packages: one message for all of them.
    validations = [":" + name + "_pin_check"]
    if page_size_check != "off":
        rdf_page_size_check(
            name = name + "_page_size_check",
            natives = (selected_native_all + selected_dirs_all) if narrow_debug else (native_parts + native_dir_parts),
            zips = {p: "%s (an AAR of this build)" % str(native.package_relative_label(aar)).replace("@@//", "//", 1) for p, aar in zip(aar_parts, aars)},
            jni_excludes = packaging["jni_excludes"],
            level = page_size_check,
            tool = hub + "tool",
            **t
        )
        validations.append(":" + name + "_page_size_check")

    # Assets of the app, its library projects and the AARs.
    asset_srcs = [":" + name + "_project_assets"]
    asset_roots = _paths(v["sources"]["assets"], True, info)
    for e in runtime:
        if e[0] == "p":
            q = model["projects"][e[1]]
            if q.get("gradle_fallback"):
                continue
            asset_srcs.append(label_of(e[1], e[2]) + "_assets")
            asset_roots += _paths(q["variants"][e[2]]["sources"]["assets"], False, info)
        elif e[0] == "a" and arts[e[1]].get("aar") and arts[e[1]]["aar"]["assets"]:
            asset_srcs.append(hub + artifact_target(e[1]) + "_assets")
            if "aar/assets" not in asset_roots:
                asset_roots.append("aar/assets")
    app_label = ("//" + native.package_name() if native.package_name() else "//") + ":" + name
    signing_note = debug_signing_note(app_label, variant, v, signing)
    rdf_zip_part(
        name = name + "_assets",
        srcs = asset_srcs,
        roots = asset_roots,
        trees = asset_trees,
        ignored = v.get("ignored_assets") or DEFAULT_IGNORED_ASSETS,
        no_compress = no_compress,
        release = not debuggable,
        note = signing_note or "",
        tool = hub + "tool",
        **t
    )

    # The marker file AGP puts in every APK, with the same line ends on every host.
    write_file(
        name = name + "_app_metadata",
        out = name + "_gen/app-metadata.properties",
        content = ["appMetadataVersion=1.1", "androidGradlePluginVersion=" + model["tools"]["agp"], ""],
        newline = "unix",
        **t
    )

    # Signing. In `auto` mode, a debuggable build and a variant whose signing configuration is the
    # debug one (what the Flutter template writes) are signed here with the debug key; `debug`
    # always uses the debug key; `external` always builds unsigned with `_sign` and `_bundle_sign`
    # so the user's release key never enters an action.
    pin_signing = v.get("signing") or {}
    if signing == "debug":
        sign_here = True
    elif signing == "external":
        sign_here = False
    else:
        sign_here = debuggable or pin_signing.get("name") == "debug"

    def flag(n):
        return "" if pin_signing.get(n) == None else str(bool(pin_signing[n])).lower()

    if sign_here and debug_key == None:
        debug_key = _pinned_debug_key(name, pin_signing, info, hub, r, visibility, t)
    key_kwargs = {"debug_key": debug_key} if sign_here and debug_key != None else {}

    common = dict(
        min_sdk = min_sdk,
        dex_store = dex_store,
        native_compress = bool(legacy_jni),
        excludes = packaging["excludes"],
        pick_firsts = packaging["pick_firsts"],
        merges = packaging["merges"],
        jni_excludes = packaging["jni_excludes"],
        jni_pick_firsts = packaging["jni_pick_firsts"],
        no_compress = no_compress,
        validations = validations,
        release = not debuggable,
        signing = "debug" if sign_here else "none",
        v1_signing = flag("v1"),
        v2_signing = flag("v2"),
        v3_signing = flag("v3"),
        tool = hub + "tool",
        **(key_kwargs | t)
    )
    metadata = {":" + name + "_app_metadata": "META-INF/com/android/build/gradle/app-metadata.properties"}
    stored = {}
    if profiles:
        rdf_art_profile(name = name + "_art_profile", profiles = final_profiles, dex = dex + desugared + global_synthetics, tool = hub + "tool", **t)
        rdf_output_group(name = name + "_art_prof", src = ":" + name + "_art_profile", group = "prof", **t)
        rdf_output_group(name = name + "_art_profm", src = ":" + name + "_art_profile", group = "profm", **t)

        # Read by the installer through a file descriptor, so never compressed.
        stored = {":" + name + "_art_prof": "assets/dexopt/baseline.prof", ":" + name + "_art_profm": "assets/dexopt/baseline.profm"}

    # 1. The whole app as one APK, as `flutter build apk` gives; with `split_per_abi`, one per ABI.
    all_dart_bundles = [":" + name + "_bundle_" + a.replace("-", "_") for a in dart_abis] if application else []
    for o in outputs:
        if narrow_debug and not o.suffix:
            native_libs = selected_native_all
            out_dir_parts = selected_dirs_all
            out_debug_attrs = dict(check_debug_abis = True, debug_allowed_abis = debug_allowed_abis)
        elif narrow_debug:
            out_abi = o.abis[0]
            native_libs = native_of.get(out_abi, []) + dart_native_of.get(out_abi, [])
            out_dir_parts = dart_native_dir_of.get(out_abi, []) + gradle_native_dir_of.get(out_abi, []) + cmake_native_dir_of.get(out_abi, [])
            out_debug_attrs = dict(check_debug_abis = True, debug_allowed_abis = o.abis)
        else:
            native_libs = []
            for abi in o.abis or [""]:
                native_libs += native_of.get(abi, [])
            if not o.suffix:
                out_dir_parts = native_dir_parts
            else:
                out_dir_parts = [
                    part
                    for abi in o.abis
                    for part in dart_native_dir_of.get(abi, []) + gradle_native_dir_of.get(abi, []) + cmake_native_dir_of.get(abi, [])
                ]
            out_debug_attrs = {}
        apk_bundles = []
        if application and narrow_debug:
            apk_bundles = [first_bundle]
        elif application:
            apk_bundles = [":" + name + "_bundle_" + a.replace("-", "_") for a in (o.abis or dart_abis) if a in dart_abis]
            if not apk_bundles:
                apk_bundles = [all_dart_bundles[0]]
        apk_extra = {}
        if dart_payload and sign_here:
            seed_apk = name + "_apk" + o.suffix + "_seed"
            rdf_apk(
                name = seed_apk,
                entries = metadata,
                stored_entries = stored,
                stored_files = dart_files,
                stored_trees = {":" + name + "_app_flutter_assets": "assets/flutter_assets"},
                stored_overlays = {
                    ":" + name + "_debug_seed_kernel": "assets/flutter_assets/kernel_blob.bin",
                    ":" + name + "_debug_vm_snapshot": "assets/flutter_assets/vm_snapshot_data",
                    ":" + name + "_debug_isolate_snapshot": "assets/flutter_assets/isolate_snapshot_data",
                },
                resources = [res_of[o.suffix]],
                dex = dex + desugared + global_synthetics,
                native_libs = native_libs,
                zips = [":" + name + "_assets"] + aar_parts + out_dir_parts,
                abis = o.abis,
                **(common | java_resources | out_debug_attrs | t)
            )
            apk_extra["seed_apk"] = ":" + seed_apk
            apk_extra["seed_kernel"] = ":" + name + "_debug_seed_kernel"
        rdf_apk(
            name = name + "_apk" + o.suffix,
            application_id = v["application_id"],
            entries = metadata,
            stored_entries = stored,
            resources = [res_of[o.suffix]],
            dex = dex + desugared + global_synthetics,
            native_libs = native_libs,
            stored_files = dart_kernel,
            zips = dart_zip + [":" + name + "_assets"] + aar_parts + out_dir_parts,
            abis = o.abis,
            flutter_bundles = apk_bundles,
            flutter_mode = mode,
            visibility = visibility,
            **(common | java_resources | apk_extra | out_debug_attrs | t)
        )
    if narrow_debug:
        all_native = selected_native_all
        bundle_dir_parts = selected_dirs_all
        bundle_debug_attrs = dict(check_debug_abis = True, debug_allowed_abis = debug_allowed_abis)
    else:
        all_native = []
        for abi in abis or [""]:
            all_native += native_of.get(abi, [])
        bundle_dir_parts = native_dir_parts
        bundle_debug_attrs = {}

    # 1b. The app bundle, as `flutter build appbundle` gives: `name_bundle`. Its resources are in the
    #     proto format: the ones R8 shrank, or the linked ones.
    if shrink_resources:
        bundle_res = ":" + name + "_res_shrunk"
    else:
        rdf_aapt2_link(
            name = name + "_res_proto",
            manifest = ":" + name + "_manifest",
            compiled = compiled,
            android_jar = sdk_jar,
            min_sdk_version = str(v["min_sdk"]),
            target_sdk_version = str(v["target_sdk"]),
            no_compress = no_compress,
            locale_filters = locale_filters,
            proto = True,
            aapt2 = hub + "aapt2",
            **t
        )
        bundle_res = ":" + name + "_res_proto"
    bundle_res = _crashlytics_patch(v, bundle_res, ":" + name + "_mapping", hub, t, r)
    bundle_metadata = {":" + name + "_app_metadata": "com.android.tools.build.gradle/app-metadata.properties"}
    if minified:
        bundle_metadata[":" + name + "_mapping"] = "com.android.tools.build.obfuscation/proguard.map"
        bundle_metadata[":" + name + "_r8_metadata"] = "com.android.tools/r8.json"
    if profiles:
        bundle_metadata[":" + name + "_art_prof"] = "com.android.tools.build.profiles/baseline.prof"
        bundle_metadata[":" + name + "_art_profm"] = "com.android.tools.build.profiles/baseline.profm"

    # The dependency report, when the pin has one (AGP writes it for the variant).
    report = bundle_options.get("dependencies")
    if report:
        rdf_dependency_report(
            name = name + "_dependencies",
            libraries = ["%s|%d|%s" % (lib[0], lib[1], lib[2]) for lib in report["libraries"]],
            library_dependencies = ["%d=%s" % (d[0], ",".join([str(i) for i in d[1]])) for d in report["library_dependencies"]],
            module_dependencies = [str(i) for i in report["module_dependencies"]],
            repositories = ["%s=%s" % (r[0], r[1]) for r in report["repositories"]],
            tool = hub + "tool",
        )
        bundle_metadata[":" + name + "_dependencies"] = "com.android.tools.build.libraries/dependencies.pb"
    bundle_symbols = []
    if symbols:
        if narrow_debug:
            if not abis:
                unfiltered_syms = []
                for part in symbol_parts:
                    rdf_output_group(name = part + "_symbols", src = ":" + part, group = "symbols", **t)
                    unfiltered_syms.append(":" + part + "_symbols")
                if unfiltered_syms:
                    native.alias(
                        name = name + "_sel_symbols_unfiltered",
                        actual = select({
                            _ANDROID_ABI_ANY: empty_target,
                            "//conditions:default": _wrap_group(name + "_all_symbols_unfiltered", unfiltered_syms, native.filegroup, tags = tags),
                        }),
                        **t
                    )
                    bundle_symbols.append(":" + name + "_sel_symbols_unfiltered")
            for abi in symbol_parts_by_abi:
                ident = abi.replace("-", "_")
                abi_syms = []
                for part in symbol_parts_by_abi[abi]:
                    sym_target = part + "_symbols"
                    if not native.existing_rule(sym_target):
                        rdf_output_group(name = sym_target, src = ":" + part, group = "symbols", **t)
                    abi_syms.append(":" + sym_target)
                if abi_syms:
                    selector = _select_abi_target if abis else _select_abi_when_explicit
                    bundle_symbols.append(selector(name + "_sel_symbols_" + ident, abi, _wrap_group(name + "_all_symbols_" + ident, abi_syms, native.filegroup, tags = tags), empty_target, native.alias, tags = tags))
        else:
            for part in symbol_parts:
                rdf_output_group(name = part + "_symbols", src = ":" + part, group = "symbols", **t)
                bundle_symbols.append(":" + part + "_symbols")
    rdf_bundle(
        name = name + "_bundle",
        application_id = v["application_id"],
        symbols = bundle_symbols,
        resources = bundle_res,
        root_entries = metadata,
        metadata = bundle_metadata,
        dex = dex + desugared + global_synthetics,
        native_libs = all_native,
        native_compress = bool(legacy_jni),
        zips = dart_zip + dart_kernel_zip + [":" + name + "_assets"] + aar_parts + bundle_dir_parts,
        flutter_bundles = [first_bundle] if (application and narrow_debug) else all_dart_bundles,
        flutter_mode = mode,
        no_splits = [d for d, key in (("ABI", "abi_split"), ("SCREEN_DENSITY", "density_split"), ("LANGUAGE", "language_split")) if bundle_options.get(key) == False],
        store_archive = bundle_options.get("store_archive") != False,
        uncompressed_globs = bundle_options.get("uncompressed_globs") or [],
        min_sdk = min_sdk,
        excludes = packaging["excludes"],
        pick_firsts = packaging["pick_firsts"],
        merges = packaging["merges"],
        jni_excludes = packaging["jni_excludes"],
        jni_pick_firsts = packaging["jni_pick_firsts"],
        signing = "debug" if sign_here else "none",
        validations = validations,
        tool = hub + "tool",
        visibility = visibility,
        **(java_resources | key_kwargs | bundle_debug_attrs | t)
    )

    install = []
    install_data = []
    if not debuggable:
        # R8 works on the whole program, so a release build has no per-project splits.
        native.filegroup(name = name, srcs = [":" + name + "_apk"], visibility = visibility, **t)
    else:
        # 2. The same app as split APKs: what an edit changes is its own small file.
        #    base: manifest, resources, R classes, Maven code, native libraries, assets
        #    one split per project the model builds (the app, each plugin): its dex and Java resources
        #    (a project Gradle builds, `gradle_fallback`, goes in the base: it may have no code)
        #    dart: flutter_assets
        # For the splits the R classes and the global synthetics go with the base; each project's
        # archive is packaged as the first step left it.
        rdf_dex_merge(
            name = name + "_dex_base",
            archives = [r_dex],
            globals = [] if use_global_synthetics else ext + libs + [app_dex, r_dex],
            **merge
        )

        # A project Gradle builds can have no code at all (a plugin with only native libraries), and
        # its split would then claim code (`hasCode`) that it lacks, which Android refuses to install.
        # Only the build knows, so its dex and Java resources go in the base, which always has code;
        # each other project keeps its own split.
        fallback = [(q, qv) for q, qv in rt_projects if model["projects"][q].get("gradle_fallback")]
        rdf_apk(
            name = name + "_base",
            entries = metadata,
            resources = [":" + name + "_res"],
            dex = [":" + name + "_dex_base", ":" + name + "_dex_ext"] + desugared + [label_of(q, qv) + "_dex_" + config for q, qv in fallback] + global_synthetics,
            native_libs = all_native,
            zips = [":" + name + "_assets"] + aar_parts + bundle_dir_parts,
            abis = abis,
            java_resource_jars = ext_jars,
            java_resource_deps = [label_of(q, qv) for q, qv in fallback],
            **(common | bundle_debug_attrs | t)
        )
        splits = [":" + name + "_base"]
        parts = {"app": dict(dex = [app_dex], java_resource_deps = [":" + name + "_project"])}
        for q, qv in rt_projects:
            if (q, qv) in fallback:
                continue
            parts[project_target(q, qv)] = dict(dex = [label_of(q, qv) + "_dex_" + config], java_resource_deps = [label_of(q, qv)])
        if dart_payload:
            # The split packs the payload itself, as `name_dart_stored` would zip it (the application's
            # assets, the kernel and snapshots a debug build adds to them, the native-assets manifest):
            # no copy of the 46 MB kernel into an assets directory and no zip part between.
            dart_kwargs = dict(
                stored_trees = {":" + name + "_app_flutter_assets": "assets/flutter_assets"},
                stored_overlays = {
                    ":" + name + "_debug_" + g: "assets/flutter_assets/" + n
                    for g, n in (("kernel_blob", "kernel_blob.bin"), ("vm_snapshot", "vm_snapshot_data"), ("isolate_snapshot", "isolate_snapshot_data"))
                },
            )
            if dart_files:
                dart_kwargs["stored_files"] = dart_files
            parts["dart"] = dart_kwargs
        for split, kwargs in parts.items():
            sn = "%s_split_%s" % (name, split)
            rdf_version_text(
                name = sn + "_manifest",
                out = sn + "_gen/AndroidManifest.xml",
                version = version,
                tool = hub + "tool",
                content = [
                    '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="%s" split="%s" android:versionCode="@VERSION_CODE@">' % (v["application_id"], split),
                    '  <application android:hasCode="%s"/>' % ("true" if "dex" in kwargs else "false"),
                    "</manifest>",
                    "",
                ],
                **t
            )
            rdf_aapt2_link(name = sn + "_res", manifest = ":" + sn + "_manifest", android_jar = sdk_jar, aapt2 = hub + "aapt2", **t)
            if "dex" in kwargs:
                rdf_dex_archive(name = sn + "_dex", srcs = kwargs.pop("dex"), **t)
                kwargs["dex"] = [":" + sn + "_dex"]
            split_extra = (bundle_debug_attrs | {"filter_apk_abis": False}) if (narrow_debug and split == "dart") else {}
            rdf_apk(name = sn, resources = [":" + sn + "_res"], **(kwargs | common | split_extra | t))
            splits.append(":" + sn)
        native.filegroup(name = name, srcs = splits, visibility = visibility, **t)
        install = ["--split", "base=$(rootpath :%s_base)" % name] + [arg for split in parts for arg in ["--split", "%s=$(rootpath :%s_split_%s)" % (split, name, split)]]
        install_data = splits

    from_debug_fallback = signing == "external" and pin_signing.get("name") in (None, "debug")
    sign_config = "release" if from_debug_fallback else (pin_signing.get("name") or "release")
    if debuggable and sign_here:
        # `bazel run :<name>_install`: sends the debug splits that changed to the device and starts the app.
        java_binary(
            name = name + "_install_raw",
            main_class = "rules_flutter.android.Install",
            runtime_deps = [Label("//flutter/private/android_model/tools:install_lib")],
            tags = ["manual"],
            visibility = ["//visibility:private"],
        )
        rdf_android_tool(
            name = name + "_install",
            binary = ":" + name + "_install_raw",
            data = install_data,
            args = ["--package", v["application_id"]] + install,
            visibility = visibility,
            **t
        )
    else:
        # `bazel run :<name>_install`: signs (when external key or `--debug-key`), builds device APKs
        # from `--bundle` when `--from-bundle` is passed, selects the device's ABI with `split_per_abi`,
        # installs, and starts the app.
        rel_install_data = [":" + name + "_apk" + o.suffix for o in outputs] + [":" + name + "_bundle"]
        rel_install_args = [
            "--package",
            v["application_id"],
            "--app",
            native.package_name() or ".",
            "--min-sdk",
            str(min_sdk),
            "--config",
            sign_config,
            "--split",
            "base=$(rootpath :%s_apk)" % name,
            "--bundle",
            "$(rootpath :%s_bundle)" % name,
        ]
        for o in outputs:
            if o.suffix:
                rel_install_args += ["--abi-apk", "%s=$(rootpath :%s_apk%s)" % (o.abis[0], name, o.suffix)]
        if not sign_here:
            rel_install_args.append("--needs-sign")
            if not from_debug_fallback:
                for n in ("v1", "v2", "v3"):
                    if pin_signing.get(n) != None:
                        rel_install_args += ["--" + n, str(bool(pin_signing[n])).lower()]
        install_args_name = name + "_install_args"
        pkg = native.package_name()
        install_file = (pkg + "/" if pkg else "") + install_args_name + ".sign_args"
        debug_key_kw = {"debug_key": debug_key} if debug_key != None else {}
        rdf_android_sign_args(
            name = install_args_name,
            args_list = rel_install_args,
            data = rel_install_data,
            include_debug_key = True,
            tags = ["manual"],
            visibility = ["//visibility:private"],
            **debug_key_kw
        )
        java_binary(
            name = name + "_install_raw",
            main_class = "rules_flutter.android.ReleaseInstall",
            runtime_deps = [hub + "tool_lib"],
            jvm_flags = ["-Drules_flutter.install_file=" + install_file],
            tags = ["manual"],
            visibility = ["//visibility:private"],
        )
        rdf_android_tool(
            name = name + "_install",
            binary = ":" + name + "_install_raw",
            data = rel_install_data + [":" + install_args_name],
            visibility = visibility,
            **t
        )

    if not sign_here:
        # `bazel run :<name>_sign`: signs the APKs with the user's key, outside the build. The key
        # store and its passwords come from the environment of that run (or a key.properties file
        # that is not checked in), so they are in no action, no output of the build and no log.
        sign_args = ["--app", native.package_name() or ".", "--min-sdk", str(min_sdk), "--config", sign_config]
        if not from_debug_fallback:
            for n in ("v1", "v2", "v3"):
                if pin_signing.get(n) != None:
                    sign_args += ["--" + n, str(bool(pin_signing[n])).lower()]
        apk_args = []
        for o in outputs:
            apk_args += ["--apk", "%s=$(rootpath :%s_apk%s)" % ("app%s-%s.apk" % (("-" + o.abis[0]) if o.suffix else "", _dashed(v)), name, o.suffix)]
        _add_sign_target(
            tool_name = name + "_sign",
            hub = hub,
            data = [":" + name + "_apk" + o.suffix for o in outputs],
            sign_args = sign_args + apk_args,
            visibility = visibility,
            common_attrs = t,
        )

        # `bazel run :<name>_bundle_sign`: the same for the app bundle.
        _add_sign_target(
            tool_name = name + "_bundle_sign",
            hub = hub,
            data = [":" + name + "_bundle"],
            sign_args = sign_args + ["--bundle", "%s/app-%s.aab=$(rootpath :%s_bundle)" % (_camel(v), _dashed(v), name)],
            visibility = visibility,
            common_attrs = t,
        )

    if bool(v.get("crashlytics")) and mode == "release":
        symbols_srcs = []
        if application:
            rdf_output_group(
                name = name + "_crashlytics_symbols",
                src = ":" + name + "_symbols",
                group = "debug_info",
                **t
            )
            symbols_srcs = [":" + name + "_crashlytics_symbols"]
        config_name = name + "_crashlytics_upload_config"
        rdf_crashlytics_upload_config(
            name = config_name,
            app_id = ((v.get("res_values") or {}).get("google_app_id") or {}).get("value") or "",
            mapping = (":" + name + "_mapping") if _crashlytics_patched(v) else None,
            resource_file = (":" + name + "_crashlytics_id") if _crashlytics_patched(v) else None,
            symbols = symbols_srcs,
            **t
        )

        # `bazel run :<name>_crashlytics_upload`: uploads R8's mapping file and Dart `.symbols` to
        # Firebase Crashlytics, outside the build. Keep `data` on `rdf_android_tool` (not `_raw`) so
        # the manifest, R8 mapping, and `.symbols` stay in the caller's configuration without
        # rebuilding under the JDK 17+ tool transition.
        upload_raw_name = name + "_crashlytics_upload_raw"
        pkg = native.package_name()
        java_binary(
            name = upload_raw_name,
            main_class = "rules_flutter.android.CrashlyticsUpload",
            runtime_deps = [Label("//flutter/private/android_model/tools:crashlytics_upload_lib")],
            jvm_flags = [
                "-Drules_flutter.crashlytics_upload=" + ((pkg + "/" if pkg else "") + config_name + ".json"),
            ],
            tags = ["manual"],
            visibility = ["//visibility:private"],
        )
        rdf_android_tool(
            name = name + "_crashlytics_upload",
            binary = ":" + upload_raw_name,
            data = [":" + config_name],
            args = ["--config", "$(rlocationpath :%s)" % config_name],
            visibility = visibility,
            **t
        )
    return struct(apk = ":" + name + "_apk", application_id = v["application_id"])

# Exposed for unit tests in //flutter/tests.
cmake_build_type = _cmake_build_type
native_problems = android_model_native_problems
variant_problems = _problems
internal_for_test = _internal
rules_for_test = _rules
select_abi_target_for_test = _select_abi_target
select_abi_when_explicit_for_test = _select_abi_when_explicit
select_first_bundle_for_test = _select_first_bundle
wrap_group_for_test = _wrap_group
