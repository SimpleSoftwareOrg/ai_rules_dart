"""The lean Android build actions that the pinned Gradle model drives.

Every tool is one the pin file names (AGP's own D8 and L8, manifest merger, R class writer, signer and
aapt2, fetched by hash) or comes from the Android SDK (`android.jar`, the NDK's `llvm-strip`). Nothing
here loads `rules_android`.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_java//java/common:java_info.bzl", "JavaInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")
load("//flutter/private:constants.bzl", "ANDROID_TOOL_MIN_JDK")
load("//flutter/private:desktop_beta.bzl", "shown_label")
load("//flutter/private:flutter_bundle_info.bzl", "make_flutter_bundle_info")
load(":ignored_assets.bzl", "asset_ignored")

RdfDexInfo = provider(
    doc = "One jar (or one project's jars) dexed in D8's intermediate mode, AGP's first dex step.",
    fields = {
        "archive": "File: a zip of dex files.",
        "globals": "File: the global synthetics D8 kept out of the archive; merged in the second step.",
    },
)

RdfApkInfo = provider(
    doc = "An APK of an app built from the pinned Gradle model, as a test runner needs it.",
    fields = {
        "apk": "File: the signed APK.",
        "application_id": "string: the application id the APK installs under.",
    },
)

RdfNativeOriginsInfo = provider(
    doc = "Where each native library of an app comes from, for the 16 KB page check (rdf_page_size_check).",
    fields = {
        "libs": """list of struct(file, entry, origin): `file` packaged as `entry` (`lib/<abi>/<name>`), or a
            directory whose files are all packaged under `entry` (`lib/<abi>/`); `origin` names its source
            for a person (a Maven coordinate, a Gradle project, a label).""",
    },
)

def _origins(ctx):
    """The origin of each file of `srcs`, by path: the `origins` given for its target, or its label."""
    origin_of = {}
    for i, t in enumerate(ctx.attr.srcs):
        origin = ctx.attr.origins[i] if i < len(ctx.attr.origins) else str(t.label).replace("@@//", "//", 1)

        # lint-allow: depset-flatten the own files of a direct src (no closure), each needing its origin by path
        for f in t.files.to_list():
            origin_of.setdefault(f.path, origin)
    return origin_of

_ORIGINS_ATTR = attr.string_list(doc = """Where each of `srcs` comes from, in the same order, as the 16 KB
    page check names it (a Maven coordinate, a Gradle project); the label of the source when empty.""")

ANDROID_WORKER_EXECUTION_REQUIREMENTS = {
    "requires-worker-protocol": "json",
    # lint-allow: worker-table the Android tool does not look at the digests of a request
    "supports-multiplex-workers": "1",
    # lint-allow: worker-table the Android tool does not look at the digests of a request
    "supports-workers": "1",
    "worker-key-mnemonic": "AndroidTool",
}

_WORKER = ANDROID_WORKER_EXECUTION_REQUIREMENTS

def _tool_args(ctx, command):
    args = ctx.actions.args()
    args.add(command)
    return args

def _tool(ctx, args, inputs, outputs, mnemonic, progress):
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    ctx.actions.run(
        toolchain = None,
        executable = ctx.executable.tool,
        arguments = [args],
        inputs = inputs,
        outputs = outputs,
        mnemonic = mnemonic,
        progress_message = progress,
        execution_requirements = _WORKER,
    )

FlutterAndroidDebugKeyInfo = provider(
    doc = "The key that signs an Android debug build: a key store with the alias and passwords of its key.",
    fields = {
        "alias": "string: the alias of the key in the key store.",
        "key_password": "string: the password of the key.",
        "keystore": "File: the key store, JKS or PKCS12.",
        "keystore_password": "string: the password of the key store.",
    },
)

def _flutter_android_debug_key_impl(ctx):
    return [
        DefaultInfo(files = depset([ctx.file.keystore])),
        FlutterAndroidDebugKeyInfo(
            alias = ctx.attr.alias,
            key_password = ctx.attr.key_password,
            keystore = ctx.file.keystore,
            keystore_password = ctx.attr.keystore_password,
        ),
    ]

flutter_android_debug_key = rule(
    doc = """A debug key: what `flutter_android_app(debug_key = ...)` and the flag
    `--@rules_flutter//flutter:android_debug_key` name, as Gradle's `signingConfigs.debug`.

    Its passwords are no secret: they are in the action graph and the build's logs, as Gradle's
    debug key has them in the clear. Never use an upload or release key as a debug key.""",
    implementation = _flutter_android_debug_key_impl,
    attrs = {
        "alias": attr.string(default = "androiddebugkey", doc = "The alias of the key in `keystore`."),
        "key_password": attr.string(default = "android", doc = "The password of the key in `keystore`."),
        "keystore": attr.label(allow_single_file = True, mandatory = True, doc = "The key store, JKS or PKCS12."),
        "keystore_password": attr.string(default = "android", doc = "The password of the key store."),
    },
)

# The debug key: what signs a debug build, and a release whose signing configuration is the debug one.
# `debug_key` (the app's, or the one of the pin's store), else the one
# `--@rules_flutter//flutter:android_debug_key` names, which is the checked-in key of these rules
# unless a developer sets it.
_DEBUG_KEY_ATTRS = {
    "debug_key": attr.label(providers = [FlutterAndroidDebugKeyInfo], doc = "A `flutter_android_debug_key`; `_debug_key_flag` when unset."),
    "_debug_key_flag": attr.label(providers = [FlutterAndroidDebugKeyInfo], default = "//flutter:android_debug_key"),
}

def _add_debug_key(ctx, args):
    """Adds the debug key's arguments to `args`; returns its key store file."""
    key = (ctx.attr.debug_key or ctx.attr._debug_key_flag)[FlutterAndroidDebugKeyInfo]
    args.add("--keystore", key.keystore)
    args.add("--ks-pass=" + key.keystore_password)
    args.add("--key-alias=" + key.alias)
    args.add("--key-pass=" + key.key_password)
    return key.keystore

# ---------------------------------------------------------------------------------------------------
# D8, first step: one jar (or one project's jars) to one dex archive, in a persistent worker.

def _runtime_jars(deps):
    jars = []
    for d in deps:
        jars.extend(d[JavaInfo].runtime_output_jars)
    return jars

def _rdf_dex_impl(ctx):
    jars = ctx.files.jars + _runtime_jars(ctx.attr.deps)
    out = ctx.actions.declare_file(ctx.label.name + ".zip")
    globals = ctx.actions.declare_file(ctx.label.name + ".globals")
    classpath = depset(ctx.files.classpath + _runtime_jars(ctx.attr.classpath_deps))
    args = _tool_args(ctx, "dex")
    if not ctx.attr.debuggable:
        args.add("--release")
    if ctx.attr.store:
        args.add("--store")
    args.add("--min-api", ctx.attr.min_sdk)
    inputs = list(jars)
    if ctx.attr.with_platform:
        args.add("--lib", ctx.file.android_jar)
        inputs.append(ctx.file.android_jar)
    if ctx.file.desugared_lib_config:
        args.add("--desugared-lib-config", ctx.file.desugared_lib_config)
        inputs.append(ctx.file.desugared_lib_config)
    args.add_all(classpath, before_each = "--classpath")
    args.add("--output", out)
    args.add("--globals", globals)
    args.add_all(jars)
    _tool(ctx, args, depset(inputs, transitive = [classpath]), [out, globals], "RdfDex", "D8 %{label}")
    return [
        DefaultInfo(files = depset([out])),
        RdfDexInfo(archive = out, globals = globals),
    ]

rdf_dex = rule(
    implementation = _rdf_dex_impl,
    attrs = {
        "android_jar": attr.label(allow_single_file = True, mandatory = True),
        "classpath": attr.label_list(allow_files = [".jar"], doc = "What D8 needs to desugar below API 24 or with core library desugaring."),
        "classpath_deps": attr.label_list(providers = [JavaInfo]),
        "debuggable": attr.bool(default = True),
        "deps": attr.label_list(providers = [JavaInfo], doc = "Libraries whose own jars are dexed."),
        "desugared_lib_config": attr.label(allow_single_file = True, doc = "Core library desugaring: the configuration D8 rewrites calls with."),
        "jars": attr.label_list(allow_files = [".jar"]),
        "min_sdk": attr.int(mandatory = True),
        "store": attr.bool(doc = "Write the dex files uncompressed (apps that package dex uncompressed)."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "with_platform": attr.bool(
            default = True,
            doc = "Give D8 android.jar. AGP gives it to a library's dexing only below API 24 or with core library desugaring.",
        ),
    },
)

# ---------------------------------------------------------------------------------------------------
# D8, second step: the archives of one scope merged to the final dex files, with the global synthetics.

def _rdf_dex_merge_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".zip")
    archives = [d[RdfDexInfo].archive for d in ctx.attr.archives]
    globals = [d[RdfDexInfo].globals for d in ctx.attr.globals]
    args = _tool_args(ctx, "dexmerge")
    if not ctx.attr.debuggable:
        args.add("--release")
    if ctx.attr.store:
        args.add("--store")
    args.add("--min-api", ctx.attr.min_sdk)
    args.add("--lib", ctx.file.android_jar)
    args.add_all(globals, before_each = "--globals")
    args.add("--output", out)
    args.add_all(archives)
    _tool(ctx, args, archives + globals + [ctx.file.android_jar], [out], "RdfDexMerge", "Merging dex %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_dex_merge = rule(
    implementation = _rdf_dex_merge_impl,
    attrs = {
        "android_jar": attr.label(allow_single_file = True, mandatory = True),
        "archives": attr.label_list(providers = [RdfDexInfo]),
        "debuggable": attr.bool(default = True),
        "globals": attr.label_list(providers = [RdfDexInfo], doc = "Archives whose global synthetics are merged in."),
        "min_sdk": attr.int(mandatory = True),
        "store": attr.bool(),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

def _rdf_dex_archive_impl(ctx):
    return [DefaultInfo(files = depset([d[RdfDexInfo].archive for d in ctx.attr.srcs]))]

rdf_dex_archive = rule(
    doc = "The dex archives of the first step as they are (a split APK packages them unmerged).",
    implementation = _rdf_dex_archive_impl,
    attrs = {"srcs": attr.label_list(providers = [RdfDexInfo])},
)

# ---------------------------------------------------------------------------------------------------
# Global synthetics dex (AGP 9.3+): API stubs and shared helpers for debug and profile builds.

def _rdf_global_synthetics_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".dex")
    args = _tool_args(ctx, "globals-dex")
    args.add("--min-api", ctx.attr.min_sdk)
    args.add("--lib", ctx.file.android_jar)
    args.add("--output", out)
    _tool(
        ctx,
        args,
        [ctx.file.android_jar],
        [out],
        "RdfGlobalSynthetics",
        "Global synthetics dex %{label}",
    )
    return [DefaultInfo(files = depset([out]))]

rdf_global_synthetics = rule(
    doc = "Global synthetics dex (API stubs and shared R8 helpers) for debug and profile builds on AGP 9.3+.",
    implementation = _rdf_global_synthetics_impl,
    attrs = {
        "android_jar": attr.label(allow_single_file = True, mandatory = True),
        "min_sdk": attr.int(mandatory = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# L8: the desugared core library itself as dex (what AGP's l8DexDesugarLib task makes).

def _rdf_l8_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".zip")
    boot_libs = [f for f in ctx.files.libraries if f != ctx.file.android_jar]
    boot = [ctx.file.android_jar] + boot_libs

    if not ctx.files.app_dex:
        args = _tool_args(ctx, "l8")
        if not ctx.attr.debuggable:
            args.add("--release")
        if ctx.attr.store:
            args.add("--store")
        args.add("--min-api", ctx.attr.min_sdk)
        args.add("--lib", ctx.file.android_jar)
        args.add("--desugared-lib-config", ctx.file.desugared_lib_config)
        args.add_all(boot_libs, before_each = "--lib")
        extra = list(ctx.files.libraries)
        outputs = [out]
        groups = {}
        if ctx.file.mapping:
            # With the app's mapping file L8 adds its own part: the whole is what retraces the app.
            mapping = ctx.actions.declare_file(ctx.label.name + "/mapping.txt")
            args.add("--mapping", ctx.file.mapping)
            args.add("--out-mapping", mapping)
            extra.append(ctx.file.mapping)
            outputs.append(mapping)
            groups["mapping"] = depset([mapping])
        if ctx.file.profile:
            # The baseline profile's rules for the desugared library, rewritten as R8 rewrites the app's.
            profile = ctx.actions.declare_file(ctx.label.name + "_baseline-prof.txt")
            args.add("--profile", ctx.file.profile)
            args.add("--out-profile", profile)
            extra.append(ctx.file.profile)
            outputs.append(profile)
            groups["profile"] = depset([profile])
        args.add("--output", out)
        args.add_all(ctx.files.jars)
        _tool(ctx, args, ctx.files.jars + extra + [ctx.file.android_jar, ctx.file.desugared_lib_config], outputs, "RdfL8", "L8 %{label}")
        return [DefaultInfo(files = depset([out])), OutputGroupInfo(**groups)]

    # Shrinking: split into desugar (independent of app code), trace (app dex + mapping id), L8
    # (independent of app_dex and full mapping), and mapping concatenation.
    desugared_jar = ctx.actions.declare_file(ctx.label.name + "/desugared.jar")
    desugar_args = _tool_args(ctx, "l8desugar")
    if not ctx.attr.debuggable:
        desugar_args.add("--release")
    desugar_args.add("--min-api", ctx.attr.min_sdk)
    desugar_args.add("--lib", ctx.file.android_jar)
    desugar_args.add("--desugared-lib-config", ctx.file.desugared_lib_config)
    desugar_args.add_all(boot_libs, before_each = "--lib")
    desugar_args.add("--output", desugared_jar)
    desugar_args.add_all(ctx.files.jars)
    _tool(
        ctx,
        desugar_args,
        ctx.files.jars + boot + [ctx.file.desugared_lib_config],
        [desugared_jar],
        "RdfL8Desugar",
        "Desugaring core library %{label}",
    )

    keep_rules = ctx.actions.declare_file(ctx.label.name + "/keep_rules.txt")
    map_id = ctx.actions.declare_file(ctx.label.name + "/map_id.txt")
    trace_args = _tool_args(ctx, "l8trace")
    trace_args.add("--desugared-jar", desugared_jar)
    trace_args.add_all(boot, before_each = "--lib")
    trace_args.add_all(ctx.files.app_dex, before_each = "--app-dex")
    trace_inputs = [desugared_jar] + boot + ctx.files.app_dex
    if ctx.file.mapping:
        trace_args.add("--mapping", ctx.file.mapping)
        trace_inputs.append(ctx.file.mapping)
    trace_args.add("--out-keep-rules", keep_rules)
    trace_args.add("--out-map-id", map_id)
    _tool(
        ctx,
        trace_args,
        trace_inputs,
        [keep_rules, map_id],
        "RdfL8Trace",
        "Tracing core library references %{label}",
    )

    l8_args = _tool_args(ctx, "l8")
    if not ctx.attr.debuggable:
        l8_args.add("--release")
    if ctx.attr.store:
        l8_args.add("--store")
    l8_args.add("--min-api", ctx.attr.min_sdk)
    l8_args.add("--lib", ctx.file.android_jar)
    l8_args.add("--desugared-lib-config", ctx.file.desugared_lib_config)
    l8_args.add_all(boot_libs, before_each = "--lib")
    l8_args.add("--desugared-jar", desugared_jar)
    l8_args.add("--keep-rules", keep_rules)
    l8_args.add("--map-id", map_id)
    l8_inputs = ctx.files.jars + boot + [ctx.file.desugared_lib_config, desugared_jar, keep_rules, map_id]
    l8_outputs = [out]
    groups = {}
    l8_mapping = None
    if ctx.file.mapping:
        l8_mapping = ctx.actions.declare_file(ctx.label.name + "/l8_mapping.txt")
        l8_args.add("--out-mapping", l8_mapping)
        l8_outputs.append(l8_mapping)
    if ctx.file.profile:
        # The baseline profile's rules for the desugared library, rewritten as R8 rewrites the app's.
        profile = ctx.actions.declare_file(ctx.label.name + "_baseline-prof.txt")
        l8_args.add("--profile", ctx.file.profile)
        l8_args.add("--out-profile", profile)
        l8_inputs.append(ctx.file.profile)
        l8_outputs.append(profile)
        groups["profile"] = depset([profile])
    l8_args.add("--output", out)
    l8_args.add_all(ctx.files.jars)
    _tool(ctx, l8_args, l8_inputs, l8_outputs, "RdfL8", "L8 %{label}")

    if ctx.file.mapping:
        # With the app's mapping file L8 adds its own part: the whole is what retraces the app.
        mapping = ctx.actions.declare_file(ctx.label.name + "/mapping.txt")
        ctx.actions.run_shell(
            inputs = [ctx.file.mapping, l8_mapping],
            outputs = [mapping],
            command = 'cat "$1" "$2" > "$3"',
            arguments = [ctx.file.mapping.path, l8_mapping.path, mapping.path],
            mnemonic = "RdfL8Mapping",
            toolchain = None,
            progress_message = "Joining mapping %{label}",
        )
        groups["mapping"] = depset([mapping])
    return [DefaultInfo(files = depset([out])), OutputGroupInfo(**groups)]

rdf_l8 = rule(
    implementation = _rdf_l8_impl,
    attrs = {
        "android_jar": attr.label(allow_single_file = True, mandatory = True),
        "app_dex": attr.label_list(allow_files = True, doc = "The app's final dex (R8's output): the desugared library is shrunk to what it uses."),
        "debuggable": attr.bool(default = True),
        "desugared_lib_config": attr.label(allow_single_file = True, mandatory = True),
        "jars": attr.label_list(allow_files = [".jar"]),
        "libraries": attr.label_list(allow_files = [".jar"], doc = "More of the boot classpath (the platform's optional libraries, the lambda stubs)."),
        "mapping": attr.label(allow_single_file = True, doc = "R8's mapping file; L8 takes the map id from it."),
        "profile": attr.label(allow_single_file = True, doc = "The merged baseline profile (text), with `app_dex`."),
        "min_sdk": attr.int(mandatory = True),
        "store": attr.bool(),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# aapt2 compile: the resource files of one library to one archive of compiled files.

def _rdf_res_compile_impl(ctx):
    if not ctx.files.srcs:
        return [DefaultInfo()]
    out = ctx.actions.declare_file(ctx.label.name + ".flata.zip")
    args = _tool_args(ctx, "rescompile")
    if not ctx.attr.crunch:
        args.add("--no-crunch")
    args.add("--aapt2", ctx.executable.aapt2)
    args.add("--out", out)
    args.add_all(ctx.files.srcs)
    ctx.actions.run(
        toolchain = None,
        executable = ctx.executable.tool,
        arguments = [args.use_param_file("@%s", use_always = True).set_param_file_format("multiline")],
        inputs = ctx.files.srcs,
        tools = [ctx.executable.aapt2],
        outputs = [out],
        mnemonic = "RdfResCompile",
        progress_message = "Compiling resources %{label}",
        execution_requirements = _WORKER,
    )
    return [DefaultInfo(files = depset([out]))]

rdf_res_compile = rule(
    doc = """The resource files of one library as one archive of compiled files.

    As in AGP, XML and plain files are compiled by AGP's resource compiler inside the tool; PNGs that
    are crunched go to the aapt2 binary.""",
    implementation = _rdf_res_compile_impl,
    attrs = {
        "aapt2": attr.label(executable = True, cfg = "exec", allow_single_file = True, mandatory = True),
        "crunch": attr.bool(default = True, doc = "AGP crunches the PNGs of AARs always and a project's own by build type."),
        "srcs": attr.label_list(allow_files = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# aapt2 link: merged manifest plus compiled resources to the resource APK and its symbol list.

def _aapt2_locale(locale):
    """Formats one locale filter tag (`en`, `pt-rBR`, `pt-BR`, `b+zh+Hans`) for `aapt2 link -c`."""
    if "+" in locale or "-" not in locale:
        return locale
    parts = locale.split("-")
    if len(parts) == 2 and parts[1].startswith("r") and len(parts[1]) == 3 and parts[1][1:].isalpha() and parts[1][1:].isupper():
        return locale
    return "b+" + locale.replace("-", "+")

def _rdf_aapt2_link_impl(ctx):
    ap = ctx.actions.declare_file(ctx.label.name + ".ap_")
    rtxt = ctx.actions.declare_file(ctx.label.name + "_R.txt")
    args = ctx.actions.args()
    args.add("link")
    args.add("-o", ap)
    args.add("--manifest", ctx.file.manifest)
    args.add("-I", ctx.file.android_jar)
    args.add("--auto-add-overlay")
    args.add("--no-version-vectors")
    args.add("--no-proguard-location-reference")
    if ctx.attr.proto:
        args.add("--proto-format")
    if ctx.attr.min_sdk_version:
        args.add("--min-sdk-version", ctx.attr.min_sdk_version)
    if ctx.attr.target_sdk_version:
        args.add("--target-sdk-version", ctx.attr.target_sdk_version)
    args.add_all(ctx.attr.no_compress, before_each = "-0")
    if ctx.attr.locale_filters:
        args.add("-c", ",".join([_aapt2_locale(c) for c in ctx.attr.locale_filters]))
    args.add_all(ctx.files.compiled, before_each = "-R")
    args.add("--output-text-symbols", rtxt)
    ctx.actions.run(
        toolchain = None,
        executable = ctx.executable.aapt2,
        arguments = [args],
        inputs = [ctx.file.manifest, ctx.file.android_jar] + ctx.files.compiled,
        outputs = [ap, rtxt],
        mnemonic = "RdfAapt2Link",
        progress_message = "aapt2 link %{label}",
    )
    return [
        DefaultInfo(files = depset([ap])),
        OutputGroupInfo(rtxt = depset([rtxt])),
    ]

rdf_aapt2_link = rule(
    implementation = _rdf_aapt2_link_impl,
    attrs = {
        "aapt2": attr.label(executable = True, cfg = "exec", allow_single_file = True, mandatory = True),
        "android_jar": attr.label(allow_single_file = True, mandatory = True),
        "compiled": attr.label_list(allow_files = True, doc = "Compiled resources, lowest priority first."),
        "locale_filters": attr.string_list(),
        "manifest": attr.label(allow_single_file = True, mandatory = True),
        "min_sdk_version": attr.string(),
        "no_compress": attr.string_list(),
        "proto": attr.bool(doc = "Link to the proto format: what R8 shrinks resources in and what a bundle carries."),
        "target_sdk_version": attr.string(),
    },
)

# ---------------------------------------------------------------------------------------------------
# A release build: R8 over the whole program, the resources shrunk in the same run, as AGP runs it.

def _rdf_r8_impl(ctx):
    name = ctx.label.name
    dex = ctx.actions.declare_file(name + ".zip")
    java_res = ctx.actions.declare_file(name + "_java_res.jar")
    mapping = ctx.actions.declare_file(name + "/mapping.txt")
    config = ctx.actions.declare_file(name + "/configuration.txt")
    usage = ctx.actions.declare_file(name + "/usage.txt")
    seeds = ctx.actions.declare_file(name + "/seeds.txt")
    profile = ctx.actions.declare_file(name + "/baseline-prof.txt")
    merged_profile = ctx.actions.declare_file(name + "/merged-baseline-prof.txt")
    metadata = ctx.actions.declare_file(name + "/r8.json")
    outputs = [dex, java_res, mapping, config, usage, seeds, profile, merged_profile, metadata]
    program = depset(ctx.files.jars, transitive = [depset(_runtime_jars(ctx.attr.deps))])
    res_jars = depset(ctx.files.java_resource_jars + _runtime_jars(ctx.attr.java_resource_deps))
    args = _tool_args(ctx, "r8")
    args.add("--min-api", ctx.attr.min_sdk)
    if ctx.attr.debuggable:
        args.add("--debuggable")
    if not ctx.attr.minify:
        args.add("--no-minify")
    if not ctx.attr.full_mode:
        args.add("--no-full-mode")
    if not ctx.attr.strict_keep_rules:
        args.add("--legacy-keep-rules")
    args.add_all(program, before_each = "--program")
    args.add_all(ctx.files.rules_jars, before_each = "--rules-jar")
    args.add_all(ctx.files.classpath, before_each = "--classpath")
    args.add_all(ctx.files.libraries, before_each = "--lib")
    args.add_all(ctx.files.configs, before_each = "--config")
    args.add_all(res_jars, before_each = "--java-res")
    args.add_all(ctx.attr.excludes, format_each = "--exclude=%s")
    args.add_all(ctx.attr.pick_firsts, format_each = "--pick-first=%s")
    args.add_all(ctx.attr.merges, format_each = "--merge=%s")
    args.add_all(ctx.files.profiles, before_each = "--profile")
    inputs = [program, res_jars, depset(ctx.files.rules_jars + ctx.files.classpath + ctx.files.libraries + ctx.files.configs + ctx.files.profiles)]
    if ctx.file.desugared_lib_config:
        args.add("--desugared-lib-config", ctx.file.desugared_lib_config)
        inputs.append(depset([ctx.file.desugared_lib_config]))
    groups = {}
    if ctx.files.resources:
        # Resource shrinking: the linked resources (proto format; one per APK the variant gives) go
        # through R8 with the code, and the resource files are read for the keep rules they carry
        # (`tools:keep`).
        log = ctx.actions.declare_file(name + "/resources.txt")
        outputs.append(log)
        for i, linked in enumerate(ctx.files.resources):
            shrunk = ctx.actions.declare_file("%s_shrunk_%d.ap_" % (name, i))
            outputs.append(shrunk)
            args.add("--resources", linked)
            args.add("--out-resources", shrunk)
            groups["resources_%d" % i] = depset([shrunk])
        args.add("--out-resources-log", log)
        args.add_all(ctx.files.resource_files, before_each = "--res-file")
        inputs.append(depset(ctx.files.resources + ctx.files.resource_files))
    args.add("--out-dex", dex)
    args.add("--out-java-res", java_res)
    args.add("--out-mapping", mapping)
    args.add("--out-config", config)
    args.add("--out-usage", usage)
    args.add("--out-seeds", seeds)
    args.add("--out-profile", profile)
    args.add("--out-merged-profile", merged_profile)
    args.add("--out-metadata", metadata)

    # A worker: R8 is minutes of work for a cold JVM and far less for a warm one, and it runs again on
    # every code edit of a release build (inside Gradle it runs in the daemon for the same reason).
    _tool(ctx, args, depset(transitive = inputs), outputs, "RdfR8", "R8 %{label}")
    return [
        DefaultInfo(files = depset([dex])),
        OutputGroupInfo(
            java_res = depset([java_res]),
            mapping = depset([mapping]),
            merged_profile = depset([merged_profile]),
            metadata = depset([metadata]),
            profile = depset([profile]),
            reports = depset([config, usage, seeds]),
            **groups
        ),
    ]

rdf_r8 = rule(
    doc = """The whole program through R8, as AGP's R8 task runs it (AGP's own driver, full mode).

    Output groups: `java_res` (the Java resources R8 kept, service files renamed), `resources_<i>`
    (the shrunk resources of the i-th input, proto format), `mapping`, `profile` (the baseline profile rewritten for the
    shrunk program), `reports` (the configuration R8 saw, what it removed and what the rules kept).""",
    implementation = _rdf_r8_impl,
    attrs = {
        "classpath": attr.label_list(allow_files = [".jar"], doc = "Compile-only jars: what the compile classpath has and the runtime classpath does not."),
        "configs": attr.label_list(allow_files = True, doc = "Shrinker rule files, in AGP's order."),
        "debuggable": attr.bool(),
        "deps": attr.label_list(providers = [JavaInfo], doc = "Libraries whose own jars are program input."),
        "desugared_lib_config": attr.label(allow_single_file = True),
        "excludes": attr.string_list(),
        "full_mode": attr.bool(default = True, doc = "android.enableR8.fullMode."),
        "jars": attr.label_list(allow_files = [".jar"], doc = "Program jars."),
        "java_resource_deps": attr.label_list(providers = [JavaInfo]),
        "java_resource_jars": attr.label_list(allow_files = [".jar"]),
        "libraries": attr.label_list(allow_files = [".jar"], doc = "android.jar, the platform's optional libraries, the lambda stubs."),
        "merges": attr.string_list(),
        "min_sdk": attr.int(mandatory = True),
        "minify": attr.bool(default = True, doc = "Rename classes and members (off when the rules say -dontobfuscate is not enough: never set by the model)."),
        "pick_firsts": attr.string_list(),
        "profiles": attr.label_list(allow_files = True, doc = "Baseline profiles (text) of the app and its libraries."),
        "resource_files": attr.label_list(allow_files = True, doc = "The resource source files; their XML is read for keep rules."),
        "resources": attr.label_list(allow_files = True, doc = "The linked resources in proto format, to shrink: one per APK the variant gives."),
        "strict_keep_rules": attr.bool(default = True, doc = "android.r8.strictFullModeForKeepRules."),
        "rules_jars": attr.label_list(allow_files = [".jar"], doc = "Maven jars whose embedded shrinker rules (META-INF/proguard, META-INF/com.android.tools) apply."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

def _rdf_res_finish_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".ap_")
    binary = ctx.file.src
    if ctx.attr.convert:
        binary = ctx.actions.declare_file(ctx.label.name + "_binary.ap_")
        ctx.actions.run(
            toolchain = None,
            executable = ctx.executable.aapt2,
            arguments = ["convert", "--output-format", "binary", "-o", binary.path, ctx.file.src.path],
            inputs = [ctx.file.src],
            outputs = [binary],
            mnemonic = "RdfAapt2Convert",
            progress_message = "aapt2 convert %{label}",
        )
    ctx.actions.run(
        toolchain = None,
        executable = ctx.executable.aapt2,
        arguments = ["optimize", binary.path, "--shorten-resource-paths", "-o", out.path],
        inputs = [binary],
        outputs = [out],
        mnemonic = "RdfAapt2Optimize",
        progress_message = "aapt2 optimize %{label}",
    )
    return [DefaultInfo(files = depset([out]))]

def _rdf_art_profile_impl(ctx):
    prof = ctx.actions.declare_file(ctx.label.name + "/baseline.prof")
    profm = ctx.actions.declare_file(ctx.label.name + "/baseline.profm")
    args = _tool_args(ctx, "artprofile")
    args.add_all(ctx.files.profiles, before_each = "--profile")
    args.add_all(ctx.files.dex, before_each = "--dex")
    args.add("--out-prof", prof)
    args.add("--out-profm", profm)
    _tool(ctx, args, ctx.files.profiles + ctx.files.dex, [prof, profm], "RdfArtProfile", "Baseline profile %{label}")
    return [
        DefaultInfo(files = depset([prof, profm])),
        OutputGroupInfo(prof = depset([prof]), profm = depset([profm])),
    ]

rdf_art_profile = rule(
    doc = "The baseline profile as the binary files a release APK carries in `assets/dexopt/` (AGP's compileArtProfile, with AGP's profgen).",
    implementation = _rdf_art_profile_impl,
    attrs = {
        "dex": attr.label_list(allow_files = True, doc = "The dex archives, in the order they are packaged."),
        "profiles": attr.label_list(allow_files = True, doc = "Profile rules (text), in the names of the final dex."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

rdf_res_finish = rule(
    doc = "The resources a release APK carries: from the proto format R8 shrank them in to binary (`convert`), then optimized as AGP's optimizeResources does.",
    implementation = _rdf_res_finish_impl,
    attrs = {
        "aapt2": attr.label(executable = True, cfg = "exec", allow_single_file = True, mandatory = True),
        "convert": attr.bool(default = True, doc = "The source is in proto format."),
        "src": attr.label(allow_single_file = True, mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# Manifest merge with AGP's own merger.

def _rdf_manifest_merge_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + "/AndroidManifest.xml")
    args = _tool_args(ctx, "manifest")
    args.add("--main", ctx.file.main)
    args.add_all(ctx.files.overlays, before_each = "--overlay")
    args.add_all(ctx.files.libs, before_each = "--lib")
    args.add("--namespace=" + ctx.attr.namespace)
    args.add("--type=" + ctx.attr.merge_type)
    for k, v in ctx.attr.properties.items():
        args.add("--property=%s=%s" % (k, v))
    for k, v in (ctx.attr.placeholders | ctx.attr.placeholder_overrides).items():
        args.add("--placeholder=%s=%s" % (k, v))
    args.add_all(ctx.attr.merger_features, format_each = "--feature=%s")
    inputs = [ctx.file.main] + ctx.files.overlays + ctx.files.libs
    if ctx.file.version:
        args.add("--version", ctx.file.version)
        args.add("--version-offset", str(ctx.attr.version_code_offset))
        inputs.append(ctx.file.version)
    args.add("--out", out)
    _tool(ctx, args, inputs, [out], "RdfManifestMerge", "Merging manifests %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_manifest_merge = rule(
    implementation = _rdf_manifest_merge_impl,
    attrs = {
        "libs": attr.label_list(allow_files = True, doc = "Library manifests, highest priority first."),
        "main": attr.label(allow_single_file = True, mandatory = True),
        "merge_type": attr.string(default = "APPLICATION", values = ["APPLICATION", "LIBRARY"]),
        "merger_features": attr.string_list(),
        "namespace": attr.string(mandatory = True),
        "overlays": attr.label_list(allow_files = True, doc = "Build type and flavor manifests, highest priority first."),
        "placeholder_overrides": attr.string_dict(doc = "Placeholders set in Bazel (`manifest_values` of the app), over `placeholders`."),
        "placeholders": attr.string_dict(doc = "The manifest placeholders of the pin."),
        "properties": attr.string_dict(),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "version": attr.label(allow_single_file = True, doc = "The app's version (`rdf_app_version`): its versionCode and versionName are set."),
        "version_code_offset": attr.int(doc = "Added to the versionCode of `version`: `1000 * n` for the APK of one ABI."),
    },
)

# ---------------------------------------------------------------------------------------------------
# The app's version, known when the build runs: what the pin says, with Flutter's markers filled in
# from the application's version file.

def _flag(ctx, name):
    return getattr(ctx.attr, name)[BuildSettingInfo].value

def _rdf_app_version_impl(ctx):
    # A literal of the app's Gradle file wins, as in a stock build; say so when a flag is ignored.
    ignored = []
    if _flag(ctx, "_build_number_flag") and not ctx.attr.code_from_version:
        ignored.append("--@rules_flutter//flutter:build_number (the Gradle file sets versionCode %s)" % (ctx.attr.code or "not at all"))
    if _flag(ctx, "_build_name_flag") and not (ctx.attr.has_name and ctx.attr.name_marker and ctx.attr.name_marker in ctx.attr.name_template):
        ignored.append("--@rules_flutter//flutter:build_name (the Gradle file sets versionName %s)" % (repr(ctx.attr.name_template) if ctx.attr.has_name else "not at all"))
    if ignored:
        # buildifier: disable=print
        print("%s: the Android app does not take %s" % (ctx.label, " or ".join(ignored)))
    out = ctx.actions.declare_file(ctx.label.name + ".txt")
    version_file = ctx.files.version_file[0] if ctx.files.version_file else None
    if not version_file:
        version_file = ctx.actions.declare_file(ctx.label.name + ".fallback.json")
        ctx.actions.write(version_file, ctx.attr.fallback_version)
    args = _tool_args(ctx, "appversion")
    args.add("--version-file", version_file)
    if ctx.attr.code_from_version:
        args.add("--code-from-version")
        args.add("--max-offset=%s" % ctx.attr.max_code_offset)
    elif ctx.attr.code:
        args.add("--code=" + ctx.attr.code)
    if ctx.attr.has_name:
        args.add("--name=" + ctx.attr.name_template)
        if ctx.attr.name_marker:
            args.add("--name-marker=" + ctx.attr.name_marker)
    args.add("--out", out)
    _tool(ctx, args, [version_file], [out], "RdfAppVersion", "Android version of %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_app_version = rule(
    doc = """The versionCode and versionName of an app variant: the pinned values, where Flutter's markers
    are filled in from `version_file` (the flag, the attribute of `flutter_application`, the pubspec),
    or from `fallback_version` when there is none (a host app without `application`).
    The action checks that a code from the build number is a whole number from 1 to 2100000000.""",
    implementation = _rdf_app_version_impl,
    attrs = {
        "code": attr.string(doc = "The versionCode the app's Gradle file sets as a literal; empty when it sets none."),
        "code_from_version": attr.bool(doc = "The versionCode is the build number of `version_file`."),
        "fallback_version": attr.string(default = "{}", doc = "The version, as `version_file` has it, when `version_file` gives no file."),
        "has_name": attr.bool(doc = "The variant has a versionName (`name_template`)."),
        "max_code_offset": attr.int(doc = "The largest offset an APK of the app adds to the versionCode (`1000 * n` with `split_per_abi`), which must stay within Google Play's limit."),
        "name_marker": attr.string(doc = "The text of `name_template` that the build name of `version_file` replaces."),
        "name_template": attr.string(doc = "The versionName, with `name_marker` where Flutter's goes."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "version_file": attr.label(allow_files = True, doc = "`FlutterApplicationInfo.version_file`, or nothing."),
        "_build_name_flag": attr.label(default = Label("//flutter:build_name"), providers = [BuildSettingInfo]),
        "_build_number_flag": attr.label(default = Label("//flutter:build_number"), providers = [BuildSettingInfo]),
    },
)

def _rdf_version_text_impl(ctx):
    template = ctx.actions.declare_file(ctx.label.name + ".in")
    ctx.actions.write(template, "\n".join(ctx.attr.content))
    out = ctx.actions.declare_file(ctx.attr.out)
    args = _tool_args(ctx, "versiontext")
    args.add("--version", ctx.file.version)
    args.add("--template", template)
    args.add("--out", out)
    _tool(ctx, args, [ctx.file.version, template], [out], "RdfVersionText", "Writing %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_version_text = rule(
    doc = """A text file (as `write_file` writes `content`, one line each) with `@VERSION_CODE@` and
    `@VERSION_NAME@` (as the body of a Java string literal) replaced by the app's version.""",
    implementation = _rdf_version_text_impl,
    attrs = {
        "content": attr.string_list(),
        "out": attr.string(mandatory = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "version": attr.label(allow_single_file = True, mandatory = True, doc = "What `rdf_app_version` resolved."),
    },
)

# ---------------------------------------------------------------------------------------------------
# R classes, as AGP writes them: per library from its own symbol list, as bytecode.

def _rdf_symbols_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + "/R-def.txt")
    args = _tool_args(ctx, "symbols")
    args.add("--package=" + ctx.attr.package)
    args.add("--android-jar", ctx.file.android_jar)
    args.add("--out", out)
    args.add_all(ctx.files.srcs)
    _tool(ctx, args, ctx.files.srcs + [ctx.file.android_jar], [out], "RdfSymbols", "Resource symbols %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_symbols = rule(
    doc = "The symbols one project's own resources declare (AGP's ParseLibraryResourcesTask).",
    implementation = _rdf_symbols_impl,
    attrs = {
        "android_jar": attr.label(allow_single_file = True, mandatory = True),
        "package": attr.string(mandatory = True),
        "srcs": attr.label_list(allow_files = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

def _rdf_crashlytics_id_impl(ctx):
    outputs = []
    args = _tool_args(ctx, "crashlyticsid")
    args.add("--application-id=" + ctx.attr.application_id)
    args.add("--mapping", ctx.file.mapping)
    if ctx.attr.out:
        out = ctx.actions.declare_file(ctx.attr.out)
        args.add("--out", out)
        outputs.append(out)
    if ctx.file.src:
        out = ctx.actions.declare_file(ctx.label.name + ".ap_")
        args.add("--patch-in", ctx.file.src)
        args.add("--patch-out", out)
        outputs.append(out)
    inputs = [ctx.file.mapping] + ([ctx.file.src] if ctx.file.src else [])
    _tool(ctx, args, inputs, outputs, "RdfCrashlyticsId", "Crashlytics mapping file id %{label}")
    return [DefaultInfo(files = depset(outputs))]

rdf_crashlytics_id = rule(
    doc = """The Crashlytics mapping file id of a release, a hash of R8's mapping file: as a values file
(`out`), or written over the placeholder in the resource table of a resource archive (`src`).""",
    implementation = _rdf_crashlytics_id_impl,
    attrs = {
        "application_id": attr.string(mandatory = True),
        "mapping": attr.label(allow_single_file = True, mandatory = True, doc = "The mapping file of the release."),
        "out": attr.string(doc = "The values file to write, in a `values` directory."),
        "src": attr.label(allow_single_file = True, doc = "A resource archive whose table holds the placeholder."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

def _rlocation(ctx, file):
    if file.short_path.startswith("../"):
        return file.short_path[3:]
    return ctx.workspace_name + "/" + file.short_path

def _rdf_crashlytics_upload_config_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".json")
    files = []
    mapping = None
    if ctx.file.mapping:
        mapping = _rlocation(ctx, ctx.file.mapping)
        files.append(ctx.file.mapping)
    resource_file = None
    if ctx.file.resource_file:
        resource_file = _rlocation(ctx, ctx.file.resource_file)
        files.append(ctx.file.resource_file)
    symbols = []
    for f in ctx.files.symbols:
        if f.basename.endswith(".symbols"):
            symbols.append(_rlocation(ctx, f))
            files.append(f)
    payload = {
        "app_id": ctx.attr.app_id,
        "mapping": mapping,
        "resource_file": resource_file,
        "symbols": symbols,
    }
    ctx.actions.write(out, json.encode(payload) + "\n")
    return [
        DefaultInfo(
            files = depset([out]),
            runfiles = ctx.runfiles(files = [out] + files),
        ),
    ]

rdf_crashlytics_upload_config = rule(
    doc = "Writes the runfiles manifest read by `<app>_crashlytics_upload`.",
    implementation = _rdf_crashlytics_upload_config_impl,
    attrs = {
        "app_id": attr.string(doc = "Firebase app id (`google_app_id` from the pin), or empty."),
        "mapping": attr.label(allow_single_file = True, doc = "R8 mapping file, when minified and uploaded."),
        "resource_file": attr.label(allow_single_file = True, doc = "Crashlytics mapping file id values XML."),
        "symbols": attr.label_list(allow_files = True, doc = "Dart `.symbols` files (per ABI)."),
    },
)

def _rdf_r_jar_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".jar")
    args = _tool_args(ctx, "rjar")
    args.add("--mode=" + ctx.attr.mode)
    inputs = []
    if ctx.attr.package:
        args.add("--package=" + ctx.attr.package)
    if ctx.attr.final_ids:
        args.add("--final-ids")
    if ctx.file.local:
        args.add("--local", ctx.file.local)
        inputs.append(ctx.file.local)
    if ctx.file.rtxt:
        args.add("--rtxt", ctx.file.rtxt)
        inputs.append(ctx.file.rtxt)
    if ctx.file.android_jar:
        args.add("--android-jar", ctx.file.android_jar)
        inputs.append(ctx.file.android_jar)
    symbol_files = []
    for target, package in ctx.attr.deps.items():
        # One symbol file per target; its path is written when the action runs.
        args.add_all(target.files, before_each = "--dep", format_each = package + "=%s")
        symbol_files.append(target.files)
    for package in ctx.attr.empty_packages:
        args.add("--dep", package + "=")
    args.add("--out", out)
    _tool(ctx, args, depset(inputs, transitive = symbol_files), [out], "RdfRJar", "R classes %{label}")
    return [
        DefaultInfo(files = depset([out])),
        JavaInfo(output_jar = out, compile_jar = out, neverlink = ctx.attr.mode != "app"),
    ]

rdf_r_jar = rule(
    doc = """R classes as bytecode, written by AGP's own writer.

    `library`: what one library project compiles against (its own symbols, ids not final).
    `external`: the same for the AARs, in one jar. `app`: the classes the app packages, one per
    library from that library's own symbol list and the app's own, with aapt2's final ids.""",
    implementation = _rdf_r_jar_impl,
    attrs = {
        "android_jar": attr.label(allow_single_file = True),
        "deps": attr.label_keyed_string_dict(allow_files = True, doc = "Symbol file (an AAR's R.txt or a project's R-def.txt) to its package."),
        "empty_packages": attr.string_list(doc = "Packages of libraries without resources: they get an empty R class."),
        "final_ids": attr.bool(doc = "`app` mode: write the fields final (android.nonFinalResIds=false)."),
        "local": attr.label(allow_single_file = True, doc = "The project's own symbols (rdf_symbols)."),
        "mode": attr.string(mandatory = True, values = ["library", "external", "app"]),
        "package": attr.string(),
        "rtxt": attr.label(allow_single_file = True, doc = "aapt2's symbol list with the final ids."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# Native libraries, stripped as AGP's stripDebugSymbols does (the engine's are 390 MB each unstripped).

def _rdf_native_libs_impl(ctx):
    outs = []
    seen = {}
    pairs = []
    origin_of = _origins(ctx)
    origins = []
    for f in ctx.files.srcs:
        if not f.basename.endswith(".so") and not ctx.attr.rename:
            continue
        abi = ctx.attr.abi or f.dirname.split("/")[-1]
        if ctx.attr.abis and abi not in ctx.attr.abis:
            continue
        key = abi + "/" + (ctx.attr.rename or f.basename)
        n = seen.get(key, 0)
        seen[key] = n + 1

        # The same name from two sources: both are kept, and the packager decides (equal content, or
        # the app's `pickFirsts`, or an error).
        out = ctx.actions.declare_file("%s/%s%s" % (ctx.label.name, "dup%d/" % n if n else "", key))

        # As AGP does: a library llvm-strip cannot read is packaged as it is, with a warning;
        # a library matched by keepDebugSymbols is copied verbatim without stripping.
        args = _tool_args(ctx, "strip")
        args.add("--strip", ctx.executable.strip)
        args.add("--entry", "lib/" + key)
        args.add_all(ctx.attr.keep_debug_symbols, format_each = "--keep-debug-symbols=%s")
        if ctx.attr.min_sdk:
            args.add("--min-sdk", ctx.attr.min_sdk)
            args.add_all(ctx.attr.above_min_sdk, format_each = "--above-min-sdk=%s")
        args.add("--out", out)
        args.add(f)
        _tool(ctx, args, depset([f, ctx.executable.strip]), [out], "RdfStrip", "Stripping %s" % f.short_path)
        outs.append(out)
        pairs.append((abi, f, out))
        origins.append(struct(file = out, entry = "lib/" + key, origin = origin_of[f.path]))
    origins_info = RdfNativeOriginsInfo(libs = origins)
    if not ctx.attr.symbols:
        return [DefaultInfo(files = depset(outs)), origins_info]

    # For an app bundle: what each library loses when it is stripped, as AGP keeps it.
    symbols = ctx.actions.declare_file(ctx.label.name + "_symbols.zip")
    args = _tool_args(ctx, "nativesymbols")
    args.add("--objcopy", ctx.executable.objcopy)
    args.add("--level", ctx.attr.symbols)
    args.add_all(ctx.attr.keep_debug_symbols, format_each = "--keep-debug-symbols=%s")
    args.add("--out", symbols)
    for abi, f, out in pairs:
        args.add("%s=%s=%s" % (abi, f.path, out.path))
    _tool(
        ctx,
        args,
        depset([f for _, f, _ in pairs] + outs + [ctx.executable.objcopy]),
        [symbols],
        "RdfNativeSymbols",
        "Native debug symbols of %{label}",
    )
    return [DefaultInfo(files = depset(outs)), OutputGroupInfo(symbols = depset([symbols])), origins_info]

_MIN_SDK_ATTR = attr.int(doc = """The app's minSdk: a library the NDK built for a higher API (its
    `.note.android.ident`) fails the build, naming it. 0 for no check: the libraries of AARs and of
    the Gradle side are as their publisher built them.""")

_ABOVE_MIN_SDK_ATTR = attr.string_list(doc = """File names of libraries packaged even though they
    target a higher API than `min_sdk` (`native_above_min_sdk` of `flutter_android_app`).""")

_KEEP_DEBUG_SYMBOLS_ATTR = attr.string_list(doc = """Glob patterns (`packaging.jniLibs.keepDebugSymbols`) whose matched native libraries are neither stripped nor emitted as symbol files.""")

_SYMBOL_ATTRS = {
    "keep_debug_symbols": _KEEP_DEBUG_SYMBOLS_ATTR,
    "objcopy": attr.label(executable = True, cfg = "exec", allow_single_file = True, doc = "The NDK's llvm-objcopy; needed with `symbols`."),
    "symbols": attr.string(
        values = ["", "symbol_table", "full"],
        doc = "What an app bundle keeps of the libraries (AGP's `ndk.debugSymbolLevel`), in the output group `symbols`.",
    ),
}

rdf_native_libs = rule(
    implementation = _rdf_native_libs_impl,
    attrs = {
        "abi": attr.string(doc = "The ABI of every file, when the directory does not say."),
        "abis": attr.string_list(doc = "The ABIs to keep; all when empty."),
        "above_min_sdk": _ABOVE_MIN_SDK_ATTR,
        "min_sdk": _MIN_SDK_ATTR,
        "origins": _ORIGINS_ATTR,
        "rename": attr.string(doc = "The name the (one) library is packaged under: the AOT library is libapp.so."),
        "srcs": attr.label_list(allow_files = True),
        "strip": attr.label(executable = True, cfg = "exec", allow_single_file = True, mandatory = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    } | _SYMBOL_ATTRS,
)

def _rdf_native_dir_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".zip")
    origin_of = _origins(ctx)
    origins_info = RdfNativeOriginsInfo(libs = [
        struct(file = d, entry = "lib/%s/" % ctx.attr.abi, origin = origin_of[d.path])
        for d in ctx.files.srcs
    ])
    args = _tool_args(ctx, "nativedir")
    args.add("--abi", ctx.attr.abi)
    args.add("--strip", ctx.executable.strip)
    args.add_all(ctx.attr.keep_debug_symbols, format_each = "--keep-debug-symbols=%s")
    if ctx.attr.min_sdk:
        args.add("--min-sdk", ctx.attr.min_sdk)
        args.add_all(ctx.attr.above_min_sdk, format_each = "--above-min-sdk=%s")
    args.add_all(ctx.attr.jni_pick_firsts, format_each = "--jni-pick-first=%s")
    args.add("--out", out)
    args.add_all(ctx.files.srcs, expand_directories = False)
    if not ctx.attr.symbols:
        _tool(ctx, args, depset(ctx.files.srcs + [ctx.executable.strip]), [out], "RdfNativeDir", "Native libraries of %{label}")
        return [DefaultInfo(files = depset([out])), origins_info]
    symbols = ctx.actions.declare_file(ctx.label.name + "_symbols.zip")
    args.add("--objcopy", ctx.executable.objcopy)
    args.add("--level", ctx.attr.symbols)
    args.add("--symbols-out", symbols)
    _tool(
        ctx,
        args,
        depset(ctx.files.srcs + [ctx.executable.strip, ctx.executable.objcopy]),
        [out, symbols],
        "RdfNativeDir",
        "Native libraries of %{label}",
    )
    return [DefaultInfo(files = depset([out])), OutputGroupInfo(symbols = depset([symbols])), origins_info]

rdf_native_dir = rule(
    doc = """Directories of native libraries whose names are known only when they are built (the
    libraries of build hooks), as one zip part under `lib/<abi>/`: each checked to be of the ABI,
    and stripped.""",
    implementation = _rdf_native_dir_impl,
    attrs = {
        "abi": attr.string(mandatory = True),
        "above_min_sdk": _ABOVE_MIN_SDK_ATTR,
        "jni_pick_firsts": attr.string_list(),
        "min_sdk": _MIN_SDK_ATTR,
        "origins": _ORIGINS_ATTR,
        "srcs": attr.label_list(allow_files = True, doc = "Directories."),
        "strip": attr.label(executable = True, cfg = "exec", allow_single_file = True, mandatory = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    } | _SYMBOL_ATTRS,
)

def _rdf_page_size_check_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".txt")
    args = _tool_args(ctx, "pagesize")
    args.add("--level", ctx.attr.level)
    args.add("--out", out)
    args.add_all(ctx.attr.jni_excludes, format_each = "--jni-exclude=%s")
    inputs = []
    for t in ctx.attr.natives:
        for lib in t[RdfNativeOriginsInfo].libs:
            args.add("--lib", lib.entry)

            # A directory of rdf_native_dir (a tree artifact) goes as one path, which the checker
            # walks: `args.add` refuses a directory, and expanding it would break the pairing of
            # each --lib with one --lib-file.
            args.add_all("--lib-file", [lib.file], expand_directories = False)
            args.add("--lib-origin=" + lib.origin)
            inputs.append(lib.file)
    for t, origin in ctx.attr.zips.items():
        # lint-allow: depset-flatten the own files of a direct zip part (no closure), each paired with its origin
        for f in t.files.to_list():
            args.add("--zip", f)
            args.add("--zip-origin=" + origin)
            inputs.append(f)
    _tool(ctx, args, depset(inputs), [out], "RdfPageSizeCheck", "Checking the native libraries of %{label} for 16 KB pages")
    return [DefaultInfo(files = depset([out]))]

rdf_page_size_check = rule(
    doc = """Checks that the 64-bit native libraries of an app load on devices with 16 KB memory pages:
    every LOAD segment aligned to 16 KB, and no RELRO segment that ends inside a 16 KB page with
    writable data after it in its LOAD segment. One message names every wrong library and its origin;
    `level` says whether it is a warning or fails the build. Its output is the message, empty when
    all is well: an APK and the bundle name it as a validation.""",
    implementation = _rdf_page_size_check_impl,
    attrs = {
        "jni_excludes": attr.string_list(doc = "The app's `packaging.jniLibs.excludes`: libraries that are not packaged."),
        "level": attr.string(mandatory = True, values = ["warn", "error"]),
        "natives": attr.label_list(providers = [RdfNativeOriginsInfo], doc = "rdf_native_libs and rdf_native_dir targets."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "zips": attr.label_keyed_string_dict(allow_files = True, doc = """Zip parts with native libraries (the AARs of the build), to
            their origin. Every ABI of a part is checked: the bundle carries them all."""),
    },
)

def _rdf_native_part_group_impl(ctx):
    libs = []
    for s in ctx.attr.srcs:
        if RdfNativeOriginsInfo in s:
            libs.extend(s[RdfNativeOriginsInfo].libs)
    return [
        DefaultInfo(files = depset(transitive = [s[DefaultInfo].files for s in ctx.attr.srcs])),
        RdfNativeOriginsInfo(libs = libs),
    ]

rdf_native_part_group = rule(
    doc = "Groups native library / native dir targets, forwarding DefaultInfo files and RdfNativeOriginsInfo.",
    implementation = _rdf_native_part_group_impl,
    attrs = {
        "srcs": attr.label_list(allow_files = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# CMake: one Android Gradle project and one ABI, built offline with Ninja and the NDK.

CMAKE_EXECUTION_REQUIREMENTS = {"block-network": "1"}

def _rdf_cmake_impl(ctx):
    if ctx.attr.prefab:
        fail("android_model: CMake project %s requires `prefab` packages, which are not supported. Build it with `gradle_fallback` on the pin target instead." % (ctx.attr.project or str(ctx.label)))
    if not ctx.executable.cmake or not ctx.executable.ninja:
        ver = (ctx.attr.cmake_version or "3.22.1").removesuffix("+")
        fail("android_model: Android SDK lacks cmake;%s. Install with: sdkmanager \"cmake;%s\"" % (ver, ver))
    out = ctx.actions.declare_directory(ctx.label.name)
    args = _tool_args(ctx, "cmake")
    args.add("--cmake", ctx.executable.cmake)
    args.add("--ninja", ctx.executable.ninja)
    args.add("--toolchain", ctx.file.toolchain)
    args.add("--cmakelists", ctx.file.cmake_lists)
    args.add("--abi", ctx.attr.abi)
    args.add("--platform", ctx.attr.platform)
    args.add("--stl", ctx.attr.stl)
    args.add("--build-type", ctx.attr.build_type)
    args.add("--out", out.path)
    if ctx.attr.project:
        args.add("--project", ctx.attr.project)
    args.add_all(ctx.attr.arguments, before_each = "--arg")
    args.add_all(ctx.attr.c_flags, before_each = "--cflag")
    args.add_all(ctx.attr.cpp_flags, before_each = "--cppflag")
    args.add_all(ctx.attr.targets, before_each = "--target")
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    inputs = depset([ctx.file.cmake_lists, ctx.file.toolchain] + ctx.files.srcs + ctx.files.ndk_files + ctx.files.cmake_files)
    ctx.actions.run(
        toolchain = None,
        executable = ctx.executable.tool,
        arguments = [args],
        inputs = inputs,
        tools = [ctx.executable.cmake, ctx.executable.ninja],
        outputs = [out],
        mnemonic = "RdfCmake",
        progress_message = "CMake %s (%s) %%{label}" % (ctx.attr.project or "", ctx.attr.abi),
        execution_requirements = CMAKE_EXECUTION_REQUIREMENTS,
    )
    return [DefaultInfo(files = depset([out]), runfiles = ctx.runfiles(files = [out]))]

rdf_cmake = rule(
    doc = "Runs CMake and Ninja offline for one Android Gradle project and one ABI; outputs a directory of `.so` files.",
    implementation = _rdf_cmake_impl,
    attrs = {
        "abi": attr.string(mandatory = True, doc = "Target Android ABI, for example `arm64-v8a` or `x86_64`."),
        "arguments": attr.string_list(doc = "CMake arguments from the Gradle model."),
        "build_type": attr.string(default = "Debug", doc = "CMake build type (`Debug`, `Release`, `RelWithDebInfo`, `MinSizeRel`)."),
        "c_flags": attr.string_list(doc = "C compiler flags from the Gradle model."),
        "cmake": attr.label(allow_single_file = True, executable = True, cfg = "exec", doc = "The `cmake` executable of the Android SDK."),
        "cmake_files": attr.label_list(allow_files = True, doc = "Supporting files of the SDK's CMake installation (`share/`, etc.)."),
        "cmake_lists": attr.label(allow_single_file = True, mandatory = True, doc = "The project's `CMakeLists.txt`."),
        "cmake_version": attr.string(doc = "The CMake version the project asks for (used in the missing-SDK error message)."),
        "cpp_flags": attr.string_list(doc = "C++ compiler flags from the Gradle model."),
        "ndk_files": attr.label_list(allow_files = True, doc = "Files of the Android NDK (`build/cmake/`, `toolchains/`, `meta/`, `source.properties`)."),
        "ninja": attr.label(allow_single_file = True, executable = True, cfg = "exec", doc = "The `ninja` executable."),
        "platform": attr.string(mandatory = True, doc = "Android platform level (`ANDROID_PLATFORM`, for example `android-24`)."),
        "prefab": attr.bool(doc = "Whether the project requires `prefab` packages (refused)."),
        "project": attr.string(doc = "Gradle project path (for error messages and progress)."),
        "srcs": attr.label_list(allow_files = True, doc = "Project sources, including files referenced outside `android/` such as `../src`."),
        "stl": attr.string(default = "c++_static", doc = "C++ STL (`ANDROID_STL`, for example `c++_static` or `c++_shared`)."),
        "targets": attr.string_list(doc = "CMake targets to build; all default targets when empty."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "toolchain": attr.label(allow_single_file = True, mandatory = True, doc = "The NDK's `android.toolchain.cmake`."),
    },
)

# ---------------------------------------------------------------------------------------------------
# A zip part: files that go into an APK as they are (assets), compressed once here.

def _package_relative(f):
    path = f.short_path
    if path.startswith("../"):
        path = path.split("/", 2)[2]
    package = f.owner.package
    return path[len(package) + 1:] if package and path.startswith(package + "/") else path

def _rdf_native_assets_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".json")
    if not ctx.files.assets:
        ctx.actions.write(out, '{"format-version":[1,0,0],"native-assets":{}}\n')
        return [DefaultInfo(files = depset([out]))]
    args = _tool_args(ctx, "nativeassets")
    args.add("--out", out)
    trees = []
    for target in ctx.attr.assets:
        args.add_all(target.files, expand_directories = False)
        trees.append(target.files)
    _tool(ctx, args, depset(transitive = trees), [out], "RdfNativeAssets", "Native-assets manifest of %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_native_assets = rule(
    doc = "The native-assets manifest that lists the targets of every `flutter_assets` directory given.",
    implementation = _rdf_native_assets_impl,
    attrs = {
        "assets": attr.label_list(allow_files = True, mandatory = True, doc = "The `flutter_assets` directory of the Dart payload of each ABI."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

def _kept_asset(prefix, ignored):
    return lambda f: None if asset_ignored(f.tree_relative_path, ignored) else "%s/%s=%s" % (prefix, f.tree_relative_path, f.path)

def _rdf_zip_part_impl(ctx):
    if ctx.attr.note:
        # buildifier: disable=print
        print(ctx.attr.note)
    out = ctx.actions.declare_file(ctx.label.name + ".zip")
    args = _tool_args(ctx, "zip")
    if ctx.attr.store:
        args.add("--store")
    if ctx.attr.release:
        args.add("--release")
    args.add_all(ctx.attr.no_compress, format_each = "--no-compress=%s")
    args.add("--out", out)
    inputs = []
    trees = []
    ignored = ctx.attr.ignored

    # Before the trees: the first file of a name is the one the part holds.
    for target, name in ctx.attr.files.items():
        args.add_all(target.files, format_each = name + "=%s")
        trees.append(target.files)
    for target, prefix in ctx.attr.trees.items():
        # A directory is passed as it is; the tool walks it.
        if ignored:
            args.add_all(target.files, map_each = _kept_asset(prefix, ignored), allow_closure = True)
        else:
            args.add_all(target.files, format_each = prefix + "=%s", expand_directories = False)
        trees.append(target.files)
    for f in ctx.files.srcs:
        rel = _package_relative(f)
        name = None
        for root in ctx.attr.roots:
            if rel.startswith(root + "/"):
                name = rel[len(root) + 1:]
                break
        if name == None:
            fail("%s: %s is under none of the roots %s" % (ctx.label, rel, ctx.attr.roots))
        if asset_ignored(name, ignored):
            continue
        args.add("%s/%s=%s" % (ctx.attr.prefix, name, f.path))
        inputs.append(f)
    _tool(ctx, args, depset(inputs, transitive = trees), [out], "RdfZip", "Zipping %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_zip_part = rule(
    implementation = _rdf_zip_part_impl,
    attrs = {
        "files": attr.label_keyed_string_dict(allow_files = True, doc = "File to its path in the APK; wins over the same path in a tree."),
        "ignored": attr.string_list(doc = "Patterns of the files of `srcs` and `trees` that stay out, as `ignoreAssetsPattern` has them."),
        "no_compress": attr.string_list(),
        "note": attr.string(doc = "Optional build-time note printed once when this target is analyzed."),
        "prefix": attr.string(default = "assets"),
        "release": attr.bool(doc = "Compress as a release build does."),
        "roots": attr.string_list(doc = "Package-relative directories of `srcs`; a file's name in the APK is `prefix` and its path under its root."),
        "srcs": attr.label_list(allow_files = True),
        "store": attr.bool(doc = "No compression (a split that is rewritten on every Dart edit)."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "trees": attr.label_keyed_string_dict(allow_files = True, doc = "Directory to its path in the APK."),
    },
)

# ---------------------------------------------------------------------------------------------------
# Package, align and sign one APK (the whole app, the base, or one split) in one worker request.

_DEBUG_ABIS_ATTRS = {
    "check_debug_abis": attr.bool(doc = "Whether `--@rules_flutter//flutter:android_abis` applies to this target (debug variants only)."),
    "debug_allowed_abis": attr.string_list(doc = "Allowed ABIs for this debug variant when `--@rules_flutter//flutter:android_abis` is set."),
    "_android_abis_flag": attr.label(default = Label("//flutter:android_abis")),
}

def _narrow_debug_abis(ctx, target_abis):
    """Intersects `target_abis` (or `debug_allowed_abis` when empty) with `--@rules_flutter//flutter:android_abis`.

    Fails with an actionable message naming both sets when the intersection is empty.
    """
    if not ctx.attr.check_debug_abis:
        return target_abis
    flag_abis = ctx.attr._android_abis_flag[BuildSettingInfo].value
    if not flag_abis:
        return target_abis
    allowed = target_abis or ctx.attr.debug_allowed_abis
    narrowed = [a for a in allowed if a in flag_abis]
    if not narrowed:
        target_desc = ", ".join(allowed)
        fail((
            "\n%s: `--@rules_flutter//flutter:android_abis=%s` has no overlap with the target's ABIs (%s). " +
            "Pass one of %s, or omit `--@rules_flutter//flutter:android_abis`."
        ) % (
            ctx.label,
            ",".join(flag_abis),
            target_desc,
            target_desc,
        ))
    return narrowed

def _rdf_apk_impl(ctx):
    narrowed_abis = _narrow_debug_abis(ctx, ctx.attr.abis)
    apk_abis = narrowed_abis if ctx.attr.filter_apk_abis else ctx.attr.abis
    unsigned = ctx.attr.signing == "none"
    out = ctx.actions.declare_file(ctx.label.name + ("-unsigned.apk" if unsigned else ".apk"))
    res_jars = ctx.files.java_resource_jars + _runtime_jars(ctx.attr.java_resource_deps)
    args = _tool_args(ctx, "pack")
    args.add("--out", out)
    entries = []
    for target, name in ctx.attr.entries.items():
        args.add_all(target.files, before_each = "--entry", format_each = name + "=%s")
        entries.append(target.files)
    for target, name in ctx.attr.stored_entries.items():
        args.add_all(target.files, before_each = "--stored-entry", format_each = name + "=%s")
        entries.append(target.files)
    stored = []
    for attr_name, flag in (("stored_files", "--stored-file"), ("stored_trees", "--stored-tree"), ("stored_overlays", "--stored-overlay")):
        for target, name in getattr(ctx.attr, attr_name).items():
            # A directory is passed as it is; the tool walks it.
            args.add_all(target.files, before_each = flag, format_each = name + "=%s", expand_directories = False)
            stored.append(target.files)
    args.add_all(ctx.files.dex, before_each = "--dex")
    if ctx.attr.dex_store:
        args.add("--dex-store")
    for f in ctx.files.native_libs:
        args.add("--native", "%s=%s" % (f.dirname.split("/")[-1], f.path))
    if ctx.attr.native_compress:
        args.add("--native-compress")
    args.add_all(ctx.files.zips, before_each = "--zip")
    args.add_all(apk_abis, format_each = "--abi=%s")
    args.add_all(ctx.files.resources, before_each = "--resources")
    args.add_all(res_jars, before_each = "--java-res")
    args.add_all(ctx.attr.excludes, format_each = "--exclude=%s")
    args.add_all(ctx.attr.pick_firsts, format_each = "--pick-first=%s")
    args.add_all(ctx.attr.merges, format_each = "--merge=%s")
    args.add_all(ctx.attr.jni_excludes, format_each = "--jni-exclude=%s")
    args.add_all(ctx.attr.jni_pick_firsts, format_each = "--jni-pick-first=%s")
    args.add_all(ctx.attr.no_compress, format_each = "--no-compress=%s")
    if ctx.attr.release:
        args.add("--release")
    inputs = ctx.files.dex + ctx.files.native_libs + ctx.files.zips + ctx.files.resources + res_jars
    if unsigned:
        # A key of the user's never enters the build: the APK is aligned here and signed by
        # `bazel run <name>_sign`, outside the action graph.
        args.add("--unsigned")
    else:
        # The debug key (see _DEBUG_KEY_ATTRS).
        inputs.append(_add_debug_key(ctx, args))
        args.add("--min-sdk", ctx.attr.min_sdk)
        v1 = ctx.attr.v1_signing
        if v1 == "true" or (v1 == "" and ctx.attr.min_sdk < 24):
            args.add("--v1")
        if ctx.attr.v2_signing == "false":
            args.add("--no-v2")
        if ctx.attr.v3_signing == "true":
            args.add("--v3")
    _tool(ctx, args, depset(inputs, transitive = entries + stored), [out], "RdfApk", "Packaging and signing %{label}")
    groups = {"_validation": depset(ctx.files.validations)}
    seed_files = [f for f in (ctx.file.seed_apk, ctx.file.seed_kernel) if f != None]
    if seed_files:
        groups["flutter_stock_dev_seed_apk"] = depset(seed_files)
    app_info = ctx.attr.flutter_bundles[0][FlutterApplicationInfo] if ctx.attr.flutter_bundles else None
    mode = ctx.attr.flutter_mode or (
        app_info.mode if app_info else (
            "debug" if not ctx.attr.release else (
                "profile" if ctx.attr._profile_flag[BuildSettingInfo].value else "release"
            )
        )
    )
    symbols = depset(transitive = [b[FlutterApplicationInfo].debug_info for b in ctx.attr.flutter_bundles])
    providers = [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(**groups),
        make_flutter_bundle_info(
            platform = "android",
            mode = mode,
            bundle = out,
            app_name = app_info.package_name if app_info else None,
            application_id = ctx.attr.application_id,
            symbols = symbols,
            application = app_info,
        ),
    ]
    if ctx.attr.application_id and not unsigned:
        providers.append(RdfApkInfo(apk = out, application_id = ctx.attr.application_id))
    return providers

rdf_apk = rule(
    implementation = _rdf_apk_impl,
    attrs = {
        "abis": attr.string_list(doc = "The ABIs of this APK: native libraries of other ABIs in `zips` are left out. All when empty."),
        "application_id": attr.string(doc = "The application id, for an APK a test runner installs (the whole app)."),
        "dex": attr.label_list(allow_files = True),
        "dex_store": attr.bool(doc = "Package dex files uncompressed."),
        "entries": attr.label_keyed_string_dict(allow_files = True, doc = "File to its name in the APK."),
        "excludes": attr.string_list(),
        "flutter_bundles": attr.label_list(providers = [FlutterApplicationInfo], doc = "Dart ABI bundles packaged in this APK."),
        "flutter_mode": attr.string(doc = "Flutter build mode (`\"debug\"`, `\"profile\"`, or `\"release\"`)."),
        "_profile_flag": attr.label(default = Label("//flutter:profile"), providers = [BuildSettingInfo]),
        "filter_apk_abis": attr.bool(default = True, doc = "Whether narrowed debug ABIs are passed as `--abi` to the packer."),
        "java_resource_deps": attr.label_list(providers = [JavaInfo]),
        "java_resource_jars": attr.label_list(allow_files = [".jar"]),
        "jni_excludes": attr.string_list(),
        "jni_pick_firsts": attr.string_list(),
        "merges": attr.string_list(),
        "min_sdk": attr.int(mandatory = True),
        "native_compress": attr.bool(doc = "Legacy packaging: native libraries compressed, extracted at install."),
        "native_libs": attr.label_list(allow_files = True),
        "no_compress": attr.string_list(),
        "pick_firsts": attr.string_list(),
        "release": attr.bool(doc = "Compress as a release build does."),
        "resources": attr.label_list(allow_files = True),
        "seed_apk": attr.label(allow_single_file = [".apk"], doc = "Debug APK whose `kernel_blob.bin` is the seed kernel (`flutter_stock_dev_seed_apk`)."),
        "seed_kernel": attr.label(allow_single_file = [".dill"], doc = "Seed kernel packed into `seed_apk`, for `--initialize-from-dill` (`flutter_stock_dev_seed_apk`)."),
        "stored_entries": attr.label_keyed_string_dict(allow_files = True, doc = "File to its name in the APK, never compressed."),
        "stored_files": attr.label_keyed_string_dict(allow_files = True, doc = "File to its name in the APK, never compressed, where a zip part's files go (the first of a name wins)."),
        "stored_overlays": attr.label_keyed_string_dict(allow_files = True, doc = "File to its name in the APK, never compressed, as part of `stored_trees`: it replaces the tree's file of that name."),
        "stored_trees": attr.label_keyed_string_dict(allow_files = True, doc = "Directory to its path in the APK: its files, never compressed, sorted by name together with `stored_overlays`. What `rdf_zip_part(store = True, trees = ...)` packs, without the zip."),
        "signing": attr.string(
            default = "debug",
            values = ["debug", "none"],
            doc = "`debug`: signed here with the debug key (`debug_key`). `none`: left unsigned; a release key signs outside the build.",
        ),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "v1_signing": attr.string(values = ["", "true", "false"], doc = "The signing configuration's enableV1Signing; empty for AGP's default."),
        "v2_signing": attr.string(values = ["", "true", "false"]),
        "v3_signing": attr.string(values = ["", "true", "false"]),
        "validations": attr.label_list(allow_files = True, doc = "Checks that must pass for this APK to build (the pin is not stale)."),
        "zips": attr.label_list(allow_files = True),
    } | _DEBUG_KEY_ATTRS | _DEBUG_ABIS_ATTRS,
)

# ---------------------------------------------------------------------------------------------------
# An app bundle: the base module, put together as AGP's module task does, through bundletool.

def _rdf_bundle_impl(ctx):
    _narrow_debug_abis(ctx, ctx.attr.debug_allowed_abis)
    unsigned = ctx.attr.signing == "none"
    out = ctx.actions.declare_file(ctx.label.name + ("-unsigned.aab" if unsigned else ".aab"))
    res_jars = ctx.files.java_resource_jars + _runtime_jars(ctx.attr.java_resource_deps)
    args = _tool_args(ctx, "bundle")
    args.add("--out", out)
    args.add("--resources", ctx.file.resources)
    entries = []
    for target, name in ctx.attr.root_entries.items():
        args.add_all(target.files, before_each = "--root-entry", format_each = name + "=%s")
        entries.append(target.files)
    for target, name in ctx.attr.metadata.items():
        args.add_all(target.files, before_each = "--metadata", format_each = name + "=%s")
        entries.append(target.files)
    args.add_all(ctx.files.dex, before_each = "--dex")
    for f in ctx.files.native_libs:
        args.add("--native", "%s=%s" % (f.dirname.split("/")[-1], f.path))
    if not ctx.attr.native_compress:
        args.add("--uncompressed-native-libs")
    args.add_all(ctx.files.zips, before_each = "--zip")
    args.add_all(res_jars, before_each = "--java-res")
    args.add_all(ctx.attr.excludes, format_each = "--exclude=%s")
    args.add_all(ctx.attr.pick_firsts, format_each = "--pick-first=%s")
    args.add_all(ctx.attr.merges, format_each = "--merge=%s")
    args.add_all(ctx.attr.jni_excludes, format_each = "--jni-exclude=%s")
    args.add_all(ctx.attr.jni_pick_firsts, format_each = "--jni-pick-first=%s")
    args.add_all(ctx.attr.no_splits, format_each = "--no-split=%s")
    args.add_all(ctx.attr.uncompressed_globs, format_each = "--uncompressed-glob=%s")
    if not ctx.attr.store_archive:
        args.add("--no-store-archive")
    args.add("--min-sdk", ctx.attr.min_sdk)
    args.add_all(ctx.files.symbols, before_each = "--symbols")
    inputs = ctx.files.dex + ctx.files.native_libs + ctx.files.zips + ctx.files.symbols + res_jars + [ctx.file.resources]
    if unsigned:
        args.add("--unsigned")
    else:
        inputs.append(_add_debug_key(ctx, args))
    _tool(ctx, args, depset(inputs, transitive = entries), [out], "RdfBundle", "Bundling %{label}")
    app_info = ctx.attr.flutter_bundles[0][FlutterApplicationInfo] if ctx.attr.flutter_bundles else None
    mode = ctx.attr.flutter_mode or (
        app_info.mode if app_info else (
            "profile" if ctx.attr._profile_flag[BuildSettingInfo].value else ("debug" if ctx.attr.signing == "debug" else "release")
        )
    )
    symbols = depset(
        direct = ctx.files.symbols,
        transitive = [b[FlutterApplicationInfo].debug_info for b in ctx.attr.flutter_bundles],
    )
    return [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(_validation = depset(ctx.files.validations)),
        make_flutter_bundle_info(
            platform = "android",
            mode = mode,
            bundle = out,
            app_name = app_info.package_name if app_info else None,
            application_id = ctx.attr.application_id,
            symbols = symbols,
            application = app_info,
        ),
    ]

rdf_bundle_impl_for_test = _rdf_bundle_impl

def _rdf_dependency_report_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".pb")
    args = _tool_args(ctx, "dependencies")
    args.add("--out", out)
    args.add_all(ctx.attr.libraries, format_each = "--library=%s")
    args.add_all(ctx.attr.library_dependencies, format_each = "--library-dependencies=%s")
    args.add_all(ctx.attr.module_dependencies, format_each = "--module-dependency=%s")
    args.add_all(ctx.attr.repositories, format_each = "--repository=%s")
    _tool(ctx, args, depset(), [out], "RdfDependencyReport", "Dependency report of %{label}")
    return [DefaultInfo(files = depset([out]))]

rdf_dependency_report = rule(
    doc = """The dependency report of an app bundle (`dependencies.pb`): the Maven libraries of the app,
    which depends on which and where each came from, as the pin recorded them from AGP's own task.""",
    implementation = _rdf_dependency_report_impl,
    attrs = {
        "libraries": attr.string_list(doc = "`<group:name:version>|<index of its repository, or -1>|<sha256 of its artifact, or empty>`."),
        "library_dependencies": attr.string_list(doc = "`<index>=<index>,...`: a library and the libraries it depends on."),
        "module_dependencies": attr.string_list(doc = "Indices of the libraries the app's projects depend on."),
        "repositories": attr.string_list(doc = "`maven=<url>` or `ivy=<url>`."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

rdf_bundle = rule(
    doc = """An app bundle (.aab) with one module, `base`, built by bundletool (the version AGP uses).

    The module is what AGP's module task makes: the manifest and the resources in proto format, the
    dex files, the native libraries, the assets, and the Java resources under `root/`.""",
    implementation = _rdf_bundle_impl,
    attrs = {
        "application_id": attr.string(doc = "The application id packaged in this app bundle."),
        "dex": attr.label_list(allow_files = True),
        "excludes": attr.string_list(),
        "flutter_bundles": attr.label_list(providers = [FlutterApplicationInfo], doc = "Dart ABI bundles packaged in this app bundle."),
        "flutter_mode": attr.string(doc = "Flutter build mode (`\"debug\"`, `\"profile\"`, or `\"release\"`)."),
        "_profile_flag": attr.label(default = Label("//flutter:profile"), providers = [BuildSettingInfo]),
        "filter_apk_abis": attr.bool(default = True, doc = "Whether narrowed debug ABIs are passed as `--abi` to the packer."),
        "java_resource_deps": attr.label_list(providers = [JavaInfo]),
        "java_resource_jars": attr.label_list(allow_files = [".jar"]),
        "jni_excludes": attr.string_list(),
        "jni_pick_firsts": attr.string_list(),
        "merges": attr.string_list(),
        "metadata": attr.label_keyed_string_dict(allow_files = True, doc = "File to `<directory>/<name>` under BUNDLE-METADATA."),
        "min_sdk": attr.int(mandatory = True),
        "native_compress": attr.bool(doc = "Legacy packaging: native libraries compressed in the APKs made from the bundle."),
        "native_libs": attr.label_list(allow_files = True),
        "no_splits": attr.string_list(doc = "Dimensions the store must not split the module by: ABI, SCREEN_DENSITY, LANGUAGE."),
        "pick_firsts": attr.string_list(),
        "resources": attr.label(allow_single_file = True, mandatory = True, doc = "The linked resources, proto format."),
        "root_entries": attr.label_keyed_string_dict(allow_files = True, doc = "File to its path under the module's `root/`."),
        "signing": attr.string(default = "debug", values = ["debug", "none"]),
        "store_archive": attr.bool(default = True),
        "symbols": attr.label_list(allow_files = True, doc = "Native debug symbols (`<abi>/<library>.sym`), under BUNDLE-METADATA."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "uncompressed_globs": attr.string_list(),
        "validations": attr.label_list(allow_files = True),
        "zips": attr.label_list(allow_files = True, doc = "Asset parts (entries under assets/)."),
    } | _DEBUG_KEY_ATTRS | _DEBUG_ABIS_ATTRS,
)

# ---------------------------------------------------------------------------------------------------
# The pin is stale when a file it was computed from changed.

def _rdf_pin_check_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".ok")
    args = _tool_args(ctx, "pincheck")
    args.add("--out", out)
    args.add("--model=" + ctx.attr.model)
    args.add("--pin=" + ctx.attr.pin_command)
    by_path = {}
    for f in ctx.files.srcs:
        path = _package_relative(f)
        by_path[path.removeprefix(ctx.attr.hub_prefix) if ctx.attr.hub_prefix else path] = f
    for path, sha in ctx.attr.inputs.items():
        f = by_path.get(path)
        args.add("--input-path=" + path)
        args.add("--input-sha=" + sha)
        args.add("--input-file=" + (f.path if f else ""))
    for path, sha in ctx.attr.optional_inputs.items():
        f = by_path.get(path)
        args.add("--input-path=" + path)
        args.add("--input-sha=" + sha)
        args.add("--input-file=" + (f.path if f else ""))

    # A directory's list of files, against the pin's hash of it. The tool sorts out which file is in
    # which directory: one can lie in another.
    args.add_all(["%s=%s" % d for d in ctx.attr.input_dirs.items()], format_each = "--input-dir=%s")
    args.add_all(["%s=%s" % d for d in ctx.attr.jar_dirs.items()], format_each = "--jar-dir=%s")
    if ctx.attr.input_dirs or ctx.attr.jar_dirs:
        args.add_all(sorted(by_path), format_each = "--input-dir-file=%s")

    # Files and folders above the app, where the hub links them (`ws/<path>`), named `//<path>`.
    by_ws = {_package_relative(f).removeprefix("ws/"): f for f in ctx.files.workspace_srcs}
    for path, sha in ctx.attr.workspace_inputs.items():
        f = by_ws.get(path)
        args.add("--input-path=//" + path)
        args.add("--input-sha=" + sha)
        args.add("--input-file=" + (f.path if f else ""))
    args.add_all(["%s=%s" % d for d in ctx.attr.workspace_input_dirs.items()], format_each = "--input-dir=//%s")
    args.add_all(["%s=%s" % d for d in ctx.attr.workspace_jar_dirs.items()], format_each = "--jar-dir=//%s")
    if ctx.attr.workspace_input_dirs or ctx.attr.workspace_jar_dirs:
        args.add_all(sorted(by_ws), format_each = "--input-dir-file=//%s")

    # The plugins of the lock that have an Android side: the pin's against the build's.
    if ctx.attr.check_plugins and ctx.files.plugin_list:
        args.add("--plugin-list", ctx.files.plugin_list[0])
        args.add_all(ctx.attr.plugins, format_each = "--plugin=%s")
        if ctx.attr.records_packages:
            args.add("--pin-records-packages")
            args.add_all(ctx.attr.packages, format_each = "--pin-package=%s")
    _tool(ctx, args, ctx.files.srcs + ctx.files.workspace_srcs + ctx.files.plugin_list, [out], "RdfPinCheck", "Checking that %s is current" % ctx.attr.model)
    return [DefaultInfo(files = depset([out]))]

rdf_pin_check = rule(
    implementation = _rdf_pin_check_impl,
    attrs = {
        "hub_prefix": attr.string(doc = "Where the hub links the app's directory; a file under it is named by the rest of its path."),
        "check_plugins": attr.bool(doc = "Whether the pin records its plugins (a pin of an app without Flutter has none to check)."),
        "input_dirs": attr.string_dict(doc = "Package-relative directory to the sha256 of the sorted list of its files the pin recorded (`srcs` holds the files there now)."),
        "inputs": attr.string_dict(doc = "Package-relative path to the sha256 the pin recorded."),
        "jar_dirs": attr.string_dict(doc = "Package-relative directory a `fileTree` takes libraries from, to the sha256 of the sorted list of its .jar and .aar files the pin recorded."),
        "optional_inputs": attr.string_dict(doc = "Package-relative path of a file Gradle reads only when it exists, to the sha256 the pin recorded or `absent`."),
        "workspace_input_dirs": attr.string_dict(doc = "A folder of build logic above the app (path in the workspace) to the sha256 of the sorted list of its files the pin recorded."),
        "workspace_jar_dirs": attr.string_dict(doc = "The same as `jar_dirs` for a directory above the app or in a library project (path in the workspace)."),
        "workspace_inputs": attr.string_dict(doc = "Path in the workspace of a file above the app to the sha256 the pin recorded."),
        "workspace_srcs": attr.label_list(allow_files = True, doc = "The files above the app where the hub links them (`ws/<path in the workspace>`)."),
        "model": attr.string(mandatory = True),
        "pin_command": attr.string(mandatory = True),
        "plugin_list": attr.label(allow_files = True, doc = "The build's own list, one `<name> <version>` a line (the application's `android_plugins` output group); nothing when the app names no lock."),
        "plugins": attr.string_list(doc = "`<name> <version>` of the plugins with an Android side that the pin was written for."),
        "packages": attr.string_list(doc = "`<name> <version>` of every package of the lock the pin was written for (its `lock_packages`)."),
        "records_packages": attr.bool(doc = "Whether the pin records `packages` (a pin written before it did has none)."),
        "srcs": attr.label_list(allow_files = True),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# The escape hatch: one plugin project built by Gradle itself, as one action the machine decides.

# Gradle runs where the app's Android project is, with the machine's Gradle home, JDK and Android
# SDK: not in a sandbox and not on a remote executor. Those decide the AAR as much as the declared
# inputs (the project's sources, the app's Gradle files, the pin) do, and none of them is in the
# action's key, so the result is not cached either (`no-cache`): a disk or remote cache shared with
# another machine, or kept across a JDK or Android SDK update, would hand back an AAR built by
# another toolchain. Within one output base the action still runs only when a declared input changes.
# `local` alone keeps Bazel 9 from caching it; `no-cache` says so, and holds when `local` is dropped
# (`--modify_execution_info=RdfGradleAar=-local`) or a release changes what `local` implies.
GRADLE_AAR_EXECUTION_REQUIREMENTS = {"local": "1", "no-cache": "1", "no-remote": "1", "no-sandbox": "1"}

def _rdf_gradle_aar_impl(ctx):
    classes = ctx.actions.declare_file(ctx.label.name + "/classes.jar")
    manifest = ctx.actions.declare_file(ctx.label.name + "/AndroidManifest.xml")
    rtxt = ctx.actions.declare_file(ctx.label.name + "/R.txt")
    res = ctx.actions.declare_directory(ctx.label.name + "/res")
    assets = ctx.actions.declare_directory(ctx.label.name + "/assets")

    # The library's consumer rules and baseline profile, for a release build: empty when the AAR
    # has none (Gradle decides, so the outputs always exist).
    proguard = ctx.actions.declare_file(ctx.label.name + "/proguard.txt")
    profile = ctx.actions.declare_file(ctx.label.name + "/baseline-prof.txt")
    args = _tool_args(ctx, "gradle-aar")
    args.add("--android", ctx.attr.android_dir)
    args.add("--project", ctx.attr.project)
    args.add("--variant", ctx.attr.variant)
    args.add("--init", ctx.file.init)
    args.add("--classes", classes)
    args.add("--manifest", manifest)
    args.add("--rtxt", rtxt)
    args.add("--res", res.path)
    args.add("--assets", assets.path)
    args.add("--proguard", proguard)
    args.add("--baseline-profile", profile)

    # The AAR's native libraries (`jni/<abi>/*.so`), one directory per ABI of the app. Their names are
    # known only once Gradle has built them, so the app packages the directories as it does the
    # libraries of build hooks.
    jni = {abi: ctx.actions.declare_directory(ctx.label.name + "/jni/" + abi) for abi in ctx.attr.abis}
    for abi, d in jni.items():
        args.add("--jni", "%s=%s" % (abi, d.path))
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    ctx.actions.run(
        toolchain = None,
        executable = ctx.executable.tool,
        arguments = [args],
        inputs = ctx.files.srcs + [ctx.file.init],
        outputs = [classes, manifest, rtxt, res, assets, proguard, profile] + jni.values(),
        mnemonic = "RdfGradleAar",
        progress_message = "Gradle builds project %s (gradle_fallback) for %%{label}" % ctx.attr.project,
        execution_requirements = GRADLE_AAR_EXECUTION_REQUIREMENTS,
        use_default_shell_env = True,
    )
    return [
        DefaultInfo(files = depset([classes])),
        JavaInfo(output_jar = classes, compile_jar = classes),
        OutputGroupInfo(
            assets = depset([assets]),
            baseline_profile = depset([profile]),
            consumer_rules = depset([proguard]),
            manifest = depset([manifest]),
            res = depset([res]),
            rtxt = depset([rtxt]),
            **{"jni_" + abi.replace("-", "_"): depset([d]) for abi, d in jni.items()}
        ),
    ]

rdf_gradle_aar = rule(
    doc = """One Gradle project built by Gradle itself: its AAR, unpacked.

    The default output is its classes (with the jars of its `libs/` and their shrinker rules); the
    output groups are `manifest`, `res`, `assets`, `rtxt`, `consumer_rules` (its `proguard.txt`),
    `baseline_profile` (its `baseline-prof.txt`) and `jni_<abi>`.

    For a plugin project the model cannot express. It needs the stock Android toolchain on the
    machine that builds, and `flutter pub get` done in the app.""",
    implementation = _rdf_gradle_aar_impl,
    attrs = {
        "abis": attr.string_list(doc = "The ABIs whose `jni/<abi>` libraries of the AAR are kept, each in its own directory in the output group `jni_<abi>` (dashes as underscores)."),
        "android_dir": attr.string(mandatory = True, doc = "The app's Gradle root, relative to the workspace."),
        "init": attr.label(allow_single_file = True, mandatory = True),
        "project": attr.string(mandatory = True, doc = "The Gradle path of the project."),
        "srcs": attr.label_list(allow_files = True, doc = "What the result depends on: the project's files, the app's Gradle files, the pin."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "variant": attr.string(mandatory = True),
    },
)

# ---------------------------------------------------------------------------------------------------
# An AAR made in this build (a Flutter module, `flutter_android_aar`), taken apart for the app.

_PROFILE_FLAG = "//flutter:profile"

def _aar_mode_transition_impl(settings, attr):
    if attr.flutter_mode in ("profile", "release"):
        return {_PROFILE_FLAG: attr.flutter_mode == "profile"}
    return {_PROFILE_FLAG: settings[_PROFILE_FLAG]}

# `flutter_android_aar` is release or profile by itself; which of the two, the app's engine says. An engine refuses the
# snapshot of another mode.
_aar_mode_transition = transition(
    implementation = _aar_mode_transition_impl,
    inputs = [_PROFILE_FLAG],
    outputs = [_PROFILE_FLAG],
)

def _check_aar_engine(ctx):
    """Fails when the app has the Flutter engine of another mode than the Flutter module in the AAR."""
    aar = ctx.attr.aar[0]  # An attribute with a transition is a list.
    engine = ctx.attr.engine_mode
    if not engine or FlutterBundleInfo not in aar or aar[FlutterBundleInfo].mode == engine:
        return
    mode = aar[FlutterBundleInfo].mode
    fail(("\n{app}: the Flutter module {aar} is a {mode} build, and this variant of the app has the {engine} engine " +
          "(`io.flutter:flutter_embedding_{engine}`), which cannot run it. {why}").format(
        app = "//%s:%s" % (ctx.label.package, ctx.label.name.rpartition("_aar")[0]),
        aar = shown_label(aar.label),
        mode = mode,
        engine = engine,
        why = ("There is no debug `flutter_android_aar`: name the `_release` artifacts of `io.flutter` for this variant " +
               "in the app's Gradle file too, and pin again.") if engine == "debug" else "Remove the transition around the AAR.",
    ))

def _rdf_aar_parts_impl(ctx):
    _check_aar_engine(ctx)
    manifest = ctx.actions.declare_file(ctx.label.name + "/AndroidManifest.xml")
    classes = ctx.actions.declare_file(ctx.label.name + "/classes.jar")
    part = ctx.actions.declare_file(ctx.label.name + "/part.zip")
    args = _tool_args(ctx, "aarparts")
    args.add("--aar", ctx.file.aar)
    args.add("--manifest", manifest)
    args.add("--classes", classes)
    args.add("--part", part)
    _tool(ctx, args, [ctx.file.aar], [manifest, classes, part], "RdfAarParts", "Taking %{label} apart")
    return [
        DefaultInfo(files = depset([manifest, classes, part])),
        OutputGroupInfo(manifest = depset([manifest]), classes = depset([classes]), part = depset([part])),
    ]

rdf_aar_parts = rule(
    doc = """The parts of an AAR that the build made: `manifest`, `classes` (a jar) and `part` (a zip
    of its native libraries as `lib/<abi>/` and its assets), as output groups.""",
    implementation = _rdf_aar_parts_impl,
    attrs = {
        "aar": attr.label(allow_single_file = [".aar"], cfg = _aar_mode_transition, mandatory = True),
        "engine_mode": attr.string(doc = "The mode of the Flutter engine on the app's class path, when it has one."),
        "flutter_mode": attr.string(doc = "The mode to build a Flutter module in: that of the engine, else of the app's variant."),
        "tool": attr.label(executable = True, cfg = "exec", mandatory = True),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
)

# ---------------------------------------------------------------------------------------------------
# Small adapters.

def _rdf_output_group_impl(ctx):
    groups = ctx.attr.src[OutputGroupInfo]
    if ctx.attr.optional and not hasattr(groups, ctx.attr.group):
        return [DefaultInfo(files = depset())]
    return [DefaultInfo(files = getattr(groups, ctx.attr.group))]

rdf_output_group = rule(
    doc = "The files of one output group of a target.",
    implementation = _rdf_output_group_impl,
    attrs = {
        "group": attr.string(mandatory = True),
        "optional": attr.bool(doc = "No files, not an error, when the target has no such group."),
        "src": attr.label(mandatory = True),
    },
)

def _rdf_app_symbols_impl(ctx):
    debug_info = depset(ctx.files.debug_info)
    obfuscation_map = depset(ctx.files.obfuscation_map)
    return [
        DefaultInfo(files = depset(transitive = [debug_info, obfuscation_map])),
        OutputGroupInfo(debug_info = debug_info, obfuscation_map = obfuscation_map),
    ]

rdf_app_symbols = rule(
    doc = "`<app>_symbols`: the Dart symbols of an app, the `.symbols` file of each ABI and the " +
          "obfuscation map, also apart in the output groups `debug_info` and `obfuscation_map`, as " +
          "`flutter_application` names them.",
    implementation = _rdf_app_symbols_impl,
    attrs = {
        "debug_info": attr.label_list(allow_files = True, doc = "The `.symbols` files."),
        "obfuscation_map": attr.label_list(allow_files = True, doc = "The obfuscation maps."),
    },
)

def _rdf_jar_import_impl(ctx):
    jar = ctx.file.jar
    return [
        DefaultInfo(files = depset([jar])),
        JavaInfo(output_jar = jar, compile_jar = jar),
    ]

rdf_jar_import = rule(
    doc = "JavaInfo for a Maven jar without running ijar, preserving META-INF/MANIFEST.MF (needed by kotlinx-serialization-core).",
    implementation = _rdf_jar_import_impl,
    attrs = {"jar": attr.label(allow_single_file = [".jar"], mandatory = True)},
    provides = [JavaInfo],
)

def _rdf_unsupported_impl(ctx):
    fail("\n" + ctx.attr.message)

rdf_unsupported = rule(
    doc = "A target that fails when it is built, with the reason.",
    implementation = _rdf_unsupported_impl,
    attrs = {"message": attr.string(mandatory = True)},
)

def _is_old_runtime(runtime):
    if not runtime:
        return True
    if runtime.isdigit():
        return int(runtime) < ANDROID_TOOL_MIN_JDK
    for prefix in ("remotejdk_", "remote_jdk"):
        if runtime.startswith(prefix):
            suffix = runtime[len(prefix):]
            if suffix.isdigit():
                return int(suffix) < ANDROID_TOOL_MIN_JDK
    return False

def android_tool_jdk_settings(lang, runtime, tool_runtime):
    """Computes the Java language and runtime version settings for an Android tool.

    Args:
        lang: Current `//command_line_option:java_language_version`.
        runtime: Current `//command_line_option:java_runtime_version`.
        tool_runtime: Current `//command_line_option:tool_java_runtime_version`.

    Returns:
        Dict of command-line option overrides for the transition.
    """
    min_str = str(ANDROID_TOOL_MIN_JDK)
    if not lang or (lang.isdigit() and int(lang) < ANDROID_TOOL_MIN_JDK):
        lang = min_str
    if _is_old_runtime(runtime):
        runtime = "remotejdk_" + min_str
    elif runtime == "local_jdk" and tool_runtime != "local_jdk":
        # In target config (`bazel run` / `bazel test`), `local_jdk` is Bazel's
        # default; reuse `--tool_java_runtime_version` when it is already new
        # enough, otherwise select `remotejdk_<min>`.
        runtime = "remotejdk_" + min_str if _is_old_runtime(tool_runtime) else tool_runtime
    return {
        "//command_line_option:java_language_version": lang,
        "//command_line_option:java_runtime_version": runtime,
    }

def _android_tool_jdk_transition_impl(settings, _attr):
    return android_tool_jdk_settings(
        settings["//command_line_option:java_language_version"],
        settings["//command_line_option:java_runtime_version"],
        settings["//command_line_option:tool_java_runtime_version"],
    )

_android_tool_jdk_transition = transition(
    implementation = _android_tool_jdk_transition_impl,
    inputs = [
        "//command_line_option:java_language_version",
        "//command_line_option:java_runtime_version",
        "//command_line_option:tool_java_runtime_version",
    ],
    outputs = [
        "//command_line_option:java_language_version",
        "//command_line_option:java_runtime_version",
    ],
)

def _android_tool_providers(ctx, include_run_env):
    target = ctx.attr.binary[0]
    exe_in = target[DefaultInfo].files_to_run.executable
    ext = ".exe" if exe_in.extension == "exe" else ""
    exe = ctx.actions.declare_file(ctx.label.name + ext)
    ctx.actions.symlink(output = exe, target_file = exe_in, is_executable = True)
    runfiles = ctx.runfiles(files = ctx.files.data).merge(target[DefaultInfo].default_runfiles)
    for d in ctx.attr.data:
        runfiles = runfiles.merge(d[DefaultInfo].default_runfiles)
    providers = [
        DefaultInfo(
            executable = exe,
            files = depset([exe]),
            runfiles = runfiles,
        ),
    ]
    if include_run_env and RunEnvironmentInfo in target:
        providers.append(target[RunEnvironmentInfo])
    return providers

def _rdf_android_tool_impl(ctx):
    return _android_tool_providers(ctx, include_run_env = True)

def _rdf_android_test_impl(ctx):
    return _android_tool_providers(ctx, include_run_env = False)

_ANDROID_TOOL_ATTRS = {
    "binary": attr.label(
        executable = True,
        cfg = _android_tool_jdk_transition,
        mandatory = True,
        doc = "The underlying `java_binary` built with the Android tool JDK.",
    ),
    "data": attr.label_list(
        allow_files = True,
        doc = "Runtime data files kept in the caller's configuration.",
    ),
}

rdf_android_tool = rule(
    doc = "Wraps an Android tool `java_binary` with the minimum JDK transition.",
    implementation = _rdf_android_tool_impl,
    executable = True,
    attrs = _ANDROID_TOOL_ATTRS,
)

rdf_android_test = rule(
    doc = "Wraps an Android tool `java_binary` test runner with the minimum JDK transition.",
    implementation = _rdf_android_test_impl,
    test = True,
    attrs = _ANDROID_TOOL_ATTRS,
)

def _rdf_android_sign_args_impl(ctx):
    expanded = [ctx.expand_location(a, targets = ctx.attr.data) for a in ctx.attr.args_list]
    files = []
    if ctx.attr.include_debug_key:
        key = (ctx.attr.debug_key or ctx.attr._debug_key_flag)[FlutterAndroidDebugKeyInfo]
        files.append(key.keystore)
        expanded += [
            "--debug-keystore",
            key.keystore.short_path,
            "--debug-alias",
            key.alias,
            "--debug-store-pass",
            key.keystore_password,
            "--debug-key-pass",
            key.key_password,
        ]
    for a in expanded:
        if "\n" in a or "\r" in a:
            fail("rdf_android_sign_args: unexpected newline in %r" % a)
    out = ctx.actions.declare_file(ctx.label.name + ".sign_args")
    ctx.actions.write(out, "\n".join(expanded) + "\n")
    return [DefaultInfo(files = depset([out]), runfiles = ctx.runfiles(files = [out] + files))]

rdf_android_sign_args = rule(
    doc = "Writes location-expanded Sign/Install arguments in the caller configuration so signing data stays outside the JDK transition.",
    implementation = _rdf_android_sign_args_impl,
    attrs = {
        "args_list": attr.string_list(mandatory = True, doc = "Argument templates passed to `Sign` or `ReleaseInstall` (may contain `$(rootpath ...)`)."),
        "data": attr.label_list(allow_files = True, doc = "Targets referenced by `args_list`."),
        "include_debug_key": attr.bool(default = False, doc = "Whether to append `--debug-keystore` and debug key metadata for `--debug-key`."),
    } | _DEBUG_KEY_ATTRS,
)
