"""The aspects that request the files the dev loop reads.

`flutter_dev` (`tools/flutter_dev`) reads build outputs off disk and hands the
app to the stock `flutter` tool. Bazel materializes an output when it belongs to
a target named on the command line, and a launchable target names only its
bundle.

This cannot be an output group on that target: on Apple platforms it is
`rules_apple`'s `macos_application` / `ios_application`. Nor a sibling target:
those rules apply a split transition to their `deps`, so the
`flutter_application` the app was assembled from sits in a configuration
(`…-ST-<hash>`) nothing can name and no sibling re-derives. An aspect rides the
existing dep edges in the configuration they already have.

`flutter_dev_files` fills five groups, with only what the stock tool and the
IDE read:

- `flutter_stock_dev`: per application or web bundle (`flutter_web_bundle`,
  hence `flutter_web_app`), its package config, its `pub_packages` entries
  (when set), its `dart_defines` file, and a JSON file naming them, the
  package, the Flutter version of the toolchain, the defines the target
  compiled with (which `flutter_dev` passes to the stock tool as
  `--dart-define`s), web template defines and `base_href` for a web bundle,
  and for a debug application its kernel. Nothing else of the target, so a web
  session builds no kernel and no web bundle.
- `flutter_stock_dev_seed`: a debug application's kernel. `flutter_dev` rewrites the kernel's file URIs to the stock tool's and
  starts the stock compiler from it (`--initialize-from-dill`), so the stock
  tool's first compile is incremental instead of the whole program again. The
  app the stock tool installs holds the same kernel, so the group adds no
  action to a build of the app; a web session does not ask for it.
- `flutter_stock_dev_seed_apk`: for a debug Android APK (`flutter_android_app`),
  its `<app>_seed.apk` (with `assets/flutter_assets/kernel_blob.bin` replaced by
  the `FlutterSeedKernel`-rewritten seed kernel) and that seed kernel `.dill`.
  `flutter_dev run` asks for this group in place of the plain APK so Android
  launches directly from the seed without a post-launch hot restart.
- `flutter_stock_dev_reload_compiler`: for an application, the reload compiler of
  the Flutter release's Dart SDK (the Dart toolchain's `reload_compiler`), when
  there is one, and a JSON file that names it and the version of that SDK. Only
  `flutter_dev --bazel-reload-compiler=rules` asks for it, so no other session
  builds the compiler.
- `flutter_stock_dev_generated`: every generated Dart source that a target lists in
  `srcs` (gen-l10n output, builder output) across the main and external
  repositories, and an application's `main` when it is generated, with a JSON
  file per such target mapping each source to the target that generates it (and,
  for external sources, its owning Dart package), and a JSON file per
  main-repository `flutter_gen_l10n` target. The tool links main-repository
  sources into the source tree, synthesizes a merged package directory under
  `.dart_tool/flutter_dev/packages/` for external packages with generated
  sources, and builds the generating targets in the top-level configuration, so
  that rebuilding one of them after an input edit updates what the link names.

A rule that returns the `FlutterApplicationInfo` of an application it wraps (as the
iOS app wrappers of `flutter_ios_app` do) must take that application in an attribute
named `application`: the aspect then gives the application's record. Through any
other attribute it takes the rule for an application of its own, and fails on the
attributes an application has (`defines`).

A second aspect, `flutter_dev_packages`, names the packages below the app's
`dev_dependencies`, so that the package config `flutter_dev` writes holds them
as `pub get`'s does (`flutter_lints`, `flutter_test` and their closure).
"""

load("@rules_dart//dart:providers.bzl", "DartInfo")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "owned_package_records")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterWebInfo")
load(
    "//flutter/private:dev_files.bzl",
    _app_scheme_root = "app_scheme_root",
    _generated_dart_srcs = "generated_dart_srcs",
    _generated_manifest = "generated_manifest",
    _reload_compiler_record = "reload_compiler_record",
)
load("//flutter/private:flutter_bundle.bzl", "FlutterPubPackagesInfo")
load("//flutter/private:flutter_defines_files.bzl", "entry_dart_env")

visibility("public")

# The groups `flutter_dev` requests (see the module docstring).
STOCK_DEV_GROUP = "flutter_stock_dev"
STOCK_DEV_GENERATED_GROUP = "flutter_stock_dev_generated"
STOCK_DEV_SEED_GROUP = "flutter_stock_dev_seed"
STOCK_DEV_SEED_APK_GROUP = "flutter_stock_dev_seed_apk"
STOCK_DEV_RELOAD_COMPILER_GROUP = "flutter_stock_dev_reload_compiler"

# The group of `flutter_dev_packages` (below).
STOCK_DEV_PACKAGES_GROUP = "flutter_stock_dev_packages"

_FLUTTER_TOOLCHAIN = "@rules_flutter//flutter:toolchain_type"

def _target_generated_dart_srcs(ctx, application):
    """The generated Dart files this target lists in `srcs` (or `main` when generated)."""
    return _generated_dart_srcs(
        getattr(ctx.rule.files, "srcs", None),
        main = getattr(ctx.rule.file, "main", None) if application else None,
    )

FlutterStockDevInfo = provider(
    doc = "What `flutter_dev` reads about one application or web bundle: the content of its `.flutter_stock_dev.json`.",
    fields = {
        "record": "dict: the JSON's fields (see `_stock_dev_record`).",
    },
)

def _pub_packages_target(ctx):
    """The application's `pub_packages` target (or its hub default), or None."""
    pub = getattr(ctx.rule.attr, "pub_packages", None) or getattr(ctx.rule.attr, "_hub_packages", None)
    if type(pub) == "list":
        pub = pub[0] if len(pub) == 1 else None
    if type(pub) == "Target" and DartInfo in pub:
        return pub
    return None

def _package_entry(record):
    """Package config entry dict of one `DartPackageInfo` record for `flutter_dev`."""
    return {
        "languageVersion": getattr(record, "language_version", ""),
        "name": record.package_name,
        "root": _app_scheme_root(record.lib_root),
    }

def _pub_package_line(record):
    """JSON line of one `DartPackageInfo` record for `flutter_dev`, or None when unnamed."""
    return json.encode(_package_entry(record)) if record.package_name else None

def _write_pub_packages_file(ctx, pub):
    """Writes the application's `pub_packages` entries as JSON lines, or None when unset."""
    if pub == None:
        return None
    out = ctx.actions.declare_file(ctx.label.name + ".flutter_stock_dev_pub_packages.jsonl")
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.add_all(pub[DartInfo].transitive_packages, map_each = _pub_package_line, uniquify = True)
    ctx.actions.write(output = out, content = args)
    return out

def _stock_dev_record(ctx, is_debug, package_config, kernel_dill, env, pub_packages_file, version_file, path_packages = {}, is_web = False):
    """The fields of the JSON `flutter_dev` reads for one application or web bundle.

    `defines` and `definesFile` are the environment the target compiled with (the `-D`s,
    after the `dart_defines` file's lines), which `flutter_dev` passes to the stock tool.
    `versionFile` is the JSON of the application's version, which it compiled with too; None on a
    line whose tool passes no version.
    `kernel` and `trackWidgetCreation` describe the debug kernel, for the stock compiler to start
    from: the file, and whether it tracks widget creation. None outside debug or on a web bundle.
    `main` is the target's entry file, relative to the workspace (`../<repo>/...` in another
    repository), which `flutter_dev` gives the stock tool as its `--target`.
    `pubPackagesFile` is the JSON-lines file of the target's `pub_packages` entries, or None.
    `pathPackages` maps each hub `path:` package name to its workspace-relative source directory.
    `web`, `webDefines`, and `baseHref` describe a web bundle (`flutter_web_bundle`).
    """
    toolchain = ctx.toolchains[_FLUTTER_TOOLCHAIN]
    sdk = getattr(toolchain, "flutter_sdk_info", None) if toolchain else None
    main = getattr(ctx.rule.file, "main", None)
    base_href = getattr(ctx.rule.attr, "base_href", None)
    record = {
        "debug": is_debug,
        "flutterVersion": sdk.version if sdk else None,
        "label": str(ctx.label),
        "main": main.short_path if main else None,
        "package": getattr(ctx.rule.attr, "package_name", None),
        "packageConfig": package_config.path,
        "pubPackagesFile": pub_packages_file.path if pub_packages_file else None,
        "kernel": None,
        "trackWidgetCreation": None,
        "defines": list(env.defines),
        "definesFile": env.flagfile.path if env.flagfile else None,
        "versionFile": version_file.path if version_file else None,
        "web": is_web,
        "webDefines": dict(getattr(ctx.rule.attr, "web_defines", None) or {}),
        "baseHref": base_href if base_href and base_href != "/" else None,
    }
    if path_packages:
        record["pathPackages"] = path_packages
    if _seeded(is_debug, kernel_dill):
        record["kernel"] = kernel_dill.path
        record["trackWidgetCreation"] = bool(getattr(ctx.rule.attr, "track_widget_creation", False))
    return record

def _version_file(ctx, app_info):
    """The application's version JSON when its compile had the version as defines (`app_build_defines`)."""
    toolchain = ctx.toolchains[_FLUTTER_TOOLCHAIN]
    sdk = getattr(toolchain, "flutter_sdk_info", None) if toolchain else None
    return app_info.version_file if sdk and sdk.line.app_build_defines else None

def _seeded(is_debug, kernel_dill):
    return is_debug and kernel_dill != None

def _stock_dev_info(ctx, is_debug, package_config, kernel_dill, version_file = None, is_web = False):
    """Writes the JSON `flutter_dev` reads for one application or web bundle; returns the groups' files."""

    # The target's environment (its attributes, as its entry module compiles with them).
    env = entry_dart_env(struct(attr = ctx.rule.attr))
    pub = _pub_packages_target(ctx)
    pub_packages_file = _write_pub_packages_file(ctx, pub)
    path_packages = (
        dict(pub[FlutterPubPackagesInfo].path_packages) if pub != None and FlutterPubPackagesInfo in pub else {}
    )
    record = _stock_dev_record(
        ctx,
        is_debug,
        package_config,
        kernel_dill,
        env,
        pub_packages_file,
        version_file,
        path_packages = path_packages,
        is_web = is_web,
    )
    info = ctx.actions.declare_file(ctx.label.name + ".flutter_stock_dev.json")
    ctx.actions.write(info, json.encode(record))
    stock = [info, package_config] + ([env.flagfile] if env.flagfile else []) + ([pub_packages_file] if pub_packages_file else []) + ([version_file] if version_file else [])
    seed = [kernel_dill] if _seeded(is_debug, kernel_dill) else []
    return struct(stock = stock, seed = seed, record = record)

def _reload_compiler_files(ctx):
    """Writes the JSON `flutter_dev` reads about the reload compiler; returns the group's files."""
    found = _reload_compiler_record(ctx.toolchains[_FLUTTER_TOOLCHAIN])
    info = ctx.actions.declare_file(ctx.label.name + ".flutter_stock_dev_reload_compiler.json")
    ctx.actions.write(info, json.encode(found.record))
    return [info] + ([found.compiler] if found.compiler else [])

def _forwarded_application(ctx):
    """The `application` this target passes its `FlutterApplicationInfo` on from, or None.

    The iOS app wrappers (`flutter_ios_application`, `flutter_ios_model_application`) return the
    provider of the application they wrap. They are not an application of their own: they have
    none of its attributes (`defines`), and a second record under their label would make
    `flutter_dev` refuse the app as having two applications below it.
    """
    dep = getattr(ctx.rule.attr, "application", None)
    if type(dep) == "list":
        # An attribute with a transition is a list.
        dep = dep[0] if len(dep) == 1 else None
    if type(dep) == "Target" and FlutterApplicationInfo in dep:
        return dep
    return None

def _flutter_dev_files_aspect_impl(target, ctx):
    stock = []
    generated = []
    seed = []
    seed_apk = []
    reload_compiler = []
    providers = []

    # The application or web bundle itself. A wrapper that passes it on gives the record of the
    # application below it, whose files reach the groups with the rest below (see
    # `_forwarded_application`).
    is_own_app = False
    if FlutterApplicationInfo in target:
        forwarded = _forwarded_application(ctx)
        if forwarded == None:
            is_own_app = True
            app_info = target[FlutterApplicationInfo]
            app = _stock_dev_info(ctx, app_info.is_debug, app_info.package_config, app_info.kernel_dill, version_file = _version_file(ctx, app_info))
            stock.append(depset(app.stock))
            seed.append(depset(app.seed))
            reload_compiler.append(depset(_reload_compiler_files(ctx)))
            providers.append(FlutterStockDevInfo(record = app.record))
        elif FlutterStockDevInfo in forwarded:
            providers.append(forwarded[FlutterStockDevInfo])
    elif FlutterWebInfo in target:
        is_own_app = True
        web_info = target[FlutterWebInfo]
        app = _stock_dev_info(ctx, web_info.is_debug, web_info.package_config, None, version_file = _version_file(ctx, web_info), is_web = True)
        stock.append(depset(app.stock))
        providers.append(FlutterStockDevInfo(record = app.record))

    # Each generated source with the target that generates it, so the tool can rebuild that
    # target alone. A source two targets list is written twice, with the same content.
    own_generated = _target_generated_dart_srcs(
        ctx,
        application = is_own_app,
    )
    if own_generated:
        records = [r for r in owned_package_records(target[DartInfo]) if r.package_name] if DartInfo in target else []
        generators = ctx.actions.declare_file(ctx.label.name + ".flutter_stock_dev_generated.json")
        ctx.actions.write(
            generators,
            json.encode(_generated_manifest(
                own_generated,
                records = records,
                app_package = getattr(ctx.rule.attr, "package_name", None) if is_own_app else None,
                workspace_root = ctx.label.workspace_root,
                label_package = ctx.label.package,
            )),
        )
        generated.append(depset(own_generated + [generators]))

    # The stock tool runs its own gen-l10n when the project has an `l10n.yaml`, into the same
    # paths: the tool must not link this target's outputs there then.
    if ctx.rule.kind == "flutter_gen_l10n" and not ctx.label.workspace_root:
        stock_generator = ctx.actions.declare_file(ctx.label.name + ".flutter_stock_dev_generated.json")
        ctx.actions.write(stock_generator, json.encode({"stockGenerator": "gen-l10n", "label": str(ctx.label)}))
        generated.append(depset([stock_generator]))

    # Anything below it. `attr_aspects = ["*"]` rather than a named edge list:
    # the path from a launchable target down to its `flutter_application` runs
    # through rules this project does not own (`macos_application` → its
    # `deps` → a generated runner), so naming the edges would encode another
    # project's attribute names and break silently when they change.
    for attr_name in dir(ctx.rule.attr):
        attr = getattr(ctx.rule.attr, attr_name)
        deps = attr if type(attr) == "list" else [attr]
        for dep in deps:
            if type(dep) == "Target" and OutputGroupInfo in dep:
                groups = dep[OutputGroupInfo]
                for name, into in [(STOCK_DEV_GROUP, stock), (STOCK_DEV_GENERATED_GROUP, generated), (STOCK_DEV_SEED_GROUP, seed), (STOCK_DEV_SEED_APK_GROUP, seed_apk), (STOCK_DEV_RELOAD_COMPILER_GROUP, reload_compiler)]:
                    group = getattr(groups, name, None)
                    if group != None:
                        into.append(group)

    out_groups = {
        STOCK_DEV_GROUP: depset(transitive = stock),
        STOCK_DEV_GENERATED_GROUP: depset(transitive = generated),
        STOCK_DEV_SEED_GROUP: depset(transitive = seed),
        STOCK_DEV_RELOAD_COMPILER_GROUP: depset(transitive = reload_compiler),
    }
    if not (OutputGroupInfo in target and hasattr(target[OutputGroupInfo], STOCK_DEV_SEED_APK_GROUP)):
        out_groups[STOCK_DEV_SEED_APK_GROUP] = depset(transitive = seed_apk)

    return [OutputGroupInfo(**out_groups)] + providers

flutter_dev_files = aspect(
    implementation = _flutter_dev_files_aspect_impl,
    attr_aspects = ["*"],
    toolchains = [config_common.toolchain_type(_FLUTTER_TOOLCHAIN, mandatory = False)],
    doc = """Collects the `flutter_application` or `flutter_web_bundle` outputs `flutter_dev` reads.

Applied by `flutter_dev`, not by users:

    bazel build //:app \\
      --aspects=@rules_flutter//flutter/internal:dev_files.bzl%flutter_dev_files \\
      --output_groups=+flutter_stock_dev,+flutter_stock_dev_generated,+flutter_stock_dev_seed

Requesting the group is what makes those files top-level, so bazel writes them
to this machine even when a cache served the actions that produced them.
""",
)

def _flutter_dev_packages_aspect_impl(target, ctx):
    files = []
    if DartInfo in target:
        records = [r for r in owned_package_records(target[DartInfo]) if r.package_name]
        if records:
            out = ctx.actions.declare_file(ctx.label.name + ".flutter_stock_dev_packages.json")
            ctx.actions.write(out, json.encode({"packages": [_package_entry(r) for r in records]}))
            files.append(depset([out]))
    for attr_name in dir(ctx.rule.attr):
        attr = getattr(ctx.rule.attr, attr_name)
        for dep in (attr if type(attr) == "list" else [attr]):
            if type(dep) == "Target" and OutputGroupInfo in dep:
                group = getattr(dep[OutputGroupInfo], STOCK_DEV_PACKAGES_GROUP, None)
                if group != None:
                    files.append(group)
    return [OutputGroupInfo(**{STOCK_DEV_PACKAGES_GROUP: depset(transitive = files)})]

flutter_dev_packages = aspect(
    implementation = _flutter_dev_packages_aspect_impl,
    attr_aspects = ["*"],
    doc = """Names the Dart packages below a target and where each one's root is.

`flutter_dev` applies it to the app's `dev_dependencies` (`@<hub>//:flutter_test`, ...), which no
application depends on, so that the package config it writes for the stock tool and the IDE lists
them as `pub get`'s does: one small JSON file per package, in the `flutter_stock_dev_packages`
group.
""",
)
