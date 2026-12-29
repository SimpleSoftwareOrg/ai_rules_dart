"""Extensions for bzlmod.

Installs a Flutter toolchain and optionally resolves pub dependencies
(including Flutter SDK packages like package:flutter).

Every module can define a toolchain version under the default name, "flutter".
The root module's request wins when it makes one (even when a dependency
requests a newer SDK); without a root request the latest of those versions
will be selected (the rest discarded), and will always be registered by
rules_flutter.

Additionally, the root module can define arbitrarily many more toolchain versions under different
names (the latest version will be picked for each name) and can register them as it sees fit,
effectively overriding the default named toolchain due to toolchain resolution precedence.

The root module can also register custom Flutter releases missing from
`flutter/private/versions.bzl` with `flutter.version(...)`, and can source a
toolchain out of a pre-extracted local SDK with
`flutter.toolchain(local_path = ...)` instead of downloading. Either can name
a tools pin (`tools_pin`), the file that pins what such a release's asset tool
and module compiler are built from. See docs/flutter-sdk-versions.md.
"""

load("@rules_dart//dart:repositories.bzl", "dart_module_compiler_sources")
load("@rules_dart//dart/pub:extensions.bzl", "touch_scanner_runtime_label")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_lock_hub.bzl", "pub_lock_hub")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:pub_lock_package.bzl", "lock_hook_settings")

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/pub/internal:pub_plan.bzl",
    "own_dep_labels",
    "plan_pub_graph",
    "plan_scope_sccs",
    "read_pub_plans",
)

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:yaml.bzl", "lock_packages", "yaml_to_json", "yaml_to_json_or_error")
load("//flutter/internal:repositories.bzl", "flutter_register_toolchains")
load("//flutter/private:artifact_urls.bzl", "source_strip_prefix")
load("//flutter/private:flutter_assets_tool_repo.bzl", "flutter_assets_tool_repo")
load("//flutter/private:flutter_cli_sdk_repo.bzl", "flutter_cli_sdk_repo")
load("//flutter/private:flutter_l10n_repo.bzl", "register_l10n_repos")
load("//flutter/private:flutter_orderedset_repo.bzl", "flutter_orderedset_repo")
load("//flutter/private:flutter_pub_apple_swiftpm.bzl", "swiftpm_model_dep_packages", "swiftpm_model_hub_products", "swiftpm_model_product_deps", "swiftpm_model_reached_packages", "swiftpm_model_repo_name")
load("//flutter/private:flutter_pub_apple_swiftpm_repo.bzl", "swiftpm_model_package")
load("//flutter/private:flutter_pub_cycle_breaks.bzl", "apply_cycle_breaks", "cycle_breaks_lock_error")
load("//flutter/private:flutter_pub_git.bzl", "git_package_subdir")
load("//flutter/private:flutter_pub_hubs.bzl", "register_pub_hubs_index")
load("//flutter/private:flutter_pub_linux_libs.bzl", "collect_linux_pkg_config")
load("//flutter/private:flutter_pub_lock_hub.bzl", "flutter_pub_hub_files", "hub_main_packages", "hub_package_graph", "hub_scc_targets", "ios_native_deps_json")
load(
    "//flutter/private:flutter_pub_overlays.bzl",
    "hub_overlay_roots",
    "spoke_overlay_roots",
)
load("//flutter/private:flutter_pub_path.bzl", "collect_path_deps", "foreign_lock_path_error", "is_absolute_lock_path", "is_relative_path_dependency", "workspace_relative_lock_path")
load("//flutter/private:flutter_pub_plugin_defines.bzl", "apple_plugin_defines_lock_error", "resolve_apple_plugin_defines")
load("//flutter/private:flutter_pub_plugin_deps.bzl", "apple_plugin_deps_lock_error", "resolve_apple_plugin_deps")
load("//flutter/private:flutter_pub_scc_spoke.bzl", "flutter_pub_scc_package")
load("//flutter/private:flutter_pub_spokes.bzl", "emit_hub_package_spokes", "hub_swiftpm_own", "hub_swiftpm_own_macos", "read_swiftpm_model_if_present")
load("//flutter/private:flutter_pub_tag.bzl", "flutter_pub_tag", "validate_swift_package_product_deps")
load("//flutter/private:flutter_pub_windows_libs.bzl", "windows_link_libs_lock_error")
load("//flutter/private:flutter_sdk_package.bzl", "declare_sdk_source", "declare_sdk_spokes", "flutter_sdk_local_source_repo")
load("//flutter/private:prebuilt_tools.bzl", "flutter_prebuilt_tools")
load("//flutter/private:pub_lock_sdks.bzl", "hosted_package_sha256", "lock_flutter_constraint", "version_below_lower_bound")
load("//flutter/private:swiftpm_binary.bzl", "swiftpm_binary_repos", "swiftpm_binary_source_unused", "swiftpm_own_binary_repos")
load("//flutter/private:swiftpm_binary_repo.bzl", "swiftpm_binary_target")
load("//flutter/private:swiftpm_package.bzl", "swiftpm_package")
load("//flutter/private:swiftpm_resolved.bzl", "check_swiftpm_config_present", "check_swiftpm_dicts", "classify_swiftpm_pin", "pub_spoke_swiftpm_attrs", "read_swiftpm_pins", "swiftpm_spoke_attrs")
load("//flutter/private:swiftpm_swift_version.bzl", "flutter_swiftpm_checks", "flutter_swiftpm_host")
load("//flutter/private:toolchain_selection.bzl", "select_toolchain_source")
load("//flutter/private:tools_pin.bzl", "asset_tool_pin_json", "parse_tools_pin", "tools_pin_label_problem", "tools_pin_version_problem")
load("//flutter/private:versions.bzl", "FLUTTER_SDK_ARCHIVES", "custom_engine_base_url", "custom_source_url", "flutter_source_sha256", "merge_custom_versions", "unknown_version_message")
load("//flutter/private/android_model:extension.bzl", _android_model = "android_model")
load("//flutter/private/apple_model:extension.bzl", _apple_model = "apple_model")
load("//flutter/private/swiftpm_model:validate.bzl", "check_model", "locked_plugin_versions", "plugin_version_problems")

visibility("public")

_DEFAULT_NAME = "flutter"

# Flutter SDK packages that exist as source under packages/ in the Flutter repo
# and that an app can depend on (`flutter_driver` depends on
# `fuchsia_remote_debug_protocol`). sky_engine is excluded — it provides dart:ui
# which is already in platform_strong.dill.
_FLUTTER_SDK_PACKAGES = {"flutter": True, "flutter_test": True, "flutter_driver": True, "flutter_goldens": True, "flutter_localizations": True, "flutter_web_plugins": True, "fuchsia_remote_debug_protocol": True, "integration_test": True}

def _unserved_sdk_package_error(hub_name, name, info):
    """The error for a `source: sdk` lock entry no SDK spoke serves (sky_engine aside)."""
    desc = info.get("description", {})
    sdk = desc.get("name", "") if type(desc) == "dict" else ""
    return (
        "flutter.pub hub \"{hub}\": package \"{pkg}\" comes from the \"{sdk}\" SDK (source: sdk), which " +
        "flutter.pub does not serve: it serves {served} from the Flutter SDK. Remove the dependency, " +
        "run `flutter pub get`, and commit the lock."
    ).format(hub = hub_name, pkg = name, sdk = sdk, served = ", ".join(sorted(_FLUTTER_SDK_PACKAGES.keys())))

_flutter_toolchain = tag_class(
    attrs = {
        "name": attr.string(doc = """\
Base name for generated repositories, allowing more than one Flutter toolchain to be registered.
Overriding the default is only permitted in the root module.
""", default = _DEFAULT_NAME),
        "flutter_version": attr.string(
            doc = "Version of the Flutter SDK. Either this or `local_path` is " +
                  "required, never both. May name a stock release from " +
                  "flutter/private/versions.bzl or a custom version registered " +
                  "with `flutter.version` in the root module.",
            default = "",
        ),
        "local_path": attr.string(
            doc = "Path to a pre-extracted Flutter SDK (bin/cache layout) to " +
                  "source the toolchain from instead of downloading. Root-only, " +
                  "and mutually exclusive with `flutter_version`. A relative " +
                  "path resolves against the main workspace root.",
            default = "",
        ),
        "tools_pin": attr.label(
            doc = "With `local_path` only: the tools pin of the local SDK's " +
                  "release, when rules_flutter does not list it (a JSON file; " +
                  "docs/flutter-sdk-versions.md, \"Tools pin\"). A downloaded " +
                  "release takes it on its `flutter.version`.",
            default = None,
        ),
    },
    doc = "Requests a Flutter SDK toolchain: either a downloadable release " +
          "via `flutter_version` or a pre-extracted local SDK via " +
          "`local_path` (exactly one of the two). `name` defaults to the " +
          "shared toolchain; the root module may register more under other names.",
)

_flutter_version = tag_class(
    attrs = {
        "version": attr.string(
            doc = "Flutter release tag to register (e.g. `\"3.47.7\"`). Must " +
                  "not already be listed in flutter/private/versions.bzl.",
            mandatory = True,
        ),
        "engine_revision": attr.string(
            doc = "Engine commit hash the release's artifacts are published under.",
            mandatory = True,
        ),
        "source_sha256": attr.string(
            doc = "SHA-256 of the framework source tarball (`source_url`, by " +
                  "default the GitHub tag tarball of `version`).",
            mandatory = True,
        ),
        "material_fonts_url": attr.string(
            doc = "GCS path of the Material icon font bundle for the release " +
                  "(a full https:// URL is used as-is).",
            mandatory = True,
        ),
        "artifact_sha256": attr.string_dict(
            doc = "Engine artifact path → SHA-256, keyed exactly like " +
                  "ARTIFACT_CHECKSUMS. Every artifact the repositories fetch " +
                  "needs an entry; a needed artifact without one fails the " +
                  "fetch naming the artifact and the version.",
            default = {},
        ),
        "engine_base_url": attr.string(
            doc = "Replacement origin serving the engine revision directory " +
                  "(an enterprise build). Empty means the default GCS base. " +
                  "Plain mirrors stay Bazel's job (`--downloader_config`).",
            default = "",
        ),
        "source_url": attr.string(
            doc = "Replacement framework source tarball URL. Empty means the " +
                  "default GitHub tag tarball of `version`. Plain mirrors stay " +
                  "Bazel's job (`--downloader_config`).",
            default = "",
        ),
        "tools_pin": attr.label(
            doc = "The release's tools pin: a JSON file with the source pin " +
                  "of its asset tool (`asset_tool`) and, when its Dart version " +
                  "is one rules_dart does not list, of its module compiler " +
                  "(`module_compiler`). Without one the release builds no " +
                  "asset bundle. docs/flutter-sdk-versions.md, \"Tools pin\", " +
                  "shows how to write it.",
            default = None,
        ),
    },
    doc = "Registers a custom Flutter release missing from the built-in " +
          "version table, so `flutter.toolchain` can download it by tag. " +
          "Root-module-only.",
)

_flutter_swiftpm_model = tag_class(
    attrs = {
        "model": attr.label(
            doc = "The checked-in `swiftpm_model.json` written by `bazel run //:swiftpm_pin`. Each package the " +
                  "model's plugins reach becomes one lazily fetched repository `swift_<identity>_<sha256>`; " +
                  "a build that reaches no Apple target fetches none. Root-module-only.",
            allow_single_file = True,
            mandatory = True,
        ),
        "lock": attr.label(
            doc = "The `pubspec.lock` the plugins' versions are compared with: the build fails when a plugin's locked " +
                  "version is not the one the model was pinned with. Leave it out to use the locks of the " +
                  "`flutter.pub` tags of the same module.",
            allow_single_file = True,
        ),
    },
    doc = "Declares the SwiftPM packages of a `swiftpm_model.json`, one repository per package.",
)

_flutter_linux_pkg_config = tag_class(
    attrs = {
        "modules": attr.string_keyed_label_dict(
            doc = "Maps Linux `pkg_check_modules(...)` module names (for " +
                  "example `\"gstreamer-1.0\"`) to Bazel targets providing " +
                  "`CcInfo`. Built-in Bullseye targets " +
                  "(`gtk+-unix-print-3.0`, `epoxy`, `libpulse`, " +
                  "`libsecret-1`, `ayatana-appindicator3-0.1`) are mapped " +
                  "automatically and can be overridden here.",
            default = {},
        ),
    },
    doc = "Root-module-only mapping from Linux pkg-config module names to Bazel `CcInfo` targets.",
)

_flutter_plugin_overlays = tag_class(
    attrs = {
        "roots": attr.label_list(
            doc = "BUILD.bazel anchors for user-supplied overlay trees. Each " +
                  "label points at an `ext/BUILD.bazel` (or equivalent) that " +
                  "anchors a directory tree of `<package>/<version>/BUILD.bazel.tpl` " +
                  "overrides. A hub consults the root module's roots first, " +
                  "then its own module's roots (when that module is not the " +
                  "root), then the bundled `@rules_flutter//ext:BUILD.bazel`; " +
                  "a dependency's roots never reach the root's hubs or another " +
                  "module's hubs. A template declares " +
                  "its language version and its dependencies by placeholder " +
                  "(`{LANGUAGE_VERSION}`, `{DEPS}`), never by hand; see " +
                  "docs/TESTING.md \"Native Assets overlay authoring\".",
            allow_files = True,
            default = [],
        ),
    },
    doc = "Names overlay BUILD trees whose plugin templates replace the " +
          "generated ones for matching packages. Every hub reads the root " +
          "module's roots first, then its own module's roots; a " +
          "dependency's roots never reach the root's hubs or another " +
          "module's hubs.",
)

def _collect_custom_tags(modules):
    """Collects `flutter.version` tags as structs for version-table merging."""
    return [
        struct(
            version = tag.version,
            engine_revision = tag.engine_revision,
            source_sha256 = tag.source_sha256,
            material_fonts_url = tag.material_fonts_url,
            artifact_sha256 = tag.artifact_sha256,
            engine_base_url = tag.engine_base_url,
            source_url = tag.source_url,
            tools_pin = tag.tools_pin,
            is_root = mod.is_root,
        )
        for mod in modules
        for tag in mod.tags.version
    ]

def _read_tools_pin(module_ctx, label, where):
    """Reads and checks one tools pin file."""
    return parse_tools_pin(module_ctx.read(label), where)

def _version_tools_pins(module_ctx, custom_tags):
    """The tools pin of each `flutter.version` that names one, by version.

    Only the root module registers versions (`merge_custom_versions`), and
    only it can name a pin, a file of its own repository; its pins are checked
    here against their version, which is known.
    """
    pins = {}
    for tag in custom_tags:
        if tag.tools_pin == None:
            continue
        where = "flutter.version(version = \"{}\") tools_pin {}".format(tag.version, tag.tools_pin)
        problem = tools_pin_label_problem(tag.tools_pin.repo_name, tag.is_root)
        if problem:
            fail("{}: {}".format(where, problem))
        pin = _read_tools_pin(module_ctx, tag.tools_pin, where)
        problem = tools_pin_version_problem(tag.version, pin.asset_tool.api)
        if problem:
            fail("{}: {}".format(where, problem))
        pins[tag.version] = struct(pin = pin, where = where)
    return pins

def _local_tools_pin(module_ctx, name, requests):
    """The tools pin of a local-SDK toolchain, or None.

    The local SDK's version is known only once it is read, so the pin meets
    its version in the repositories (`flutter_assets_tool_repo`,
    `flutter_engine_artifacts`).
    """
    labels = {str(r.tools_pin): r.tools_pin for r in requests if r.is_root and r.local_path and r.tools_pin != None}
    if not labels:
        return None
    if len(labels) > 1:
        fail("Flutter toolchain {} names more than one tools_pin {}; keep one.".format(name, sorted(labels.keys())))
    label = labels.values()[0]
    where = "flutter.toolchain(name = \"{}\") tools_pin {}".format(name, label)
    return struct(pin = _read_tools_pin(module_ctx, label, where), where = where)

def _module_compiler_pin(name, tools_pin):
    """Declares the module compiler sources of a tools pin; returns what the host repos take."""
    if tools_pin == None or tools_pin.pin.module_compiler == None:
        return None
    part = tools_pin.pin.module_compiler
    repo = name + "_module_compiler"
    dart_module_compiler_sources(
        name = repo,
        dart_version = part.dart_version,
        sha256 = part.sha256,
        revision = part.revision,
        language_versions = part.language_versions,
        url = part.url,
        strip_prefix = part.strip_prefix,
    )
    return struct(repo = repo, dart_version = part.dart_version, revision = part.revision, where = tools_pin.where)

def _asset_tool_pin_attrs(tools_pin):
    """The `flutter_assets_tool_repo` attributes of a tools pin."""
    if tools_pin == None:
        return {}
    return {"pin": asset_tool_pin_json(tools_pin.pin.asset_tool), "tools_pin": tools_pin.where}

def _workspace_label(label):
    """A label of the main repository as a user writes it (`//:pubspec.lock`), any other as Bazel prints it."""
    if label.repo_name == "":
        return "//%s:%s" % (label.package, label.name)
    return str(label)

def _first_lock_message(hub_name, lock, state):
    """What a hub without a lock yet says when something uses it: the lock and the command that writes it.

    Args:
        hub_name: The `flutter.pub` tag's name.
        lock: The tag's `lock` label, in the main repository.
        state: `"does not exist yet"` or `"is empty"`.
    """
    directory = " --directory " + lock.package if lock.package else ""
    return (
        "flutter.pub hub \"{hub}\": {lock} {state}, so the hub has no packages.\n" +
        "Run: bazel run @rules_flutter//flutter:pub -- get{directory}"
    ).format(hub = hub_name, lock = _workspace_label(lock), state = state, directory = directory)

def _read_pub_yaml(module_ctx):
    """Reads every `flutter.pub` tag's `pubspec.lock` in one `yaml2json` run.

    Each file is watched, whether it exists or not, so editing or creating it
    re-evaluates the extension.

    A root-module `flutter.pub` lock that does not exist yet, or is empty,
    reads as a lock without packages (`{"packages": {}, "sdks": {}}`), so
    that `bazel run @rules_flutter//flutter:pub -- get` can run, from this
    extension's toolchain, and write it. The hub of such a lock is empty and
    says so when it is used (`first_locks`). Any other file that does not
    exist is an error naming it; an empty one fails where it is read.

    Args:
        module_ctx: The module extension context.

    Returns:
        `(pub_yaml, first_locks)`: dict of label string to the file's decoded
        top-level mapping, and dict of the label string of each root lock read
        as empty to `"does not exist yet"` or `"is empty"`.
    """
    labels = {}
    users = {}
    root_locks = {}
    for mod in module_ctx.modules:
        for pub_tag in mod.tags.pub:
            labels[str(pub_tag.lock)] = pub_tag.lock
            users.setdefault(str(pub_tag.lock), 'the lock of flutter.pub(name = "%s")' % pub_tag.name)
            if mod.is_root:
                root_locks[str(pub_tag.lock)] = True
        for model_tag in mod.tags.swiftpm_model:
            if model_tag.lock != None:
                labels[str(model_tag.lock)] = model_tag.lock
                users.setdefault(str(model_tag.lock), "the lock of flutter.swiftpm_model(model = %s)" % _workspace_label(model_tag.model))
    names = sorted(labels.keys())
    present = []
    first_locks = {}
    for name in names:
        module_ctx.watch(labels[name])
        if module_ctx.path(labels[name]).exists:
            present.append(name)
        elif name in root_locks:
            first_locks[name] = "does not exist yet"
        else:
            fail("flutter: {file} does not exist. It is {user}; create it, or fix the label.".format(
                file = _workspace_label(labels[name]),
                user = users[name],
            ))
    pub_yaml = dict(zip(present, yaml_to_json(module_ctx, [labels[name] for name in present], present)))
    for name in root_locks:
        if name in first_locks or pub_yaml[name] == {}:
            first_locks.setdefault(name, "is empty")
            pub_yaml[name] = {"packages": {}, "sdks": {}}
    return pub_yaml, first_locks

def _collect_lock_floors(module_ctx, pub_yaml):
    """Collects pub-lock Flutter floors, keyed by lock label string.

    In download mode these are checked at evaluation; in local mode they
    travel with the toolchain registration and each host repo checks them
    once the SDK is read (the version is only known then).
    """
    lock_flutter_constraints = {}
    for mod in module_ctx.modules:
        for pub_tag in mod.tags.pub:
            constraint = lock_flutter_constraint(pub_yaml[str(pub_tag.lock)])
            if constraint:
                lock_flutter_constraints[str(pub_tag.lock)] = constraint
    return lock_flutter_constraints

def _collect_registrations(modules):
    """Validates `flutter.toolchain` tags and groups them by toolchain name."""
    registrations = {}
    for mod in modules:
        for toolchain in mod.tags.toolchain:
            if toolchain.name != _DEFAULT_NAME and not mod.is_root:
                fail("""\
                Only the root module may override the default name for the Flutter toolchain.
                This prevents conflicting registrations in the global namespace of external repos.
                """)
            if toolchain.local_path and not mod.is_root:
                fail("Only the root module may source a Flutter toolchain from a local SDK (local_path); dependencies must request downloadable versions.")
            if toolchain.local_path and toolchain.flutter_version:
                fail("flutter.toolchain(local_path = ...) is mutually exclusive with downloading: set exactly one of local_path and flutter_version.")
            if not toolchain.local_path and not toolchain.flutter_version:
                fail("flutter.toolchain() needs exactly one of flutter_version and local_path.")
            if toolchain.tools_pin != None:
                problem = tools_pin_label_problem(toolchain.tools_pin.repo_name, mod.is_root)
                if problem:
                    fail("flutter.toolchain(name = \"{}\") tools_pin {}: {}".format(toolchain.name, toolchain.tools_pin, problem))
            if toolchain.tools_pin != None and not toolchain.local_path:
                fail((
                    "flutter.toolchain(name = \"{}\") sets tools_pin without local_path: a downloaded " +
                    "release takes its tools pin on its flutter.version(version = \"{}\", tools_pin = ...)."
                ).format(toolchain.name, toolchain.flutter_version))
            if toolchain.name not in registrations.keys():
                registrations[toolchain.name] = []
            registrations[toolchain.name].append(struct(
                version = toolchain.flutter_version,
                local_path = toolchain.local_path,
                tools_pin = toolchain.tools_pin,
                is_root = mod.is_root,
                module = mod.name,
            ))
    return registrations

def _register_local_toolchain(name, local_path, lock_flutter_constraints, tools_pin = None):
    """Registers one local-SDK toolchain and its asset tool repo."""
    flutter_register_toolchains(
        name = name,
        local_path = local_path,
        flutter_constraints = lock_flutter_constraints,
        module_compiler_pin = _module_compiler_pin(name, tools_pin),
    )
    flutter_assets_tool_repo(
        name = name + "_assets_tool",
        local_path = local_path,
        **_asset_tool_pin_attrs(tools_pin)
    )

    # The SDK's packages under the name a downloaded SDK's source has: the Android model links a
    # plugin of the SDK (integration_test) from there.
    flutter_sdk_local_source_repo(
        name = name + "_sdk_source",
        local_path = local_path,
    )
    return struct(version = "", local_path = local_path, source_label = "")

def _register_download_toolchain(name, selected, merged, prebuilt_tools, untracked_packs, tools_pin = None):
    """Registers one downloaded toolchain and its asset tool repo."""
    if selected not in merged.versions:
        fail(unknown_version_message(selected))
    meta = merged.versions[selected]
    version_source_url = custom_source_url(selected, merged.source_urls)
    flutter_register_toolchains(
        name = name,
        flutter_version = selected,
        engine_revision = meta.engine_revision,
        source_sha256 = flutter_source_sha256(selected, merged.versions),
        material_fonts_url = meta.material_fonts_url,
        artifact_sha256s = merged.checksums[selected],
        engine_base_url = custom_engine_base_url(selected, merged.engine_base_urls),
        source_url = version_source_url,
        source_strip_prefix = source_strip_prefix(selected, version_source_url),
        prebuilt_tools = prebuilt_tools,
        untracked_packs = untracked_packs,
        module_compiler_pin = _module_compiler_pin(name, tools_pin),
    )

    # One extraction of the release's source tarball, shared by every SDK
    # package spoke and the asset tool built from its flutter_tools.
    # Declared unconditionally because bzlmod repositories are lazy: a
    # workspace that never references them never fetches the tarball.
    source_label = declare_sdk_source(
        name,
        selected,
        flutter_source_sha256(selected, merged.versions),
        version_source_url,
    )
    flutter_assets_tool_repo(
        name = name + "_assets_tool",
        flutter_version = selected,
        sdk_source = source_label,
        **_asset_tool_pin_attrs(tools_pin)
    )
    return struct(version = selected, local_path = "", source_label = source_label)

def _register_all_toolchains(module_ctx, registrations, merged, lock_flutter_constraints, version_pins = {}):
    """Registers every requested toolchain; returns name → selected info."""
    sources = {}
    for name, requests in registrations.items():
        source = select_toolchain_source(name, requests)
        if source.note:
            # buildifier: disable=print
            print("NOTE: " + source.note)
        sources[name] = source

    # The release's prebuilt tools (`//flutter/private:prebuilt_tools.bzl`):
    # the hub offers the default toolchain's, and each downloaded toolchain
    # of a listed version takes its archives.
    default = sources.get(_DEFAULT_NAME)
    prebuilt = flutter_prebuilt_tools(
        module_ctx,
        default.version if default != None and not default.local_path else "",
    )
    selected_info = {}
    for name, source in sources.items():
        if source.local_path:
            selected_info[name] = _register_local_toolchain(
                name,
                source.local_path,
                lock_flutter_constraints,
                _local_tools_pin(module_ctx, name, registrations[name]),
            )
            continue
        selected_info[name] = _register_download_toolchain(
            name,
            source.version,
            merged,
            prebuilt.tools.get(source.version, {}),
            prebuilt.untracked_packs.get(source.version, {}),
            version_pins.get(source.version),
        )
    return selected_info

def _check_pub_flutter_floor(lock_data, toolchain_info, pub_tag):
    """Fails when the lock's Flutter floor exceeds the pinned toolchain.

    This is the one moment where the SDK that resolved the lock and
    the SDK that will consume it are both in view. Pub does not
    record the resolver's version, but it does record the floor its
    solution needs; a toolchain below that floor cannot compile what
    the lock pins. A local SDK reads its version out of
    bin/cache/flutter.version.json at fetch time, so in local mode
    the floor travels with the toolchain registration (see above)
    and each host repo checks it once the SDK is read; only the
    download-mode pin is checked here.
    """
    flutter_constraint = lock_flutter_constraint(lock_data)
    flutter_version = toolchain_info.version
    if flutter_constraint and flutter_version and version_below_lower_bound(flutter_version, flutter_constraint):
        fail((
            "{lock} was resolved against a newer Flutter than this " +
            "build pins: the lock requires flutter {constraint}, and " +
            "flutter.toolchain() pins {version}.\n" +
            "Either raise flutter.toolchain(flutter_version = ...) or " +
            "re-resolve with the pinned toolchain:\n" +
            "    bazel run @rules_flutter//flutter:pub -- upgrade"
        ).format(
            lock = str(pub_tag.lock),
            constraint = flutter_constraint,
            version = flutter_version,
        ))

def _fail_on_odd_package_name(hub_name, package_name):
    """Refuse a lock package name that cannot survive BUILD emission.

    Pub package names are lowercase letters, digits and underscores, but a
    hand-edited lock can say anything; the name lands in spoke repository
    names, hub aliases and generated target names. Anything holding a quote,
    a backslash, a newline, whitespace or a label separator fails here,
    naming the hub and the package, rather than emitting it into BUILD text.
    """
    for ch in ['"', "\\", "\n", "\r", " ", "\t", ":", "/"]:
        if ch in package_name:
            fail((
                "flutter.pub hub \"{hub}\": package name {name} cannot be " +
                "a Bazel target name. Rename the package rather than " +
                "emitting a hub that cannot name it."
            ).format(
                hub = hub_name,
                name = repr(package_name),
            ))

def _classify_lock_packages(hub_name, lock_label, lock_pkgs):
    """Splits lock packages into hosted, git, path, Flutter-SDK, and all names."""
    hosted = {}
    git = {}
    path_pkgs = {}
    sdk_flutter = {}
    all_package_names = []
    for name, info in lock_pkgs.items():
        _fail_on_odd_package_name(hub_name, name)
        source = info.get("source", "unknown")
        if source == "hosted":
            hosted[name] = info
            all_package_names.append(name)
        elif source == "git":
            desc = info.get("description", {})
            desc = desc if type(desc) == "dict" else {}
            url = desc.get("url", "")
            if type(url) != "string" or not url:
                fail("flutter.pub hub \"{hub}\": git dependency \"{pkg}\" has no url in the lock. Re-resolve the lock.".format(
                    hub = hub_name,
                    pkg = name,
                ))
            path = desc.get("path", ".")
            git[name] = struct(
                version = info.get("version", ""),
                url = url,
                resolved_ref = str(desc.get("resolved-ref", "")).strip(),
                path = git_package_subdir(path if type(path) == "string" else "."),
            )
            all_package_names.append(name)
        elif source == "path":
            desc = info.get("description", {})
            entry_path = desc.get("path", "") if type(desc) == "dict" else ""
            relative_value = desc.get("relative", False) if type(desc) == "dict" else False
            if type(entry_path) != "string" or not entry_path or not is_relative_path_dependency(relative_value):
                fail("flutter.pub hub \"{hub}\": path dependency \"{pkg}\" has no workspace-relative path in the lock. Re-resolve the lock with a relative `path:` dependency.".format(
                    hub = hub_name,
                    pkg = name,
                ))
            if is_absolute_lock_path(entry_path):
                fail("flutter.pub hub \"{hub}\": path dependency \"{pkg}\" has absolute path {path} in the lock. Re-resolve the lock with a relative `path:` dependency inside the workspace.".format(
                    hub = hub_name,
                    pkg = name,
                    path = repr(entry_path),
                ))
            refusal = foreign_lock_path_error(hub_name, name, lock_label)
            if refusal:
                fail(refusal)
            path_pkgs[name] = struct(
                path = workspace_relative_lock_path(hub_name, name, lock_label, entry_path),
                version = info.get("version", ""),
            )
            all_package_names.append(name)
        elif source == "sdk":
            if name in _FLUTTER_SDK_PACKAGES:
                sdk_flutter[name] = info
                all_package_names.append(name)
            elif name != "sky_engine":
                fail(_unserved_sdk_package_error(hub_name, name, info))
        else:
            fail((
                "flutter.pub hub \"{hub}\": package \"{pkg}\" {version} has source \"{source}\", which " +
                "flutter.pub cannot serve: it serves hosted, git, path and sdk entries. Depend on the package " +
                "from a pub server, a git repository or a path inside the workspace, run `flutter pub get`, " +
                "and commit the lock."
            ).format(hub = hub_name, pkg = name, version = info.get("version", ""), source = source))
    return hosted, git, path_pkgs, sdk_flutter, all_package_names

def _create_swiftpm_spokes(hub_name, pub_tag, module_ctx):
    """Creates one `swiftpm_package` spoke per SwiftPM pin.

    Reads the `swift_package_resolved` file, validates the sha256 and
    build-file dicts against it, and creates a
    `<hub>__swiftpm-<identity>` repo per pin. Unpinned entries still get a
    repo: it fails at fetch time (before any download) naming the
    `swift_package_sha256` fix. A `swift_package_build_files` entry swaps
    the generated BUILD file for a hand-written one; that file sees the
    package root (`Package.swift`, `Sources/...`, whatever the revision), for
    example `glob(["Sources/**/*.swift"])`.

    Args:
        hub_name: The hub repository name.
        pub_tag: The `flutter.pub` tag.
        module_ctx: The module context, for reading the resolved file.

    The resolved file is read here for the extension's own checks, but
    no hub-wide pin list reaches a spoke: each SwiftPM spoke gets only
    its own pin, and pub plugin spokes read the resolved file and
    checksum table lazily at fetch time. A pin or checksum edit
    therefore never changes a pure-Dart spoke.
    """
    config_error = check_swiftpm_config_present(
        str(pub_tag.swift_package_resolved) if pub_tag.swift_package_resolved else None,
        pub_tag.swift_package_sha256,
        pub_tag.swift_package_build_files,
    )
    if config_error:
        fail(config_error)
    if not pub_tag.swift_package_resolved:
        return
    resolved_label = str(pub_tag.swift_package_resolved)
    pins = read_swiftpm_pins(module_ctx.read(pub_tag.swift_package_resolved), resolved_label)
    if not pins.ok:
        fail(pins.error)
    dicts_error = check_swiftpm_dicts(
        pub_tag.swift_package_sha256,
        pub_tag.swift_package_build_files,
        [pin.identity for pin in pins.pins],
        resolved_label,
    )
    if dicts_error:
        fail(dicts_error)
    for pin in pins.pins:
        classified = classify_swiftpm_pin(pin, pub_tag.swift_package_sha256, hub_name, resolved_label)
        swiftpm_attrs = swiftpm_spoke_attrs(
            hub_name,
            pin,
            classified,
            pub_tag.swift_package_build_files.get(pin.identity),
        )
        swiftpm_package(
            name = swiftpm_attrs.name,
            identity = swiftpm_attrs.identity,
            hub_name = swiftpm_attrs.hub_name,
            archive_url = swiftpm_attrs.archive_url,
            sha256 = swiftpm_attrs.sha256,
            unpinned_error = swiftpm_attrs.unpinned_error,
            build_file = swiftpm_attrs.build_file,
        )
    return

def _has_standalone_swiftpm_model(mod, pub_tag, macos = False):
    """Whether `mod` declares a root `flutter.swiftpm_model` tag covering `pub_tag.lock`."""
    if not mod.is_root:
        return False
    for tag in mod.tags.swiftpm_model:
        is_macos_model = tag.model.name.endswith("_macos.json")
        if is_macos_model != macos:
            continue
        if tag.lock == None or tag.lock == pub_tag.lock:
            return True
    return False

def _collect_pub_hub(
        pub_tag,
        selected_info,
        user_overlay_roots,
        pub_yaml,
        first_locks,
        has_standalone_swiftpm_model = False,
        has_standalone_swiftpm_model_macos = False):
    """Checks one `flutter.pub` tag and classifies its lock for planning.

    Returns:
        A struct with the tag, its hub name, its packages by kind and its
        planning scope: the hosted and git packages, planned by rules_dart's planner
        in the hub's own namespace (`<hub>__<package>`). `first_lock` is the
        message of a hub whose lock does not exist yet or is empty, else "".
    """
    hub_name = pub_tag.name

    validate_swift_package_product_deps(hub_name, pub_tag.swift_package_product_deps)
    lock_data = pub_yaml[str(pub_tag.lock)]
    lock_pkgs = lock_packages(lock_data, str(pub_tag.lock))

    toolchain_info = selected_info.get(_DEFAULT_NAME)
    if not toolchain_info:
        fail("flutter.pub() requires a flutter.toolchain() to be registered.")

    _check_pub_flutter_floor(lock_data, toolchain_info, pub_tag)

    hosted_info, git, path_pkgs, sdk_flutter, all_package_names = _classify_lock_packages(hub_name, pub_tag.lock, lock_pkgs)
    cycle_error = cycle_breaks_lock_error(pub_tag.cycle_breaks, all_package_names, sdk_flutter)
    if cycle_error:
        fail(cycle_error)
    resolved_defines = resolve_apple_plugin_defines(hub_name, pub_tag.apple_plugin_defines, pub_tag.ios_plugin_defines)
    if resolved_defines.error:
        fail(resolved_defines.error)
    if resolved_defines.warning:
        # buildifier: disable=print
        print("DEPRECATED: " + resolved_defines.warning)
    resolved_deps = resolve_apple_plugin_deps(hub_name, pub_tag.apple_plugin_deps, pub_tag.ios_plugin_deps)
    if resolved_deps.error:
        fail(resolved_deps.error)
    if resolved_deps.warning:
        # buildifier: disable=print
        print("DEPRECATED: " + resolved_deps.warning)
    defines_error = apple_plugin_defines_lock_error(resolved_defines.defines, all_package_names, sdk_flutter)
    if defines_error:
        fail(defines_error)
    deps_error = apple_plugin_deps_lock_error(resolved_deps.deps, all_package_names, sdk_flutter)
    if deps_error:
        fail(deps_error)
    win_libs_error = windows_link_libs_lock_error(pub_tag.windows_plugin_link_libs, all_package_names, sdk_flutter)
    if win_libs_error:
        fail(win_libs_error)

    # Hosted packages are fetched by checksum only. An entry with no sha256
    # is a lock that predates the field, or was edited by hand; refuse it
    # rather than download unverified bytes.
    hosted = {}
    for name in sorted(hosted_info.keys()):
        info = hosted_info[name]
        desc = info.get("description", {})
        hosted[name] = struct(
            version = info.get("version", ""),
            sha256 = hosted_package_sha256(name, info, pub_tag.lock),
            url = desc.get("url", "https://pub.dev") if type(desc) == "dict" else "https://pub.dev",
        )
    all_package_names = sorted(all_package_names)
    return struct(
        hub_name = hub_name,
        pub_tag = pub_tag,
        overlay_roots = spoke_overlay_roots(user_overlay_roots),
        hosted = hosted,
        git = git,
        path_pkgs = path_pkgs,
        sdk_flutter = sdk_flutter,
        all_package_names = all_package_names,
        apple_plugin_defines = resolved_defines.defines,
        apple_plugin_deps = resolved_deps.deps,
        windows_plugin_link_libs = {k: list(v) for k, v in pub_tag.windows_plugin_link_libs.items()},
        kinds = {name: str(info.get("dependency", "")) for name, info in lock_pkgs.items() if type(info) == "dict"},
        toolchain_info = toolchain_info,
        scope = struct(hosted = hosted, git = git),
        first_lock = _first_lock_message(hub_name, pub_tag.lock, first_locks[str(pub_tag.lock)]) if str(pub_tag.lock) in first_locks else "",
        has_standalone_swiftpm_model = has_standalone_swiftpm_model,
        has_standalone_swiftpm_model_macos = has_standalone_swiftpm_model_macos,
    )

# How deep pub workspaces nest under a lock's directory, at most, for
# `_workspace_dependencies`.
_WORKSPACE_DEPTH = 8

def _workspace_dependencies(module_ctx, lock):
    """The regular dependencies the lock's pubspec and the members of its pub workspace declare.

    pub marks a member's dependencies `transitive` in the lock, which names
    the direct dependencies of the lock's own pubspec only. A workspace a
    member declares is followed too.

    Returns:
        The names; None when a pubspec cannot be read (then every package of
        the lock is taken as a regular dependency).
    """
    found = {}
    level = [module_ctx.path(lock).dirname]
    for _ in range(_WORKSPACE_DEPTH):
        pubspecs = [d.get_child("pubspec.yaml") for d in level]
        for pubspec in pubspecs if lock.repo_name == "" else []:
            module_ctx.watch(pubspec)
        present = [i for i in range(len(pubspecs)) if pubspecs[i].exists]
        decoded = yaml_to_json_or_error(module_ctx, [pubspecs[i] for i in present])
        if decoded.error != None:
            return None
        nested = []
        for k in range(len(present)):
            spec = decoded.data[k]
            deps = spec.get("dependencies") if type(spec) == "dict" else None
            for name in deps if type(deps) == "dict" else []:
                found[name] = True
            members = spec.get("workspace") if type(spec) == "dict" else None
            for member in members if type(members) == "list" else []:
                if type(member) == "string" and member and "*" not in member and not member.startswith("/") and member[1:2] != ":":
                    nested.append(module_ctx.path(str(level[present[k]]) + "/" + member))
        if not nested:
            break
        level = nested
    return sorted(found)

def _plan_hub_graph(module_ctx, hub, plans):
    """Plans one hub's dependency cycles from the planned and the path packages' names.

    Hosted and git packages are planned by rules_dart's planner (`plans`).

    A path package has no server: its pubspec is read here, confined to the
    workspace. `cycle_breaks` drops its edges before the cycles are planned,
    and each break must name a dependency the package's pubspec declares.

    Returns:
        `struct(raw, kept, sccs)`: every package's planned names, the names
        left after `cycle_breaks`, and rules_dart's cycle plan.
    """
    raw = {name: plans[name]["deps"] for name in list(hub.hosted.keys()) + list(hub.git.keys())}
    raw.update(collect_path_deps(module_ctx, hub.hub_name, hub.path_pkgs, hub.pub_tag.lock))
    kept = {}
    for name in sorted(raw.keys()):
        applied = apply_cycle_breaks(name, raw[name], hub.pub_tag.cycle_breaks.get(name, []))
        if applied.error:
            fail(applied.error)
        kept[name] = applied.dependencies
    sccs = plan_scope_sccs(sorted(raw.keys()), {}, [hub.hub_name], hub.hub_name, kept)
    return struct(raw = raw, kept = kept, sccs = sccs)

def _scc_member_spec(hub, member, plans, graph):
    """The `members_json` entry of one cycle member: its coordinates and planned names."""
    if member in hub.hosted:
        pkg = hub.hosted[member]
        return {
            "name": member,
            "source": "hosted",
            "version": pkg.version,
            "sha256": pkg.sha256,
            "url": plans[member]["archive_url"],
            "planned_deps": graph.raw[member],
        }
    if member in hub.git:
        pkg = hub.git[member]
        return {
            "name": member,
            "source": "git",
            "version": pkg.version,
            "url": pkg.url,
            "resolved_ref": pkg.resolved_ref,
            "path": pkg.path,
            "planned_deps": graph.raw[member],
        }
    path_info = hub.path_pkgs[member]
    return {
        "name": member,
        "source": "path",
        "path": path_info.path,
        "version": path_info.version,
        "planned_deps": graph.raw[member],
    }

def _emit_scc_spokes(hub, plans, graph, labels, swiftpm_own, swiftpm_own_macos = {}):
    """Creates one `flutter_pub_scc_package` per dependency cycle of the hub."""
    pub_tag = hub.pub_tag
    swiftpm_attrs = pub_spoke_swiftpm_attrs(
        pub_tag,
        include_ios_native_deps = True,
        has_standalone_swiftpm_model = hub.has_standalone_swiftpm_model,
        has_standalone_swiftpm_model_macos = hub.has_standalone_swiftpm_model_macos,
    )
    for repo in sorted(graph.sccs.merged.keys()):
        members = graph.sccs.merged[repo]
        for m in members:
            if m in swiftpm_own:
                fail('flutter.pub(name = "{}"): plugin {} is in a dependency cycle ({}) and its swiftpm_model has an `own` entry for it, which a cycle spoke does not build; break the cycle with `cycle_breaks`.'.format(pub_tag.name, repr(m), ", ".join(members)))
            if m in swiftpm_own_macos:
                fail('flutter.pub(name = "{}"): plugin {} is in a dependency cycle ({}) and its swiftpm_model_macos has an `own` entry for it, which a cycle spoke does not build; break the cycle with `cycle_breaks`.'.format(pub_tag.name, repr(m), ", ".join(members)))
        in_cycle = {m: True for m in members}
        outside = {}
        for m in members:
            for label in own_dep_labels(m, [d for d in graph.kept[m] if d not in in_cycle], labels):
                outside[label] = True
        if "flutter" in labels and "flutter" not in in_cycle:
            outside[labels["flutter"]] = True
        flutter_pub_scc_package(
            name = repo,
            repo_name = repo,
            hub_name = hub.hub_name,
            hub_packages = "@%s//:pub_packages.json" % hub.hub_name,
            desktop_libraries = "@%s//:desktop_libraries.bzl" % hub.hub_name,
            members_json = json.encode([_scc_member_spec(hub, m, plans, graph) for m in members]),
            deps = sorted(outside.keys()),
            apple_plugin_defines = {m: hub.apple_plugin_defines[m] for m in members if m in hub.apple_plugin_defines},
            apple_plugin_deps = {
                m: str(hub.apple_plugin_deps[m])
                for m in sorted(hub.apple_plugin_deps)
                if m in in_cycle
            },
            windows_plugin_link_libs = {
                m: hub.windows_plugin_link_libs[m]
                for m in members
                if m in hub.windows_plugin_link_libs
            },
            overlay_roots = hub.overlay_roots,
            package_resolved = swiftpm_attrs.package_resolved,
            package_sha256 = swiftpm_attrs.package_sha256,
            ios_native_deps = swiftpm_attrs.ios_native_deps,
            has_swiftpm_model = swiftpm_attrs.has_swiftpm_model,
            has_swiftpm_model_macos = swiftpm_attrs.has_swiftpm_model_macos,
            swiftpm_own_macos = {m: swiftpm_own_macos[m] for m in members if m in swiftpm_own_macos},
            pubspec_lock = pub_tag.lock,
        )

def _emit_pub_hub(module_ctx, hub, plans, hook_settings, checks_by_model = {}, linux_pkg_config = None):
    """Generates one hub's repositories from its plan.

    Every package repository's attributes are its own: its coordinates, the
    names planning used, its own dependency labels (each the hub's alias,
    `@<hub>//:<dep>`), and the hub-wide plugin configuration. A plugin's
    Android code is not built from these repositories: an app's Android side
    comes from its pinned Gradle model (see //flutter/private/android_model).
    """
    hub_name = hub.hub_name
    pub_tag = hub.pub_tag
    graph = _plan_hub_graph(module_ctx, hub, plans)
    labels = {name: "@%s//:%s" % (hub_name, name) for name in hub.all_package_names}
    swiftpm_own = hub_swiftpm_own(module_ctx, pub_tag, checks_by_model)
    swiftpm_own_macos = hub_swiftpm_own_macos(module_ctx, pub_tag, checks_by_model)

    emit_hub_package_spokes(hub, plans, graph, labels, hook_settings, swiftpm_own, swiftpm_own_macos = swiftpm_own_macos)

    _emit_scc_spokes(hub, plans, graph, labels, swiftpm_own, swiftpm_own_macos)

    # A downloaded version's SDK spokes all link into the toolchain's one
    # shared source extraction; a local SDK's symlink the package out of the
    # local tree.
    declare_sdk_spokes(
        struct(hub_name = hub_name, hub_packages = "@%s//:pub_packages.json" % hub_name),
        sorted(hub.sdk_flutter.keys()),
        hub.toolchain_info,
    )
    _create_swiftpm_spokes(hub_name, pub_tag, module_ctx)

    pub_lock_hub(
        name = hub_name,
        hub_name = hub_name,
        spoke_prefix = hub_name,
        packages = hub.all_package_names,
        scc_targets = hub_scc_targets(graph.sccs.members),
        files = _first_lock_files(hub.first_lock, flutter_pub_hub_files(
            hub_name,
            hub.all_package_names,
            graph.sccs.members,
            pub_tag.swift_package_sha256,
            ios_native_deps_json(
                _hub_product_deps(module_ctx, pub_tag, "swiftpm_model"),
                _hub_product_deps(module_ctx, pub_tag, "swiftpm_model_macos"),
            ),
            hub_package_graph(
                {name: pkg.version for pkgs in (hub.hosted, hub.git, hub.path_pkgs) for name, pkg in pkgs.items()},
                graph.raw,
            ),
            main_packages = _hub_main_packages(module_ctx, hub, graph),
            path_packages = {name: pkg.path for name, pkg in hub.path_pkgs.items()},
            git_refs = {name: pkg.resolved_ref for name, pkg in hub.git.items()},
            linux_pkg_config = linux_pkg_config,
            spm_products = _hub_spm_products(module_ctx, pub_tag),
        )),
        fail_message = hub.first_lock,
    )

def _first_lock_files(message, files):
    """The hub's files; for a hub without a lock yet, `packages/BUILD.bazel` stops with its message too.

    An app's default `pub_packages` is the hub's `packages:main`: without this, an app
    whose package holds the lock would build against no packages and fail on an import.
    """
    if message:
        files["packages/BUILD.bazel"] = "fail(%s)\n" % json.encode(message)
    return files

def _hub_product_deps(module_ctx, pub_tag, model_attr = "swiftpm_model"):
    """The hub's `<identity>:<product>` to label map: its own entries, and those `model_attr` implies."""
    deps = {key: str(pub_tag.swift_package_product_deps[key]) for key in pub_tag.swift_package_product_deps}
    model_label = getattr(pub_tag, model_attr, None)
    if not model_label:
        return deps
    model = read_swiftpm_model_if_present(module_ctx, model_label)
    if model == None:
        return deps

    # `_declare_swiftpm_model_repos` validates and emits unknown-key warnings once per pin.
    check_model(model, str(model_label), warn = False)
    for key, label in swiftpm_model_product_deps(model).items():
        if key in deps:
            fail('flutter.pub(name = "{}"): swift_package_product_deps key {} is also given by its {} {}; remove it from the attribute.'.format(pub_tag.name, repr(key), model_attr, model_label))
        deps[key] = label
    return deps

def _hub_spm_products(module_ctx, pub_tag):
    """The hub's `@<hub>//spm/<identity>:<product>` alias map from `swiftpm_model`, `swiftpm_model_macos`, and `swift_package_product_deps`."""
    products = {}
    for model_attr in ("swiftpm_model", "swiftpm_model_macos"):
        model_label = getattr(pub_tag, model_attr, None)
        if not model_label:
            continue
        model = read_swiftpm_model_if_present(module_ctx, model_label)
        if model != None:
            check_model(model, str(model_label), warn = False)
            for identity, pkg_products in swiftpm_model_hub_products(model).items():
                dst = products.setdefault(identity, {})
                for product, label in pkg_products.items():
                    dst.setdefault(product, label)
    for key in sorted(pub_tag.swift_package_product_deps.keys()):
        identity, _, product = key.partition(":")
        products.setdefault(identity, {})[product] = str(pub_tag.swift_package_product_deps[key])
    return products

def _hub_main_packages(module_ctx, hub, graph):
    """The packages of the hub's `packages:main`: those the project's regular dependencies reach."""
    members = _workspace_dependencies(module_ctx, hub.pub_tag.lock)
    if members == None:
        return None
    return hub_main_packages(hub.all_package_names, hub.kinds, graph.raw, members)

def _register_pub_hubs(module_ctx, selected_info, root_overlay_roots, pub_yaml, first_locks, checks_by_model = {}, linux_pkg_config = None):
    """Plans every `flutter.pub` tag with rules_dart's planner and generates its repositories.

    All hubs are planned together: one listing request per distinct hosted
    package name, none for a package the lockfile facts already plan.

    Returns:
        The facts to record, or None when no tag declares a hosted package.
    """
    hubs = []
    for mod in module_ctx.modules:
        for pub_tag in mod.tags.pub:
            hubs.append(_collect_pub_hub(
                pub_tag,
                selected_info,
                hub_overlay_roots(root_overlay_roots, _overlay_roots_of_module(mod), mod.is_root),
                pub_yaml,
                first_locks,
                has_standalone_swiftpm_model = _has_standalone_swiftpm_model(mod, pub_tag, macos = False),
                has_standalone_swiftpm_model_macos = _has_standalone_swiftpm_model(mod, pub_tag, macos = True),
            ))
    hook_settings = lock_hook_settings(module_ctx, [
        struct(
            name = hub.hub_name,
            isolated = True,
            lock = hub.pub_tag.lock,
            hook_data = hub.pub_tag.hook_data,
            hook_network = hub.pub_tag.hook_network,
        )
        for hub in hubs
    ], "") if hubs else {}
    if not any([hub.hosted or hub.git for hub in hubs]):
        for hub in hubs:
            _emit_pub_hub(module_ctx, hub, {}, hook_settings.get(hub.hub_name, {}), checks_by_model, linux_pkg_config = linux_pkg_config)
        return None

    # The archive fallback scans through rules_dart's scanner; resolving its
    # label on every evaluation keeps cold and warm lockfiles identical.
    touch_scanner_runtime_label(module_ctx)
    recorded = {}
    plan_files = [hub.pub_tag.plan for hub in hubs if hub.pub_tag.plan]
    scope_plans = plan_pub_graph(
        module_ctx,
        [hub.scope for hub in hubs],
        recorded,
        read_pub_plans(module_ctx, plan_files),
        rule = "flutter.pub",
    )
    for hub, plans in zip(hubs, scope_plans):
        _emit_pub_hub(module_ctx, hub, plans, hook_settings.get(hub.hub_name, {}), checks_by_model, linux_pkg_config = linux_pkg_config)
    return recorded

def _overlay_roots_of_module(mod):
    """Overlay roots one module declares, in tag order."""
    roots = []
    for tag in mod.tags.plugin_overlays:
        roots.extend(tag.roots)
    return roots

def _stale_plugin_versions(model, label, locks, pub_yaml):
    """Messages for the plugins whose locked version is not the one the model was pinned with."""
    problems = []
    for lock_label in locks:
        lock = str(lock_label)
        locked = locked_plugin_versions(lock_packages(pub_yaml[lock], lock))
        problems.extend([p for p in plugin_version_problems(model, locked, str(label)) if p not in problems])
    return problems

def _swiftpm_model_labels(module_ctx):
    """The distinct SwiftPM model labels of the root module: its tags' and its hubs' attributes.

    Returns `(label, locks, is_macos)` tuples: the locks a model's plugin versions are compared with,
    and whether the model is for macOS (`swiftpm_model_macos` or `*_macos.json`). A
    `flutter.swiftpm_model` tag uses its `lock`, else the lock of each `flutter.pub` tag of the module;
    a hub's model uses that hub's lock.
    """
    labels = {}
    locks = {}
    is_macos = {}
    for mod in module_ctx.modules:
        if not mod.is_root:
            for pub_tag in mod.tags.pub:
                if pub_tag.swiftpm_model:
                    fail('flutter.pub(name = "{}"): swiftpm_model is root-module-only.'.format(pub_tag.name))
                if pub_tag.swiftpm_model_macos:
                    fail('flutter.pub(name = "{}"): swiftpm_model_macos is root-module-only.'.format(pub_tag.name))
            continue
        for tag in mod.tags.swiftpm_model:
            key = str(tag.model)
            labels[key] = tag.model
            if tag.model.name.endswith("_macos.json"):
                is_macos[key] = True
            for lock in [tag.lock] if tag.lock != None else [pub_tag.lock for pub_tag in mod.tags.pub]:
                if lock not in locks.setdefault(key, []):
                    locks[key].append(lock)
        for pub_tag in mod.tags.pub:
            for model_label, macos in ((pub_tag.swiftpm_model, False), (pub_tag.swiftpm_model_macos, True)):
                if not model_label:
                    continue
                key = str(model_label)
                labels[key] = model_label
                if macos:
                    is_macos[key] = True
                if pub_tag.lock not in locks.setdefault(key, []):
                    locks[key].append(pub_tag.lock)
    return [(labels[key], locks.get(key, []), is_macos.get(key, False)) for key in sorted(labels.keys())]

def _swiftpm_pin_target(label, is_macos = False):
    return _workspace_label(label.same_package_label("swiftpm_pin_macos" if is_macos else "swiftpm_pin"))

def _merge_package_entries(identity, existing, incoming):
    """Merge two model entries for the same package identity and archive sha256."""
    if existing["traits"] != incoming["traits"]:
        fail("swiftpm_model: package {} is pinned with different traits by two models of this module; give each model its own module.".format(identity))
    merged = dict(existing)
    targets = dict(existing["targets"])
    for name, target in incoming["targets"].items():
        if name not in targets:
            targets[name] = target
        elif targets[name] != target:
            fail("swiftpm_model: package {} target {} differs between two models of this module; give each model its own module.".format(identity, name))
    merged["targets"] = targets
    products = dict(existing["products"])
    for product, members in incoming["products"].items():
        if product not in products:
            products[product] = members
        else:
            seen = {m: True for m in products[product]}
            products[product] = list(products[product]) + [m for m in members if m not in seen]
    merged["products"] = products
    return merged

def _merge_dep_repos(identity, existing, incoming):
    """Merge `dep_repos` mappings for a shared package, failing if a transitive pin differs."""
    merged = dict(existing)
    for dep, dep_repo in incoming.items():
        if dep in merged and merged[dep] != dep_repo:
            fail(
                "swiftpm_model: package {} dependency {} differs between two models of this module; give each model its own module.".format(identity, dep),
            )
        merged[dep] = dep_repo
    return merged

def _declare_swiftpm_model_repos(module_ctx, pub_yaml):
    """Declares one lazy `swift_<identity>_<sha256>` repository per package the model's plugins reach."""
    flutter_swiftpm_host(name = "flutter_swiftpm_host")
    checks = {}
    checks_by_model = {}
    binary_specs = {}
    package_specs = {}
    package_entries = {}
    orderedset_repos = []
    for index, (label, locks, is_macos) in enumerate(_swiftpm_model_labels(module_ctx)):
        model = read_swiftpm_model_if_present(module_ctx, label)
        if model == None:
            continue
        check_model(model, str(label))
        stale = _stale_plugin_versions(model, label, locks, pub_yaml)
        if stale:
            fail("\n".join(stale))
        check_id = "check_%d" % index
        checks[check_id] = json.encode({
            "file": _workspace_label(label),
            "pin_target": _swiftpm_pin_target(label, is_macos = is_macos),
            "swift": model["toolchain"]["swift"],
        })
        check_label = "@flutter_swiftpm_checks//:%s" % check_id
        checks_by_model[str(label)] = check_label
        packages = model["packages"]
        reached = swiftpm_model_reached_packages(model)

        # A dependency's repository name is a function of the model, declared or not: a target no plugin
        # reaches may name a package that gets no repository, and fails only if something analyses it.
        # Two models that agree on a package (same sha256) share its repository.
        repos = {identity: swiftpm_model_repo_name(identity, package["source"]["sha256"]) for identity, package in packages.items()}
        binary = swiftpm_binary_repos(model, reached)
        for identity in sorted(binary.keys()):
            for target, repo in sorted(binary[identity].items()):
                if repo not in binary_specs:
                    entry = packages[identity]["targets"][target]
                    binary_specs[repo] = {
                        "identity": identity,
                        "target": target,
                        "url": entry["url"],
                        "checksum": entry["checksum"],
                        "version_checks": [check_label],
                    }
                elif check_label not in binary_specs[repo]["version_checks"]:
                    binary_specs[repo]["version_checks"].append(check_label)
        own_binary = swiftpm_own_binary_repos(model)
        for plugin_name in sorted(own_binary.keys()):
            bin_entries = model["plugins"][plugin_name]["own"]["binary_targets"]
            for target, repo in sorted(own_binary[plugin_name].items()):
                entry = bin_entries[target]
                if repo not in binary_specs:
                    binary_specs[repo] = {
                        "identity": plugin_name,
                        "target": target,
                        "url": entry["url"],
                        "checksum": entry["checksum"],
                        "version_checks": [check_label],
                        "owners": [plugin_name],
                    }
                else:
                    if check_label not in binary_specs[repo]["version_checks"]:
                        binary_specs[repo]["version_checks"].append(check_label)
                    owners = binary_specs[repo].setdefault("owners", [])
                    if plugin_name not in owners:
                        owners.append(plugin_name)
        for identity in sorted(reached.keys()):
            repo = repos[identity]
            if identity == "orderedset" and repo not in orderedset_repos:
                orderedset_repos.append(repo)
            dep_repos = {dep: repos[dep] for dep in swiftpm_model_dep_packages(packages[identity])}
            source_unused = swiftpm_binary_source_unused(packages[identity], reached[identity])
            if repo in package_specs:
                spec = package_specs[repo]
                package_entries[repo] = _merge_package_entries(identity, package_entries[repo], packages[identity])
                spec["reached_targets"] = sorted({t: True for t in spec["reached_targets"] + reached[identity]}.keys())
                spec["binary_repos"] = dict(spec["binary_repos"], **binary.get(identity, {}))
                spec["source_unused"] = spec["source_unused"] and source_unused
                spec["dep_repos"] = _merge_dep_repos(identity, spec["dep_repos"], dep_repos)
                if check_label not in spec["version_checks"]:
                    spec["version_checks"].append(check_label)
                continue
            package_entries[repo] = packages[identity]
            package_specs[repo] = {
                "binary_repos": binary.get(identity, {}),
                "reached_targets": reached[identity],
                "source_unused": source_unused,
                "identity": identity,
                "dep_repos": dep_repos,
                "version_checks": [check_label],
            }
    flutter_swiftpm_checks(name = "flutter_swiftpm_checks", models = checks)
    for repo in sorted(binary_specs.keys()):
        spec = dict(binary_specs[repo])
        owners = spec.pop("owners", [])
        if owners:
            spec["plugin"] = ", ".join(sorted(owners))
        swiftpm_binary_target(name = repo, **spec)
    for repo in sorted(package_specs.keys()):
        spec = dict(package_specs[repo], package_json = json.encode(package_entries[repo]))
        swiftpm_model_package(name = repo, **spec)
    return struct(checks_by_model = checks_by_model, orderedset_repos = orderedset_repos)

def _toolchain_extension(module_ctx):
    pub_yaml, first_locks = _read_pub_yaml(module_ctx)
    swiftpm_info = _declare_swiftpm_model_repos(module_ctx, pub_yaml)
    checks_by_model = swiftpm_info.checks_by_model

    # Lazy OrderedSet 6.0.3 dependency for ext/flutter_inappwebview_ios/1/.
    # Provenance: CocoaPods trunk OrderedSet 6.0.3 ->
    # https://github.com/Weebly/OrderedSet/archive/refs/tags/v6.0.3.tar.gz
    # (sha256 97c20e51126c924f5eff9c62ff237dfc0820b68460641586eabce3e45e370e7d).
    # Reuses swiftpm_model's OrderedSet repo when already present to avoid
    # duplicate linking, and is never fetched unless flutter_inappwebview_ios
    # is reached on iOS.
    orderedset_repos = swiftpm_info.orderedset_repos
    flutter_orderedset_repo(
        name = "flutter_orderedset",
        swiftpm_repo = orderedset_repos[0] if len(orderedset_repos) == 1 else "",
        conflict = "" if len(orderedset_repos) < 2 else (
            "flutter_inappwebview_ios: the swiftpm_model files of this workspace pin OrderedSet in more than one version ({}), " +
            "and the plugin links one. Pin one OrderedSet version in every swiftpm_model.json (bazel run //:swiftpm_pin)."
        ).format(", ".join(orderedset_repos)),
    )

    # Custom versions first: every later lookup resolves against the merged
    # tables, so a custom release behaves exactly like a stock one.
    custom_tags = _collect_custom_tags(module_ctx.modules)
    merged = merge_custom_versions(custom_tags)
    version_pins = _version_tools_pins(module_ctx, custom_tags)

    # Pub lock floors, collected before any toolchain registers: download mode
    # checks them at evaluation below, while local mode hands them to the
    # host repos, which check them against the local SDK's own version at
    # fetch time (the version is only known once the SDK is read).
    lock_flutter_constraints = _collect_lock_floors(module_ctx, pub_yaml)

    registrations = _collect_registrations(module_ctx.modules)
    selected_info = _register_all_toolchains(module_ctx, registrations, merged, lock_flutter_constraints, version_pins)

    default_cli = selected_info.get(_DEFAULT_NAME)
    cli_version = default_cli.version if default_cli != None else ""
    cli_local_path = default_cli.local_path if default_cli != None else ""
    raw_archives = FLUTTER_SDK_ARCHIVES.get(cli_version, None) if cli_version and not cli_local_path else None
    cli_archives = {
        host: {"archive": entry.archive, "sha256": entry.sha256}
        for host, entry in raw_archives.items()
    } if raw_archives != None else {}
    flutter_cli_sdk_repo(
        name = "flutter_cli_sdk",
        cli_info_json = json.encode({
            "version": cli_version,
            "local_path": cli_local_path,
            "is_custom": bool(cli_version and not cli_local_path and raw_archives == None),
            "archives": cli_archives,
        }),
        local_path = cli_local_path,
    )

    # Collect user-supplied overlay roots from `flutter.plugin_overlays(...)`
    # tags. Each hub consults the root module's roots first, then its own
    # module's roots (see `hub_overlay_roots`): a dependency's overlays
    # never reach the root's hubs or another module's hubs.
    root_overlay_roots = []
    for mod in module_ctx.modules:
        if mod.is_root:
            root_overlay_roots.extend(_overlay_roots_of_module(mod))

    linux_pkg_config = collect_linux_pkg_config(module_ctx.modules)

    # Handle flutter.pub() tags — resolve pubspec.lock with Flutter SDK support.
    recorded = _register_pub_hubs(
        module_ctx,
        selected_info,
        root_overlay_roots,
        pub_yaml,
        first_locks,
        checks_by_model,
        linux_pkg_config = linux_pkg_config,
    )

    # Which repositories are those hubs, for an app's default `pub_packages`,
    # and what gen-l10n writes for each project of their locks.
    register_pub_hubs_index(module_ctx)
    register_l10n_repos(module_ctx, pub_yaml)

    # Don't declare root_module_direct_deps: flutter_register_toolchains creates
    # many repos (iOS, Android, web, desktop, cross-compile per platform) and
    # each user workspace only needs a subset — a macOS-only app doesn't want
    # Android engine repos forced into its use_repo. Declaring a strict subset
    # makes `bazel mod tidy` strip out repos the user actually needs; declaring
    # the full set makes tidy force repos they don't. Letting users maintain
    # their own use_repo lists (rules_python does the same) is the right
    # tradeoff for an extension with this many optional outputs.
    #
    # Reproducible even when planning records facts: every generated repo
    # is a function of the watched inputs and the facts, and the lockfile
    # keeps the facts in their own section. A non-reproducible result would
    # store every generated repo spec (the hub's package graph included)
    # and host-specific recorded inputs in `MODULE.bazel.lock`.
    if recorded:
        return module_ctx.extension_metadata(facts = recorded, reproducible = True)
    return module_ctx.extension_metadata(reproducible = True)

flutter = module_extension(
    implementation = _toolchain_extension,
    tag_classes = {
        "toolchain": _flutter_toolchain,
        "version": _flutter_version,
        "pub": flutter_pub_tag,
        "linux_pkg_config": _flutter_linux_pkg_config,
        "plugin_overlays": _flutter_plugin_overlays,
        "swiftpm_model": _flutter_swiftpm_model,
    },
    doc = "Installs a Flutter SDK toolchain and optionally resolves pub dependencies including Flutter SDK packages.",
)

# Pin extensions also exported here so all Bzlmod extensions live in one file;
# the legacy loads from `//flutter:android.bzl` and `//flutter:ios.bzl` point
# to these same extension definitions and share the same canonical repositories.
android_model = _android_model
apple_model = _apple_model
